import AVFoundation
import Foundation

/// How the keyboard is connected to the Mac.
public enum InputProfile: String, Sendable, Hashable, Codable, CaseIterable {
    /// Microphone in front of the keyboard speakers (standard on the PSR-F52 without MIDI).
    case microphone
    /// Keyboard headphone output → Line-In/USB interface.
    case cable

    public var displayName: String {
        switch self {
        case .microphone: return "Microphone"
        case .cable: return "Cable"
        }
    }
}

/// Live recognition settings.
public struct LiveListenerConfiguration: Sendable {
    public var profile: InputProfile
    public var tracker: OnlineNoteTracker.Parameters
    /// Default settings for the equalizers (`StepJudge`/`TempoJudge`) tailored to the profile. The
    /// LiveListener itself does not evaluate; the app takes these values into the judges.
    public var judge: JudgeParameters
    public var streaming: StreamingTranscriber.Configuration
    /// Background noise in dBFS (from `NoiseFloorEstimator`); determines the threshold level of the tracker.
    public var noiseFloorDB: Float
    /// Level readings per second.
    public var levelUpdatesPerSecond: Double = 30
    /// From this amount, a sample is considered oversampled (≈ -0.1 dBFS).
    public var clipThreshold: Float = 0.989
    /// If there is more than that much unprocessed audio in the queue (GPU overloaded), new blocks are
    /// discarded instead of letting the delay keep growing.
    public var maximumBacklogSeconds: Double = 1.5

    public init(profile: InputProfile, tracker: OnlineNoteTracker.Parameters, judge: JudgeParameters,
                streaming: StreamingTranscriber.Configuration, noiseFloorDB: Float) {
        self.profile = profile
        self.tracker = tracker
        self.judge = judge
        self.streaming = streaming
        self.noiseFloorDB = noiseFloorDB
    }

    /// Presets per input profile.
    ///
    /// Microphone: Bass octave tolerance is enabled (small speakers barely radiate deep bass notes),
    /// unexpected tones require a lot of evidence (room reverb, overtones). Cable: root note is in the
    /// signal, noise is very low ⇒ no octave tolerance, slightly lower threshold for false tones, higher
    /// distance to the (much lower) noise floor. The values are starting values from Phase 1 (synthetic) and
    /// are adjusted after measurements on the real keyboard (docs/PROTOTYPE-RECOGNITION.md).
    public static func preset(_ profile: InputProfile) -> LiveListenerConfiguration {
        var tracker = OnlineNoteTracker.Parameters()
        var judge = JudgeParameters()
        switch profile {
        case .microphone:
            tracker.gateDB = 12
            judge.bassOctaveToleranceBelow = 48
            judge.unexpectedThreshold = 0.6
            return LiveListenerConfiguration(profile: profile, tracker: tracker, judge: judge,
                                             streaming: .init(), noiseFloorDB: -65)
        case .cable:
            tracker.gateDB = 15
            judge.bassOctaveToleranceBelow = nil
            judge.bassHarmonicToleranceBelow = nil
            judge.unexpectedThreshold = 0.5
            return LiveListenerConfiguration(profile: profile, tracker: tracker, judge: judge,
                                             streaming: .init(), noiseFloorDB: -85)
        }
    }
}

/// Entrance level (for the level display and the over-level warning).
public struct LevelReading: Sendable, Hashable {
    /// Host time (seconds) at the end of the measurement window.
    public var hostTime: Double
    public var rmsDB: Float
    public var peakDB: Float
    /// At least one sample in the window was oversampled.
    public var clipping: Bool
}

/// Currently held (recognized) keys.
public struct HeardKeys: Sendable, Hashable {
    public var hostTime: Double
    public var keys: Set<Int>
}

/// Energy at the partials of each key per model frame (≈ 86 per second), for evaluations that need to
/// determine the course of a pressed key – e.g., whether a half or whole note was held (`KeyReleaseDetector`,
/// Rhythm playing).
public struct KeyLevelFrames: Sendable, Hashable {
    /// Host time per frame in seconds (same time as `NoteEvent.time`).
    public var times: [Double]
    /// Per frame 88 values in dBFS (keys from A0 = `Posteriorgram.lowestMIDI`, `Posteriorgram.partialDB`).
    public var partialDB: [[Float]]

    public init(times: [Double], partialDB: [[Float]]) {
        self.times = times
        self.partialDB = partialDB
    }

