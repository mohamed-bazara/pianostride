import Foundation
import MusicCore

// MARK: - Mistake

/// Error when using the lesson progression (programming error of the interface or invalid content) – with
/// German message for record and developer display.
public enum LessonRunnerError: LocalizedError, Hashable, Sendable {
    case noSteps(lessonID: String)
    case notStarted
    case alreadyStarted
    case finished
    case requiredStepIncomplete(index: Int, title: String)
    case notSkippable(index: Int, title: String)
    case outcomeMismatch(step: StepType, outcome: String)
    case atFirstStep

    public var errorDescription: String? {
        switch self {
        case .noSteps(let id): return "Lesson \(id) has no steps."
        case .notStarted: return "The lesson has not been started yet."
        case .alreadyStarted: return "The lesson is already running."
        case .finished: return "The lesson has already ended."
        case .requiredStepIncomplete(let i, let t): return "Step \(i + 1) (“\(t)”) is required and not passed yet."
        case .notSkippable(let i, let t): return "Step \(i + 1) (“\(t)”) is required and can't be skipped."
        case .outcomeMismatch(let step, let outcome):
            return "Result “\(outcome)” doesn't match a step of type “\(step.rawValue)”."
        case .atFirstStep: return "There is no previous step."
        }
    }
}

// MARK: - Lesson result

/// What comes out at the end of a lesson (evaluation screen + storage).
public struct LessonResult: Hashable, Sendable {
    public var lessonID: String
    /// Stars of this passage.
    public var stars: Int
    /// Best stars before this run.
    public var previousStars: Int
    public var maxStars: Int
    public var stepEvaluations: [StepEvaluation]
    public var xpEvents: [XPEvent]
    public var xp: Int
    /// Cards that will be repeated from now on (only upon first passing).
    public var newCards: [CardSpec]
    /// Newly activated lesson or stage.
    public var unlockedLessonID: String?
    public var unlockedStageID: String?
    /// This lesson concludes their stage for the first time (final lesson ★★).
    public var completesStage: Bool
    public var completedAt: Date

    public var bestStars: Int { max(stars, previousStars) }
    public var improved: Bool { stars > previousStars }
}

// MARK: - State machine

/// The process of a lesson about their steps.
///
/// As a value type with `mutating` methods instead of a class with callbacks: The state is small, fully
/// testable, and can be saved/restored (app crash in the middle of the lesson). The interface keeps the
/// runner in its model and reflects `phase`. Rules: Mandatory steps must be completed before proceeding;
/// optional ones can be skipped; "Back" and "Repeat" are always allowed, results accumulate (the best attempt
/// counts). Ending is possible at any time – without completing all mandatory steps, there will simply be 0
/// stars.
public struct LessonRunner: Sendable {
    public enum Phase: Hashable, Sendable {
        case ready
        case running(step: Int)
        /// Complete all steps, evaluation is pending.
        case summary
        case finished
    }

    public let lesson: Lesson
    public let rules: PassRules
    public private(set) var phase: Phase = .ready
    /// Results per step index in reporting order.
    public private(set) var outcomes: [Int: [StepOutcome]] = [:]
    /// How often a step was started anew.
    public private(set) var repeats: [Int: Int] = [:]

    public init(lesson: Lesson, rules: PassRules? = nil) {
        self.lesson = lesson
        self.rules = rules ?? lesson.effectivePassRules
    }

    public var currentIndex: Int? {
        if case .running(let i) = phase { return i }
        return nil
    }

    public var currentStep: LessonStep? { currentIndex.map { lesson.steps[$0] } }

    public var isLastStep: Bool { currentIndex == lesson.steps.count - 1 }

    public func evaluation(at index: Int) -> StepEvaluation {
        LessonScoring.evaluate(step: lesson.steps[index], outcomes: outcomes[index] ?? [], rules: rules)
    }

    /// Progress 0...1 (for the top bar).
    public var fraction: Double {
        guard !lesson.steps.isEmpty else { return 0 }
        switch phase {
        case .ready: return 0
        case .running(let i): return Double(i) / Double(lesson.steps.count)
        case .summary, .finished: return 1
        }
    }

    /// Can we go further from the current step?
    public var canAdvance: Bool {
        guard let i = currentIndex else { return false }
        return !lesson.steps[i].isRequired || evaluation(at: i).completed
    }

    public mutating func start() throws {
        guard !lesson.steps.isEmpty else { throw LessonRunnerError.noSteps(lessonID: lesson.id) }
        guard phase == .ready else { throw phase == .finished ? LessonRunnerError.finished : LessonRunnerError.alreadyStarted }
        phase = .running(step: 0)
    }

