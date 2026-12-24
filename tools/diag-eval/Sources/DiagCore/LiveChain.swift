import AVFoundation
import Foundation
import Recognition

/// Live chain settings (such as the app: `LiveListenerConfiguration.preset(profil)` and
/// `AudioService.judgeParameters(level: 0)`).
public struct ChainSettings: Sendable {
    public var configuration: LiveListenerConfiguration
    public var judge: JudgeParameters
    /// Block size in device samples (the app receives a block every ~5 ms; the size only determines how
    /// finely events are bundled, not the detection).
    public var blockSize: Int
    /// Additional delay until evaluation in the app (GPU, main thread), seconds.
    public var arrivalDelay: Double
    /// Silence at the end, so that the last frames are rendered.
    public var tailSeconds: Double

    public init(configuration: LiveListenerConfiguration, judge: JudgeParameters, blockSize: Int = 512,
                arrivalDelay: Double = 0, tailSeconds: Double = 0.8) {
        self.configuration = configuration
        self.judge = judge
        self.blockSize = blockSize
        self.arrivalDelay = arrivalDelay
        self.tailSeconds = tailSeconds
    }

    /// Exactly the values with which the app runs the diagnostic tool, calibration, and lessons of stage 0.
    public static func app(profile: InputProfile) -> ChainSettings {
        let c = LiveListenerConfiguration.preset(profile)
        var j = c.judge
        j.unexpectedThreshold = max(j.unexpectedThreshold, JudgeParameters.forLevel(0).unexpectedThreshold)
        return ChainSettings(configuration: c, judge: j)
    }
}

/// Events of a model run, as they arrive to the subscribers of the app.
public struct Delivery: Sendable {
    /// Arrival in the app (end of the input block + `arrivalDelay`), seconds from start of recording.
    public var arrival: Double
    public var events: [NoteEvent]
    /// `AudioService.heardKeys` upon arrival: Status after the previous model run-through (the `.heard`
    /// notification of the same run-through doesn't arrive in the app until after the events).
    public var sounding: Set<Int>
    /// Judgments from the sound template comparison that were completed in this block
    /// (`LiveListenerOutput.strikes`; in the app after the events of the same block). A delivery can contain
    /// only judgments. `StrikeVerdict.time` is the time the note-on that requested the judgment was sent.
    /// Empty if there are no sound templates.
    public var verdicts: [Recognition.StrikeVerdict] = []
}

/// “Heard” display after a run of the model.
public struct HeardState: Sendable {
    public var time: Double
    public var keys: Set<Int>
    /// Background noise, with which the tracker's level threshold is just calculating.
    public var floorDB: Float = 0
}

public struct ChainRun: Sendable {
    public var sampleRate: Double
    /// Duration of recording (without attached silence).
    public var duration: Double
    public var deliveries: [Delivery]
    public var heard: [HeardState]
    /// All frames of the live chain (note/onset activation, level, salience), Frame 0 = start of recording.
    public var posteriorgram: Posteriorgram

    /// All note-on events with arrival time, in order of registration.
    public var onEvents: [(event: NoteEvent, arrival: Double)] {
        deliveries.flatMap { d in d.events.filter { $0.kind == .on }.map { ($0, d.arrival) } }
    }

    /// Maximum note activation of a key in the time range.
    public func maxActivation(_ midi: Int, from t0: Double, to t1: Double) -> Float {
        let b = midi - Posteriorgram.lowestMIDI
        guard b >= 0, b < 88, posteriorgram.frameCount > 0 else { return 0 }
        let f0 = max(0, Int((t0 - posteriorgram.startTime) * Posteriorgram.framesPerSecond))
        let f1 = min(posteriorgram.frameCount - 1, Int((t1 - posteriorgram.startTime) * Posteriorgram.framesPerSecond))
        guard f1 >= f0 else { return 0 }
        var m: Float = 0
        for f in f0...f1 { m = max(m, posteriorgram.note[f][b]) }
        return m
    }
}

/// The app's live recognition, rebuilt offline: device blocks → state-dependent sampling rate conversion
/// (22,050 Hz) → `StreamingTranscriber` → `OnlineNoteTracker`.
///
/// This is the same processing as `LiveListener.ingest/feedModel` (Recognition), except that the posterior
/// grammar and the listening indicator are also recorded here. With `listenerEvents(…)` you can check at any
/// time that the result matches the actual `LiveListener` (option `--check-listener`).
///
/// With `verdicts` (sound templates), the chain calculates a verdict for each note event according to
/// `setKeyTemplates` just like the `LiveListener`: each transformed block is sent to the
/// `StrikeVerdictComputer` along with the duration of the sound (previously transformed samples / 22,050 –
/// the time axis of the events), and each note event requests a verdict; the final results are retrieved
/// after each block.
public final class LiveChain {
    public let settings: ChainSettings
    private let model: BasicPitchModel
    private let verdicts: StrikeVerdictComputer?

