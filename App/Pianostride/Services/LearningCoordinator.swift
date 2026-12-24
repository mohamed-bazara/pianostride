import Content
import Foundation
import Learning
import MusicCore
import MusicIO
import Observation
import Persistence
import Practice
import SwiftUI

/// How a lesson was started (for storage and feedback to daily plan/skip test).
struct LessonLaunch: Identifiable, Hashable {
    enum Purpose: Hashable {
        case normal
        /// "I can already": final lesson of the stage as an simplified skip test.
        case skipTest(stageID: String)
        /// Block of the daily plan.
        case daily(blockID: Int)
    }

    let id = UUID()
    var lessonID: String
    var purpose: Purpose = .normal
}

/// What is fixed after saving a lesson result (result card).
struct LessonSaveSummary: Hashable {
    var nextLesson: Lesson?
    var unlockedLessonTitle: String?
    var unlockedStageTitle: String?
    var newCardTitles: [String]
    var xpGained: Int
    var levelBefore: Int
    var levelAfter: Int
    var skipTestPassed: Bool?
    var consolidated: Bool
    var dailyPlanCompleted = false
    var savingFailed: String?

    var leveledUp: Bool { levelAfter > levelBefore }
}

/// Condition and procedures for learning path, lesson flow, daily plan and weekly series (path/today/lesson).
///
/// Why here and not in the views? The Path, Today, and Lesson show the same level of progress; a lesson
/// result changes unlocks, cards, XP, daily plan, and series simultaneously. The `ProgressModel` (Learning)
/// is the truth for unlock logic and recommendations; it is built from the database and updated locally after
/// each result, so the interface is always up to date, even if saving takes a little time.
@MainActor
@Observable
final class LearningCoordinator {
    weak var app: AppModel?

    // MARK: Contents and progress

    private(set) var curriculum: Curriculum?
    private(set) var catalog: PieceCatalog?
    private(set) var progress = ProgressModel()
    private(set) var loadError: String?
    private(set) var isLoaded = false

    // MARK: Today

    private(set) var plan: DailyPlan?
    private(set) var completedBlocks: Set<Int> = []
    private(set) var streak: StreakStatus?
    private(set) var totalXP = 0
    private(set) var weeklyGoalDays = 4
    private(set) var dueCardCount = 0
    private(set) var minutesToday: Double = 0
    /// The length of the daily plan (5 or 30 minutes) is recorded.
    var dailyMinutes: Int = LearningCoordinator.storedDailyMinutes {
        didSet {
            guard dailyMinutes != oldValue else { return }
            UserDefaults.standard.set(dailyMinutes, forKey: ProfileSession.key(Keys.dailyMinutes))
            Task { await rebuildPlan(force: true) }
        }
    }

    // MARK: Presentation

    /// Running lesson, in the entire window (`AppModel.activities`, `ActivityHost`). Setting it to nil closes
    /// it along with the player or game.
    var presentedLesson: LessonLaunch? {
        get { app?.activities.first(where: { $0.lesson != nil })?.lesson }
        set {
            if let newValue {
                app?.showLesson(newValue)
            } else if let id = app?.activities.first(where: { $0.lesson != nil })?.id {
                app?.closeActivity(id)
            }
        }
    }

    /// A lesson started the microphone and was replaced by the next one (“Next: …”) as long as it was
    /// running: The next one closes it when leaving (`LessonFlowView`), not the old one.
    @ObservationIgnored var lessonMicrophoneHandedOver = false

    let calendar = Calendar.pianostride()

    @ObservationIgnored private let library = ContentLibrary.bundled
    @ObservationIgnored private var extras: [String: LessonExtras] = LearningCoordinator.loadExtras()

    init() {
        if SnapshotRunner.isActive { loadSnapshotSample() }
    }

    private var database: AppDatabase? { app?.data.database }

    // MARK: Laden