    /// Reports a result for the current step and returns the new analysis.
    @discardableResult
    public mutating func report(_ outcome: StepOutcome) throws -> StepEvaluation {
        guard let i = currentIndex else { throw phase == .finished ? LessonRunnerError.finished : LessonRunnerError.notStarted }
        let step = lesson.steps[i]
        guard LessonRunner.accepts(step, outcome) else {
            throw LessonRunnerError.outcomeMismatch(step: step.type, outcome: LessonRunner.name(of: outcome))
        }
        outcomes[i, default: []].append(outcome)
        return evaluation(at: i)
    }

    /// Continue to the next step; after the last → `.summary`.
    public mutating func advance() throws {
        guard let i = currentIndex else { throw phase == .finished ? LessonRunnerError.finished : LessonRunnerError.notStarted }
        guard canAdvance else { throw LessonRunnerError.requiredStepIncomplete(index: i, title: lesson.steps[i].title) }
        phase = i + 1 < lesson.steps.count ? .running(step: i + 1) : .summary
    }

    /// Skip optional step.
    public mutating func skip() throws {
        guard let i = currentIndex else { throw phase == .finished ? LessonRunnerError.finished : LessonRunnerError.notStarted }
        guard !lesson.steps[i].isRequired else { throw LessonRunnerError.notSkippable(index: i, title: lesson.steps[i].title) }
        phase = i + 1 < lesson.steps.count ? .running(step: i + 1) : .summary
    }

    /// Back to the previous step (back to the last step from the analysis).
    public mutating func back() throws {
        switch phase {
        case .running(let i):
            guard i > 0 else { throw LessonRunnerError.atFirstStep }
            phase = .running(step: i - 1)
        case .summary:
            phase = .running(step: lesson.steps.count - 1)
        case .ready: throw LessonRunnerError.notStarted
        case .finished: throw LessonRunnerError.finished
        }
    }

    /// Take the current step again (results remain, the best attempt counts).
    public mutating func repeatStep() throws {
        guard let i = currentIndex else { throw phase == .finished ? LessonRunnerError.finished : LessonRunnerError.notStarted }
        repeats[i, default: 0] += 1
    }

    /// Stars according to the current status.
    public var currentStars: Int { LessonScoring.stars(for: lesson, outcomes: outcomes, rules: rules) }

    /// End the lesson and calculate the result against the previous progress. `progress` is NOT changed –
    /// that is done by the caller with `ProgressModel.record`.
    public mutating func finish(progress: ProgressModel, curriculum: Curriculum, at date: Date,
                                xpRules: XPRules = .standard) throws -> LessonResult {
        switch phase {
        case .ready: throw LessonRunnerError.notStarted
        case .finished: throw LessonRunnerError.finished
        default: break
        }
        phase = .finished
        let stars = currentStars
        let previous = progress.stars(lesson.id)
        let evaluations = lesson.steps.indices.map(evaluation(at:))
        var events: [XPEvent] = evaluations.filter { $0.completed && $0.attempts > 0 }.map { _ in .stepCompleted }
        events.append(.lessonCompleted(stars: stars, previousStars: previous))

        // Disabling: Compare the state before and after this result.
        var after = progress
        after.lessons[lesson.id, default: LessonProgress()].stars = max(previous, stars)
        var unlockedLesson: String?
        var unlockedStage: String?
        if let next = curriculum.lesson(after: lesson.id),
           !progress.isUnlocked(lessonID: next.id, in: curriculum), after.isUnlocked(lessonID: next.id, in: curriculum) {
            unlockedLesson = next.id
            if let s = curriculum.stage(containing: next.id), s.lessons.first?.id == next.id { unlockedStage = s.id }
        }
        var completesStage = false
        if let stage = curriculum.stage(containing: lesson.id), stage.finalLessonID == lesson.id,
           !progress.isStagePassed(stage), after.isStagePassed(stage) {
            completesStage = true
            events.append(.stageCompleted)
        }
        let newCards = previous == 0 && stars >= 1 ? lesson.introducesCards : []
        return LessonResult(lessonID: lesson.id, stars: stars, previousStars: previous,
                            maxStars: LessonScoring.maxStars(for: lesson), stepEvaluations: evaluations,
                            xpEvents: events, xp: XP.total(events, rules: xpRules), newCards: newCards,
                            unlockedLessonID: unlockedLesson, unlockedStageID: unlockedStage,
                            completesStage: completesStage, completedAt: date)
    }

