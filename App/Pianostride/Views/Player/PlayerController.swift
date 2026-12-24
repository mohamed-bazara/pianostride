import AppKit
import Learning
import MusicCore
import Notation
import Observation
import Practice
import Recognition
import SwiftUI

/// Control of the practice screen: holds the `PracticeSession`, the control bar settings, and the result
/// state.
///
/// Why an object of its own instead of `@State` in the view? A session must be ended and rebuilt cleanly on
/// every change of settings (hands, mode, loop, “Easier”), its callback saves and evaluates after every pass,
/// and on leaving, microphone and playback must be released exactly once. That belongs in one place with a
/// clear lifetime — the view only describes what is visible.
@MainActor
@Observable
final class PlayerController {
    enum ViewMode: String, CaseIterable, Identifiable {
        case notation, falling, split
        var id: String { rawValue }

        var title: String {
            switch self {
            case .notation: return "Sheet Music"
            case .falling: return "Falling Notes"
            case .split: return "Split"
            }
        }

        var symbol: String {
            switch self {
            case .notation: return "music.note.list"
            case .falling: return "chart.bar.fill"
            case .split: return "rectangle.split.1x2"
            }
        }
    }

    enum Microphone: Equatable {
        case preparing
        case ready
        /// No release: Watch and preview, do not rate.
        case denied
        case failed(String)
        /// Snapshot/Preview: No audio.
        case offline
    }

    /// Short announcement about the note area (e.g., stage passed, note flash tip).
    struct Banner: Equatable {
        var symbol: String
        var text: String
        var tint: Color = Theme.Palette.brand
    }

    let request: PracticeRequest
    let baseScore: Score
    private(set) var score: Score
    private(set) var session: PracticeSession?
    private(set) var setupError: String?
    private(set) var microphone: Microphone

    // MARK: Control panel settings
    private(set) var mode: PracticeMode
    private(set) var hands: HandSelection
    private(set) var loop: ClosedRange<Int>?
    private(set) var metronome: Bool
    private(set) var autoTempo: Bool
    private(set) var playOtherHand = false
    /// Death Mode: Pressing the wrong key immediately sends the passage back to the beginning (section start
    /// or loop/section start). Saved per profile; not in lessons and in guided practice, which have their own
    /// passage rules.
    private(set) var deathMode: Bool
    private(set) var simplification: SimplificationLevel?
    private(set) var plannedTempo: Double
    var helpLevel: HelpLevel
    var viewMode: ViewMode

    // MARK: Flow
    private(set) var sections: [PracticeSection]
    private(set) var guided: GuidedProgress?
    private(set) var passCount = 0
    var banner: Banner?
    var results: PlayerResults?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var output: EnginePracticeOutput?
    @ObservationIgnored private var input: PracticeInput?
    @ObservationIgnored private var recording: PracticeCoordinator.Recording?
    @ObservationIgnored private var previousBest: Double?
    @ObservationIgnored private var startedListening = false
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    /// Practice time that is (still) not part of any completed passage.
    @ObservationIgnored private var activeSince: Date?
    @ObservationIgnored private var unrecordedActive: TimeInterval = 0
    @ObservationIgnored private var bestSummary: (attempt: AttemptResult, stars: Int)?
    @ObservationIgnored private var lastHints: [FeedbackHint] = []
    @ObservationIgnored private let onFinish: (PracticeOutcome) -> Void
    /// Note event → Notes of the practiced timeline (hand, fingering of the current keys).
    @ObservationIgnored private(set) var notesByEvent: [Int: [TimelineNote]] = [:]
    /// Notes of the unpracticed hand (pale in the falling notes).
    @ObservationIgnored private(set) var otherNotes: [TimelineNote] = []
    /// Events outside of hands/loop (blurred in the score view).
    @ObservationIgnored private(set) var dimmedEvents: Set<Int> = []
    /// Practiced timeline, as long as (there is) no session yet.
    @ObservationIgnored private(set) var fallbackTimeline: Timeline
    /// Measure per note event of the entire score (clicking on the note image jumps there).
    @ObservationIgnored private var measureByEvent: [Int: Int] = [:]

