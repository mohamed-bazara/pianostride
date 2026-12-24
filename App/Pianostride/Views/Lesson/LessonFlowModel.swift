import Content
import Foundation
import Learning
import MusicCore
import MusicIO
import Notation
import Observation

/// Play as a sheet from a lesson step.
struct LessonGameSheet: Identifiable {
    let id = UUID()
    var game: GameLaunch
    var stepIndex: Int
}

/// State of a running lesson: holds the `LessonRunner` and translates the results from the player, games, and
/// own steps into `StepOutcome`.
///
/// Why a separate model instead of state in the view? Players and games report their results asynchronously
/// from a sheet; the runner must associate them with the correct step, even though the step view has since
/// been rebuilt.
@MainActor
@Observable
final class LessonFlowModel {
    enum Phase: Equatable {
        case step
        case saving
        case result
    }

    let launch: LessonLaunch
    let lesson: Lesson
    let stage: Stage?
    private(set) var runner: LessonRunner
    private(set) var phase: Phase = .step
    private(set) var result: LessonResult?
    private(set) var summary: LessonSaveSummary?
    private(set) var error: String?
    /// Latest feedback per step (player hints, game result) for the display.
    private(set) var feedback: [Int: String] = [:]
    /// Counters, so that step views start fresh when "Repeat" is clicked.
    private(set) var stepGeneration = 0

    var practiceRequest: PracticeRequest?
    var gameSheet: LessonGameSheet?

    @ObservationIgnored private(set) var startedAt = Date()
    @ObservationIgnored private var sheetOpenedAt: Date?
    @ObservationIgnored private var sheetSeconds: Double = 0
    @ObservationIgnored private var bestTiming: Double?
    @ObservationIgnored private var scoreCache: [String: Score] = [:]
    @ObservationIgnored private var heightCache: [String: CGFloat] = [:]
    /// Was the microphone turned on in this lesson (then turned off again when closing)?
    @ObservationIgnored var startedListening = false

    /// "Are you still there?": remaining seconds, as long as the question is in place (otherwise `nil`).
    private(set) var idleSecondsLeft: Int?
    @ObservationIgnored private var idleWatch = IdleWatch()
    /// Listening step views and whether they are still waiting for a key press. A dictionary instead of a
    /// switch, because when switching steps the new view can appear before the old one disappears.
    @ObservationIgnored private var keyListeners: [UUID: Bool] = [:]

    init(lesson: Lesson, stage: Stage?, launch: LessonLaunch) {
        self.lesson = lesson
        self.stage = stage
        self.launch = launch
        runner = LessonRunner(lesson: lesson)
        try? runner.start()
    }

    // MARK: Stand

    var stepIndex: Int? { runner.currentIndex }
    var step: LessonStep? { runner.currentStep }
    var stepCount: Int { lesson.steps.count }
    var canAdvance: Bool { runner.canAdvance }
    var isLastStep: Bool { runner.isLastStep }
    var level: Int { stage?.number ?? LessonID.parseStage(lesson.id) ?? 0 }

    func evaluation(at index: Int) -> StepEvaluation { runner.evaluation(at: index) }

    /// Lessons of stages 3–8, whose exercises are still missing: just look, don't evaluate anything.
    var isPlaceholder: Bool { LearningCoordinator.isPlaceholder(lesson) }

    var isSkipTest: Bool {
        if case .skipTest = launch.purpose { return true }
        return false
    }

    // MARK: Notes

    /// Score for a note reference (stored temporarily; nil in case of an error in the content).
    func score(for ref: ScoreRef) -> Score? {
        if let s = scoreCache[ref.key] { return s }
        guard let s = try? ContentLibrary.bundled.score(for: ref) else { return nil }
        scoreCache[ref.key] = s
        return s
    }

    /// Height of a note preview (up to two systems), so that no empty space remains under short examples.
    /// Saved temporarily because the playback view often redraws when playing back.
    func previewHeight(for score: Score, key: String, staffSpace: CGFloat = 10) -> CGFloat {
        if let h = heightCache[key] { return h }
        var o = WegStyle.previewNotation(staffSpace: staffSpace)
        o.width = 840
        let layout = NotationLayout.layout(score: score, options: o)
        let systems = layout.systems.prefix(2)
        let bottom = systems.last.map { $0.frame.maxY } ?? layout.size.height
        let h = min(320, max(90, bottom + 30))
        heightCache[key] = h
        return h
    }