    // MARK: Check result types

    static func accepts(_ step: LessonStep, _ outcome: StepOutcome) -> Bool {
        switch (step, outcome) {
        case (.explain, .viewed), (.listen, .viewed), (.setup, .viewed): return true
        case (.play, .attempt), (.accompany, .attempt): return true
        case (.quiz, .answered): return true
        case (.findKeys, .tasks), (.ear, .tasks), (.rhythm, .tasks): return true
        case (.game, .game), (.game, .tasks): return true
        case (.improvise, .done), (.improvise, .viewed): return true
        default: return false
        }
    }

    static func name(of outcome: StepOutcome) -> String {
        switch outcome {
        case .viewed: return "viewed"
        case .attempt: return "Attempt"
        case .answered: return "Answer"
        case .tasks: return "Tasks"
        case .game: return "Game"
        case .done: return "done"
        }
    }
}

// MARK: - Progress

/// Progress of a lesson.
public struct LessonProgress: Codable, Hashable, Sendable {
    /// Best stars.
    public var stars = 0
    public var attempts = 0
    public var firstCompletedAt: Date?
    /// Time of the first ★★ (starting point for the overnight check).
    public var firstTwoStarAt: Date?
    public var lastAttemptAt: Date?
    /// "Confirmed": overnight check-in passed.
    public var consolidatedAt: Date?
    /// Stars come from the skip test.
    public var fromSkipTest = false

    public init() {}

    public var isCompleted: Bool { stars >= 1 }
    public var isConsolidated: Bool { consolidatedAt != nil }
}

/// State of a stage on the path map.
public enum StageStatus: String, Codable, Sendable {
    case locked, unlocked, inProgress, completed, consolidated

    public var displayName: String {
        switch self {
        case .locked: return "Still Locked"
        case .unlocked: return "Open"
        case .inProgress: return "In Progress"
        case .completed: return "Completed"
        case .consolidated: return "Consolidated"
        }
    }
}

/// Recommend the "Next" button.
public enum NextRecommendation: Hashable, Sendable {
    case startLesson(String)
    /// Already tried, but still without ★.
    case retryLesson(String)
    /// The final lesson has ★, needs ★★ for the next stage.
    case improveStageFinal(String)
    /// Play the closing piece on a later day than the first one (overnight check).
    case overnightCheck(String)
    case curriculumComplete

    public var lessonID: String? {
        switch self {
        case .startLesson(let id), .retryLesson(let id), .improveStageFinal(let id), .overnightCheck(let id): return id
        case .curriculumComplete: return nil
        }
    }

    public func titleText(in curriculum: Curriculum) -> String {
        let title = lessonID.flatMap { curriculum.lesson(id: $0)?.title } ?? ""
        switch self {
        case .startLesson: return "Next: \(title)"
        case .retryLesson: return "Once more: \(title)"
        case .improveStageFinal: return "For the next stage: \(title) with ★★"
        case .overnightCheck: return "Overnight check: play \(title) first thing"
        case .curriculumComplete: return "Learning path completed – choose freely from the library"
        }
    }
}

/// Progress throughout the entire learning path and the activation logic (FEATURE-SPEC §4, LEARNING PATH §4).
///
/// - The next lesson of a stage opens at ★ the previous one.
/// - The next stage opens at ★★ the final lesson (or passed skipping test).
/// - The skip test gives all stage lessons a ★ and is considered passed – it also tests the final piece,
///   which is why it also opens the next level.
/// - "Locked" is just a recommendation: The surface allows locked items to be opened with a hint.
public struct ProgressModel: Codable, Hashable, Sendable {
    public var lessons: [String: LessonProgress]
    /// Stages, whose skip test has been passed.
    public var skippedStages: Set<String>

    public init(lessons: [String: LessonProgress] = [:], skippedStages: Set<String> = []) {
        self.lessons = lessons
        self.skippedStages = skippedStages
    }

    public func stars(_ lessonID: String) -> Int { lessons[lessonID]?.stars ?? 0 }

    public func isStagePassed(_ stage: Stage) -> Bool {
        skippedStages.contains(stage.id) || stars(stage.finalLessonID) >= 2
    }

    public func isStageUnlocked(_ stageID: String, in curriculum: Curriculum) -> Bool {
        guard let index = curriculum.stages.firstIndex(where: { $0.id == stageID }) else { return false }
        if index == 0 || skippedStages.contains(stageID) { return true }
        return isStagePassed(curriculum.stages[index - 1])
    }

