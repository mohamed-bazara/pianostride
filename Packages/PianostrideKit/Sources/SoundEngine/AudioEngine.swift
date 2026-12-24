import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import MusicCore

/// Facade over *one* `AVAudioEngine` for playback, metronome, input and monitoring.
///
/// Wiring:
/// ```
/// click clock (AVAudioSourceNode) ─► clickBus ─┐
/// sampler (piano) ─► pianoEQ ─► pianoReverb ─► pianoBus ─┼─► mainMixer ─► output
/// inputNode ─┬─► monitorBus (monitoring) ───┘
///            └─► sink (InputTap) ─► ring buffer ─► consumers (recognition, recording)
/// ```
///
/// Why one engine instead of separate engines for input and output? Otherwise the sequencer clock and the
/// microphone timestamps would run on two independent render timelines; self-sound mask and latency
/// measurement would need their own clock synchronization. With one engine both sides share the same host
/// time.
///
/// Why an offline mode in the same class? So that tests can verify the actual graph (sampler, click nodes,
/// sequencer planning) without an audio device and faster than in real time—a test platform would not cover
/// sample-accurate timing at all.
///
/// Thread safety: Control methods are serialized over a recursive lock and may be called by any thread
/// (including the main thread); they only block briefly. Exception: `loadInstrument` loads samples (up to
/// ~0.5 s) and should not be on the main thread.
public final class AudioEngine: @unchecked Sendable {
    public enum Mode: Sendable, Equatable {
        /// Genuine Audi device.
        case realtime
        /// Manual rendering without device (tests, export): Render with `renderOffline`.
        case offline(sampleRate: Double, maximumFrameCount: Int)

        public static let offlineDefault = Mode.offline(sampleRate: 48_000, maximumFrameCount: 256)

        var isOffline: Bool { if case .offline = self { return true } else { return false } }
    }

    /// App-wide instance (real-time). A singleton because there is exactly one audio device pair per process,
    /// and two engines would argue over the device, buffer size, and microphone.
    public static let shared = AudioEngine(mode: .realtime)

    public let mode: Mode
    // CoreAudio objects are only created during initialization under `OfflineRenderer.lock` (parallel
    // creation of multiple engines occasionally crashes, measured in parallel test runs).
    /// The AVAudioEngine below. It is replaced by a fresh one (`replaceEngine`) when the input is
    /// disconnected, so that the microphone actually works – i.e., it doesn't get noticed across calls.
    public private(set) var engine: AVAudioEngine
    public let sampler: AVAudioUnitSampler
    public let sequencer: Sequencer
    /// Input (microphone/cable): register consumers with `input.addConsumer`.
    public let input = InputTap()

    let pianoBus: AVAudioMixerNode
    /// Timbre of the piano: a slight treble boost (high shelf) plus level compensation (globalGain). The
    /// grand piano is brighter than the earlier upright sound but quieter, see
    /// `defaultBrightnessDB`/`pianoMakeupGainDB`.
    let pianoEQ: AVAudioUnitEQ
    /// Decent room acoustics for the piano only (clicks and monitoring remain dry, so latency calibration and
    /// the metronome remain sample-accurate without change). Why? The samples are closely microphoned and
    /// completely dry; over laptop speakers, it sounds boxy and digital.
    let pianoReverb: AVAudioUnitReverb
    let clickBus: AVAudioMixerNode
    let monitorBus: AVAudioMixerNode
    private var clickNode: AVAudioSourceNode?
    private var sinkNode: AVAudioSinkNode?

    let lock = NSRecursiveLock()
    public private(set) var sampleRate: Double
    private var setupError: SoundEngineError?
    private var wantsRunning = false
    private(set) var inputConnected = false
    var monitorConnected = false
    private var notifyInstalled = false
    private var configObserver: NSObjectProtocol?
    private var callbacks: [@Sendable (AudioEngine) -> Void] = []
    public private(set) var instrumentResult: InstrumentLoadResult?
    /// Last error when restarting automatically after switching devices (for a hint in the app).
    public private(set) var lastError: SoundEngineError?
    /// Selected input device; is only used when connecting the input (see `setInputDevice`).
    private var selectedInputDevice: AudioDeviceID?
    /// Selected output device (for stable identity only, see `currentOutputDevice`).
    private var selectedOutputDevice: AudioDeviceID?