    /// Value of a key in frame `i` (nil outside of the 88 keys).
    public func level(midi: Int, frame i: Int) -> Float? {
        let k = midi - Posteriorgram.lowestMIDI
        guard partialDB.indices.contains(i), k >= 0, k < partialDB[i].count else { return nil }
        return partialDB[i][k]
    }
}

public enum LiveListenerOutput: Sendable {
    /// Note on/off; `NoteEvent.time` is host time in seconds (same clock as the sequencer).
    case notes([NoteEvent])
    case heard(HeardKeys)
    case level(LevelReading)
    /// Only when `LiveListener.emitsKeyLevels` is on (otherwise, no one will receive this message).
    case keyLevels(KeyLevelFrames)
    /// Results of the sound template comparison (only with `LiveListener.setKeyTemplates`), ≈ 0.3 s after the
    /// strike. `StrikeVerdict.time` is exactly the `NoteEvent.time` of the note event that requested the
    /// verdict (for multiple messages of the same strike, the first one).
    case strikes([StrikeVerdict])
}

/// Live detection: Input blocks → Resampling (22,050 Hz) → `StreamingTranscriber` (GPU) → `OnlineNoteTracker`
/// → Events with host time.
///
/// Why does the LiveListener take plain samples instead of `InputBlock`? Recognition deliberately depends
/// only on MusicCore (module boundary): the recognition should run without an audio device, e.g. on files or
/// rendered signals. The app connects both sides with one line: `tap.addConsumer { b in
/// listener.process(samples: b.samples, sampleRate: b.sampleRate, hostTime: b.captureHostTime, peak: b.peak)
/// }`.
///
/// Time axis: Each block carries the host time of its first sample. The listener records each block (input
/// second → host time) and maps the model's frame times accordingly. This ensures that the times remain
/// consistent even after discarded blocks or device gaps, and they align with the same clock as
/// `PlayedEvent.hostTime` (self-clock mask, TempoJudge).
///
/// Why a *stateful* converter over all blocks? A new `AVAudioConverter` per block would have the filter
/// retrigger at every block boundary (click sounds every 5–20 ms that the model can interpret as strikes) and
/// lose the filter delay each time.
public final class LiveListener: @unchecked Sendable {
    public let configuration: LiveListenerConfiguration
    /// Serial work queue (never the main thread); outputs are reported to it.
    public let queue = DispatchQueue(label: "de.tastenweg.livelistener", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<UInt8>()

    private let transcriber: StreamingTranscriber
    private let tracker: OnlineNoteTracker

    // Only on `queue`.
    private var resampler: StreamResampler?
    private var inputSeconds = 0.0
    private var streamSamples = 0
    private var anchors: [(input: Double, host: Double)] = []
    private var nextHostGuess: Double?
    private var lastHeard: Set<Int> = []
    private var levelSumSquares: Double = 0
    private var levelPeak: Float = 0
    private var levelCount = 0
    private var levelClipped = false
    /// Sound template matching; nil without templates (then there are no `.strikes`).
    private var strikes: StrikeVerdictComputer?
    /// Time of a requested strike → reported host time of its event. The verdict thus accurately reflects the
    /// time of the event, even if the block anchors change until the verdict (≈ 0.3 s later).
    private var strikeHostTimes: [Double: Double] = [:]

    // Shared (guarded by `lock`).
    private let lock = NSLock()
    private var running = false
    private var backlog = 0.0
    private var dropped = 0
    private var errors = 0
    private var lastErrorText: String?
    private var handler: (@Sendable (LiveListenerOutput) -> Void)?
    private var continuations: [UUID: AsyncStream<LiveListenerOutput>.Continuation] = [:]
    private var heardNow: Set<Int> = []
    private var keyLevelsWanted = false

    public init(model: BasicPitchModel, configuration: LiveListenerConfiguration = .preset(.microphone)) {
        self.configuration = configuration
        transcriber = StreamingTranscriber(model: model, configuration: configuration.streaming)
        tracker = OnlineNoteTracker(parameters: configuration.tracker, noiseFloorDB: configuration.noiseFloorDB)
        queue.setSpecific(key: queueKey, value: 1)
    }

    /// Synchronize on `queue` – directly if already there (call from `onOutput`), otherwise `queue.sync`.
    private func onQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return body() }
        return queue.sync(execute: body)
    }

    /// The model loads itself (takes about 100 ms; do not call on the main thread).
    public convenience init(configuration: LiveListenerConfiguration = .preset(.microphone)) throws {
        try self.init(model: BasicPitchModel(), configuration: configuration)
    }

    // MARK: Control

    /// Return call for all outputs (on `queue`). Alternatively `outputs()` as an AsyncStream.
    public var onOutput: (@Sendable (LiveListenerOutput) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    /// New electricity for all expenses from now on (multiple subscribers possible).
    public func outputs(bufferingNewest limit: Int = 512) -> AsyncStream<LiveListenerOutput> {
        AsyncStream(bufferingPolicy: .bufferingNewest(max(1, limit))) { continuation in
            let id = UUID()
            lock.withLock { continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.continuations[id] = nil }
            }
        }
    }

    public func start() { lock.withLock { running = true } }

    /// Hold on; already stacked blocks will be discarded.
    public func stop() { lock.withLock { running = false } }

    public var isRunning: Bool { lock.withLock { running } }

    /// Additionally report `.keyLevels` (partial energy of all keys per frame)? Standard: off – only
    /// those who analyze the progression of individual keys (Rhythm: Hold) turn it on; the other subscribers
    /// do not receive additional notifications.
    public var emitsKeyLevels: Bool {
        get { lock.withLock { keyLevelsWanted } }
        set { lock.withLock { keyLevelsWanted = newValue } }
    }

    /// Discards all state (new timeline, no sounding notes).
    public func reset() {
        onQueue { resetOnQueue() }
    }

    /// Wait until all inserted blocks are processed.
    public func flush() { onQueue {} }

    /// New noise floor (after calibration), appears from the next block.
    public func setNoiseFloor(_ db: Float) {
        guard db.isFinite else { return }
        queue.async { [tracker] in tracker.noiseFloorDB = max(-120, min(0, db)) }
    }

    /// Sound templates of the user (recordings of single keys) for matching every strike; nil or too few
    /// recordings remove it. The patterns are built on the work queue (converting 61 recordings and two
    /// spectra per key: a few 100 ms in which incoming blocks wait) – so set it before practicing, not
    /// during.
    public func setKeyTemplates(_ recordings: [KeyTemplateBank.Recording]?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.strikes = recordings.flatMap { StrikeVerdictComputer(recordings: $0) }
            self.strikeHostTimes = [:]
        }
    }

    /// Keys for which the comparison has a pattern (empty without sound templates). Waiting for the work
    /// queue.
    public var keyTemplateKeys: [Int] { onQueue { strikes?.keys ?? [] } }

    /// Dropped blocks (back-ups) and model errors - for the diagnostic tool.
    public var droppedBlocks: Int { lock.withLock { dropped } }
    public var modelErrors: Int { lock.withLock { errors } }
    public var lastError: String? { lock.withLock { lastErrorText } }

    /// Currently held keys (snapshot).
    public var soundingNotes: Set<Int> { lock.withLock { heardNow } }

    // MARK: Input

    /// Inserts a block (any thread, returns immediately).
    ///
    /// - Parameters:
    ///   - Samples: Mono samples in device sample rates.
    ///   - hostTime: Host time of the first sample (preferably `InputBlock.captureHostTime`); nil ⇒ connect
    ///     seamlessly to the previous block (files, tests).
    ///   - peak: Amount maximum across all channels before mixing, if known.
    public func process(samples: [Float], sampleRate: Double, hostTime: Double? = nil, peak: Float? = nil) {
        guard sampleRate.isFinite, sampleRate > 0, !samples.isEmpty else { return }
        let seconds = Double(samples.count) / sampleRate
        let accept: Bool = lock.withLock {
            guard running else { return false }
            if backlog > configuration.maximumBacklogSeconds {
                dropped += 1
                return false
            }
            backlog += seconds
            return true
        }
        guard accept else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let isRunning: Bool = self.lock.withLock {
                self.backlog = max(0, self.backlog - seconds)
                return self.running
            }
            guard isRunning else { return }
            self.emit(self.ingest(samples, sampleRate: sampleRate, hostTime: hostTime, peak: peak))
        }
    }

    /// Processes a block synchronously and also returns the outputs (tests, files).
    @discardableResult
    public func processSynchronously(samples: [Float], sampleRate: Double, hostTime: Double? = nil,
                                     peak: Float? = nil) -> [LiveListenerOutput] {
        guard sampleRate.isFinite, sampleRate > 0, !samples.isEmpty else { return [] }
        return onQueue {
            let out = ingest(samples, sampleRate: sampleRate, hostTime: hostTime, peak: peak)
            emit(out)
            return out
        }
    }

    // MARK: Processing (on `queue`)

    private func resetOnQueue() {
        transcriber.reset()
        tracker.reset()
        resampler = nil
        inputSeconds = 0
        streamSamples = 0
        anchors = []
        nextHostGuess = nil
        lastHeard = []
        lock.withLock { heardNow = [] }
        levelSumSquares = 0
        levelPeak = 0
        levelCount = 0
        levelClipped = false
        strikes?.reset()
        strikeHostTimes = [:]
    }

    private func ingest(_ samples: [Float], sampleRate: Double, hostTime: Double?, peak: Float?) -> [LiveListenerOutput] {
        var out: [LiveListenerOutput] = []
        let host = hostTime ?? nextHostGuess ?? inputSeconds
        nextHostGuess = host + Double(samples.count) / sampleRate

        // Re-set the converter when changing the rate and align the model current with the input time so that
        // the time representation current time ≙ input time remains valid.
        if resampler?.inputRate != sampleRate {
            resampler = StreamResampler(inputRate: sampleRate, outputRate: BasicPitchModel.sampleRate)
            let expected = Int((inputSeconds * BasicPitchModel.sampleRate).rounded())
            if expected > streamSamples { feedModel([Float](repeating: 0, count: expected - streamSamples), into: &out) }
        }
        anchors.append((inputSeconds, host))
        if anchors.count > 1_024 { anchors.removeFirst(anchors.count - 1_024) }

        out += levels(samples, sampleRate: sampleRate, host: host, blockPeak: peak)
        inputSeconds += Double(samples.count) / sampleRate

        guard let resampler else { return out }
        let converted = resampler.process(samples)
        feedModel(converted, into: &out)
        return out
    }

    private func feedModel(_ samples: [Float], into out: inout [LiveListenerOutput]) {
        guard !samples.isEmpty else { return }
        // Same time axis as the tracker events: Frame f of the model is at sample f·256 of the signal
        // (`Posteriorgram.time(ofFrame:)`), sample n is therefore at n / 22 050 s.
        strikes?.append(samples, startTime: Double(streamSamples) / BasicPitchModel.sampleRate)
        streamSamples += samples.count
        defer { pollStrikes(into: &out) }
        let pg: Posteriorgram?
        do {
            pg = try transcriber.process(samples)
        } catch {
            lock.withLock {
                errors += 1
                lastErrorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            return
        }
        guard let pg, pg.frameCount > 0 else { return }
        var events = tracker.process(pg)
        for i in events.indices {
            let stream = events[i].time
            events[i].time = hostTime(forStream: stream)
            if let strikes, events[i].kind == .on {
                strikes.request(onset: stream)
                // In the event of multiple reports of the same strike, the comparison retains the first one.
                if strikeHostTimes[stream] == nil { strikeHostTimes[stream] = events[i].time }
            }
        }
        if !events.isEmpty { out.append(.notes(events)) }
        if !pg.partialDB.isEmpty, lock.withLock({ keyLevelsWanted }) {
            let times = (0..<pg.frameCount).map { hostTime(forStream: pg.time(ofFrame: $0)) }
            out.append(.keyLevels(KeyLevelFrames(times: times, partialDB: pg.partialDB)))
        }
        let sounding = tracker.soundingNotes
        if sounding != lastHeard {
            lastHeard = sounding
            lock.withLock { heardNow = sounding }
            out.append(.heard(HeardKeys(hostTime: hostTime(forStream: pg.time(ofFrame: pg.frameCount - 1)), keys: sounding)))
        }
    }

    /// Pick up finished verdicts and convert their time into the host time of the requested event.
    private func pollStrikes(into out: inout [LiveListenerOutput]) {
        guard let strikes else { return }
        var verdicts = strikes.poll()
        for i in verdicts.indices {
            let stream = verdicts[i].time
            verdicts[i].time = strikeHostTimes.removeValue(forKey: stream) ?? hostTime(forStream: stream)
        }
        if !verdicts.isEmpty { out.append(.strikes(verdicts)) }
        // Entries of merged or expired requests: whatever is older than the buffer of the matching no longer
        // gets a verdict.
        if !strikeHostTimes.isEmpty {
            let oldest = Double(streamSamples) / BasicPitchModel.sampleRate - strikes.parameters.historySeconds
            strikeHostTimes = strikeHostTimes.filter { $0.key >= oldest }
        }
    }

    /// Power time (seconds since reset) → Host time via block anchors.
    func hostTime(forStream t: Double) -> Double {
        guard let first = anchors.first else { return t }
        var lo = 0, hi = anchors.count - 1
        if t < first.input { return first.host + (t - first.input) }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if anchors[mid].input <= t { lo = mid } else { hi = mid - 1 }
        }
        let a = anchors[lo]
        return a.host + (t - a.input)
    }

    private func levels(_ x: [Float], sampleRate: Double, host: Double, blockPeak: Float?) -> [LiveListenerOutput] {
        var out: [LiveListenerOutput] = []
        let window = max(1, Int(sampleRate / max(1, configuration.levelUpdatesPerSecond)))
        let clip = configuration.clipThreshold
        if let p = blockPeak, p >= clip { levelClipped = true }
        for (i, v) in x.enumerated() {
            let a = abs(v)
            levelSumSquares += Double(v * v)
            if a > levelPeak { levelPeak = a }
            if a >= clip { levelClipped = true }
            levelCount += 1
            if levelCount >= window {
                let rms = Float((levelSumSquares / Double(levelCount)).squareRoot())
                out.append(.level(LevelReading(hostTime: host + Double(i + 1) / sampleRate,
                                               rmsDB: 20 * log10(max(rms, 1e-9)), peakDB: 20 * log10(max(levelPeak, 1e-9)),
                                               clipping: levelClipped)))
                levelSumSquares = 0
                levelPeak = 0
                levelCount = 0
                levelClipped = false
            }
        }
        return out
    }

    private func emit(_ outputs: [LiveListenerOutput]) {
        guard !outputs.isEmpty else { return }
        let (h, conts): ((@Sendable (LiveListenerOutput) -> Void)?, [AsyncStream<LiveListenerOutput>.Continuation]) =
            lock.withLock { (handler, Array(continuations.values)) }
        for o in outputs {
            h?(o)
            for c in conts { c.yield(o) }
        }
    }
}