    public func isUnlocked(lessonID: String, in curriculum: Curriculum) -> Bool {
        guard let stage = curriculum.stage(containing: lessonID),
              let i = stage.lessons.firstIndex(where: { $0.id == lessonID }) else { return false }
        guard isStageUnlocked(stage.id, in: curriculum) else { return false }
        if i == 0 || skippedStages.contains(stage.id) { return true }
        return stars(stage.lessons[i - 1].id) >= 1
    }

    public func stageStatus(_ stageID: String, in curriculum: Curriculum) -> StageStatus {
        guard let stage = curriculum.stage(id: stageID), isStageUnlocked(stageID, in: curriculum) else { return .locked }
        let allDone = stage.lessons.allSatisfy { stars($0.id) >= 1 }
        if allDone && isStagePassed(stage) {
            return lessons[stage.finalLessonID]?.isConsolidated == true || skippedStages.contains(stageID) ? .consolidated : .completed
        }
        let started = stage.lessons.contains { (lessons[$0.id]?.attempts ?? 0) > 0 || stars($0.id) > 0 }
        return started ? .inProgress : .unlocked
    }

    /// Records a lesson result. overnight check automatic: ★★ on a later calendar day than the first ★★, and
    /// on the first attempt of this lesson on that day.
    public mutating func record(_ result: LessonResult, calendar: Calendar) {
        var p = lessons[result.lessonID] ?? LessonProgress()
        let date = result.completedAt
        let firstOfDay = p.lastAttemptAt.map { !calendar.isDate($0, inSameDayAs: date) && $0 < date } ?? true
        if result.stars >= 2, p.consolidatedAt == nil, let first = p.firstTwoStarAt, firstOfDay,
           calendar.startOfDay(for: date) > calendar.startOfDay(for: first) {
            p.consolidatedAt = date
        }
        p.attempts += 1
        p.stars = max(p.stars, result.stars)
        if result.stars >= 1, p.firstCompletedAt == nil { p.firstCompletedAt = date }
        if result.stars >= 2, p.firstTwoStarAt == nil { p.firstTwoStarAt = date }
        p.lastAttemptAt = max(p.lastAttemptAt ?? date, date)
        if result.stars > 0 { p.fromSkipTest = false }
        lessons[result.lessonID] = p
    }

    /// Passed skip test: all lessons of the stage on at least ★. Returns the IDs of the lessons that thus get
    /// new ★.
    @discardableResult
    public mutating func applySkipTest(stageID: String, in curriculum: Curriculum, at date: Date) -> [String] {
        guard let stage = curriculum.stage(id: stageID) else { return [] }
        skippedStages.insert(stageID)
        var changed: [String] = []
        for lesson in stage.lessons where stars(lesson.id) < 1 {
            var p = lessons[lesson.id] ?? LessonProgress()
            p.stars = 1
            p.firstCompletedAt = p.firstCompletedAt ?? date
            p.fromSkipTest = true
            lessons[lesson.id] = p
            changed.append(lesson.id)
        }
        return changed
    }

    public mutating func markConsolidated(lessonID: String, at date: Date) {
        lessons[lessonID, default: LessonProgress()].consolidatedAt = date
    }

    /// Stage on which you are currently working (first one not passed; otherwise the last one).
    public func currentStage(in curriculum: Curriculum) -> Stage? {
        curriculum.stages.first { !isStagePassed($0) } ?? curriculum.stages.last
    }

    /// Next sensible step for "Continue".
    public func recommendation(in curriculum: Curriculum, now: Date, calendar: Calendar) -> NextRecommendation {
        for stage in curriculum.stages {
            if isStagePassed(stage) {
                // Overnight check of the final piece as soon as a new day has begun.
                if !skippedStages.contains(stage.id), let p = lessons[stage.finalLessonID], p.consolidatedAt == nil,
                   let first = p.firstTwoStarAt, calendar.startOfDay(for: now) > calendar.startOfDay(for: first),
                   p.lastAttemptAt.map({ !calendar.isDate($0, inSameDayAs: now) }) ?? true {
                    return .overnightCheck(stage.finalLessonID)
                }
                continue
            }
            for lesson in stage.lessons where stars(lesson.id) < 1 {
                return (lessons[lesson.id]?.attempts ?? 0) > 0 ? .retryLesson(lesson.id) : .startLesson(lesson.id)
            }
            return .improveStageFinal(stage.finalLessonID)
        }
        return .curriculumComplete
    }
}