    /// When starting: load the learning path, product catalog and progress.
    func load() {
        let library = self.library
        Task {
            do {
                let (curriculum, catalog) = try await Task.detached(priority: .userInitiated) {
                    (try library.curriculum(), try library.pieceCatalog())
                }.value
                self.curriculum = curriculum
                self.catalog = catalog
                loadError = nil
            } catch {
                loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            await reloadProgress()
            await refreshStats()
            await rebuildPlan(force: false)
            isLoaded = true
        }
    }

    /// Rebuild the ProgressModel from the database.
    func reloadProgress() async {
        guard let database, let curriculum else { return }
        do {
            let records = try await database.lessons.fetchAll()
            progress = Self.makeProgress(records: records, extras: extras, curriculum: curriculum)
        } catch {
            loadError = "Progress could not be loaded: \(error.localizedDescription)"
        }
    }

    static func makeProgress(records: [LessonProgressRecord], extras: [String: LessonExtras],
                             curriculum: Curriculum) -> ProgressModel {
        var lessons: [String: LessonProgress] = [:]
        for r in records {
            var p = LessonProgress()
            p.stars = r.skippedByTest ? max(r.stars, 1) : r.stars
            p.attempts = r.attempts
            p.firstCompletedAt = r.firstCompletedAt
            p.lastAttemptAt = r.lastPracticedAt
            p.fromSkipTest = r.skippedByTest && r.stars == 0
            p.firstTwoStarAt = extras[r.lessonID]?.firstTwoStarAt
            p.consolidatedAt = extras[r.lessonID]?.consolidatedAt
            lessons[r.lessonID] = p
        }
        // Skip test: markSkippedByTest sets all lessons of the stage, including the final lesson.
        let skipped = Set(curriculum.stages.filter { stage in
            records.first { $0.lessonID == stage.finalLessonID }?.skippedByTest == true
        }.map(\.id))
        return ProgressModel(lessons: lessons, skippedStages: skipped)
    }

    // MARK: Queries for the interface

    var stages: [Stage] { curriculum?.stages ?? [] }

    func lesson(_ id: String) -> Lesson? { curriculum?.lesson(id: id) }

    func stage(containing lessonID: String) -> Stage? { curriculum?.stage(containing: lessonID) }

    var recommendation: NextRecommendation? {
        guard let curriculum else { return nil }
        return progress.recommendation(in: curriculum, now: Date(), calendar: calendar)
    }

    var recommendedLesson: Lesson? { recommendation?.lessonID.flatMap(lesson) }

    var currentStage: Stage? { curriculum.flatMap { progress.currentStage(in: $0) } }

    func status(of stage: Stage) -> StageStatus {
        guard let curriculum else { return .locked }
        return progress.stageStatus(stage.id, in: curriculum)
    }

    func isUnlocked(_ lesson: Lesson) -> Bool {
        guard let curriculum else { return false }
        return progress.isUnlocked(lessonID: lesson.id, in: curriculum)
    }

    func stars(_ lessonID: String) -> Int { progress.stars(lessonID) }

    func lessonProgress(_ lessonID: String) -> LessonProgress? { progress.lessons[lessonID] }

    /// Percentage of lessons with at least ★.
    func completion(of stage: Stage) -> Double {
        guard !stage.lessons.isEmpty else { return 0 }
        return Double(stage.lessons.filter { stars($0.id) >= 1 }.count) / Double(stage.lessons.count)
    }

    func starTotals(of stage: Stage) -> (earned: Int, possible: Int) {
        (stage.lessons.reduce(0) { $0 + stars($1.id) },
         stage.lessons.reduce(0) { $0 + LessonScoring.maxStars(for: $1) })
    }

    /// Stages 3–8 have so far been only a framework of placeholder explanation cards.
    static func isPlaceholder(_ stage: Stage) -> Bool {
        stage.lessons.allSatisfy { lesson in
            lesson.steps.allSatisfy { if case .explain = $0 { return true } else { return false } }
                && lesson.steps.count <= 1
        }
    }

    static func isPlaceholder(_ lesson: Lesson) -> Bool {
        lesson.steps.count <= 1 && lesson.steps.allSatisfy { if case .explain = $0 { return true } else { return false } }
    }

    var levelProgress: LevelProgress { LevelCurve.progress(forXP: totalXP) }

    /// Closing piece of a stage: the first piece of a mandatory step of the final lesson.
    static func finalPieceID(of stage: Stage) -> String? {
        guard let final = stage.finalLesson else { return nil }
        let required = final.steps.filter(\.isRequired).compactMap { $0.scoreRef?.pieceID }
        return required.first ?? final.referencedPieceIDs.sorted().first
    }

    func pieceTitle(_ id: String) -> String? { catalog?.piece(id: id)?.title }

    /// Score for a note reference (piece from the Library or TNT in the learning path).
    func score(for ref: ScoreRef) throws -> Score { try library.score(for: ref) }

    func score(pieceID: String, variantID: String? = nil) throws -> Score {
        try library.score(pieceID: pieceID, variantID: variantID)
    }

    // MARK: Start

    func start(lessonID: String, purpose: LessonLaunch.Purpose = .normal) {
        // From an open lesson ("Continue: ...", "Again" on the results card) the new one replaces the old one
        // immediately: There is no longer any sheet in the entire window, the new content is overlaid
        // (previously 450 ms close and reopen, earlier versions).
        presentedLesson = LessonLaunch(lessonID: lessonID, purpose: purpose)
    }

    func startRecommended() {
        if let id = recommendation?.lessonID { start(lessonID: id) }
    }

    /// "I can already": Final lesson of the stage as a test (★★ ⇒ stage is considered passed).
    func startSkipTest(for stage: Stage) {
        start(lessonID: stage.finalLessonID, purpose: .skipTest(stageID: stage.id))
    }

    // MARK: Save result

    /// Book a lesson result: Progress (unlocking follows from the stars), overnight check, new learning
    /// cards, XP, practice session, daily plan, skip test.
    func save(_ result: LessonResult, launch: LessonLaunch, accuracy: Double, timing: Double,
              startedAt: Date, activeSeconds: Double) async -> LessonSaveSummary {
        let now = result.completedAt
        let before = progress
        progress.record(result, calendar: calendar)
        let consolidated = before.lessons[result.lessonID]?.consolidatedAt == nil
            && progress.lessons[result.lessonID]?.consolidatedAt != nil

        var skipPassed: Bool?
        var skipChanged: [String] = []
        if case .skipTest(let stageID) = launch.purpose, let curriculum {
            skipPassed = result.stars >= 2
            if result.stars >= 2 {
                skipChanged = progress.applySkipTest(stageID: stageID, in: curriculum, at: now)
            }
        }
        rememberExtras(for: result.lessonID)

        let levelBefore = LevelCurve.level(forXP: totalXP)
        let xp = result.xp
        totalXP += xp
        var summary = LessonSaveSummary(
            nextLesson: curriculum?.lesson(after: result.lessonID),
            unlockedLessonTitle: result.unlockedLessonID.flatMap { lesson($0)?.title },
            unlockedStageTitle: result.unlockedStageID.flatMap { curriculum?.stage(id: $0) }.map { "Stage \($0.number): \($0.title)" },
            newCardTitles: result.newCards.map(\.title),
            xpGained: xp, levelBefore: levelBefore, levelAfter: LevelCurve.level(forXP: totalXP),
            skipTestPassed: skipPassed, consolidated: consolidated, savingFailed: nil)
        if skipPassed == true, let curriculum, case .skipTest(let stageID) = launch.purpose,
           let index = curriculum.stages.firstIndex(where: { $0.id == stageID }), index + 1 < curriculum.stages.count {
            let next = curriculum.stages[index + 1]
            summary.unlockedStageTitle = "Stage \(next.number): \(next.title)"
            summary.nextLesson = next.lessons.first
        }

        guard let database else { return summary }
        do {
            try await database.lessons.recordResult(lessonID: result.lessonID, stars: result.stars,
                                                    accuracy: min(1, max(0, accuracy)), timing: min(1, max(0, timing)),
                                                    at: now)
            if let next = result.unlockedLessonID { try await database.lessons.unlock([next]) }
            if !skipChanged.isEmpty, case .skipTest(let stageID) = launch.purpose,
               let stage = curriculum?.stage(id: stageID) {
                try await database.lessons.markSkippedByTest(stage.lessons.map(\.id))
                if let stages = curriculum?.stages, let index = stages.firstIndex(where: { $0.id == stageID }),
                   stages.indices.contains(index + 1), let next = stages[index + 1].lessons.first {
                    try await database.lessons.unlock([next.id])
                }
            }
            if !result.newCards.isEmpty {
                let cards = result.newCards.map { spec -> SRSCardRecord in
                    let card = Card(spec: spec, createdAt: now)
                    return SRSCardRecord(id: card.id, kind: card.kind.rawValue, due: now)
                }
                try await database.srs.insertMissing(cards)
            }
            let session = try await database.practice.startSession(kind: .lesson, refID: result.lessonID, at: startedAt)
            if let id = session.id {
                try await database.practice.finishSession(id: id, endedAt: now, activeSeconds: max(0, activeSeconds),
                                                          xpEarned: xp)
            }
            let gained = xp
            let profile = try await database.profile.update(now: now) { p in
                p.xp += gained
                p.level = LevelCurve.level(forXP: p.xp)
                p.lastPracticeDate = CalendarDay(now, calendar: Calendar.pianostride())
            }
            totalXP = profile.xp
            // Check off the block – even if the lesson from the daily plan was skipped. Only
            // completed lessons (★ and more) should be checked off, even from the daily plan.
            let dailyID: Int? = if case .daily(let id) = launch.purpose, result.stars >= 1 { id } else { nil }
            let matchingID = result.stars >= 1
                ? plan?.blocks.first { $0.target == .lesson(result.lessonID) && !completedBlocks.contains($0.id) }?.id
                : nil
            if let blockID = dailyID ?? matchingID, await markBlockDone(blockID) {
                summary.dailyPlanCompleted = true
                summary.xpGained += XP.points(for: .dailyPlanCompleted)
            }
            summary.levelAfter = LevelCurve.level(forXP: totalXP)
        } catch {
            summary.savingFailed = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        await refreshStats()
        await rebuildPlan(force: false)
        return summary
    }

    // MARK: Daily plan

    /// When opening "Today": get a new plan after midnight, refresh the series and cards.
    func refreshForToday() async {
        guard isLoaded else { return }
        if let plan, !calendar.isDateInToday(plan.date) { await rebuildPlan(force: false) }
        await refreshStats()
    }

    /// Creates the daily plan or loads the saved plan for the day. Saved so that the plan remains stable
    /// throughout the day, even if the learning progress changes.
    func rebuildPlan(force: Bool) async {
        guard let curriculum else { return }
        let now = Date()
        let day = CalendarDay(now, calendar: calendar)
        guard let database else {
            plan = DailyPlanner().plan(await plannerInput(curriculum: curriculum, now: now))
            return
        }
        do {
            var old = plan
            var oldDone = completedBlocks
            if !force, let record = try await database.dailyPlans.fetch(day),
               let stored = try? record.plan(as: DailyPlan.self) {
                let storedDone = Set((try? record.completed(as: [Int].self)) ?? [])
                if stored.targetMinutes == dailyMinutes {
                    plan = stored
                    completedBlocks = storedDone
                    return
                }
                // First launch after the update (old 15-minute plan, `plan` still nil): take over what was
                // done from the saved record instead of overwriting it.
                if old == nil {
                    old = stored
                    oldDone = storedDone
                }
            }
            let fresh = DailyPlanner().plan(await plannerInput(curriculum: curriculum, now: now))
            // Take over the tasks completed during the switch from 5/30, as long as the same exercise is
            // included in the new plan.
            let doneKeys = Set(old?.blocks.filter { oldDone.contains($0.id) }.map(Self.blockKey) ?? [])
            let carried = Set(fresh.blocks.filter { doneKeys.contains(Self.blockKey($0)) }.map(\.id))
            try await database.dailyPlans.savePlan(fresh, for: day)
            try await database.dailyPlans.setCompleted(Array(carried).sorted(), for: day)
            plan = fresh
            completedBlocks = carried
        } catch {
            plan = DailyPlanner().plan(await plannerInput(curriculum: curriculum, now: now))
        }
    }

    private static func blockKey(_ block: PlanBlock) -> String {
        "\(block.kind.rawValue)|\(block.target.map { String(describing: $0) } ?? "-")"
    }

    /// Unchecks a building block. Returns true if the entire plan is completed with it (one-time).
    @discardableResult
    func markBlockDone(_ id: Int) async -> Bool {
        guard let plan, !completedBlocks.contains(id) else { return false }
        completedBlocks.insert(id)
        let allDone = plan.blocks.allSatisfy { completedBlocks.contains($0.id) }
        if let database {
            let day = CalendarDay(plan.date, calendar: calendar)
            try? await database.dailyPlans.setCompleted(Array(completedBlocks).sorted(), for: day)
            if allDone {
                let bonus = XP.points(for: .dailyPlanCompleted)
                if let p = try? await database.profile.update({ $0.xp += bonus; $0.level = LevelCurve.level(forXP: $0.xp) }) {
                    totalXP = p.xp
                }
            }
        }
        return allDone
    }

    /// Next open block “New Lesson” in today’s daily plan, except `blockID` (the one just played).
    /// The result card thus decides between “Continue: …” and “Done” – regardless of whether `save` has
    /// already checked off the current building block (otherwise the label will jump).
    func openDailyLessonBlock(excluding blockID: Int) -> PlanBlock? {
        plan?.blocks.first { b in
            guard b.id != blockID, b.kind == .newLesson, !completedBlocks.contains(b.id),
                  case .lesson? = b.target else { return false }
            return true
        }
    }

    var planFraction: Double {
        guard let plan, !plan.blocks.isEmpty else { return 0 }
        return Double(plan.blocks.filter { completedBlocks.contains($0.id) }.count) / Double(plan.blocks.count)
    }

    private func plannerInput(curriculum: Curriculum, now: Date) async -> PlannerInput {
        let stage = progress.currentStage(in: curriculum)
        let next = progress.recommendation(in: curriculum, now: now, calendar: calendar).lessonID
            .flatMap { curriculum.lesson(id: $0) }
        var input = PlannerInput(targetMinutes: dailyMinutes, date: now, calendar: calendar,
                                 stage: stage?.number ?? 0,
                                 nextLessons: Self.nextLessons(from: next, in: curriculum).map(LessonRef.init),
                                 readingLevel: max(1, stage?.number ?? 1),
                                 seed: SeededRandom.seed(from: "tagesplan-" + CalendarDay(now, calendar: calendar).string))
        input.dueReviews = lessonReviews(curriculum: curriculum, now: now, excluding: next?.id)
        if let stage, let pieceID = Self.finalPieceID(of: stage), let title = pieceTitle(pieceID) {
            input.currentPiece = PieceRef(id: pieceID, title: title)
        }
        guard let database else { return input }
        if let records = try? await database.srs.fetchAll() {
            input.cards = records.map(Self.card(from:))
        }
        if let due = try? await database.pieces.repertoireDue(asOf: now) {
            input.repertoire = due.map { PieceRef(id: $0.pieceID, title: pieceTitle($0.pieceID) ?? $0.pieceID) }
        }
        if let heat = try? await database.statistics.noteErrorHeatmap(days: 30, now: now, calendar: calendar) {
            input.weakNotes = Dictionary(heat.filter { $0.total >= 4 }.map { ($0.midi, $0.errorRate) },
                                         uniquingKeysWith: max)
        }
        if let from = calendar.date(byAdding: .day, value: -3, to: now),
           let sessions = try? await database.practice.sessions(from: from, to: now.addingTimeInterval(60)) {
            input.recentActivities = sessions.compactMap { s in
                let kind: PlanBlockKind? = switch s.kind {
                case .lesson: .newLesson
                case .piece: .piece
                case .game: .game
                case .exercise: .warmUp
                case .daily, .free: nil
                }
                return kind.map { PlannerActivity(kind: $0, date: s.startedAt) }
            }
        }
        return input
    }

    /// The recommended lesson and up to two following ones of the same stage (daily plan 30 min.: up to three
    /// lessons; the results card leads from one to the next with "Next").
    static func nextLessons(from first: Lesson?, in curriculum: Curriculum) -> [Lesson] {
        guard let first else { return [] }
        let stageID = curriculum.stage(containing: first.id)?.id
        var result = [first]
        while result.count < 3, let n = curriculum.lesson(after: result[result.count - 1].id),
              curriculum.stage(containing: n.id)?.id == stageID {
            result.append(n)
        }
        return result
    }

    /// Excerpt for the daily plan (5 min.): Standard version of the piece and the first section that has not
    /// yet been played in any ★★ passage of this version (otherwise play in order by day).
    func dailyExcerpt(pieceID: String, now: Date = Date()) async throws
        -> (score: Score, variantID: String, section: PracticeSection?) {
        let variantID = try library.variant(pieceID: pieceID).variant.id
        let score = try library.score(pieceID: pieceID, variantID: variantID)
        var passed: [ClosedRange<Int>?] = []
        if let database, let records = try? await database.practice.attempts(kind: .piece, refID: pieceID) {
            passed = records.compactMap { r -> ClosedRange<Int>?? in
                guard r.stars >= 2, let d = try? r.details(as: PracticeCoordinator.AttemptDetails.self),
                      d.variant == variantID, !d.simplified else { return nil }
                return .some(d.attempt.measures)
            }
        }
        let day = calendar.ordinality(of: .day, in: .era, for: now) ?? 0
        return (score, variantID, SectionPlanner.dailyExcerpt(sections: SectionPlanner.sections(for: score),
                                                              passed: passed, dayIndex: day))
    }

    /// Refreshment of lessons after 1, 3, 7, 14, 30, 60 days (LEARNING PATH §5): Each attempt moves one step
    /// forward, ★★★ one additional step, ★ one step back.
    private func lessonReviews(curriculum: Curriculum, now: Date, excluding: String?) -> [ReviewCandidate] {
        let ladder = [1, 3, 7, 14, 30, 60]
        return curriculum.allLessons.compactMap { lesson in
            guard lesson.id != excluding, LessonScoring.maxStars(for: lesson) == 3,
                  let p = progress.lessons[lesson.id], p.stars >= 1, !p.fromSkipTest, let last = p.lastAttemptAt
            else { return nil }
            let bonus = p.stars >= 3 ? 1 : (p.stars <= 1 ? -1 : 0)
            let index = min(ladder.count - 1, max(0, p.attempts - 1 + bonus))
            guard let due = calendar.date(byAdding: .day, value: ladder[index], to: calendar.startOfDay(for: last)) else { return nil }
            return ReviewCandidate(id: lesson.id, kind: .lesson, title: lesson.title,
                                   strand: lesson.primaryStrand ?? .reading, due: due)
        }
    }

    static func card(from r: SRSCardRecord) -> Card {
        var c = Card(id: r.id, kind: CardKind(rawValue: r.kind), createdAt: r.due)
        c.state = CardState(rawValue: r.state.rawValue) ?? .new
        c.due = r.due
        c.stability = r.stability
        c.difficulty = r.difficulty
        c.reps = r.reps
        c.lapses = r.lapses
        c.lastReview = r.lastReview
        return c
    }

    // MARK: Streak, XP, Cards

    func refreshStats() async {
        guard let database else { return }
        let now = Date()
        if let profile = try? await database.profile.fetchOrCreate(now: now) {
            totalXP = profile.xp
            weeklyGoalDays = profile.weeklyGoalDays
        }
        dueCardCount = (try? await database.srs.dueCount(asOf: now)) ?? 0
        let from = calendar.date(byAdding: .day, value: -26 * 7, to: now) ?? now
        if let sessions = try? await database.practice.sessions(from: from, to: now.addingTimeInterval(60)) {
            let status = WeeklyStreakCalculator(goalDays: weeklyGoalDays, timeZone: calendar.timeZone)
                .status(practiceDates: sessions.map(\.startedAt), now: now)
            streak = status
            minutesToday = sessions.filter { calendar.isDate($0.startedAt, inSameDayAs: now) }
                .reduce(0) { $0 + $1.activeMinutes }
            if let p = try? await database.profile.fetch(), p.streakWeeks != status.current {
                let current = status.current
                _ = try? await database.profile.update { $0.streakWeeks = current }
            }
        }
    }

    // MARK: Additional data (overnight check)

    /// Learning progress fields that don't yet know about the `LessonProgressRecord`.
    struct LessonExtras: Codable, Hashable {
        var firstTwoStarAt: Date?
        var consolidatedAt: Date?
    }

    /// Belong to each profile (`ProfileSession.perProfileKeys`): always address via `ProfileSession.key`.
    private enum Keys {
        static let dailyMinutes = "learning.dailyMinutes"
        static let extras = "learning.lessonExtras"
    }

    private static var storedDailyMinutes: Int {
        let v = UserDefaults.standard.integer(forKey: ProfileSession.key(Keys.dailyMinutes))
        // Earlier 15/30 - old 15 (and "not set") will be included in the detailed plan.
        return v == 5 ? 5 : 30
    }

    private static func loadExtras() -> [String: LessonExtras] {
        guard let data = UserDefaults.standard.data(forKey: ProfileSession.key(Keys.extras)) else { return [:] }
        return (try? JSONDecoder().decode([String: LessonExtras].self, from: data)) ?? [:]
    }

    private func rememberExtras(for lessonID: String) {
        guard let p = progress.lessons[lessonID], p.firstTwoStarAt != nil || p.consolidatedAt != nil else { return }
        extras[lessonID] = LessonExtras(firstTwoStarAt: p.firstTwoStarAt, consolidatedAt: p.consolidatedAt)
        guard !SnapshotRunner.isActive, let data = try? JSONEncoder().encode(extras) else { return }
        UserDefaults.standard.set(data, forKey: ProfileSession.key(Keys.extras))
    }

    // MARK: Snapshot sample

    /// Example status for visual inspection: stage 0 completed, stage 1 in progress.
    private func loadSnapshotSample() {
        guard let curriculum = try? library.curriculum() else { return }
        self.curriculum = curriculum
        catalog = try? library.pieceCatalog()
        let now = Date()
        let day: (Int) -> Date = { self.calendar.date(byAdding: .day, value: -$0, to: now) ?? now }
        var lessons: [String: LessonProgress] = [:]
        func set(_ id: String, _ stars: Int, attempts: Int = 1, daysAgo: Int) {
            var p = LessonProgress()
            p.stars = stars
            p.attempts = attempts
            p.firstCompletedAt = stars > 0 ? day(daysAgo) : nil
            p.lastAttemptAt = day(daysAgo)
            if stars >= 2 { p.firstTwoStarAt = day(daysAgo) }
            lessons[id] = p
        }
        let stage0 = [3, 3, 2, 3, 2, 3, 1, 2]
        for (i, s) in stage0.enumerated() { set("s0.\(i + 1)", s, attempts: 2, daysAgo: 14 - i) }
        lessons["s0.8"]?.consolidatedAt = day(5)
        set("s1.1", 3, daysAgo: 4)
        set("s1.2", 2, attempts: 2, daysAgo: 3)
        set("s1.3", 2, daysAgo: 2)
        set("s1.4", 1, attempts: 3, daysAgo: 1)
        progress = ProgressModel(lessons: lessons)
        totalXP = 1_380
        dueCardCount = 6
        minutesToday = 0
        let practiceDays = [1, 2, 3, 5, 8, 9, 11, 12, 15, 16, 17, 19, 22, 23, 25, 26].map(day)
        streak = WeeklyStreakCalculator(goalDays: 4, timeZone: calendar.timeZone).status(practiceDates: practiceDays, now: now)
        var input = PlannerInput(targetMinutes: 30, date: now, calendar: calendar, stage: 1,
                                 nextLessons: Self.nextLessons(from: curriculum.lesson(id: "s1.5"), in: curriculum)
                                     .map(LessonRef.init),
                                 readingLevel: 1, seed: SeededRandom.seed(from: "snapshot"))
        input.dueReviews = lessonReviews(curriculum: curriculum, now: now, excluding: "s1.5")
        input.currentPiece = PieceRef(id: "ode-an-die-freude", title: pieceTitle("ode-an-die-freude") ?? "Ode to Joy")
        input.cards = ["note:treble:C4", "note:treble:D4", "note:treble:E4"].map { Card(id: $0, createdAt: day(2)) }
        plan = DailyPlanner().plan(input)
        completedBlocks = Set(plan?.blocks.prefix(1).map(\.id) ?? [])
        isLoaded = true
    }
}
