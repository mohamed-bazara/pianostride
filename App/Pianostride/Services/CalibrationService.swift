import AVFoundation
import Foundation
import MusicCore
import Observation
import Persistence
import Recognition
import SoundEngine

/// Collects input blocks thread-safe (consumer of `InputTap`, runs on its queue).
///
/// Why a collector of its own instead of `Recorder`? Calibration and diagnostics need the samples in memory
/// (evaluation) and the host time of every block (latency, strike time from live recognition → sample index).
final class InputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [Float] = []
    private var anchorList: [(index: Int, host: Double)] = []
    private var rate: Double = 0

    func append(_ block: InputBlock) {
        lock.withLock {
            if rate == 0 { rate = block.sampleRate }
            anchorList.append((buffer.count, block.captureHostTime))
            buffer += block.samples
        }
    }

    var sampleRate: Double { lock.withLock { rate } }
    var count: Int { lock.withLock { buffer.count } }
    var samples: [Float] { lock.withLock { buffer } }
    var firstHostTime: Double? { lock.withLock { anchorList.first?.host } }
    var seconds: Double { lock.withLock { rate > 0 ? Double(buffer.count) / rate : 0 } }

    /// Sample index for a host time (through the block anchors); nil before the first block.
    func index(forHost t: Double) -> Int? {
        lock.withLock {
            guard rate > 0, let first = anchorList.first else { return nil }
            var best = first
            for a in anchorList where a.host <= t { best = a }
            return max(0, best.index + Int(((t - best.host) * rate).rounded()))
        }
    }

    /// Blocks with host time of the first sample (for `LatencyMeasurer.addRecording`).
    var blocks: [(samples: ArraySlice<Float>, host: Double)] {
        lock.withLock {
            anchorList.enumerated().map { i, a in
                let end = i + 1 < anchorList.count ? anchorList[i + 1].index : buffer.count
                return (buffer[a.index..<end], a.host)
            }
        }
    }
}

/// Errors in the measurement processes (German for the display).
enum MeasurementError: LocalizedError {
    case notListening(String?)
    case noAudio
    case noStrike
    case skipped
    /// Use during sound calibration (Back, repeat key).
    case navigate(TemplateRequest)

    var errorDescription: String? {
        switch self {
        case .notListening(let reason):
            return reason ?? "The audio input can't be started. Has microphone access been granted?"
        case .noAudio:
            return "No audio data is arriving from the input. Is the right input device selected?"
        case .noStrike:
            return "No key press heard. Please strike the key clearly and hold it for about a second."
        case .skipped:
            return "Skipped."
        case .navigate:
            return nil
        }
    }
}

/// Control request during sound calibration.
enum TemplateRequest: Equatable {
    case skip, back, redo
}

/// Calibration: Noise, level, test tones (tuning), latency, sound templates, devices and profile.
///
/// Why a service instead of logic in the views? The same measurements are run during the initial start
/// (briefly) and during setup (completely); the results should remain consistent between the two and be saved
/// at the end as a profile for each input device.
@MainActor
@Observable
final class CalibrationService {
    /// What is being measured right now.
    enum Job: Hashable {
        case noise, level, tone(Int), latency, templates

        var key: String {
            switch self {
            case .noise: return "noise"
            case .level: return "level"
            case .tone(let m): return "tone-\(m)"
            case .latency: return "latency"
            case .templates: return "templates"
            }
        }

        /// Which profile value comes from this measurement (all test notes together give the tuning). The
        /// sound calibration saves by itself once all 61 keys are recorded.
        var profileKey: String? {
            switch self {
            case .noise, .level, .latency: return key
            case .tone: return CalibrationService.tuningKey
            case .templates: return nil
            }
        }
    }

    nonisolated static let tuningKey = "tuning"

    /// Test notes of the listening test: lowest key, middle C, highest key.
    static let testTones = [KeyboardRange.lowest, KeyboardRange.middleC, KeyboardRange.highest]

    weak var coordinator: OnboardingCoordinator?
    var app: AppModel? { coordinator?.app }

    // MARK: Condition of the measurements

    private(set) var running: Job?
    private(set) var progress: Double = 0
    /// Instructions for the user during a measurement.
    private(set) var prompt = ""
    private(set) var errors: [String: String] = [:]

    var noise: NoiseFloorResult?
    var level: LevelCheckResult?
    var tones: [Int: TuningResult] = [:]
    var latency: LatencyResult?
    /// The latency came from the multiplayer test (cable): never exactly 5 ms, but still saved.
    @ObservationIgnored private var latencyIsTapAlong = false

    /// Active profile of the selected input device (from the database).
    var activeProfile: CalibrationProfileRecord?
    private(set) var savedMessage: String?
    /// Measurement values of this session, which are in the active profile (`Job.profileKey`).
    private(set) var persisted: Set<String> = []
    /// Device for which the last save was made (display "Saved for ...").
    private(set) var savedDeviceName: String?
    /// Profile line that created this session: Update additional measurements instead of creating a new line
    /// for each measurement (history = one line per session and device).
    @ObservationIgnored private var sessionProfileID: Int64?

