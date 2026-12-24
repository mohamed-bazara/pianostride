import Foundation
import Testing
@testable import Learning
import MusicCore

/// Two stages with two lessons each (the second is the final lesson in each case).
func twoStageCurriculum() -> Curriculum {
    func lesson(_ id: String, final: Bool = false) -> Lesson {
        Lesson(id: id, title: "Lesson \(id)", strands: [.reading],
               steps: [.explain(ExplainCard(title: "Why", paragraphs: ["…"])),
                       .play(PlayStep(title: "Play", scoreRef: .piece(id: "p-\(id)", variant: nil), mode: .tempo))],
               introducesCards: [CardSpec(id: "term:\(id.replacingOccurrences(of: ".", with: "-"))")], isStageFinal: final)
    }
    return Curriculum(stages: [
        Stage(id: "s0", number: 0, title: "Arrival", helpLevel: .a, lessons: [lesson("s0.1"), lesson("s0.2", final: true)],
              finalLessonID: "s0.2"),
        Stage(id: "s1", number: 1, title: "C Position", helpLevel: .b, lessons: [lesson("s1.1"), lesson("s1.2", final: true)],
              finalLessonID: "s1.2"),
    ])
}

@Suite("Lesson flow")
struct LessonRunnerTests {
    @Test func fullRunThroughFixtureLesson() throws {
        let c = try loadFixture()
        let lesson = try #require(c.lesson(id: "s0.1"))
        var runner = LessonRunner(lesson: lesson)
        #expect(runner.phase == .ready && runner.currentStep == nil)
        #expect(throws: LessonRunnerError.notStarted) { try runner.report(.viewed) }
        try runner.start()
        #expect(throws: LessonRunnerError.alreadyStarted) { try runner.start() }
        #expect(runner.currentIndex == 0 && !runner.canAdvance)
        #expect(throws: LessonRunnerError.self) { try runner.advance() }  // // Setup is mandatory
        #expect(throws: LessonRunnerError.notSkippable(index: 0, title: "Prepare the Keyboard")) { try runner.skip() }
        try runner.report(.viewed)
        try runner.advance()
        try runner.report(.viewed)
        try runner.advance()
        // Find keys: incorrect result type is rejected.
        #expect(throws: LessonRunnerError.outcomeMismatch(step: .findKeys, outcome: "Answer")) {
            try runner.report(.answered(correct: true, firstTry: true))
        }
        // Finding the keys is achieved as soon as reported (all targets found); wrong keys only lower the
        // rating.
        let weak = try runner.report(.tasks(correct: 2, total: 6))
        #expect(weak.completed && runner.canAdvance && weak.score == 2.0 / 6)
        try runner.repeatStep()
        #expect(try runner.report(.tasks(correct: 6, total: 6)).completed)
        try runner.advance()
        try runner.back()
        #expect(runner.currentIndex == 2 && runner.repeats[2] == 1)
        try runner.advance()
        try runner.report(.answered(correct: true, firstTry: true))
        try runner.advance()
        #expect(runner.isLastStep)
        try runner.skip()  // last step optional
        #expect(runner.phase == .summary && runner.fraction == 1)
        try runner.back()
        #expect(runner.currentIndex == 4)
        try runner.advance()