    init(request: PracticeRequest, onFinish: @escaping (PracticeOutcome) -> Void) {
        self.request = request
        self.onFinish = onFinish
        baseScore = request.score
        score = request.score
        mode = request.mode == .guided ? .tempo : request.mode
        hands = request.hands
        loop = request.measures
        metronome = request.metronome
        autoTempo = request.autoTempo
        plannedTempo = min(125, max(25, request.tempoPercent))
        helpLevel = request.helpLevel
        deathMode = UserDefaults.standard.bool(forKey: ProfileSession.key(Self.deathModeKey))
        viewMode = request.level == 0 ? .split : .notation
        sections = SectionPlanner.sections(for: request.score)
        fallbackTimeline = Timeline(score: request.score, hands: request.hands, measureRange: request.measures)
        microphone = .preparing
        if request.mode == .guided {
            guided = GuidedProgress(plan: SectionPlanner.guidedPlan(for: request.score,
                                                                    targetTempoPercent: request.targetTempoPercent))
        }
        indexScore()
        updateDecorations(hands: hands, measures: loop)
    }

    // MARK: Derived values

    var tempoPercent: Double { session?.tempoPercent ?? plannedTempo }
    var measureCount: Int { score.measures.count }
    var isGuided: Bool { guided != nil }
    var isSimplified: Bool { simplification != nil }
    /// Death Mode can only be activated during free practice (not in lessons, not guided).
    var deathModeAvailable: Bool { request.allowsCustomization && !isGuided }
    /// UserDefaults key (per profile via `ProfileSession.key`), see `SettingsKeys.deathMode`.
    static let deathModeKey = SettingsKeys.deathMode

    /// Help level currently in effect: when hesitating, take a short stage generously.
    var displayedHelpLevel: HelpLevel {
        session?.helpSuggested == true ? helpLevel.looser : helpLevel
    }

    var effectiveMode: PracticeMode {
        if let stage = guided?.currentStage { return stage.mode }
        return mode
    }

    var guidedStageTitle: String? {
        guard let g = guided else { return nil }
        guard let stage = g.currentStage else { return "Guided practice completed" }
        return "Stage \(g.stageIndex + 1) of \(g.plan.stages.count): \(stage.title)"
    }

    /// Section (2–4 measures) where the cursor is located.
    var currentSection: PracticeSection? {
        let m = session?.currentPosition.measureIndex ?? loop?.lowerBound ?? 0
        return sections.first { $0.measures.contains(m) }
    }

    // MARK: Setup

    /// Starts the microphone and recognition and builds the first session. Never in snapshot mode.
    func prepare(model: AppModel) async {
        guard output == nil, !finished else { return }
        self.model = model
        previousBest = await model.practice.previousBestAccuracy(for: request)
        let audio = model.audio
        let wasListening = audio.isListening
        await audio.startListening()
        startedListening = !wasListening && audio.isListening
        // Right-click selection and the first loading of the model may take some time. If the player is
        // turned off during this time, turn it back on immediately—otherwise, the microphone will remain
        // without a host.
        if finished {
            if startedListening { audio.stopListening() }
            startedListening = false
            return
        }
        try? audio.engine.start()
        output = EnginePracticeOutput(engine: audio.engine)
        if let listener = audio.listener {
            input = LiveListenerPracticeInput(listener: listener)
            microphone = .ready
        } else {
            input = SilentPracticeInput()
            switch audio.permission {
            case .denied, .restricted: microphone = .denied
            default: microphone = .failed(audio.lastError ?? "Note recognition could not be started.")
            }
        }
        recording = model.practice.beginRecording(for: request)
        rebuildSession()
    }