    public init(mode: Mode = .realtime) {
        self.mode = mode
        // Engines are (in tests) generated in parallel; generate, graph construction and initialization are
        // serialized (CoreAudio otherwise occasionally crashes, see OfflineRenderer.lock).
        OfflineRenderer.lock.lock()
        defer { OfflineRenderer.lock.unlock() }
        engine = AVAudioEngine()
        sampler = AVAudioUnitSampler()
        pianoBus = AVAudioMixerNode()
        pianoEQ = AVAudioUnitEQ(numberOfBands: 1)
        pianoReverb = AVAudioUnitReverb()
        clickBus = AVAudioMixerNode()
        monitorBus = AVAudioMixerNode()
        var rate = 48_000.0
        if case .offline(let r, _) = mode, r > 0 { rate = r }
        sampleRate = rate
        sequencer = Sequencer(sampleRate: rate)
        for node in [sampler, pianoEQ, pianoReverb, pianoBus, clickBus, monitorBus] as [AVAudioNode] { engine.attach(node) }
        configurePianoEQ(gainDB: AudioEngine.defaultBrightnessDB)
        configurePianoReverb(mix: AudioEngine.defaultReverbMix)
        monitorBus.outputVolume = 0
        clickBus.outputVolume = 0.8
        do {
            switch mode {
            case .offline:
                try Self.enableOfflineRendering(engine, mode: mode)
            case .realtime:
                sampleRate = hardwareOutputRate()
            }
            try buildGraph()
            installSamplerNotify()
        } catch {
            setupError = (error as? SoundEngineError) ?? .graphConfigurationFailed(error.localizedDescription)
        }
        observeConfigurationChanges()
    }