        let result = try runner.finish(progress: ProgressModel(), curriculum: c, at: day(2026, 10, 1))
        #expect(result.stars == 3 && result.previousStars == 0 && result.maxStars == 3)
        #expect(result.newCards.map(\.id) == ["note:treble:C4", "term:mittleres-c"])
        #expect(result.unlockedLessonID == "s0.2" && result.unlockedStageID == nil && !result.completesStage)
        // XP: 4 completed steps (the skipped one does not count) + first pass + 3 new stars.
        #expect(result.xp == 4 * 5 + 25 + 3 * 20)
        #expect(runner.phase == .finished)
        #expect(throws: LessonRunnerError.finished) { try runner.advance() }
        #expect(throws: LessonRunnerError.finished) { _ = try runner.finish(progress: ProgressModel(), curriculum: c, at: Date()) }
    }

    @Test func quittingEarlyGivesNoStars() throws {
        let c = try loadFixture()
        var runner = LessonRunner(lesson: try #require(c.lesson(id: "s0.3")))
        try runner.start()
        try runner.report(.attempt(attempt(.wait, hits: 0, steps: 10, firstTry: 10)))
        let r = try runner.finish(progress: ProgressModel(), curriculum: c, at: day(2026, 10, 1))
        #expect(r.stars == 0 && r.newCards.isEmpty && r.unlockedLessonID == nil)
        #expect(r.xpEvents.contains(.lessonCompleted(stars: 0, previousStars: 0)))
        let empty = Lesson(id: "s0.1", title: "empty", strands: [], steps: [])
        var e = LessonRunner(lesson: empty)
        #expect(throws: LessonRunnerError.noSteps(lessonID: "s0.1")) { try e.start() }
        #expect(LessonRunnerError.noSteps(lessonID: "s0.1").errorDescription == "Lesson s0.1 has no steps.")
    }

    @Test func stageFinalUnlocksNextStage() throws {
        let c = twoStageCurriculum()
        var progress = ProgressModel()
        progress.lessons["s0.1"] = LessonProgress()
        progress.lessons["s0.1"]?.stars = 1
        var runner = LessonRunner(lesson: c.stages[0].lessons[1])
        try runner.start()
        try runner.report(.viewed)
        try runner.advance()
        // Only ★ in the final lesson: the next stage remains.
        try runner.report(.attempt(attempt(.tempo, hits: 18, missed: 2, tempo: 70)))
        var copy = runner
        let one = try copy.finish(progress: progress, curriculum: c, at: day(2026, 10, 1))
        #expect(one.stars == 1 && one.unlockedStageID == nil && !one.completesStage)
        // ★★ opens stage 1.
        try runner.report(.attempt(attempt(.tempo, hits: 19, missed: 1, tempo: 85)))
        let two = try runner.finish(progress: progress, curriculum: c, at: day(2026, 10, 1))
        #expect(two.stars == 2 && two.unlockedStageID == "s1" && two.unlockedLessonID == "s1.1" && two.completesStage)
        #expect(two.xpEvents.contains(.stageCompleted))
    }
}

@Suite("Progress and unlocking")
struct ProgressModelTests {
    let cal = gregorian()

    func result(_ id: String, stars: Int, at date: Date) -> LessonResult {
        LessonResult(lessonID: id, stars: stars, previousStars: 0, maxStars: 3, stepEvaluations: [], xpEvents: [], xp: 0,
                     newCards: [], unlockedLessonID: nil, unlockedStageID: nil, completesStage: false, completedAt: date)
    }

    @Test func unlockRules() {
        let c = twoStageCurriculum()
        var p = ProgressModel()
        #expect(p.isUnlocked(lessonID: "s0.1", in: c))
        #expect(!p.isUnlocked(lessonID: "s0.2", in: c))
        #expect(!p.isUnlocked(lessonID: "s1.1", in: c))
        #expect(!p.isUnlocked(lessonID: "gibt-es-nicht", in: c))
        #expect(p.stageStatus("s0", in: c) == .unlocked && p.stageStatus("s1", in: c) == .locked)
        p.record(result("s0.1", stars: 1, at: day(2026, 10, 1)), calendar: cal)
        #expect(p.isUnlocked(lessonID: "s0.2", in: c) && p.stageStatus("s0", in: c) == .inProgress)
        p.record(result("s0.2", stars: 1, at: day(2026, 10, 1)), calendar: cal)
        #expect(!p.isUnlocked(lessonID: "s1.1", in: c))
        #expect(p.recommendation(in: c, now: day(2026, 10, 1), calendar: cal) == .improveStageFinal("s0.2"))
        p.record(result("s0.2", stars: 2, at: day(2026, 10, 1, 13)), calendar: cal)
        #expect(p.isUnlocked(lessonID: "s1.1", in: c) && !p.isUnlocked(lessonID: "s1.2", in: c))
        #expect(p.stageStatus("s0", in: c) == .completed)
        #expect(p.currentStage(in: c)?.id == "s1")
        // A poorer later attempt does not lower the stars.
        p.record(result("s0.2", stars: 0, at: day(2026, 10, 1, 14)), calendar: cal)
        #expect(p.stars("s0.2") == 2 && p.lessons["s0.2"]?.attempts == 3)
    }