    // MARK: Devices and monitoring

    private(set) var inputs: [AudioDevice] = []
    private(set) var outputs: [AudioDevice] = []
    var selectedInputID: AudioDeviceID?
    var selectedOutputID: AudioDeviceID?
    private(set) var monitoring: MonitoringStatus = .off
    var monitoringVolume: Float = 0.8 {
        didSet { app?.audio.engine.monitoringVolume = monitoringVolume }
    }
    @ObservationIgnored private var deviceObserver: AudioDeviceObserver?

    // MARK: Sound calibration (61 keys)

    private(set) var templateDone: Set<Int> = []
    private(set) var templateCurrent: Int?
    /// The last one was a wrong key during sound calibration (note “belongs to: …”).
    private(set) var templateHeardOther: Int?
    /// Only an overtone of the low key we are looking for arrived (e.g. C4 for F2): not a wrong key, but the
    /// key itself was too weak for a clean recording.
    private(set) var templateHeardOvertone = false
    /// In short, when the current key has been pressed (green check mark).
    private(set) var templateJustRecorded: Int?
    @ObservationIgnored private var templateRequest: TemplateRequest?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Did this service start the listening (then does it end it again)?
    @ObservationIgnored private var startedListening = false
    /// Counts `releaseListening`: A start that is still running when leaving the view (right-click, first
    /// loading of the model) detects that no one wants to listen anymore - even if it came from a non-saved
    /// task (button "Listen", monitoring).
    @ObservationIgnored private var releaseGeneration = 0
    /// Running starts that this service has started (`releaseListening` stops them).
    @ObservationIgnored private var pendingStarts = 0

    private enum Keys {
        static let inputUID = "audio.inputDeviceUID"
        static let outputUID = "audio.outputDeviceUID"
        /// + Folder name: sound templates from aggregate folders for this device have already been copied.
        static let templatesAdoptedPrefix = "calibration.templatesAdopted."
    }

    var isBusy: Bool { running != nil }

    func error(for job: Job) -> String? { errors[job.key] }

    // MARK: Listen

    /// Engine starts when needed, input and recognition via the AudioService.
    func ensureListening() async throws {
        guard let audio = app?.audio else { throw MeasurementError.notListening(nil) }
        guard !audio.isListening else { return }
        let generation = releaseGeneration
        pendingStarts += 1
        await audio.startListening()
        pendingStarts -= 1
        // Exit view while charging (measurement aborted or `releaseListening`): Turn off the microphone
        // immediately if the start-up still completed - otherwise it will remain ownerless.
        if Task.isCancelled || generation != releaseGeneration {
            if audio.isListening { audio.stopListening() }
            throw CancellationError()
        }
        guard audio.isListening else { throw MeasurementError.notListening(audio.lastError) }
        startedListening = true
        applyActiveProfile()
    }

    /// End listening if this service started it or is starting it (when leaving the view), and turn off
    /// monitoring.
    func releaseListening() {
        releaseGeneration += 1
        cancel()
        // A still running start then doesn't turn on the microphone at all (`AudioService`).
        if startedListening || pendingStarts > 0 { app?.audio.stopListening() }
        startedListening = false
        // If someone else continues to listen, keep the monitoring on otherwise (only the display would be
        // off).
        app?.audio.engine.setMonitoring(false)
        monitoring = .off
    }

    /// Cancels the running measurement.
    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Skips the current sound calibration key.
    func skipCurrentKey() { templateRequest = .skip }
    /// Press the back key and record it again.
    func previousKey() { templateRequest = .back }
    /// Disregard the recording of the current key and wait again (e.g., after a wrong key).
    func redoCurrentKey() { templateRequest = .redo }