    /// Example of a note for an explanatory card (TNT text).
    func snippet(_ tnt: String) -> Score? {
        let key = "snippet:" + tnt
        if let s = scoreCache[key] { return s }
        guard let s = try? TNT.parse(tnt) else { return nil }
        scoreCache[key] = s
        return s
    }

    // MARK: Report results

    @discardableResult
    func report(_ outcome: StepOutcome) -> StepEvaluation? {
        do { return try runner.report(outcome) } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Result of a player pass (step `play`).
    func handle(_ outcome: PracticeOutcome, stepIndex: Int) {
        closeSheetTimer()
        practiceRequest = nil
        guard !outcome.cancelled, let attempt = outcome.result, stepIndex == runner.currentIndex else { return }
        if attempt.mode.isTimed, attempt.hitCount > 0 { bestTiming = max(bestTiming ?? 0, attempt.timing) }
        report(.attempt(attempt))
        let hints = outcome.hints.prefix(2).map(\.message)
        feedback[stepIndex] = hints.isEmpty ? nil : hints.joined(separator: "\n")
    }

    /// Result of a game (hearing, rhythm, playing, improvisation, accompanying).
    func handle(_ outcome: GameOutcome, stepIndex: Int) {
        closeSheetTimer()
        gameSheet = nil
        guard !outcome.cancelled, stepIndex == runner.currentIndex, let step = runner.currentStep else { return }
        let accuracy = outcome.accuracy.map { min(1, max(0, $0)) } ?? (outcome.passed ? 1 : 0)
        switch step {
        case .ear(let s):
            let total = max(1, s.count)
            report(.tasks(correct: Int((accuracy * Double(total)).rounded()), total: total))
        case .rhythm:
            // The rhythm rating is continuous (average of pattern ratings). Do not round to whole patterns –
            // otherwise, from 75% for two patterns, it would be 100%.
            report(.tasks(correct: Int((accuracy * 1000).rounded()), total: 1000))
        case .game:
            if let points = outcome.score {
                report(.game(points: points, accuracy: outcome.accuracy))
            } else {
                report(.tasks(correct: Int((accuracy * 100).rounded()), total: 100))
            }
        case .improvise:
            report(.done)
        case .accompany:
            // The accompanying building block delivers the real speed result.
            if let attempt = outcome.attempt {
                report(.attempt(attempt))
                break
            }
            // Without AttemptResult: an honest representation without invented notes – a waiting-mode result
            // of "right the first time" (only notes are evaluated, so error-free, i.e., ★★★).
            let attempt = AttemptResult(mode: .wait, outcomes: [], steps: 100,
                                        firstTryCorrect: Int((accuracy * 100).rounded()),
                                        startedAt: sheetOpenedAt ?? Date(), duration: 0)
            report(.attempt(attempt))
        default:
            break
        }
        var parts: [String] = []
        if let score = outcome.score { parts.append("\(score) points") }
        if let acc = outcome.accuracy { parts.append("\(Int((acc * 100).rounded()))% correct") }
        feedback[stepIndex] = parts.isEmpty ? (outcome.passed ? "Completed." : nil) : parts.joined(separator: " · ")
    }

    func openPlayer(_ request: PracticeRequest) {
        sheetOpenedAt = Date()
        practiceRequest = request
    }

    func openGame(_ game: GameLaunch, stepIndex: Int) {
        sheetOpenedAt = Date()
        gameSheet = LessonGameSheet(game: game, stepIndex: stepIndex)
    }

    private func closeSheetTimer() {
        if let t = sheetOpenedAt { sheetSeconds += Date().timeIntervalSince(t) }
        sheetOpenedAt = nil
    }

    // MARK: Navigation

    func next(learning: LearningCoordinator) {
        guard canAdvance else { return }
        do {
            try runner.advance()
            stepChanged()
            if runner.phase == .summary { Task { await finish(learning: learning) } }
        } catch { self.error = error.localizedDescription }
    }

    func skip() {
        do { try runner.skip(); stepChanged() } catch { self.error = error.localizedDescription }
    }

    func back() {
        do { try runner.back(); stepChanged() } catch { self.error = error.localizedDescription }
    }

    func repeatStep() {
        do { try runner.repeatStep(); stepChanged() } catch { self.error = error.localizedDescription }
    }

    /// New step (or same fresh): Rebuild view, restart the timer.
    private func stepChanged() {
        stepGeneration += 1
        idleWatch.activity(now: Date())
    }

    // MARK: Are you still there?

    /// Total duration of the countdown in the question (for the ring).
    var idleCountdown: Int { Int(idleWatch.countdownSeconds.rounded(.up)) }

    /// A step is listening (`NoteListener`); `awaitsKeys`: It is still waiting for keys (not yet resolved). A
    /// newly appearing step view begins a new resting phase.
    func keyListener(_ id: UUID, awaitsKeys: Bool) {
        if keyListeners[id] == nil { idleWatch.activity(now: Date()) }
        keyListeners[id] = awaitsKeys
    }

    func keyListenerGone(_ id: UUID) {
        keyListeners[id] = nil
    }

    /// Strike (true or false) or click the on-screen keyboard: You're there.
    func keyActivity() {
        idleWatch.activity(now: Date())
        if idleSecondsLeft != nil { idleSecondsLeft = nil }
    }

    /// "Continue" in the question "Are you still there?".
    func continueAfterIdle() { keyActivity() }

    /// measure of the lesson view (every ¼ s). `blocked`: other dialog open, microphone off, or pianostride
    /// not in front – then the app cannot hear a key press or anyone cannot see the question; silence does
    /// not count (an open question disappears). Returns `true` if the question has expired unanswered: Then
    /// the lesson is exited without evaluating anything.
    func tickIdle(now: Date, blocked: Bool) -> Bool {
        let waits = phase == .step && !blocked && practiceRequest == nil && gameSheet == nil
            && keyListeners.values.contains(true)
        if waits { idleWatch.resume(now: now) } else { idleWatch.pause() }
        let state = idleWatch.tick(now: now)
        var left: Int?
        if case .asking(let s) = state { left = s }
        if idleSecondsLeft != left { idleSecondsLeft = left }
        return state == .expired
    }

    /// Evaluate and store through the coordinator.
    func finish(learning: LearningCoordinator) async {
        guard phase == .step, let curriculum = learning.curriculum else { return }
        phase = .saving
        let now = Date()
        do {
            let result = try runner.finish(progress: learning.progress, curriculum: curriculum, at: now)
            self.result = result
            let scores = result.stepEvaluations.compactMap(\.score)
            let accuracy = scores.isEmpty ? (result.stars >= 1 ? 1 : 0) : scores.reduce(0, +) / Double(scores.count)
            let active = max(0, now.timeIntervalSince(startedAt) - sheetSeconds)
            summary = await learning.save(result, launch: launch, accuracy: accuracy, timing: bestTiming ?? 0,
                                          startedAt: startedAt, activeSeconds: active)
        } catch {
            self.error = error.localizedDescription
        }
        phase = .result
    }

    /// For the snapshot scene: go through all steps with example results and evaluate them (without saving);
    /// `makeSummary` builds the result card from the actual `LessonResult`.
    func showSampleResult(progress: ProgressModel, curriculum: Curriculum,
                          makeSummary: (LessonResult) -> LessonSaveSummary) {
        jump(to: lesson.steps.count)
        guard let r = try? runner.finish(progress: progress, curriculum: curriculum, at: Date()) else { return }
        result = r
        summary = makeSummary(r)
        phase = .result
    }

    /// For the snapshot scene: Jump to a specific step (previous with example result).
    func jump(to index: Int) {
        while let current = runner.currentIndex, current < index {
            if !runner.evaluation(at: current).completed {
                _ = try? runner.report(Self.sampleOutcome(for: lesson.steps[current]))
            }
            if (try? runner.advance()) == nil { break }
        }
    }

    private static func sampleOutcome(for step: LessonStep) -> StepOutcome {
        switch step {
        case .quiz: return .answered(correct: true, firstTry: true)
        case .findKeys, .ear, .rhythm: return .tasks(correct: 1, total: 1)
        case .game: return .game(points: 10, accuracy: 1)
        case .improvise: return .done
        case .play(let p) where p.mode.isTimed:
            let hits = (0..<19).map { _ in NoteOutcome(expectedMIDI: 60, playedMIDI: 60, result: .hit) }
            let late = NoteOutcome(expectedMIDI: 62, playedMIDI: 62, result: .late)
            return .attempt(AttemptResult(mode: p.mode, tempoPercent: 90, targetTempoPercent: 100,
                                          outcomes: hits + [late], startedAt: Date(), duration: 40))
        case .play, .accompany:
            return .attempt(AttemptResult(mode: .wait, outcomes: [], steps: 10, firstTryCorrect: 10,
                                          startedAt: Date(), duration: 30))
        default: return .viewed
        }
    }
}