    /// Without audio (Snapshot, preview): display only.
    func prepareOffline(microphone state: Microphone = .offline) {
        microphone = state
    }

    private func makeConfiguration() -> PracticeConfiguration {
        var c = PracticeConfiguration(
            score: score, mode: mode, hands: hands, tempoPercent: plannedTempo,
            targetTempoPercent: request.targetTempoPercent, measures: loop,
            repetitions: loop != nil && loop != request.measures ? .endless : request.repetitions,
            autoTempo: autoTempo, metronome: metronome,
            countInBars: max(request.countInBars, PracticeConfiguration.defaultCountInBars(level: request.level)),
            level: request.level, inputProfile: model?.audio.inputProfile ?? .microphone,
            playOtherHand: playOtherHand, scoreKey: scoreKey)
        c.helpLevel = helpLevel
        // ★★-Starting tempo from the request (lesson step/library), never from `plannedTempo`: this follows
        // the tempo controller and passes "Again".
        c.prescribedStartTempoPercent = min(125, max(25, request.tempoPercent))
        // Tempo mode: shift expected times by the measured latency (never set until round 8).
        c.latencyCompensation = model?.latencyCompensation ?? 0
        if let rules = request.passRules { c.passRules = rules }
        c.previousBestAccuracy = previousBest
        c.restartOnMistake = deathMode && deathModeAvailable
        if let g = guided, let staged = g.plan.configuration(for: g.stageIndex, base: c) {
            c = staged
        }
        return c
    }

    private var scoreKey: String {
        switch request.context {
        case .piece(let id, let variant): return "\(id).\(variant)"
        case .lesson(let id, let step): return "\(id)#\(step)"
        case .daily(let id): return "daily.\(id)"
        case .free: return "free.\(baseScore.title)"
        }
    }

