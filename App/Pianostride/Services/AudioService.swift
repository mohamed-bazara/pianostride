import Foundation
import Observation
import Recognition
import SoundEngine

/// Connects the Audio Engine (playback + input) and live speaker detection for the UI.
///
/// Why a separate service instead of direct use in the views? The microphone, engine, and recognition model
/// exist only once; multiple areas (calibration, player, note flash, audio) listen simultaneously. The
/// service distributes events to subscribers and keeps the visible state (pressed keys, levels) on the
/// MainActor — the processing itself runs on the background queue of the LiveListener, never on the main
/// thread.
@MainActor
@Observable
final class AudioService {
    let engine: AudioEngine

    private(set) var permission: MicrophonePermission = MicrophonePermission.current
    private(set) var isListening = false
    private(set) var isPreparing = false
    /// Currently sounding (heard) keys, MIDI 36...96 - without the app's own sounds.
    private(set) var heardKeys: Set<Int> = []
    private(set) var level: LevelReading?
    private(set) var lastError: String?

    var inputProfile: InputProfile {
        didSet {
            UserDefaults.standard.set(inputProfile.rawValue, forKey: "inputProfile")
            if isListening { restartListener() }
        }
    }

    /// Active recognition power (for practice sessions: `LiveListenerPracticeInput(listener:)`).
    @ObservationIgnored private(set) var listener: LiveListener?
    @ObservationIgnored private var model: BasicPitchModel?
    @ObservationIgnored private var tapToken: InputTap.Token?
    @ObservationIgnored private var subscribers: [UUID: @MainActor ([NoteEvent]) -> Void] = [:]
    /// `stopListening` came while `startListening` was still waiting (rights check, first model load): The
    /// view that wanted to listen is gone again. Then the start does not turn on the microphone at all –
    /// otherwise it would stay on without an owner (earlier versions: “The microphone is on all the time”).
    @ObservationIgnored private var stopRequestedWhilePreparing = false

    init(engine: AudioEngine = .shared) {
        self.engine = engine
        inputProfile = InputProfile(rawValue: UserDefaults.standard.string(forKey: "inputProfile") ?? "") ?? .microphone
    }

    /// Apply saved sound settings (volume, clarity) to the engine - when starting, not only when opening the
    /// settings.
    func applySavedSoundSettings() {
        let d = UserDefaults.standard
        if d.object(forKey: SettingsKeys.pianoVolume) != nil { engine.pianoVolume = Float(d.double(forKey: SettingsKeys.pianoVolume)) }
        if d.object(forKey: SettingsKeys.metronomeVolume) != nil { engine.metronomeVolume = Float(d.double(forKey: SettingsKeys.metronomeVolume)) }
        if d.object(forKey: SettingsKeys.pianoBrightness) != nil {
            // Range now only 0...9 dB: limit larger stored values (also for the slider).
            let stored = d.double(forKey: SettingsKeys.pianoBrightness)
            let clamped = min(max(0, stored.isFinite ? stored : 0), Double(AudioEngine.maxBrightnessDB))
            if clamped != stored { d.set(clamped, forKey: SettingsKeys.pianoBrightness) }
            engine.pianoBrightnessDB = Float(clamped)
        }
        if d.object(forKey: SettingsKeys.pianoRoom) != nil { applyPianoRoom(d.bool(forKey: SettingsKeys.pianoRoom)) }
    }

    // MARK: Permission

    func refreshPermission() { permission = MicrophonePermission.current }

    func requestPermission() async {
        permission = await MicrophonePermission.request()
    }

    // MARK: Listen