    /// Switch a fresh engine to Manual Rendering (Offline mode) at the rate of the mode.
    private static func enableOfflineRendering(_ engine: AVAudioEngine, mode: Mode) throws {
        guard case .offline(let r, let maxFrames) = mode else { return }
        let rate = r > 0 ? r : 48_000
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
            throw SoundEngineError.offlineRenderFailed("Invalid sample rate \(rate) Hz.")
        }
        try engine.enableManualRenderingMode(.offline, format: fmt,
                                             maximumFrameCount: AVAudioFrameCount(max(16, min(4_096, maxFrames))))
    }

    /// Observes device changes of the *current* engine (register again after `replaceEngine`).
    private func observeConfigurationChanges() {
        guard !mode.isOffline else { return }
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in self?.handleConfigurationChange() }
    }

    deinit {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        // Fully unload under the global lock: stop, release all own locks, reset. Otherwise, the later
        // release of the AVAudioEngine will de-initialize its audio units outside of the lock - and CoreAudio
        // will crash (measured: SIGSEGV in caulk with parallel test suites) in parallel with another engine.
        OfflineRenderer.lock.lock()
        engine.stop()
        if notifyInstalled {
            AudioUnitRemoveRenderNotify(sampler.audioUnit, AudioEngine.samplerNotify,
                                        Unmanaged.passUnretained(sequencer).toOpaque())
        }
        for node in [clickNode, sinkNode, sampler, pianoEQ, pianoReverb, pianoBus, clickBus, monitorBus].compactMap({ $0 as AVAudioNode? }) {
            engine.disconnectNodeOutput(node)
            engine.detach(node)
        }
        engine.reset()
        OfflineRenderer.lock.unlock()
        input.stopDelivery()
    }

    // MARK: Graph

    private func hardwareOutputRate() -> Double {
        let r = engine.outputNode.outputFormat(forBus: 0).sampleRate
        return r > 0 ? r : 48_000
    }

    /// (New) Rebuilding the output page for `sampleRate`. The click node is recreated each time because its
    /// format is fixed: if it runs at a different rate than the mixer, the engine inserts a converter in
    /// front of it, and its render timestamps are no longer on the same sample axis as the sampler's (the
    /// sequencer planning would jump).
    private func buildGraph() throws {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw SoundEngineError.graphConfigurationFailed("Invalid sample rate \(sampleRate) Hz.")
        }
        if let old = clickNode {
            engine.disconnectNodeOutput(old)
            engine.detach(old)
        }
        let seq = sequencer
        let node = AVAudioSourceNode(format: mono) { isSilence, timestamp, frameCount, abl in
            let t = timestamp.pointee
            seq.processCycle(sampleTime: t.mSampleTime, frames: Int(frameCount), hostTicks: t.mHostTime,
                             hostValid: t.mFlags.contains(.hostTimeValid))
            if seq.renderClicks(into: abl, sampleTime: t.mSampleTime, frames: Int(frameCount)) {
                isSilence.pointee = true
            }
            return noErr
        }
        engine.attach(node)
        clickNode = node
        for n in [clickBus, pianoBus, monitorBus, pianoReverb, pianoEQ, sampler] as [AVAudioNode] { engine.disconnectNodeOutput(n) }
        // Connect the click branch first: The mixer pulls its inputs in bus order, so the click clock usually
        // plans before the sampler render (the render observer on the sampler ensures the other case is
        // secured, see `Sequencer`).
        try engine.tw_connect(node, to: clickBus, format: mono)
        try engine.tw_connect(clickBus, to: engine.mainMixerNode, format: stereo)
        try engine.tw_connect(sampler, to: pianoEQ, format: stereo)
        try engine.tw_connect(pianoEQ, to: pianoReverb, format: stereo)
        try engine.tw_connect(pianoReverb, to: pianoBus, format: stereo)
        try engine.tw_connect(pianoBus, to: engine.mainMixerNode, format: stereo)
        try engine.tw_connect(monitorBus, to: engine.mainMixerNode, format: stereo)
        if !mode.isOffline {
            let hw = engine.outputNode.outputFormat(forBus: 0)
            let outFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                          channels: max(1, min(2, hw.channelCount)))
            try engine.tw_connect(engine.mainMixerNode, to: engine.outputNode, format: outFormat)
        }
    }

    /// Renderer observer on the sampler (before rendering it): ensures sample-accurate planning if the mixer
    /// pulls the sampler before the click clock.
    private static let samplerNotify: AURenderCallback = { refCon, flags, timestamp, _, frames, _ in
        guard flags.pointee.contains(.unitRenderAction_PreRender) else { return noErr }
        let seq = Unmanaged<Sequencer>.fromOpaque(refCon).takeUnretainedValue()
        let t = timestamp.pointee
        seq.processCycle(sampleTime: t.mSampleTime, frames: Int(frames), hostTicks: t.mHostTime,
                         hostValid: t.mFlags.contains(.hostTimeValid))
        return noErr
    }

    private func installSamplerNotify() {
        guard !notifyInstalled else { return }
        let status = AudioUnitAddRenderNotify(sampler.audioUnit, AudioEngine.samplerNotify,
                                              Unmanaged.passUnretained(sequencer).toOpaque())
        notifyInstalled = status == noErr
    }

    private func configureSequencer() {
        let latency = mode.isOffline ? 0 : engine.outputNode.presentationLatency
        sequencer.configure(sampleRate: sampleRate, midiBlock: sampler.auAudioUnit.scheduleMIDIEventBlock,
                            fallbackUnit: sampler.audioUnit, outputLatency: latency)
    }

    // MARK: Start/stop

    /// Starts the engine (loads the included piano sound first if necessary).
    public func start() throws {
        // Serialize the start (prepare/initialization, loading the sound bank) globally – also in real time:
        // if a real-time engine starts at the same time as an offline engine (export, tests), CoreAudio
        // aborts. Order: first the instance, then global – like all paths that call `start()` under the
        // instance lock (device change, monitoring, input). The other way round, a piano note and a
        // simultaneous device change deadlocked.
        lock.lock(); defer { lock.unlock() }
        OfflineRenderer.lock.lock()
        defer { OfflineRenderer.lock.unlock() }
        if let e = setupError { throw e }
        wantsRunning = true
        if engine.isRunning { return }
        // Has the output device changed rate or channel count since setup? Only then should you perform the
        // appropriate reconfiguration. Example: A Bluetooth headset whose microphone was
        // used for listening switches back to the music profile (44.1 kHz, stereo) from the telephony profile
        // (16 kHz, mono) for about a second after `stopInput`; the system stops the engine for this purpose,
        // and the switch notification occurs only after the next startup. Otherwise, a tone in this gap would
        // continue on the old graph, and the reconfiguration during the notification would cut it off.
        if !mode.isOffline && !graphMatchesHardware() {
            sampleRate = hardwareOutputRate()
            try buildGraph()
            if inputConnected { try connectInput() }
        }
        // Load the sound bank before *every* start, not only after: The sampler loses it as soon as the
        // engine is stopped, reset, or restarted, and then plays its sine standard tone (earlier versions and
        // 2: “Preview beeps”; measured in RealtimeSoundTests). Loaded before starting, it already has them in
        // the first render cycle. Previously, it was loaded after `engine.start()`; tones that triggered
        // playback exactly in that gap then continued to sound like sine waves – for example, when restarting
        // after switching devices shortly after listening.
        instrumentResult = try (instrumentResult?.requested ?? .bundledPiano).load(into: sampler)
        engine.prepare()
        configureSequencer()
        do {
            try engine.start()
        } catch {
            throw SoundEngineError.engineStartFailed(error.localizedDescription)
        }
        // The output latency is only reliable when the device is running.
        configureSequencer()
        if inputConnected { input.startDelivery() }
    }

    /// Stops engine, playback and input/output.
    ///
    /// Explicitly without `OfflineRenderer.lock`: Multiple paths hold the instance lock and then call
    /// `start()` (global lock); a `stop()` that locks globally and then the instance could run into them
    ///. The crash of parallel tests when stopping was due to the `OfflineRenderer`, which
    /// now reuses its engines and no longer stops them.
    public func stop() {
        lock.lock(); defer { lock.unlock() }
        wantsRunning = false
        sequencer.stop()
        engine.stop()
        input.stopDelivery()
    }

    public var isRunning: Bool { engine.isRunning }

    /// Loads an instrument into the sampler (does not load on the main thread).
    @discardableResult
    public func loadInstrument(_ instrument: PianoInstrument) throws -> InstrumentLoadResult {
        lock.lock(); defer { lock.unlock() }
        let result = try instrument.load(into: sampler)
        instrumentResult = result
        return result
    }

    /// Call back after a configuration change (device, sampling rate); occurs on any thread.
    public func addConfigurationChangeHandler(_ handler: @escaping @Sendable (AudioEngine) -> Void) {
        lock.lock(); defer { lock.unlock() }
        callbacks.append(handler)
    }

    /// The engine stops automatically when switching devices; here the graph is brought to the new rate and –
    /// if desired – restarted. A running playback continues at the same point (the sequencer detects the jump
    /// in the sample time).
    private func handleConfigurationChange() {
        lock.lock()
        do {
            // Do not modify without an input and with unchanged output (rate, number of channels): The engine
            // will usually simply continue running, and the modification along with a restart cut off the
            // sound (e.g., if `start()` has already reconfigured the graph appropriately, see there). With an
            // input, it remains a full rebuild, because its format can change independently.
            if inputConnected || !graphMatchesHardware() {
                try rebuildForHardware()
            } else if engine.isRunning {
                configureSequencer() // // Device may have been replaced: Refresh output latency
            }
            if wantsRunning && !engine.isRunning { try start() }
            lastError = nil
        } catch {
            lastError = (error as? SoundEngineError) ?? .engineStartFailed(error.localizedDescription)
        }
        let handlers = callbacks
        lock.unlock()
        for h in handlers { h(self) }
    }

    private func rebuildForHardware() throws {
        guard !mode.isOffline else { return }
        try rebuildGraph(sampleRate: hardwareOutputRate())
    }

    /// Does the output page of the graph still fit the device (sampling rate, number of channels as in
    /// `buildGraph`)?
    private func graphMatchesHardware() -> Bool {
        guard !mode.isOffline else { return true }
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        let built = engine.mainMixerNode.outputFormat(forBus: 0)
        return hardwareOutputRate() == sampleRate && built.sampleRate == sampleRate
            && built.channelCount == max(1, min(2, hardware.channelCount))
    }

    /// Rebuild the output side (switch device, new sampling rate, microphone turned on).
    func rebuildGraph(sampleRate newRate: Double) throws {
        // Offline (tests, export) serialize like Init/Start: Parallel rebuilding of multiple engines breaks
        // in CoreAudio (see OfflineRenderer.lock).
        if mode.isOffline { OfflineRenderer.lock.lock() }
        defer { if mode.isOffline { OfflineRenderer.lock.unlock() } }
        let was = engine.isRunning
        if was { engine.stop() }
        sampleRate = newRate
        try buildGraph()
        if inputConnected { try connectInput() }
        // When reconnecting, the sampler loses its sound bank; `start()` reloads it before each start. If the
        // engine was not running, this will happen on the next start.
        if was { try start() }
    }

    // MARK: Timbre

    /// Standard height boost (dB, cowbell from 4 kHz). Measured: The "Pianostride Grand" keyboard
    /// has approximately 4 dB more energy at 4–8 kHz compared to the previous upright with its +14 dB boost.
    /// A small boost is sufficient for laptop speakers; more will sound quickly dull on the loud attack
    /// levels. (Previous upright: 14 dB, measured with DebugTimbre G4: 4–8 kHz −55 → −45 dB.) New setting key
    /// so that the saved 14 dB boost no longer applies (`SettingsKeys.pianoBrightness`).
    public static let defaultBrightnessDB: Float = 3

    /// Piano level equalization (dB, via `pianoEQ.globalGain`). The grand piano is overall ~6 dB quieter than
    /// the previous upright; +3 dB partially compensates for this. Measured (`loudChordStaysBelowFullScale`,
    /// eight notes v127 with reverb, piano volume 1.0): +4 dB → peak −1.1 dBFS (too tight), +3 dB → −2.1
    /// dBFS; with the app volume set to 0.9, there is still ~1 dB more headroom.
    public static let pianoMakeupGainDB: Float = 3

    /// Largest treble boost (dB). Previously 18 dB for the dull upright; with the grand piano, the level
    /// compensation (+3 dB) and only ~2 dB of headroom for loud chords, a brighter high shelf would clip.
    public static let maxBrightnessDB: Float = 9

    /// Increase in the height of the piano in dB (0 = original sound, up to `maxBrightnessDB`).
    public var pianoBrightnessDB: Float {
        get { pianoEQ.bands.first?.gain ?? 0 }
        set { configurePianoEQ(gainDB: newValue) }
    }

    /// Corner frequency of the height increase (Hz).
    public var pianoBrightnessFrequency: Float = 4_000 {
        didSet { configurePianoEQ(gainDB: pianoBrightnessDB) }
    }

    private func configurePianoEQ(gainDB: Float) {
        pianoEQ.globalGain = AudioEngine.pianoMakeupGainDB
        guard let band = pianoEQ.bands.first else { return }
        band.filterType = .highShelf
        band.frequency = pianoBrightnessFrequency
        band.bandwidth = 1
        band.gain = max(0, min(AudioEngine.maxBrightnessDB, gainDB.isFinite ? gainDB : 0))
        band.bypass = band.gain == 0
    }

    // MARK: Room sound

    /// Standard room portion of the piano (percentage wet). Why `.mediumRoom` with 12%? A small room
    /// (`.smallRoom`) sounds barely different from dry over laptop speakers; a concert hall would blur the
    /// tone and extend the self-sound mask of recognition. A medium room with a low portion gives the tone
    /// air without you hearing "reverb"; its decay (below −20 dB after ~0.3 s) covers `pianoTailSeconds`.
    public static let defaultReverbMix: Float = 12

    /// How long a piano note is audible (and audible by the microphone) after being released: the reverb of
    /// the sound bank plus room reverb. A common constant for all self-sound windows (`SelfSoundMask`,
    /// `PracticePasses.isSelfSound`, muting of the games); it is located in `MusicCore.PianoSound` because
    /// the detection does not depend on the SoundEngine.
    public static let pianoTailSeconds: Double = PianoSound.tailSeconds

    /// Percentage of the piano's room size (0 = dry/off, up to 50).
    public var pianoReverbMix: Float {
        get { pianoReverb.bypass ? 0 : pianoReverb.wetDryMix }
        set { configurePianoReverb(mix: newValue) }
    }

    private func configurePianoReverb(mix: Float) {
        // Set default each time: When disconnecting from an engine, the node resets its parameters (as with
        // EQ, see `replaceEngine`).
        pianoReverb.loadFactoryPreset(.mediumRoom)
        let m = max(0, min(50, mix.isFinite ? mix : 0))
        pianoReverb.wetDryMix = m
        pianoReverb.bypass = m == 0
    }

    // MARK: Volume (0 ... 1)

    public var pianoVolume: Float {
        get { pianoBus.outputVolume }
        set { pianoBus.outputVolume = clampVolume(newValue) }
    }

    public var metronomeVolume: Float {
        get { clickBus.outputVolume }
        set { clickBus.outputVolume = clampVolume(newValue) }
    }

    public var masterVolume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = clampVolume(newValue) }
    }

    func clampVolume(_ v: Float) -> Float { v.isFinite ? min(1, max(0, v)) : 0 }

    // MARK: Playback

    /// Starts a playback (replaces an ongoing one). See `Sequencer.play`. In real-time mode, the engine is
    /// started as needed.
    @discardableResult
    public func play(_ events: [SequencedEvent], tempoFactor: Double = 1, startDelay: Double = 0,
                     from position: Double = 0, loop: ClosedRange<Double>? = nil) -> PlaybackHandle {
        if !mode.isOffline && !engine.isRunning { try? start() }
        return sequencer.play(events, tempoFactor: tempoFactor, startDelay: startDelay, from: position, loop: loop)
    }

    /// Playback with count-in before `from`: The clicks are located before the start position, and the
    /// lead-in is calculated accordingly to the tempo factor.
    @discardableResult
    public func play(_ events: [SequencedEvent], countIn: CountIn, tempoFactor: Double = 1,
                     from position: Double = 0, loop: ClosedRange<Double>? = nil) -> PlaybackHandle {
        var start = position
        if let l = loop, !(l.lowerBound..<l.upperBound).contains(start) { start = l.lowerBound }
        return play(SequencedEvent.withCountIn(events, countIn: countIn, before: start), tempoFactor: tempoFactor, startDelay: countIn.startDelay(tempoFactor: tempoFactor),
                    from: start, loop: loop)
    }

    public func stopPlayback() { sequencer.stop() }
    public func setTempoFactor(_ factor: Double) { sequencer.setTempoFactor(factor) }
    public func setLoop(_ loop: ClosedRange<Double>?) { sequencer.setLoop(loop) }
    /// Audible position in the piece (seconds, original tempo); nil without playback.
    public var currentPosition: Double? { sequencer.currentPosition }
    public func countIn(beats: Int, bpm: Double) -> CountIn { Metronome.countIn(beats: beats, bpm: bpm) }

    /// Single tone immediately (listening training, screen keyboard).
    public func playNote(midi: Int, velocity: Int = 90, duration: Double = 1.0) {
        if !mode.isOffline && !engine.isRunning { try? start() }
        sequencer.playNote(midi: midi, velocity: velocity, duration: duration)
    }

    /// Playback protocol (for `TempoJudge.addSelfSounds` and latency measurement).
    public var playedLog: [PlayedEvent] { sequencer.playedLog }

    // MARK: Offline rendering

    /// Renders `frames` frames (only in offline mode; starts the engine if needed).
    public func renderOffline(frames: Int) throws -> AVAudioPCMBuffer {
        guard case .offline(_, let maxFrames) = mode else { throw SoundEngineError.notInOfflineMode }
        OfflineRenderer.lock.lock()
        defer { OfflineRenderer.lock.unlock() }
        try start()
        let format = engine.manualRenderingFormat
        let block = AVAudioFrameCount(max(16, min(4_096, maxFrames)))
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, frames))),
              let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block),
              let dst = out.floatChannelData, let src = chunk.floatChannelData else {
            throw SoundEngineError.offlineRenderFailed("Render buffer could not be created.")
        }
        let channels = Int(format.channelCount)
        var done = 0
        var stalls = 0
        while done < frames {
            let n = AVAudioFrameCount(min(Int(block), frames - done))
            let status: AVAudioEngineManualRenderingStatus
            do {
                status = try engine.renderOffline(n, to: chunk)
            } catch {
                throw SoundEngineError.offlineRenderFailed(error.localizedDescription)
            }
            switch status {
            case .success:
                let got = Int(chunk.frameLength)
                for c in 0..<channels { (dst[c] + done).update(from: src[c], count: got) }
                done += got
                stalls = 0
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                stalls += 1
                if stalls > 100 { throw SoundEngineError.offlineRenderFailed("Rendering makes no progress.") }
            case .error:
                throw SoundEngineError.offlineRenderFailed("Error while rendering.")
            @unknown default:
                throw SoundEngineError.offlineRenderFailed("Unknown render status.")
            }
        }
        out.frameLength = AVAudioFrameCount(done)
        return out
    }

    /// Renders `seconds` seconds and mixes in mono.
    public func renderOfflineMono(seconds: Double) throws -> [Float] {
        let frames = max(0, Int((seconds.isFinite ? seconds : 0) * sampleRate))
        guard frames > 0 else { return [] }
        let buffer = try renderOffline(frames: frames)
        guard let data = buffer.floatChannelData else { return [] }
        let channels = Int(buffer.format.channelCount)
        let n = Int(buffer.frameLength)
        var out = [Float](repeating: 0, count: n)
        for c in 0..<channels { for i in 0..<n { out[i] += data[c][i] } }
        if channels > 1 { for i in 0..<n { out[i] /= Float(channels) } }
        return out
    }

    // MARK: Input

    /// Connects the input and starts delivery to `input` consumers. Throws an error without microphone
    /// permission (call `MicrophonePermission.request()` beforehand).
    public func startInput() throws {
        guard !mode.isOffline else {
            throw SoundEngineError.inputUnavailable("There is no device input in offline mode (feed blocks with `input.inject`).")
        }
        try MicrophonePermission.requireAuthorized()
        lock.lock(); defer { lock.unlock() }
        if !inputConnected {
            let was = engine.isRunning
            if was { engine.stop() }
            inputConnected = true
            do {
                try connectInput()
            } catch {
                inputConnected = false
                if was { try? start() }
                throw error
            }
        }
        try start()
        input.startDelivery()
    }

    /// It separates the input and shuts down the microphone (monitoring ends with this). Playback and
    /// metronome then continue on a fresh engine without an input side.
    public func stopInput() {
        lock.lock(); defer { lock.unlock() }
        guard inputConnected else { return }
        let was = engine.isRunning
        if was { engine.stop() }
        input.stopDelivery()
        do {
            try replaceEngine()
        } catch {
            // Rare (the graph could not be built on the new engine): Note for the app; it will try again at
            // the next start or device change.
            lastError = (error as? SoundEngineError) ?? .graphConfigurationFailed(error.localizedDescription)
        }
        if was { try? start() }
    }

    /// Replace the AVAudioEngine with a fresh one without an input side and attach the playback graph
    /// (sampler, timbre, buses, click clock) to it. The engine must be stopped in the process.
    ///
    /// Why a new engine instead of just disconnecting the input? Even the first access to `inputNode` turns
    /// on the input side of the shared input/output audio unit, and disconnecting doesn't turn it off: Every
    /// subsequent start—for a piano note or the metronome—opened the microphone, and the orange microphone
    /// dot remained as long as the app was running (Earlier versions). The new engine only activates
    /// `inputNode` with the next `startInput`.
    ///
    /// The sound bank reloads `start()` after wrapping (as before every start). Volumes and sound color are
    /// transferred: When disconnecting from the old engine, the nodes reset their parameters (measured: piano
    /// volume is back to 1 afterwards).
    func replaceEngine() throws {
        // First the instance, then globally – like all paths that call under the instance lock `start()`
        // (device switching, monitoring). Conversely, it could be affected by a device switch in a cross
        // context. Globally, because shutting down and starting an engine can be interrupted in parallel with
        // another one in CoreAudio.
        lock.lock(); defer { lock.unlock() }
        OfflineRenderer.lock.lock(); defer { OfflineRenderer.lock.unlock() }
        if let o = configObserver {
            NotificationCenter.default.removeObserver(o)
            configObserver = nil
        }
        let master = engine.mainMixerNode.outputVolume
        let piano = pianoBus.outputVolume
        let click = clickBus.outputVolume
        let brightness = pianoBrightnessDB
        let reverb = pianoReverbMix
        // Fully disassemble the old engine (as shown in deinit) so that its deinitialization does not
        // deinitialize any audio units outside the lock.
        autoreleasepool {
            let old = engine
            old.stop()
            if notifyInstalled {
                AudioUnitRemoveRenderNotify(sampler.audioUnit, AudioEngine.samplerNotify,
                                            Unmanaged.passUnretained(sequencer).toOpaque())
                notifyInstalled = false
            }
            for node in [clickNode, sinkNode, sampler, pianoEQ, pianoReverb, pianoBus, clickBus, monitorBus].compactMap({ $0 as AVAudioNode? }) {
                old.disconnectNodeOutput(node)
                old.detach(node)
            }
            old.reset()
        }
        clickNode = nil
        sinkNode = nil
        inputConnected = false
        monitorConnected = false

        let fresh = AVAudioEngine()
        engine = fresh
        for node in [sampler, pianoEQ, pianoReverb, pianoBus, clickBus, monitorBus] as [AVAudioNode] { fresh.attach(node) }
        if mode.isOffline {
            try Self.enableOfflineRendering(fresh, mode: mode)
        } else {
            // Reset the selected output device on the new engine (otherwise system standard).
            if let id = selectedOutputDevice, let unit = fresh.outputNode.audioUnit {
                var dev = id
                _ = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                         &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
            }
            sampleRate = hardwareOutputRate()
        }
        try buildGraph()
        installSamplerNotify()
        fresh.mainMixerNode.outputVolume = master
        pianoBus.outputVolume = piano
        clickBus.outputVolume = click
        monitorBus.outputVolume = 0
        configurePianoEQ(gainDB: brightness)
        configurePianoReverb(mix: reverb)
        observeConfigurationChanges()
    }

    /// Connects inputNode → Sink (+ listen bus). Call only when the engine is stopped.
    func connectInput() throws {
        let inputNode = engine.inputNode
        if let id = selectedInputDevice, let unit = inputNode.audioUnit {
            var dev = id
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else { throw SoundEngineError.coreAudio(status: status, operation: "Set input device") }
        }
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw SoundEngineError.inputUnavailable("The selected input device provides no channels.")
        }
        engine.disconnectNodeOutput(inputNode)
        if sinkNode == nil {
            let tap = input
            let sink = AVAudioSinkNode { ts, frames, abl in tap.receive(ts, frames, abl) }
            engine.attach(sink)
            sinkNode = sink
        }
        guard let sink = sinkNode else { return }
        var points = [AVAudioConnectionPoint(node: sink, bus: 0)]
        if monitorConnected { points.append(AVAudioConnectionPoint(node: monitorBus, bus: 0)) }
        try engine.tw_connect(inputNode, to: points, fromBus: 0, format: format)
        input.configure(sampleRate: format.sampleRate, inputLatency: inputNode.presentationLatency)
    }

    // MARK: Devices

    /// Device on which the engine side is currently running (`kAudioOutputUnitProperty_CurrentDevice`).
    ///
    /// Only for engine internals (buffer size): as soon as the input is connected, this is usually the
    /// private per-process aggregate “CADefaultDeviceAggregate-<PID>-0” – for input *and* output, because
    /// both IO nodes share one audio unit. It is useless as an identity (`currentDeviceID`). Without a
    /// connected input, the input side returns nil.
    func engineDeviceID(input isInput: Bool) -> AudioDeviceID? {
        guard !mode.isOffline else { return nil }
        lock.lock(); defer { lock.unlock() }
        // Only touch `engine.inputNode` when the input is really connected: the access alone activates the
        // input side of the engine, and its next start would open the microphone (permission dialog at the
        // wrong moment, or a start error without permission).
        if isInput && !inputConnected { return nil }
        let node: AVAudioIONode = isInput ? engine.inputNode : engine.outputNode
        guard let unit = node.audioUnit else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    /// Stable identity of the current device of the output or input side (nil in offline mode).
    ///
    /// Never a per-process aggregate, but the requested device (selection, otherwise system standard) or the
    /// appropriate sub-device of the aggregate - works immediately after restarting, therefore suitable as a
    /// key for calibration profiles and sound templates (`AudioDeviceIdentity`, earlier versions).
    public func currentDeviceID(input isInput: Bool) -> AudioDeviceID? { currentDevice(input: isInput)?.id }

    public var currentOutputDevice: AudioDevice? { currentDevice(input: false) }
    public var currentInputDevice: AudioDevice? { currentDevice(input: true) }

    private func currentDevice(input isInput: Bool) -> AudioDevice? {
        guard !mode.isOffline else { return nil }
        lock.lock()
        let selected = isInput ? selectedInputDevice : selectedOutputDevice
        lock.unlock()
        let reported = engineDeviceID(input: isInput).flatMap { AudioDevices.device(id: $0) }
        let requested = (selected ?? AudioDevices.defaultDeviceID(input: isInput)).flatMap { AudioDevices.device(id: $0) }
        return AudioDeviceIdentity.stable(reported: reported, requested: requested, input: isInput,
                                          lookup: { AudioDevices.device(uid: $0) })
    }

    /// Select the output device. The engine is briefly stopped and restarted for this purpose.
    public func setOutputDevice(_ id: AudioDeviceID) throws {
        try setDevice(id, input: false)
    }

    /// Select the input device (e.g., USB interface for the cable profile).
    ///
    /// Note: If input and output are on different devices, their controls do not run in sync; the
    /// AVAudioEngine compensates for this internally. This does not matter for detection because all
    /// timestamps are host times.
    public func setInputDevice(_ id: AudioDeviceID) throws {
        try setDevice(id, input: true)
    }

    private func setDevice(_ id: AudioDeviceID, input isInput: Bool) throws {
        guard !mode.isOffline else { throw SoundEngineError.deviceNotFound("Offline mode") }
        guard let device = AudioDevices.device(id: id), isInput ? device.isInput : device.isOutput else {
            throw SoundEngineError.deviceNotFound("ID \(id)")
        }
        lock.lock(); defer { lock.unlock() }
        if isInput {
            selectedInputDevice = id
            // Without a connected input, just note it; `connectInput` connects it.
            guard inputConnected else { return }
            let was = engine.isRunning
            if was { engine.stop() }
            try connectInput()
            if was || wantsRunning { try start() }
            return
        }
        let was = engine.isRunning
        if was { engine.stop() }
        let node: AVAudioIONode = isInput ? engine.inputNode : engine.outputNode
        guard let unit = node.audioUnit else { throw SoundEngineError.deviceNotFound(device.name) }
        var dev = id
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else {
            if was { try? start() }
            throw SoundEngineError.coreAudio(status: status, operation: isInput ? "Set input device" : "Set output device")
        }
        selectedOutputDevice = id
        sampleRate = hardwareOutputRate()
        try buildGraph()
        if inputConnected { try connectInput() }
        if was || wantsRunning { try start() }
    }

    /// Sets the IO buffer size of the current devices (input and output) and returns the actual output value.
    @discardableResult
    public func setIOBufferSize(_ frames: Int) throws -> Int {
        // The device on which the engine actually runs (in the case of separate standard devices, the
        // assembly).
        guard let out = engineDeviceID(input: false) else { throw SoundEngineError.deviceNotFound("Output") }
        let actual = try AudioDevices.setBufferFrameSize(frames, for: out)
        if inputConnected, let inp = engineDeviceID(input: true), inp != out {
            _ = try? AudioDevices.setBufferFrameSize(frames, for: inp)
        }
        return actual
    }

    /// Warning if outputting over Bluetooth/AirPlay (latency 100–300 ms).
    public var outputHasWirelessLatency: Bool { currentOutputDevice?.transport.isHighLatencyWireless ?? false }
}