    /// End the current session and start a new one with the current settings.
    func rebuildSession(autoStart: Bool = false) {
        if let old = session {
            old.onPassCompleted = nil
            old.onMistakeRestart = nil
            old.stop()
            plannedTempo = old.tempoPercent
        }
        session = nil
        guard let output, let input else { return }
        do {
            let s = try PracticeSession(configuration: makeConfiguration(), output: output, input: input)
            s.onPassCompleted = { [weak self] summary in self?.passCompleted(summary) }
            s.onMistakeRestart = { [weak self] n in
                self?.flash(Banner(symbol: "arrow.counterclockwise",
                                   text: "Wrong key – back to the start (\(n)×)", tint: Theme.Palette.wrong),
                            seconds: 2)
            }
            if autoStart { markActive(true) } else { markActive(false) }
            notesByEvent = Dictionary(grouping: s.timeline.notes, by: \.eventID)
            updateDecorations(hands: s.configuration.hands, measures: s.configuration.effectiveMeasures)
            session = s
            setupError = nil
            if autoStart { s.start() }
        } catch {
            setupError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func updateDecorations(hands h: HandSelection, measures: ClosedRange<Int>?) {
        let d = PlayerFrame.decorations(score: score, hands: h, measures: measures)
        fallbackTimeline = d.timeline
        otherNotes = d.otherNotes
        dimmedEvents = d.dimmed
    }

    /// Audible position in the piece (seconds, original tempo) for the falling notes.
    func audiblePosition() -> Double {
        guard let s = session else { return 0 }
        switch s.phase {
        case .countIn, .playing, .demonstrating:
            if let p = output?.currentPosition, p.isFinite { return p }
        default:
            break
        }
        return s.currentPosition.seconds
    }

    private func indexScore() {
        let full = Timeline(score: score)
        measureByEvent = Dictionary(full.notes.map { ($0.eventID, $0.measureIndex) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Control (keyboard shortcuts)

    /// Enter key: Start, pause, continue.
    func toggleRun() {
        guard let s = session else { return }
        switch s.phase {
        case .ready, .finished:
            results = nil
            s.start()
            markActive(true)
        case .paused:
            s.resume()
            markActive(true)
        case .demonstrating:
            if s.isRunning { s.pause() } else { s.stop() }
            markActive(false)
        case .countIn, .playing, .waitingForStep:
            s.pause()
            markActive(false)
        }
    }

    /// "Something hurts": stop a running session or the playback (do not end anything).
    func pauseForPain() {
        guard let s = session else { return }
        switch s.phase {
        case .countIn, .playing, .waitingForStep, .demonstrating: toggleRun()
        case .ready, .paused, .finished: break
        }
    }

    /// Counts practice time (for sessions that end without a completed pass).
    private func markActive(_ active: Bool) {
        if let since = activeSince { unrecordedActive += Date().timeIntervalSince(since) }
        activeSince = active ? Date() : nil
    }

    /// R: restart at the beginning of the section.
    func restart() {
        results = nil
        session?.restart()
        markActive(true)
    }

    /// H: right → left → both.
    func cycleHands() {
        guard request.allowsCustomization, !isGuided else { return }
        switch hands {
        case .both: setHands(.right)
        case .right: setHands(.left)
        case .left: setHands(.both)
        }
    }

    func setHands(_ h: HandSelection) {
        guard h != hands else { return }
        leaveGuided()
        hands = h
        if h == .both { playOtherHand = false }
        rebuildSession()
    }

    func setMode(_ m: PracticeMode) {
        guard m != .guided, m != mode || isGuided else { return }
        leaveGuided()
        mode = m
        if m != .tempo { autoTempo = false }
        if m == .runThrough { loop = nil }
        rebuildSession()
    }

    func setTempo(_ percent: Double) {
        let v = min(125, max(25, (percent / 5).rounded() * 5))
        plannedTempo = v
        session?.setTempoPercent(v)
    }

    func nudgeTempo(_ delta: Double) { setTempo(tempoPercent + delta) }

    func toggleMetronome() {
        metronome.toggle()
        rebuildSession()
    }

    func toggleAutoTempo() {
        autoTempo.toggle()
        if autoTempo && mode == .wait { mode = .tempo }
        rebuildSession()
    }

    /// X: Death Mode on/off (saved per profile).
    func toggleDeathMode() {
        guard deathModeAvailable else { return }
        deathMode.toggle()
        UserDefaults.standard.set(deathMode, forKey: ProfileSession.key(Self.deathModeKey))
        rebuildSession()
    }

    func togglePlayOtherHand() {
        playOtherHand.toggle()
        rebuildSession()
    }

    func setLoop(_ range: ClosedRange<Int>?) {
        let clamped = range.map { r in
            let lo = min(max(0, r.lowerBound), measureCount - 1)
            return lo...min(max(lo, r.upperBound), measureCount - 1)
        }
        guard clamped != loop else { return }
        leaveGuided()
        loop = clamped
        if clamped != nil && mode == .runThrough { mode = .tempo }
        rebuildSession()
    }

    /// ⌘L: loop the current section (again: loop off).
    func toggleLoopCurrentSection() {
        guard request.allowsCustomization, mode != .runThrough, let section = currentSection else { return }
        setLoop(loop == section.measures ? nil : section.measures)
    }

    func setSimplification(_ level: SimplificationLevel?) {
        guard level != simplification else { return }
        leaveGuided()
        simplification = level
        score = level.map { ScoreTransform.simplified(baseScore, level: $0) } ?? baseScore
        sections = SectionPlanner.sections(for: score)
        if let r = loop, r.upperBound >= score.measures.count { loop = nil }
        let leftEmpty = Timeline(score: score, hands: .left).notes.isEmpty
        if leftEmpty && hands == .left { hands = .both }
        indexScore()
        rebuildSession()
    }

    func cycleViewMode() {
        let all = ViewMode.allCases
        viewMode = all[(all.firstIndex(of: viewMode)! + 1) % all.count]
    }

    func demonstrate(_ target: DemonstrationTarget = .current) {
        session?.demonstrate(target)
    }

    /// Click into the score: continue from there.
    func jump(toEvent eventID: Int) {
        guard let m = measureByEvent[eventID], let s = session else { return }
        if case .finished = s.phase { return }
        if s.isRunning || loop.map({ $0.contains(m) }) ?? true {
            s.jumpToMeasure(m)
        }
    }

    private func leaveGuided() {
        guard guided != nil else { return }
        guided = nil
        mode = .tempo
    }

    // MARK: Hint actions

    func perform(_ action: HintAction) {
        switch action {
        case .loop(let measures, let tempo):
            results = nil
            leaveGuided()
            loop = measures.clamped(to: 0...(measureCount - 1))
            if mode == .runThrough { mode = .tempo }
            plannedTempo = min(125, max(25, Double(tempo)))
            rebuildSession(autoStart: true)
        case .handsSeparately(let hand):
            results = nil
            leaveGuided()
            hands = hand == .left ? .left : .right
            rebuildSession(autoStart: true)
        case .slowDown(let percent):
            results = nil
            plannedTempo = min(125, max(25, Double(percent)))
            rebuildSession(autoStart: true)
        case .checkFingering(let measure):
            results = nil
            leaveGuided()
            let m = min(max(0, measure), measureCount - 1)
            loop = m...m
            mode = .wait
            helpLevel = .a
            rebuildSession(autoStart: true)
        case .takeBreak:
            done()
        case .noteFlash, .thumbUnderExercise:
            break // // Just a note; the training is located in the "Training" section.
        }
    }

    // MARK: Passages

    private func passCompleted(_ summary: PassSummary) {
        passCount += 1
        // The time of this passage is in the attempt itself.
        unrecordedActive = 0
        if activeSince != nil { activeSince = Date() }
        lastHints = summary.hints
        let a = summary.attempt
        if let best = bestSummary {
            if (summary.stars, a.accuracy) > (best.stars, best.attempt.accuracy) { bestSummary = (a, summary.stars) }
        } else {
            bestSummary = (a, summary.stars)
        }
        if let recording, let model {
            model.practice.record(a, stars: summary.stars, simplified: isSimplified,
                                  helpLevel: helpLevel, in: recording)
        }
        if var g = guided {
            let passed = g.record(a)
            guided = g
            if passed {
                activeSince = nil
                session?.onPassCompleted = nil
                session?.stop()
                if g.isComplete {
                    showResults(attempt: a, stars: summary.stars, hints: summary.hints, guidedComplete: true)
                } else {
                    flash(Banner(symbol: "checkmark.circle.fill",
                                 text: "Stage completed. Continuing with: \(g.currentStage?.title ?? "")",
                                 tint: Theme.correct))
                    rebuildSession()
                }
                return
            }
        }
        // Only after this callback does the session possibly end the series.
        Task { @MainActor [weak self] in
            guard let self, let s = self.session else { return }
            if case .finished = s.phase { self.activeSince = nil }
            if case .finished(let attempt) = s.phase, self.results == nil {
                self.showResults(attempt: attempt, stars: summary.stars, hints: summary.hints)
            }
        }
    }

    private func showResults(attempt: AttemptResult, stars: Int, hints: [FeedbackHint], guidedComplete: Bool = false) {
        results = PlayerResults(attempt: attempt, stars: stars, hints: hints, passCount: passCount,
                                title: request.title, guidedComplete: guidedComplete,
                                recognitionNote: PlayerResults.recognitionNote(for: attempt,
                                                                               profile: model?.audio.inputProfile ?? .microphone),
                                mistakeRestarts: session?.mistakeRestarts ?? 0)
    }

    func flash(_ banner: Banner, seconds: Double = 4) {
        self.banner = banner
        bannerTask?.cancel()
        bannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    /// "Again" in the result.
    func again() {
        results = nil
        if guided?.isComplete == true { guided = nil }
        if session == nil || session?.isRunning == false { rebuildSession(autoStart: true) } else { session?.restart() }
    }

    // MARK: Quit

    /// Esc: Show results when passes have already been made, otherwise end.
    func requestExit() {
        if results != nil { done(); return }
        if passCount > 0, let last = session?.lastSummary {
            if session?.isRunning == true { session?.pause() }
            showResults(attempt: last.attempt, stars: last.stars, hints: last.hints)
            return
        }
        if passCount > 0, let best = bestSummary {
            showResults(attempt: best.attempt, stars: best.stars, hints: lastHints)
            return
        }
        done()
    }

    /// “Done”: reports the best result of this session (stars are fair, hints come from the last pass).
    func done() {
        guard !finished else { return }
        let outcome: PracticeOutcome
        if let best = bestSummary {
            outcome = PracticeOutcome(result: best.attempt, stars: best.stars, hints: lastHints, cancelled: false)
        } else {
            outcome = .cancelled
        }
        finish(with: outcome)
    }

    func cancel() { finish(with: bestSummary == nil ? .cancelled : PracticeOutcome(
        result: bestSummary?.attempt, stars: bestSummary?.stars ?? 0, hints: lastHints, cancelled: false)) }

    /// For setup (calibration, cables, microphone release).
    func openSetup() {
        // First, report the result (closes the player), then close everything in the entire window -
        // including a lesson below - and show the setup.
        let model = model
        done()
        model?.openSection(.setup)
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func finish(with outcome: PracticeOutcome) {
        guard !finished else { return }
        finished = true
        teardown()
        onFinish(outcome)
    }

    /// Opens a session, playback, and (if started by the player) the microphone.
    func teardown() {
        bannerTask?.cancel()
        markActive(false)
        if let recording, let model {
            model.practice.close(recording, extraActiveSeconds: unrecordedActive)
        }
        unrecordedActive = 0
        recording = nil
        session?.onPassCompleted = nil
        session?.stop()
        output?.stop()
        if startedListening { model?.audio.stopListening() }
        startedListening = false
    }

    /// View disappears (e.g., window closed): Follow the "onFinish exactly once" contract.
    func viewDisappeared() {
        if microphone == .offline { return }
        if !finished { cancel() }
    }
}

/// Input without microphone (no playback): The session is running for viewing and previewing.
final class SilentPracticeInput: PracticeInput {
    func start(_ handler: @escaping @Sendable (LiveListenerOutput) -> Void) {}
    func stop() {}
}

/// Content of the results view.
struct PlayerResults {
    var attempt: AttemptResult
    var stars: Int
    var hints: [FeedbackHint]
    var passCount: Int
    var title: String
    var guidedComplete = false
    /// Honest note, if the recognition was probably also responsible.
    var recognitionNote: String?
    /// Death Mode: how often it happened in this session because of a wrong key at the front.
    var mistakeRestarts = 0

    /// Many errors in the bass (the microphone hears low tones worse) or almost only wrong tones.
    static func recognitionNote(for attempt: AttemptResult, profile: InputProfile) -> String? {
        let errors = attempt.outcomes.filter { $0.result == .missed || $0.result == .wrong }
        guard errors.count >= 4 else { return nil }
        let bass = errors.filter { ($0.expectedMIDI ?? $0.playedMIDI ?? 60) < 48 }
        if Double(bass.count) >= Double(errors.count) * 0.5 {
            return profile == .microphone
                ? "Many mistakes were in the bass range (below C3). The microphone finds low notes harder to hear. A calibration or a cable from the headphone output makes recognition there much more reliable."
                : "Many mistakes were in the bass range (below C3). If you are sure you played correctly there, a new calibration helps."
        }
        if attempt.wrongCount > attempt.hitCount && attempt.wrongCount >= 6 {
            return "The app heard many notes that are not in the score. If you are sure you played correctly: check background noise, volume or the distance to the microphone – or recalibrate in Setup."
        }
        return nil
    }
}