    /// Starts engine, input and recognition. Loads the model (GPU) in the background on the first try.
    ///
    /// The microphone is only open as long as someone is listening: `stopListening` closes it completely
    /// (`AudioEngine.stopInput`), playback and metronome don't need it.
    func startListening() async {
        // A new wish during the wait cancels a previous cancellation (view changed).
        if isPreparing { stopRequestedWhilePreparing = false }
        guard !isListening, !isPreparing else { return }
        lastError = nil
        isPreparing = true
        stopRequestedWhilePreparing = false
        defer { isPreparing = false }
        if permission == .notDetermined { await requestPermission() }
        guard permission == .authorized else {
            lastError = RecognitionError.microphoneDenied.localizedDescription
            return
        }
        do {
            if model == nil {
                model = try await Task.detached(priority: .userInitiated) { try BasicPitchModel() }.value
            }
            guard !stopRequestedWhilePreparing else { return }
            try engine.start()
            try engine.startInput()
            attachListener()
            isListening = true
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func stopListening() {
        if isPreparing { stopRequestedWhilePreparing = true }
        guard isListening else { return }
        if let t = tapToken { engine.input.removeConsumer(t) }
        tapToken = nil
        listener?.stop()
        listener = nil
        engine.stopInput()
        isListening = false
        heardKeys = []
        rawHeardKeys = []
        level = nil
    }

    private func restartListener() {
        if let t = tapToken { engine.input.removeConsumer(t) }
        listener?.stop()
        attachListener()
    }

    private func attachListener() {
        guard let model else { return }
        let l = LiveListener(model: model, configuration: .preset(inputProfile))
        if let floor = noiseFloorDB { l.setNoiseFloor(floor) }
        l.emitsKeyLevels = !keyLevelSubscribers.isEmpty
        if let keyTemplates { l.setKeyTemplates(keyTemplates) }
        l.onOutput = { [weak self] output in
            Task { @MainActor in self?.handle(output) }
        }
        l.start()
        listener = l
        tapToken = engine.input.addConsumer { block in
            l.process(samples: block.samples, sampleRate: block.sampleRate,
                      hostTime: block.captureHostTime, peak: block.peak)
        }
    }

    private func handle(_ output: LiveListenerOutput) {
        switch output {
        case .notes(let events):
            refreshSelfMask()
            let kept = selfMask.filter(events)
            guard !kept.isEmpty else { return }
            for s in subscribers.values { s(kept) }
        case .heard(let h):
            refreshSelfMask()
            rawHeardKeys = h.keys
            let keys = selfMask.filter(keys: h.keys, at: h.hostTime)
            if keys != heardKeys { heardKeys = keys }
        case .level(let l):
            level = l
            // Recognition only reports "belongs" when there are changes: Show hidden keys again after the
            // mask has expired if they still sound (e.g., real strikes in the window).
            if heardKeys != rawHeardKeys {
                let keys = selfMask.filter(keys: rawHeardKeys, at: HostClock.now())
                if keys != heardKeys { heardKeys = keys }
            }
        case .keyLevels(let frames):
            for s in keyLevelSubscribers.values { s(frames) }
        case .strikes(let verdicts):
            for s in strikeSubscribers.values { s(verdicts) }
        }
    }

    // MARK: Sound template matching

    /// Sound templates of the current input device (61 recordings of individual keys from the calibration).
    @ObservationIgnored private var keyTemplates: [KeyTemplateBank.Recording]?
    /// Does the detection match every strike with the sound templates? Then judgments (`subscribeStrikes`)
    /// come for the events, and the lessons wait for us shortly after the uncertain messages.
    private(set) var hasKeyTemplates = false
    @ObservationIgnored private var strikeSubscribers: [UUID: @MainActor ([StrikeVerdict]) -> Void] = [:]

    /// set sound templates (nil = none). Affects the currently running and any listeners started later.
    ///
    /// Matching the attack spectrum with the recordings of the user's own keyboard hits the note on
    /// 251 out of 253 real strikes (C2–B3: 91/91). Basic Pitch alone only weakly detects low notes because
    /// the small speaker barely radiates their root note.
    func setKeyTemplates(_ recordings: [KeyTemplateBank.Recording]?) {
        let usable = (recordings?.count ?? 0) >= 2 ? recordings : nil
        keyTemplates = usable
        hasKeyTemplates = usable != nil
        listener?.setKeyTemplates(usable)
    }

    /// Results of the sound template comparison (≈ 0.3 s after the strike; `StrikeVerdict.time` is the
    /// `NoteEvent.time` of the event it requested). Results for events that have thrown away the own-sound
    /// mask are not found in the subscriber's pending strikes and are discarded there.
    @discardableResult
    func subscribeStrikes(_ handler: @escaping @MainActor ([StrikeVerdict]) -> Void) -> UUID {
        let id = UUID()
        strikeSubscribers[id] = handler
        return id
    }

    func unsubscribeStrikes(_ id: UUID) { strikeSubscribers[id] = nil }

    // MARK: Partial energy per key (Rhythm: holding)

    @ObservationIgnored private var keyLevelSubscribers: [UUID: @MainActor (KeyLevelFrames) -> Void] = [:]

    /// Partial note energy of all keys per frame (`KeyLevelFrames`), e.g., to check whether a half or whole
    /// note was held. The detection only provides it as long as someone has subscribed to it.
    @discardableResult
    func subscribeKeyLevels(_ handler: @escaping @MainActor (KeyLevelFrames) -> Void) -> UUID {
        let id = UUID()
        keyLevelSubscribers[id] = handler
        listener?.emitsKeyLevels = true
        return id
    }

    func unsubscribeKeyLevels(_ id: UUID) {
        keyLevelSubscribers[id] = nil
        if keyLevelSubscribers.isEmpty { listener?.emitsKeyLevels = false }
    }

    // MARK: Self-sound mask

    /// own-sound mask for all subscribers (`subscribe`) and the Heard-notification (`heardKeys`).
    ///
    /// Why central here? If the app plays through the Mac speakers (listening training, previews in lessons,
    /// screen keyboard, Library), does the microphone pick it up? Earlier versions showed gray “played”
    /// keys—often overtones, i.e., not even the correct ones. Every playback (`playNote`, `engine.play`,
    /// Sequencer) is recorded in the playback log (`engine.playedLog`) with its actual playback time. Before
    /// each distribution, its new entries are copied; thus, no view needs its own mask. App tones, their
    /// overtones (`JudgeParameters.harmonicIntervals`), and invented undertones are considered app tones
    /// (`SelfSoundMask`) until `PianoSound.tailSeconds` (0.9 s: release and the piano’s room sound) after the
    /// end of the score.
    ///
    /// - The PracticeSession reads the listener directly (`LiveListenerPracticeInput`) and masks itself –
    ///   expected keys are still counted there. It does not subscribe here, so it is not masked twice.
    ///   Therefore, the entire log is read, never `takeNewPlayedEvents` (the session's shared read
    ///   pointer).
    /// - Local solutions remain: `GameListener.mute`, `muteUntil` in the lessons and the click mask in Rhythm
    ///   additionally cover the time during which no answer counts yet.
    /// - Metronome clicks do not mask the mask (`PlayedEvent.selfSound` is nil): Real strikes on the click
    ///   should count.
    /// - Cable input or headphones on the Mac: The microphone doesn't hear the app, the mask stays empty -
    ///   otherwise simultaneous real strikes would have been lost.
    @ObservationIgnored private var selfMask = SelfSoundMask()
    /// Most recently adopted log entry (the log is only attached and shortened at the front).
    @ObservationIgnored private var lastMaskedPlayback: PlayedEvent?
    /// Previously, heardKeys was the key before the mask (this is the display after the mask).
    @ObservationIgnored private var rawHeardKeys: Set<Int> = []

    private func refreshSelfMask() {
        let now = HostClock.now()
        let log = engine.playedLog
        guard let newest = log.last, newest != lastMaskedPlayback else {
            if !selfMask.isEmpty { selfMask.prune(before: now) }
            return
        }
        var fresh: [PlayedEvent] = []
        for p in log.reversed() {
            if p == lastMaskedPlayback || fresh.count >= 512 { break }
            fresh.append(p)
        }
        lastMaskedPlayback = newest
        let notes = fresh.compactMap { p -> (midi: Int, start: Double, duration: Double)? in
            guard let s = p.selfSound else { return nil }
            // Without a valid host time (rarely), the moment of takeover is considered the start.
            let start = p.hostTimeValid ? s.hostTime : now
            return start + s.duration + selfMask.tail >= now ? (s.midi, start, s.duration) : nil
        }
        if !notes.isEmpty, !appIsInaudible(now: now) {
            for n in notes { selfMask.add(midi: n.midi, start: n.start, duration: n.duration) }
        }
        selfMask.prune(before: now)
    }

    @ObservationIgnored private var inaudibleCheck: (value: Bool, time: Double)?

    /// Is the microphone not picking up the app playback? (Cable input or headphones on the Mac.) Device
    /// polling runs at most every two seconds (ongoing playback provides new sounds constantly).
    private func appIsInaudible(now: Double) -> Bool {
        if inputProfile == .cable { return true }
        if let c = inaudibleCheck, now - c.time < 2 { return c.value }
        let value = Self.outputIsPrivate
        inaudibleCheck = (value, now)
        return value
    }

    /// Headphones on the Mac? Same recognition as in the improvisation game.
    static var outputIsPrivate: Bool {
        guard let out = AudioDevices.defaultOutput() else { return false }
        if out.headphonesConnected == true { return true }
        let n = out.name.lowercased()
        return n.contains("kopfhörer") || n.contains("headphone") || n.contains("airpods")
    }

    // MARK: Subscriptions (players, games, calibration)

    /// Recognition events without the app's own sounds (own-sound mask, see below).
    /// - Passive parameter: Only listens while someone is already listening, and never needs to listen (pause
    ///   note); therefore does not count for `isListeningNeeded`.
    @discardableResult
    func subscribe(passive: Bool = false, _ handler: @escaping @MainActor ([NoteEvent]) -> Void) -> UUID {
        let id = UUID()
        subscribers[id] = handler
        if passive { passiveSubscribers.insert(id) }
        return id
    }

    func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
        passiveSubscribers.remove(id)
    }

    @ObservationIgnored private var passiveSubscribers: Set<UUID> = []

    /// Does it currently need a listening area – even if it’s turned off at the moment? Yes, as long as it
    /// has subscribed to events, judgments, or partial energy (lesson, game, workshop recording and step
    /// input, diagnosis) or is itself extracting blocks from the input (calibration, recording files).
    /// Passive subscriptions and the user’s own extractor of recognition do not count. The Listen-to-Panel
    /// only stops listening when closing if no one else needs it.
    var isListeningNeeded: Bool {
        subscribers.count > passiveSubscribers.count || !strikeSubscribers.isEmpty || !keyLevelSubscribers.isEmpty
            || engine.input.consumerCount > (tapToken == nil ? 0 : 1)
    }

    /// Comparison thresholds suitable for the entrance and the stage (see `JudgeParameters.forLevel`).
    func judgeParameters(level: Int) -> JudgeParameters {
        var p = listener?.configuration.judge ?? LiveListenerConfiguration.preset(inputProfile).judge
        p.unexpectedThreshold = max(p.unexpectedThreshold, JudgeParameters.forLevel(level).unexpectedThreshold)
        return p
    }

    /// Take over the noise level from the calibration (nil = default of the input profile, e.g. after
    /// switching to a device without calibration). Takes effect immediately and for all later listening – the
    /// app calls this at launch with the saved profile.
    func setNoiseFloor(_ db: Float?) {
        noiseFloorDB = db
        listener?.setNoiseFloor(trackerNoiseFloorDB)
    }

    /// Background noise, which the live tracker accounts for: calibration, otherwise the profile's default
    /// setting (the tracker continuously estimates this itself and takes the lower value, E29). This is also
    /// specified in the diagnostic export (`trackerNoiseFloorDB`), so that diag-eval can calculate
    /// accordingly.
    var trackerNoiseFloorDB: Float {
        noiseFloorDB ?? LiveListenerConfiguration.preset(inputProfile).noiseFloorDB
    }

    /// Most recently calibrated noise floor; is applied to every newly generated listener (otherwise it would
    /// be lost when changing profile or restarting listening).
    @ObservationIgnored private var noiseFloorDB: Float?

    // MARK: Playback

    /// Turn on the room sound of the piano (decent standard volume) or turn it off (dry).
    func applyPianoRoom(_ on: Bool) {
        engine.pianoReverbMix = on ? AudioEngine.defaultReverbMix : 0
    }

    func playNote(_ midi: Int, duration: Double = 0.8) {
        do { try engine.start() } catch { lastError = error.localizedDescription; return }
        engine.playNote(midi: midi, velocity: PianoVoicing.defaultVelocity, duration: duration)
    }
}