    private func run(_ job: Job, _ body: @escaping @MainActor () async throws -> Void) {
        guard running == nil else { return }
        running = job
        progress = 0
        prompt = ""
        errors[job.key] = nil
        task = Task { @MainActor in
            do {
                try await ensureListening()
                try await body()
                await measurementFinished(job)
            } catch is CancellationError {
                // Aborted: no error message.
            } catch {
                errors[job.key] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            running = nil
            progress = 0
            prompt = ""
            templateCurrent = nil
            // Hints of the sound calibration are only valid while it is running (otherwise a red key, for
            // example, would stay on the picture).
            templateHeardOther = nil
            templateHeardOvertone = false
            templateJustRecorded = nil
            task = nil
        }
    }

    /// Does it save measurements immediately? Under Settings yes; during initial startup it only saves
    /// “Continue” (“Skip step” is deliberately discarded there).
    private var autoSaves: Bool { coordinator?.isPresented != true }

    /// After a successful measurement: Mark the value as unsaved and – except on first launch – write it
    /// directly to the profile. Earlier versions: The new noise measurement (−69 dBFS) disappeared after
    /// restarting; “Save to profile” was easily overlooked and also saved under the changing aggregate UID.
    private func measurementFinished(_ job: Job) async {
        guard let key = job.profileKey else { return }
        persisted.remove(key)
        guard autoSaves, hasUnsavedMeasurements else { return }
        do {
            try await saveProfile()
        } catch {
            errors[job.key] = "Measured but not saved: "
                + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    // MARK: Recording components

    /// Takes `seconds` seconds from the input.
    private func capture(seconds: Double, collector: InputCollector = InputCollector(),
                         progressRange: ClosedRange<Double> = 0...1) async throws -> InputCollector {
        guard let engine = app?.audio.engine else { throw MeasurementError.noAudio }
        let token = engine.input.addConsumer { collector.append($0) }
        defer { engine.input.removeConsumer(token) }
        let start = Date()
        while collector.seconds < seconds {
            try await Task.sleep(for: .milliseconds(50))
            if collector.count == 0, Date().timeIntervalSince(start) > 2 { throw MeasurementError.noAudio }
            let p = min(1, collector.seconds / seconds)
            progress = progressRange.lowerBound + p * (progressRange.upperBound - progressRange.lowerBound)
        }
        return collector
    }

    // MARK: Measurements

    /// a) 5 s silence → noise floor; immediately transfers the value to live detection. Digital silence
    ///    (silent/incorrect microphone) not: Your value made the tracker overly sensitive.
    func measureNoise(seconds: Double = 5) {
        run(.noise) { [self] in
            prompt = "Please don't play, and stay quiet …"
            let c = try await capture(seconds: seconds)
            var estimator = NoiseFloorEstimator(sampleRate: c.sampleRate)
            estimator.add(c.samples)
            let result = try estimator.result()
            noise = result
            if result.isUsable { app?.audio.setNoiseFloor(result.recommendedTrackerFloorDB) }
        }
    }

    /// b) Play a few notes → Level ok, too quiet or too loud.
    func checkLevel(seconds: Double = 6) {
        run(.level) { [self] in
            prompt = "Play a few notes at normal strength, low and high ones too …"
            let c = try await capture(seconds: seconds)
            var check = LevelCheck(sampleRate: c.sampleRate, noiseFloorDB: noise?.floorDB ?? -60)
            for b in c.blocks { check.add(Array(b.samples)) }
            level = try check.result()
        }
    }

    /// c) Test tone: press a key → pitch, tuning, transposition, octave.
    func testTone(_ midi: Int) {
        run(.tone(midi)) { [self] in
            prompt = "Now strike \(Self.keyDescription(midi)) and hold it for about a second."
            let strike = try await captureRecognized(expecting: midi, anyKey: true, after: 1.5)
            tones[midi] = try TuningEstimator.estimate(samples: strike.samples, sampleRate: strike.rate,
                                                       expectedMIDI: midi)
        }
    }

    /// e) Latency: Microphone → 5 clicks over the engine; Cable → Play-along test (clicks do not reach the
    ///    cable).
    func measureLatency() {
        let tapAlong = app?.audio.inputProfile == .cable
        run(.latency) { [self] in
            guard let engine = app?.audio.engine else { throw MeasurementError.noAudio }
            let interval = tapAlong ? 0.75 : 0.7
            let countIn = tapAlong ? 4 : 0
            let measured = tapAlong ? 8 : 5
            let events = (0..<(countIn + measured)).map { i in
                SequencedEvent.click(at: 0.4 + Double(i) * interval, accent: i == 0 || i == countIn, tag: i)
            }
            prompt = tapAlong
                ? "Listen to the clicks: after four count-in clicks, play middle C with every click."
                : "Please stay quiet – the app plays five clicks through the speaker."
            let collector = InputCollector()
            let token = engine.input.addConsumer { collector.append($0) }
            defer { engine.input.removeConsumer(token) }
            try await Task.sleep(for: .milliseconds(200))
            let handle = engine.play(events)
            let total = 0.4 + Double(countIn + measured) * interval + 0.6
            let start = Date()
            while Date().timeIntervalSince(start) < total {
                try await Task.sleep(for: .milliseconds(50))
                progress = min(1, Date().timeIntervalSince(start) / total)
            }
            handle.stop()
            var config = LatencyMeasurer.Configuration()
            if tapAlong {
                config.earliest = -0.2
                config.maximumLatency = 0.4
            }
            var measurer = LatencyMeasurer(sampleRate: collector.sampleRate, configuration: config)
            for b in collector.blocks { measurer.addRecording(Array(b.samples), hostTime: b.host) }
            for e in engine.playedLog where e.playbackID == handle.id && e.event.isClick && e.event.tag >= countIn {
                measurer.addEmission(hostTime: e.hostTime)
            }
            latency = measurer.measure()
            latencyIsTapAlong = tapAlong
        }
    }

    // MARK: Sound calibration

    /// d) Press all 61 keys in succession, saving each for 1 second as a CAF.
    ///
    /// Recording only begins when live detection hears the *desired* key (for low keys, the octave above is
    /// also counted, see bass octave tolerance). Earlier versions only waited for "something loud": the release
    /// tail of the previous key or a sound triggered the next recording, and calibration ran automatically.
    /// Now, the user determines the tempo; back, repeat, and skip are possible at any time.
    /// - Parameter only: record only this one key (new).
    func recordTemplates(only: Int? = nil) {
        run(.templates) { [self] in
            let dir = try templateDirectory()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let keys = only.map { [$0] } ?? Array(KeyboardRange.range)
            var i = only == nil ? (keys.firstIndex { !templateDone.contains($0) } ?? keys.count) : 0
            while i < keys.count {
                let midi = keys[i]
                templateCurrent = midi
                templateHeardOther = nil
                templateHeardOvertone = false
                progress = Double(templateDone.count) / Double(KeyboardRange.keyCount)
                prompt = "Key \(midi - KeyboardRange.lowest + 1) of \(KeyboardRange.keyCount): strike \(Self.keyDescription(midi)) and hold it briefly."
                do {
                    let strike = try await captureKey(midi, after: 1.0)
                    try Self.writeCAF(strike.samples, sampleRate: strike.rate,
                                      to: dir.appendingPathComponent("\(midi).caf"))
                    templateDone.insert(midi)
                    templateJustRecorded = midi
                    // Briefly show that it worked, and let the key click.
                    try await Task.sleep(for: .milliseconds(900))
                    templateJustRecorded = nil
                    i += 1
                    if only == nil { while i < keys.count && templateDone.contains(keys[i]) { i += 1 } }
                } catch MeasurementError.navigate(let request) {
                    switch request {
                    case .skip: i += 1
                    case .redo: break
                    case .back:
                        if i > 0 { i -= 1 }
                        templateDone.remove(keys[i])
                    }
                }
            }
            progress = Double(templateDone.count) / Double(KeyboardRange.keyCount)
            if templateDone.count == KeyboardRange.keyCount { try await saveProfile() }
            // New or newly recorded keys are immediately valid for comparison.
            applyKeyTemplates()
        }
    }

    /// Discards all sound templates of this input device (e.g., after a failed round).
    func discardTemplates() {
        guard running == nil, let dir = try? templateDirectory() else { return }
        try? FileManager.default.removeItem(at: dir)
        templateDone = []
        applyKeyTemplates()
    }

    /// Wait until the `midi` detection hears, and record for `after` seconds from the strike.
    private func captureKey(_ midi: Int, after: Double) async throws -> (samples: [Float], rate: Double) {
        try await captureRecognized(expecting: midi, anyKey: false, after: after)
    }

    /// Wait until live detection confirms a tone, and record for `after` seconds after that strike.
    ///
    /// Why detection instead of a level? A level trigger already activates when you click the button
    /// (trackpad) or release the tail of the previous key – Earlier versions: The listening test required three
    /// attempts for Middle C. Detection only confirms real tones (partial check).
    /// - Parameters:
    ///   - midi: expected key (deep keys can be recognized over their partials).
    ///   - anyKey: any other securely recognized key also starts the recording (listening test: this is how
    ///     transposition, duo mode and octave errors are never noticed).
    private func captureRecognized(expecting midi: Int, anyKey: Bool, after: Double) async throws -> (samples: [Float], rate: Double) {
        guard let audio = app?.audio else { throw MeasurementError.noAudio }
        let collector = InputCollector()
        let token = audio.engine.input.addConsumer { collector.append($0) }
        defer { audio.engine.input.removeConsumer(token) }
        var judge = audio.judgeParameters(level: 0)
        // Sound templates must contain exactly this key: no recognition via partials (otherwise a sound of
        // another key is considered "recorded" - Earlier versions).
        if !anyKey { judge.bassHarmonicToleranceBelow = nil }
        var filter = ExpectationFilter(parameters: judge)
        let parameters = filter.parameters
        var onsetHost: Double?
        let expected: Set<Int> = [midi]
        // Only strikes from now on: The click on the measurement button (trackpad) or the release tail of the
        // previous key is required, but its message will arrive immediately afterwards – during the listening
        // test, every key that is clearly recognized counts (as in the lessons, Earlier versions).
        let since = HostClock.now() + 0.1
        let sub = audio.subscribe { [weak self] allEvents in
            guard onsetHost == nil else { return }
            let events = allEvents.filter { $0.kind != .on || $0.time >= since }
            guard events.contains(where: { $0.kind == .on }) else { return }
            // The desired key itself, clearly struck, always counts - even if the tracker has marked it as
            // partial/uncertain in the same strike.
            if !anyKey, let direct = events.first(where: { $0.kind == .on && $0.midi == midi && $0.confidence >= 0.5 }) {
                onsetHost = direct.time
                return
            }
            for m in filter.accept(events, expected: expected, sounding: audio.heardKeys) {
                guard m == midi || anyKey else {
                    // An overtone of the low key we are looking for (octave, twelfth …) is not a wrong key:
                    // on a small speaker a low key often arrives mainly like that. It is still only recorded
                    // once the key itself is recognized – otherwise a C4 that was really played by mistake
                    // could end up as the template for F2.
                    let interval = m - midi
                    if midi < 60, [12, 19, 24, 28, 31].contains(interval) {
                        self?.templateHeardOvertone = true
                        self?.templateHeardOther = nil
                    } else {
                        self?.templateHeardOther = m
                        self?.templateHeardOvertone = false
                    }
                    continue
                }
                // Time of the attack of the event that led to `m` (also shown over an octave/partial).
                onsetHost = events.filter { $0.kind == .on }.first { e in
                    e.midi == m || parameters.mapToExpected(e.midi, expected: [m]) == m
                }?.time ?? events.first { $0.kind == .on }?.time
                break
            }
        }
        defer { audio.unsubscribe(sub) }
        templateRequest = nil
        let start = Date()
        while true {
            try await Task.sleep(for: .milliseconds(40))
            if let r = templateRequest { templateRequest = nil; throw MeasurementError.navigate(r) }
            if collector.count == 0, Date().timeIntervalSince(start) > 2 { throw MeasurementError.noAudio }
            if anyKey, onsetHost == nil, Date().timeIntervalSince(start) > 30 { throw MeasurementError.noStrike }
            let rate = collector.sampleRate
            guard let t = onsetHost, rate > 0, let onset = collector.index(forHost: t) else { continue }
            let needed = onset + Int(after * rate)
            if collector.count >= needed {
                let all = collector.samples
                let from = max(0, onset - Int(0.05 * rate))
                return (Array(all[from..<min(all.count, needed)]), rate)
            }
        }
    }

    /// Folder of the sound templates of the selected input device (common for all profiles).
    func templateDirectory() throws -> URL {
        let layout = try app?.data.rootLayout ?? StorageLayout.standard()
        return layout.calibrationDirectory.appendingPathComponent(Self.folderName(forDeviceUID: currentInputUID),
                                                                  isDirectory: true)
    }

    /// Read existing templates (e.g., continue after restarting).
    func loadTemplateState() {
        loadedInputUID = currentInputUID
        guard let dir = try? templateDirectory() else {
            templateDone = []
            applyKeyTemplates()
            return
        }
        adoptAggregateTemplateFolders(into: dir)
        templateDone = CalibrationTemplateFolders.templateKeys(in: dir)
        applyKeyTemplates()
    }

    // MARK: Sound template matching

    @ObservationIgnored private var keyTemplatesTask: Task<Void, Never>?
    /// Status of the templates that were last processed for recognition (folder and latest change) – so that
    /// the same 61 files are not read again each time the facility is opened.
    @ObservationIgnored private var appliedTemplates: String?

    /// It sends the sound templates to the recognition engine as soon as all 61 keys have been recorded;
    /// otherwise, it removes them. It runs already at app startup (via `loadTemplateState`), not only during
    /// setup.
    ///
    /// With the templates, the recognition determines the key of each strike on the spectrum of the
    /// user's keyboard (`StrikeVerdictComputer`) - more accurately than Basic Pitch alone, especially in the
    /// two low octaves.
    private func applyKeyTemplates() {
        guard let audio = app?.audio else { return }
        guard templateDone.count == KeyboardRange.keyCount, let dir = try? templateDirectory() else {
            keyTemplatesTask?.cancel()
            appliedTemplates = nil
            if audio.hasKeyTemplates { audio.setKeyTemplates(nil) }
            return
        }
        let newest = KeyboardRange.range.compactMap { midi in
            (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("\(midi).caf").path))?[.modificationDate] as? Date
        }.max() ?? .distantPast
        let signature = "\(dir.path)|\(newest.timeIntervalSince1970)"
        guard signature != appliedTemplates || !audio.hasKeyTemplates else { return }
        appliedTemplates = signature
        keyTemplatesTask?.cancel()
        keyTemplatesTask = Task { [weak self] in
            let recordings = await Task.detached(priority: .utility) { Self.readKeyTemplates(in: dir) }.value
            guard !Task.isCancelled, let self, self.appliedTemplates == signature else { return }
            // Unreadable files: better without comparison than with incomplete patterns.
            self.app?.audio.setKeyTemplates(recordings.count == KeyboardRange.keyCount ? recordings : nil)
        }
    }

    /// Read the recordings of all the keys (strike anchored at the level increase, as measured during
    /// calibration).
    nonisolated static func readKeyTemplates(in dir: URL) -> [KeyTemplateBank.Recording] {
        KeyboardRange.range.compactMap { midi in
            guard let a = try? readMono(dir.appendingPathComponent("\(midi).caf")), !a.samples.isEmpty else { return nil }
            return StrikeVerdictComputer.recording(midi: midi, samples: a.samples, sampleRate: a.sampleRate)
        }
    }

    /// Once per device: copy sound templates from folders named after the engine's per-process aggregate (up
    /// to Earlier versions, sound calibration always recorded there, see `CalibrationTemplateFolders`). Only
    /// once, so that "Discard All" does not retrieve older recordings on the next startup.
    private func adoptAggregateTemplateFolders(into dir: URL) {
        guard app?.audio.engine.currentInputDevice != nil else { return }
        let key = Keys.templatesAdoptedPrefix + dir.lastPathComponent
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            try CalibrationTemplateFolders.adoptAggregateFolders(in: dir.deletingLastPathComponent(),
                                                                 into: dir.lastPathComponent)
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            // Try again at the next store; the recordings remain where they are.
        }
    }

    // MARK: Profile

    /// UID, under which it would be stored without an input device.
    static let fallbackDeviceUID = "standard"

    /// Stable UID of the input device (never the engine's per-process aggregate, see `AudioDeviceIdentity`).
    var currentInputUID: String {
        app?.audio.engine.currentInputDevice?.uid ?? Self.fallbackDeviceUID
    }

    var currentInputName: String {
        app?.audio.engine.currentInputDevice?.name ?? "Default Input"
    }

    private var currentInputKind: InputKind { app?.audio.inputProfile == .cable ? .cable : .mic }

    /// Tuning deviation (cents) as the median of the test notes with a plausible pitch.
    var measuredTuningCents: Double? {
        let values = tones.values.filter {
            switch $0.hint {
            case .inTune, .slightlyOff, .detuned: return true
            case .transposed, .octaveShifted: return false
            }
        }.map(\.cents).sorted()
        guard !values.isEmpty else { return nil }
        return values[values.count / 2]
    }

    /// Stored measurement values of this session - without measurement errors: digital silence, no signal,
    /// fluctuating click latency (these should not replace a stored value).
    private var freshNoiseFloorDB: Double? { noise.flatMap { $0.isUsable ? Double($0.recommendedTrackerFloorDB) : nil } }
    private var freshGainDB: Double? { level.flatMap { $0.isUsable ? Double($0.playingDB) : nil } }
    private var freshLatencyMs: Double? { latency?.storableMs(allowApproximate: latencyIsTapAlong) }

    private var storableKeys: Set<String> {
        var keys: Set<String> = []
        if freshNoiseFloorDB != nil { keys.insert(Job.noise.key) }
        if freshGainDB != nil { keys.insert(Job.level.key) }
        if freshLatencyMs != nil { keys.insert(Job.latency.key) }
        if measuredTuningCents != nil { keys.insert(Self.tuningKey) }
        return keys
    }

    /// Are there measurement values from this session that are not yet in the profile (e.g., from a skipped
    /// first start step or after an error when saving)?
    var hasUnsavedMeasurements: Bool { !storableKeys.subtracting(persisted).isEmpty }

    /// Is the value of this measurement already stored in the saved profile?
    func isSaved(_ job: Job) -> Bool { job.profileKey.map(persisted.contains) ?? false }

    /// Why a fresh measurement was not saved (nil = saved, running or nothing measured).
    func notSavedReason(_ job: Job) -> String? {
        guard running == nil, !isSaved(job) else { return nil }
        switch job {
        case .noise:
            guard let noise else { return nil }
            if !noise.isUsable { return "Not saved: the microphone delivered only digital silence." }
        case .level:
            guard let level else { return nil }
            if !level.isUsable { return "Not saved: no sound arrived." }
        case .latency:
            guard let latency else { return nil }
            if latency.medianMs == nil { return "Not saved: no click found." }
            if freshLatencyMs == nil { return "Not saved because the measurement fluctuates. The previous value stays." }
        case .tone:
            guard !tones.isEmpty else { return nil }
            if measuredTuningCents == nil { return nil }
        case .templates:
            return nil
        }
        // At first start, "Continue" is saved - "not yet saved" is the normal case there.
        return autoSaves ? "Not saved yet." : nil
    }

    /// Stores the measurement values as an active profile of the input device. Unmeasured values are taken
    /// over from the previous profile.
    ///
    /// The first recording of a session creates a row; subsequent measurements of the same session update it
    /// (date = last measurement) as long as it is the device's active profile. Without a noise measurement
    /// and without a previous profile, the default input profile applies (previously fixed at -60 dBFS – too
    /// high for the cable input at -85 dBFS; since the profile is applied at startup, this took effect
    /// immediately).
    func saveProfile() async throws {
        guard let db = app?.data.deviceDatabase else { return }
        let uid = currentInputUID
        let keys = storableKeys
        let previous = try await db.calibrations.active(forDeviceUID: uid)
        let templatesPath: String? = templateDone.count == KeyboardRange.keyCount
            ? Self.folderName(forDeviceUID: uid) : previous?.templatesPath
        let presetFloor = LiveListenerConfiguration.preset(app?.audio.inputProfile ?? .microphone).noiseFloorDB
        var record = CalibrationProfileRecord(
            inputDeviceUID: uid,
            inputKind: currentInputKind,
            noiseFloorDB: freshNoiseFloorDB ?? previous?.noiseFloorDB ?? Double(presetFloor),
            gainDB: freshGainDB ?? previous?.gainDB,
            latencyMs: max(0, freshLatencyMs ?? previous?.latencyMs ?? 0),
            tuningCents: measuredTuningCents ?? previous?.tuningCents ?? 0,
            templatesPath: templatesPath,
            createdAt: Date(),
            isActive: true)
        if let id = sessionProfileID, previous?.id == id { record.id = id }
        let saved = try await db.calibrations.save(record)
        sessionProfileID = saved.id
        activeProfile = saved
        persisted = keys
        savedDeviceName = currentInputName
        savedMessage = "Saved for “\(currentInputName)”."
        errors["save"] = nil
        applyActiveProfile()
    }

    /// For snapshots only (without database): The example values are considered saved.
    func markSavedForSnapshot(profile: CalibrationProfileRecord, deviceName: String) {
        activeProfile = profile
        persisted = storableKeys
        savedDeviceName = deviceName
    }

    /// Save with error display (for buttons).
    func saveProfileFromUI() {
        Task {
            do { try await saveProfile() } catch {
                errors["save"] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// Loads the active profile of the input device and applies it (at startup, when opening the setup, after
    /// switching devices).
    ///
    /// It takes over a newer profile, which was stored under the per-process UID
    /// "CADefaultDeviceAggregate-<PID>-0" until Earlier versions (`activeAdoptingAggregateProfiles`).
    func loadActiveProfile() async {
        guard let db = app?.data.deviceDatabase else { return }
        let device = app?.audio.engine.currentInputDevice
        let uid = device?.uid ?? Self.fallbackDeviceUID
        let profile: CalibrationProfileRecord?
        if device != nil {
            profile = try? await db.calibrations.activeAdoptingAggregateProfiles(
                forDeviceUID: uid, inputKind: currentInputKind, templatesPath: Self.folderName(forDeviceUID: uid))
        } else {
            profile = try? await db.calibrations.active(forDeviceUID: uid)
        }
        // Have you chosen a different device in the meantime? Then this result no longer belongs here.
        guard uid == currentInputUID else { return }
        activeProfile = profile
        applyActiveProfile()
    }

    /// Take the values of the active profile into account for detection: Background noise → AudioService
    /// (also affects any listening sessions started later; default is used without a profile). A fresh,
    /// usable noise measurement from this session takes precedence. Latency is read directly from
    /// `activeProfile` by `AppModel.latencyCompensation`.
    func applyActiveProfile() {
        guard noise?.isUsable != true else { return }
        app?.audio.setNoiseFloor(activeProfile.map { Float($0.noiseFloorDB) })
    }

    // MARK: Devices

    func refreshDevices() {
        inputs = AudioDevices.inputs()
        outputs = AudioDevices.outputs()
        let engine = app?.audio.engine
        selectedInputID = engine?.currentInputDevice?.id
        selectedOutputID = engine?.currentOutputDevice?.id
        if deviceObserver == nil {
            deviceObserver = AudioDeviceObserver { [weak self] in
                Task { @MainActor in self?.refreshDevices() }
            }
        }
        // Without an own selection, the input follows the system standard (AirPods plugged in, USB microphone
        // unplugged). Then the profile and sound templates of the new device apply – patterns from another
        // microphone would confuse the matching.
        if let loaded = loadedInputUID, loaded != currentInputUID {
            loadedInputUID = currentInputUID
            Task { await loadActiveProfile(); loadTemplateState() }
        }
    }

    /// Input device for which the profile and sound templates were last loaded.
    @ObservationIgnored private var loadedInputUID: String?

    func selectInput(_ id: AudioDeviceID) {
        guard let engine = app?.audio.engine else { return }
        do {
            try engine.setInputDevice(id)
            selectedInputID = id
            if let uid = AudioDevices.device(id: id)?.uid { UserDefaults.standard.set(uid, forKey: Keys.inputUID) }
            noise = nil; level = nil; tones = [:]; latency = nil
            persisted = []; savedMessage = nil; savedDeviceName = nil
            Task { await loadActiveProfile(); loadTemplateState() }
        } catch {
            errors["devices"] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func selectOutput(_ id: AudioDeviceID) {
        guard let engine = app?.audio.engine else { return }
        do {
            try engine.setOutputDevice(id)
            selectedOutputID = id
            if let uid = AudioDevices.device(id: id)?.uid { UserDefaults.standard.set(uid, forKey: Keys.outputUID) }
            if monitoring.isOn { setMonitoring(true) }
        } catch {
            errors["devices"] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// At startup: reset the most recently selected devices (if connected). A noted aggregate UID (previously
    /// selectable in the device list) no longer applies: it is no longer available after a restart; the
    /// system default remains in effect.
    func restoreDeviceSelection() {
        // Monitor device changes from the start, not only when the setup is opened (`refreshDevices`
        // initializes the observer and reloads it when a device change occurs).
        defer { refreshDevices() }
        guard let engine = app?.audio.engine else { return }
        for (key, isInput) in [(Keys.inputUID, true), (Keys.outputUID, false)] {
            guard let uid = UserDefaults.standard.string(forKey: key) else { continue }
            if AudioDeviceIdentity.isProcessAggregate(uid: uid) {
                UserDefaults.standard.removeObject(forKey: key)
                continue
            }
            guard let d = AudioDevices.device(uid: uid) else { continue }
            if isInput { try? engine.setInputDevice(d.id) } else { try? engine.setOutputDevice(d.id) }
        }
    }

    var selectedOutput: AudioDevice? { outputs.first { $0.id == selectedOutputID } }

    /// Monitoring only with headphones/external output (the engine refuses built-in speakers).
    func setMonitoring(_ on: Bool) {
        guard let engine = app?.audio.engine else { return }
        guard on else {
            monitoring = engine.setMonitoring(false)
            return
        }
        let generation = releaseGeneration
        Task {
            // View already left before the task ran: turn off everything.
            guard generation == releaseGeneration else { return }
            do {
                try await ensureListening()
                monitoring = engine.setMonitoring(true, volume: monitoringVolume)
            } catch is CancellationError {
                // Exit view while the microphone is starting up: monitoring remains off.
            } catch {
                monitoring = .refused((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    // MARK: Aids

    /// "middle C (C4, in the Yamaha manual C3)" etc. - Yamaha numbering only as an addition
    /// (docs/GLOSSARY.md, Rule 5).
    static func keyDescription(_ midi: Int) -> String {
        let yamaha = "\(yamahaName(midi)) in the Yamaha manual"
        switch midi {
        case KeyboardRange.lowest: return "the lowest key (\(scientificName(midi)), \(yamaha))"
        case KeyboardRange.middleC: return "middle C (\(scientificName(midi)), \(yamaha))"
        case KeyboardRange.highest: return "the highest key (\(scientificName(midi)), \(yamaha))"
        default: return "\(scientificName(midi)) (Yamaha: \(yamahaName(midi)))"
        }
    }

    /// Yamaha notation (an octave lower than scientific, Middle C = C3) with ♯, note name over
    /// `PitchNaming.standard`.
    nonisolated static func yamahaName(_ midi: Int) -> String {
        let p = SpelledPitch.spelling(forMIDI: midi)
        return PitchNaming.standard.letterName(p) + "\(PitchNaming.yamahaOctave(p))"
    }

    /// Scientific spelling (C4 = Middle C), as everywhere in the app.
    nonisolated static func scientificName(_ midi: Int) -> String { PitchLabel.name(midi) }

    /// Device UIDs contain, for example, colons; only safe characters are allowed as folder names.
    nonisolated static func folderName(forDeviceUID uid: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(uid.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.isEmpty ? "standard" : String(cleaned.prefix(80))
    }

    nonisolated static func writeCAF(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let recorder = Recorder()
        try recorder.start(url: url, format: .caf, sampleRate: sampleRate)
        recorder.append(samples)
        _ = recorder.stop()
    }

    nonisolated static func readMono(_ url: URL) throws -> (samples: [Float], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)) else {
            throw MeasurementError.noAudio
        }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else { throw MeasurementError.noAudio }
        let n = Int(buffer.frameLength)
        return (Array(UnsafeBufferPointer(start: data[0], count: n)), file.processingFormat.sampleRate)
    }
}

// MARK: - Listening test evaluation

/// Clear evaluation of the test tones with operating instructions according to the manual.
struct HearingTestAdvice: Hashable {
    enum Kind { case ok, info, problem }
    var kind: Kind
    var title: String
    var detail: String
}

extension CalibrationService {
    static func advice(for result: TuningResult) -> HearingTestAdvice {
        switch result.hint {
        case .inTune:
            return .init(kind: .ok, title: "Pitch is correct", detail: String(format: "Deviation %+.0f cents – fine.", result.cents))
        case .slightlyOff(let c):
            return .init(kind: .info, title: String(format: "Slightly out of tune (%+.0f cents)", c),
                         detail: "Not critical for recognition. If you want it exact, set the tuning to 440 Hz – [SHIFT] + \(keyDescription(58)), display “40.0” (manual p. 7, 9).")
        case .detuned(let c):
            return .init(kind: .problem, title: String(format: "%.0f cents too %@", abs(c), c > 0 ? "high" : "low"),
                         detail: "The keyboard is out of tune. Set the tuning to 440 Hz: [SHIFT] + \(keyDescription(58)), display “40.0” (manual p. 7, 9).")
        case .transposed(let s):
            return .init(kind: .problem, title: "\(abs(s)) half step\(abs(s) == 1 ? "" : "s") \(s > 0 ? "too high" : "too low")",
                         detail: "Transpose is changed. Back to 0: [SHIFT] + \(keyDescription(54)), display “00” (manual p. 9).")
        case .octaveShifted(let o):
            return .init(kind: .problem, title: "Off by an octave" + (abs(o) > 1 ? " (\(abs(o)) octaves)" : ""),
                         detail: "Duo mode is on or voice 001 is not selected. Duo off: [SHIFT] + middle C (\(scientificName(60)), \(yamahaName(60)) in the Yamaha manual), display “doF”; select voice 001: [VOICE], then [−]/[+] (manual p. 6–9).")
        }
    }
}