    @Test func overnightConsolidation() {
        let c = twoStageCurriculum()
        var p = ProgressModel()
        p.record(result("s0.1", stars: 1, at: day(2026, 10, 1, 9)), calendar: cal)
        p.record(result("s0.2", stars: 2, at: day(2026, 10, 1, 10)), calendar: cal)
        // The same day: not yet due, so continue on the path.
        #expect(p.recommendation(in: c, now: day(2026, 10, 1, 20), calendar: cal) == .startLesson("s1.1"))
        // The next day, first the overnight check-in.
        #expect(p.recommendation(in: c, now: day(2026, 10, 2, 8), calendar: cal) == .overnightCheck("s0.2"))
        // Same day, second attempt: doesn't count.
        p.record(result("s0.2", stars: 2, at: day(2026, 10, 1, 21)), calendar: cal)
        #expect(p.lessons["s0.2"]?.isConsolidated == false)
        // The next day, first attempt weak, second good: doesn't count (practice).
        p.record(result("s0.2", stars: 1, at: day(2026, 10, 2, 9)), calendar: cal)
        p.record(result("s0.2", stars: 2, at: day(2026, 10, 2, 9, 10)), calendar: cal)
        #expect(p.lessons["s0.2"]?.isConsolidated == false)
        #expect(p.recommendation(in: c, now: day(2026, 10, 2, 10), calendar: cal) == .startLesson("s1.1"))
        // The day after tomorrow, cold ★★: fixed.
        p.record(result("s0.2", stars: 2, at: day(2026, 10, 3, 7)), calendar: cal)
        #expect(p.lessons["s0.2"]?.consolidatedAt == day(2026, 10, 3, 7))
        #expect(p.stageStatus("s0", in: c) == .consolidated)
        #expect(p.recommendation(in: c, now: day(2026, 10, 4), calendar: cal) == .startLesson("s1.1"))
    }

    @Test func skipTestAndRecommendations() {
        let c = twoStageCurriculum()
        var p = ProgressModel()
        #expect(p.recommendation(in: c, now: day(2026, 10, 1), calendar: cal) == .startLesson("s0.1"))
        p.record(result("s0.1", stars: 0, at: day(2026, 10, 1)), calendar: cal)
        #expect(p.recommendation(in: c, now: day(2026, 10, 1), calendar: cal) == .retryLesson("s0.1"))
        let changed = p.applySkipTest(stageID: "s0", in: c, at: day(2026, 10, 1))
        #expect(changed == ["s0.1", "s0.2"])
        #expect(p.stars("s0.1") == 1 && p.lessons["s0.2"]?.fromSkipTest == true)
        #expect(p.isUnlocked(lessonID: "s1.1", in: c))
        #expect(p.stageStatus("s0", in: c) == .consolidated)
        #expect(p.recommendation(in: c, now: day(2026, 10, 2), calendar: cal) == .startLesson("s1.1"))
        #expect(p.applySkipTest(stageID: "s9", in: c, at: day(2026, 10, 1)).isEmpty)
        // The skip test directly for stage 1 (without stage 0) opens this stage.
        var q = ProgressModel()
        q.applySkipTest(stageID: "s1", in: c, at: day(2026, 10, 1))
        #expect(q.isUnlocked(lessonID: "s1.2", in: c))
        q.applySkipTest(stageID: "s0", in: c, at: day(2026, 10, 1))
        #expect(q.recommendation(in: c, now: day(2026, 10, 2), calendar: cal) == .curriculumComplete)
        #expect(NextRecommendation.curriculumComplete.titleText(in: c).contains("Learning path completed"))
        #expect(NextRecommendation.startLesson("s1.1").titleText(in: c) == "Next: Lesson s1.1")
        // Empty learning path.
        #expect(ProgressModel().recommendation(in: Curriculum(stages: []), now: Date(), calendar: cal) == .curriculumComplete)
    }

    @Test func codableRoundTrip() throws {
        var p = ProgressModel()
        p.record(result("s0.1", stars: 2, at: day(2026, 10, 1)), calendar: cal)
        p.skippedStages = ["s3"]
        let back = try JSONDecoder().decode(ProgressModel.self, from: JSONEncoder().encode(p))
        #expect(back == p)
    }
}