    public init(model: BasicPitchModel, settings: ChainSettings, verdicts: StrikeVerdictComputer? = nil) {
        self.model = model
        self.settings = settings
        self.verdicts = verdicts
    }

    public func run(_ audio: MonoAudio) throws -> ChainRun {
        let config = settings.configuration
        let transcriber = StreamingTranscriber(model: model, configuration: config.streaming)
        let tracker = OnlineNoteTracker(parameters: config.tracker, noiseFloorDB: max(-120, min(0, config.noiseFloorDB)))
        let resampler = BlockResampler(inputRate: audio.sampleRate, outputRate: BasicPitchModel.sampleRate)
        var all = Posteriorgram.empty
        var deliveries: [Delivery] = []
        var heard: [HeardState] = []
        let input = audio.samples + [Float](repeating: 0, count: Int(settings.tailSeconds * audio.sampleRate))
        let block = max(16, settings.blockSize)
        verdicts?.reset()
        var streamSamples = 0
        var i = 0
        while i < input.count {
            let end = min(i + block, input.count)
            let converted = resampler.process(Array(input[i..<end]))
            i = end
            guard !converted.isEmpty else { continue }
            let arrival = Double(end) / audio.sampleRate + settings.arrivalDelay
            // Like `LiveListener.feedModel`: audio to the match, then the model, then the final judgments.
            verdicts?.append(converted, startTime: Double(streamSamples) / BasicPitchModel.sampleRate)
            streamSamples += converted.count
            var events: [NoteEvent] = []
            var before: Set<Int> = []
            if let pg = try transcriber.process(converted), pg.frameCount > 0 {
                before = tracker.soundingNotes
                events = tracker.process(pg)
                all.append(pg)
                if let verdicts { for e in events where e.kind == .on { verdicts.request(onset: e.time) } }
                heard.append(HeardState(time: pg.time(ofFrame: pg.frameCount - 1), keys: tracker.soundingNotes,
                                        floorDB: tracker.effectiveNoiseFloorDB))
            }
            let ready = verdicts?.poll() ?? []
            if !events.isEmpty || !ready.isEmpty {
                deliveries.append(Delivery(arrival: arrival, events: events, sounding: before, verdicts: ready))
            }
        }
        return ChainRun(sampleRate: audio.sampleRate, duration: audio.duration, deliveries: deliveries, heard: heard,
                        posteriorgram: all)
    }

    /// Same recording by the real `LiveListener` (note-on events) - Counterexample.
    public func listenerEvents(_ audio: MonoAudio) -> [NoteEvent] {
        var config = settings.configuration
        config.maximumBacklogSeconds = .infinity
        let listener = LiveListener(model: model, configuration: config)
        listener.start()
        let input = audio.samples + [Float](repeating: 0, count: Int(settings.tailSeconds * audio.sampleRate))
        let block = max(16, settings.blockSize)
        var out: [NoteEvent] = []
        var i = 0
        while i < input.count {
            let end = min(i + block, input.count)
            for o in listener.processSynchronously(samples: Array(input[i..<end]), sampleRate: audio.sampleRate) {
                if case .notes(let e) = o { out += e.filter { $0.kind == .on } }
            }
            i = end
        }
        listener.stop()
        return out
    }
}

/// State-dependent resampling transformation like `Recognition.StreamResampler` (package-internal): a
/// permanently retained `AVAudioConverter` (max quality, Prime mode "normal" ⇒ no time shift), input in
/// blocks with `.noDataNow` so that the filter state is preserved.
final class BlockResampler {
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

/// Estimate the noise floor from a recording when the calibrated value of the app is unknown: 50-ms window
/// like `NoiseFloorEstimator`, of which the quietest 20% (pauses), from which the 90th percentile -
/// corresponds to `NoiseFloorResult.recommendedTrackerFloorDB` of a silence measurement.
public enum NoiseFloorGuess {
    public static func windowLevels(_ audio: MonoAudio) -> [Float] {
        var est = NoiseFloorEstimator(sampleRate: audio.sampleRate, windowSeconds: 0.05)
        est.add(audio.samples)
        return est.windowLevelsDB
    }

    public static func estimate(levels: [Float]) -> Float? {
        let s = levels.filter { $0.isFinite && $0 > -140 }.sorted()
        guard s.count >= 10 else { return nil }
        let quiet = Array(s.prefix(max(5, s.count / 5)))
        let idx = Int((Double(quiet.count - 1) * 0.9).rounded())
        return max(-100, min(-20, quiet[idx]))
    }
}