/// State-dependent sample rate conversion (mono, Float32) via a permanently running `AVAudioConverter`.
///
/// The converter runs in the “normal” prime mode (standard): it captures silence at the front and outputs
/// *without* filter delay – output sample k is exactly equal to input time k/output rate. To do this, it
/// holds back some samples at the end until the next data arrives; this only delays availability, not the
/// time axis.
final class StreamResampler {
    let inputRate: Double
    let outputRate: Double
    private let inFormat: AVAudioFormat?
    private let outFormat: AVAudioFormat?
    private let converter: AVAudioConverter?

    init(inputRate: Double, outputRate: Double) {
        self.inputRate = inputRate
        self.outputRate = outputRate
        inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false)
        outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1, interleaved: false)
        if inputRate != outputRate, let i = inFormat, let o = outFormat {
            converter = AVAudioConverter(from: i, to: o)
            converter?.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        } else {
            converter = nil
        }
    }

    func process(_ x: [Float]) -> [Float] {
        guard !x.isEmpty else { return [] }
        if inputRate == outputRate { return x }
        guard let converter, let inFormat, let outFormat,
              let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(x.count)),
              let dst = inBuf.floatChannelData?[0] else { return [] }
        x.withUnsafeBufferPointer { src in
            if let base = src.baseAddress { dst.update(from: base, count: x.count) }
        }
        inBuf.frameLength = AVAudioFrameCount(x.count)
        let capacity = AVAudioFrameCount(Double(x.count) * outputRate / inputRate) + 64
        var out: [Float] = []
        out.reserveCapacity(Int(capacity))
        var given = false
        for _ in 0..<16 {
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { break }
            var error: NSError?
            let status = converter.convert(to: outBuf, error: &error) { _, inputStatus in
                if given {
                    // Not `.endOfStream`: The converter should retain its state for the next block.
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                given = true
                inputStatus.pointee = .haveData
                return inBuf
            }
            if outBuf.frameLength > 0, let p = outBuf.floatChannelData?[0] {
                out.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(outBuf.frameLength)))
            }
            if status != .haveData { break }
        }
        return out
    }
}

extension NSLock {
    @inline(__always) func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
