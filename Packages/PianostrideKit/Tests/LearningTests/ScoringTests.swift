import Foundation
import Testing
@testable import Learning
import MusicCore

let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt

func gregorian(_ tz: TimeZone = berlin) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

/// Date in Berlin time.
func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, tz: TimeZone = berlin) -> Date {
    var comps = DateComponents(year: y, month: m, day: d, hour: h, minute: min)
    comps.timeZone = tz
    return gregorian(tz).date(from: comps) ?? Date(timeIntervalSince1970: 0)
}

/// Try with `hits` hits (including `early`/`late` outside the beat window), `missed` and `wrong`.
func attempt(_ mode: PracticeMode = .tempo, hits: Int, early: Int = 0, late: Int = 0, missed: Int = 0, wrong: Int = 0,
             tempo: Double = 100, target: Double = 100, hands: HandSelection = .both, measures: ClosedRange<Int>? = nil,
             at date: Date = day(2026, 10, 1), steps: Int? = nil, firstTry: Int? = nil,
             start: Double? = nil) -> AttemptResult {
    var outcomes: [NoteOutcome] = []
    for i in 0..<hits { outcomes.append(NoteOutcome(expectedMIDI: 60 + i % 5, playedMIDI: 60 + i % 5, result: .hit, deviation: 0.01)) }
    for _ in 0..<early { outcomes.append(NoteOutcome(expectedMIDI: 62, playedMIDI: 62, result: .early, deviation: -0.12)) }
    for _ in 0..<late { outcomes.append(NoteOutcome(expectedMIDI: 64, playedMIDI: 64, result: .late, deviation: 0.12)) }
    for _ in 0..<missed { outcomes.append(NoteOutcome(expectedMIDI: 65, playedMIDI: nil, result: .missed)) }
    for _ in 0..<wrong { outcomes.append(NoteOutcome(expectedMIDI: 67, playedMIDI: 66, result: .wrong)) }
    return AttemptResult(mode: mode, hands: hands, tempoPercent: tempo, targetTempoPercent: target, outcomes: outcomes,
                         steps: steps, firstTryCorrect: firstTry, measures: measures, startedAt: date, duration: 60,
                         startTempoPercent: start)
}

@Suite("Scoring and stars")
struct ScoringTests {
    let rules = PassRules.standard

    @Test func metrics() {
        let a = attempt(hits: 16, early: 2, late: 2, missed: 0, wrong: 2)
        #expect(a.expectedCount == 20)
        #expect(a.hitCount == 20 && a.onTimeCount == 16 && a.wrongCount == 2)
        #expect(abs(a.accuracy - 0.95) < 1e-9)  // (20 − 0,5·2) / 20
        #expect(abs(a.timing - 0.8) < 1e-9)
        #expect(a.durationScore == nil)
        #expect(a.meanDeviation.map { abs($0 - 0.008) < 1e-9 } == true)
    }

    @Test func noExpectedNotesGiveNoStars() {
        let empty = AttemptResult(mode: .tempo, outcomes: [], startedAt: day(2026, 1, 1), duration: 0)
        #expect(!empty.isScorable && empty.accuracy == 0 && empty.timing == 0)
        #expect(rules.stars(for: empty) == 0)
        let onlyWrong = AttemptResult(mode: .tempo, outcomes: [NoteOutcome(expectedMIDI: nil, playedMIDI: 61, result: .wrong)],
                                      startedAt: day(2026, 1, 1), duration: 5)
        #expect(onlyWrong.expectedCount == 0 && rules.stars(for: onlyWrong) == 0)
        let waitNoSteps = attempt(.wait, hits: 0, steps: 0, firstTry: 0)
        #expect(rules.stars(for: waitNoSteps) == 0)
    }

    @Test func starThresholds() {
        // Wait mode: only the tones count – ★ from 85%, ★★ from 90%, ★★★ from 96%: all three
        // stages are reachable (F5).
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 10, firstTry: 10)) == 3)
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 10, firstTry: 9)) == 2)
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 20, firstTry: 18)) == 2)  // 90 %
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 20, firstTry: 17)) == 1)  // 85 %
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 100, firstTry: 88)) == 1) // 88 %
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 100, firstTry: 84)) == 0) // 84 %
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 10, firstTry: 8)) == 0)
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 25, firstTry: 24)) == 3)  // 96 %
        #expect(rules.stars(for: attempt(.wait, hits: 0, steps: 20, firstTry: 19)) == 2)  // 95 %
        // A custom ★ threshold stays in effect.
        var lenient = PassRules.standard
        lenient.oneStarFirstTryAccuracy = 0.8
        #expect(lenient.stars(for: attempt(.wait, hits: 0, steps: 10, firstTry: 8)) == 1)
        // Speed mode: ★ remains at 90% tones (the lowered waiting ★ threshold does not apply there).
        #expect(rules.stars(for: attempt(hits: 43, early: 0, late: 0, missed: 7, tempo: 50)) == 0)  // 86 %
        // ★★: ≥ 90% tones, ≥ 80% timing, ≥ 80% target tempo.
        #expect(rules.stars(for: attempt(hits: 8, early: 1, late: 1, tempo: 80)) == 2)
        #expect(rules.stars(for: attempt(hits: 7, early: 2, late: 1, tempo: 80)) == 1)  // Timing 70 %
        #expect(rules.stars(for: attempt(hits: 18, early: 2, tempo: 75)) == 1)  // // Too slow
        // ★★★★: Target tempo, ≥ 96% notes, ≥ 90% timing.
        #expect(rules.stars(for: attempt(hits: 45, early: 4, missed: 1)) == 3)
        #expect(rules.stars(for: attempt(hits: 45, early: 4, missed: 1, tempo: 95)) == 2)
        #expect(rules.stars(for: attempt(hits: 40, early: 4, missed: 6)) == 0)  // // 88% tones → no stars
        #expect(rules.stars(for: attempt(hits: 32, early: 10, late: 4, missed: 4)) == 1)  // // 92% tones, timing 70% → ★
        // Target pace under 100%: the ratio matters.
        #expect(rules.stars(for: attempt(hits: 20, tempo: 92, target: 92)) == 3)
    }

    @Test func startTempoAllowsTwoStars() {
        // Lesson step "75 → 100": error-free at the specified starting pace ★★ …
        #expect(rules.stars(for: attempt(hits: 20, tempo: 75, target: 100, start: 75)) == 2)
        // ... without a starting tempo (old attempts to practice freely under 80%) it remains at ★.
        #expect(rules.stars(for: attempt(hits: 20, tempo: 75, target: 100)) == 1)
        // Slower than specified (speed reduced): no ★★.
        #expect(rules.stars(for: attempt(hits: 20, tempo: 70, target: 100, start: 75)) == 1)
        // A high starting pace does not increase the ★★ threshold.
        #expect(rules.stars(for: attempt(hits: 20, tempo: 80, target: 100, start: 100)) == 2)
        // ★★★★ continue to demand the target pace.
        #expect(rules.stars(for: attempt(hits: 20, tempo: 95, target: 100, start: 75)) == 2)
        #expect(rules.stars(for: attempt(hits: 20, tempo: 100, target: 100, start: 75)) == 3)
        // Timing continues to matter in the starting pace.
        #expect(rules.stars(for: attempt(hits: 7, early: 2, late: 1, tempo: 75, start: 75)) == 1)
    }

    @Test func perfectWaitLessonGetsThreeStars() {
        let play = PlayStep(title: "Melody", scoreRef: .inlineTNT("x"), mode: .wait)
        let lesson = Lesson(id: "s9.1", title: "Notes only", strands: [.reading], steps: [.play(play)])
        let perfect: [Int: [StepOutcome]] = [0: [.attempt(attempt(.wait, hits: 0, steps: 12, firstTry: 12))]]
        #expect(LessonScoring.evaluate(step: lesson.steps[0], outcomes: perfect[0] ?? [], rules: rules).stars == 3)
        #expect(LessonScoring.stars(for: lesson, outcomes: perfect) == 3)
    }

    @Test func perfectTimedLessonAtStartTempo() {
        // Speed requirement at start speed 75 → 100: flawless ★★ (sufficient for the step gate), at finish
        // speed ★★★.
        let play = PlayStep(title: "In time", scoreRef: .inlineTNT("x"), mode: .tempo)
        let lesson = Lesson(id: "s9.2", title: "Tempo", strands: [.rhythm], steps: [.play(play)])
        var o: [Int: [StepOutcome]] = [0: [.attempt(attempt(hits: 20, tempo: 75, target: 100, start: 75))]]
        #expect(LessonScoring.stars(for: lesson, outcomes: o) == 2)
        o[0]?.append(.attempt(attempt(hits: 20, tempo: 100, target: 100, start: 75)))
        #expect(LessonScoring.stars(for: lesson, outcomes: o) == 3)
    }

    @Test func accompanyWithoutResultIsNotCappedAtOneStar() {
        // Without AttemptResult, the lesson flow creates a waiting attempt of "correct on the first attempt".
        let lesson = Lesson(id: "s9.3", title: "Accompany", strands: [.rhythm],
                            steps: [.accompany(AccompanyStep(title: "Play Along", progression: ["I", "V"], pattern: .waltz))])
        let fake = AttemptResult(mode: .wait, outcomes: [], steps: 100, firstTryCorrect: 100,
                                 startedAt: day(2026, 10, 1), duration: 0)
        #expect(LessonScoring.stars(for: lesson, outcomes: [0: [.attempt(fake)]]) == 3)
    }

    @Test func waitAttemptsAloneGiveNoBronze() {
        let eval = MasteryEvaluator(calendar: gregorian())
        let sections = [0...3, 4...7]
        let w1 = attempt(.wait, hits: 0, measures: 0...3, steps: 10, firstTry: 10)
        let w2 = attempt(.wait, hits: 0, measures: 4...7, steps: 10, firstTry: 10)
        let status = eval.status(attempts: [w1, w2], sections: sections, measureCount: 8)
        #expect(status.level == .none && status.sectionStars == [1, 1])
        // The easier starting pace of the lessons does not apply to medals.
        let slow1 = attempt(hits: 20, tempo: 60, measures: 0...3, start: 60)
        let slow2 = attempt(hits: 20, tempo: 60, measures: 4...7, start: 60)
        #expect(eval.level(attempts: [slow1, slow2], sections: sections, measureCount: 8) == .none)
    }

    @Test func passRulesOverrideOnlyNamedFields() throws {
        let r = try JSONDecoder().decode(PassRules.self, from: Data(#"{"threeStarNoteAccuracy": 0.9}"#.utf8))
        #expect(r.threeStarNoteAccuracy == 0.9 && r.twoStarTiming == 0.8)
        #expect(throws: CurriculumError.self) {
            try JSONDecoder().decode(PassRules.self, from: Data(#"{"threeStar": 0.9}"#.utf8))
        }
    }

    @Test func lessonStarsFromSteps() throws {
        let c = try loadFixture()
        let s03 = try #require(c.lesson(id: "s0.3"))
        // Required: play wait (0), play tempo (1). Optional: game (2), accompany (3).
        var outcomes: [Int: [StepOutcome]] = [0: [.attempt(attempt(.wait, hits: 0, steps: 10, firstTry: 10))]]
        #expect(LessonScoring.stars(for: s03, outcomes: outcomes) == 0)  // // Speed requirement missing
        outcomes[1] = [.attempt(attempt(hits: 18, early: 2, tempo: 80)), .attempt(attempt(hits: 10, missed: 10))]
        #expect(LessonScoring.stars(for: s03, outcomes: outcomes) == 2)  // // The best attempt counts
        outcomes[1]?.append(.attempt(attempt(hits: 30)))
        #expect(LessonScoring.stars(for: s03, outcomes: outcomes) == 3)
        #expect(LessonScoring.maxStars(for: s03) == 3)

        let s01 = try #require(c.lesson(id: "s0.1"))
        // setup, explain, findKeys, quiz(key), quiz(optional)
        var o1: [Int: [StepOutcome]] = [0: [.viewed], 1: [.viewed], 2: [.tasks(correct: 6, total: 6)],
                                        3: [.answered(correct: true, firstTry: true)]]
        #expect(LessonScoring.stars(for: s01, outcomes: o1) == 3)
        o1[3] = [.answered(correct: false, firstTry: true), .answered(correct: true, firstTry: false)]
        #expect(LessonScoring.stars(for: s01, outcomes: o1) == 1)  // Ø (1 + 0,5) / 2 = 0,75
        o1[2] = [.tasks(correct: 3, total: 6)]
        // Keys are not found blocked (earlier versions): done, but Ø (0.5 + 0.5) / 2 = 0.5 → ★
        #expect(LessonScoring.stars(for: s01, outcomes: o1) == 1)
        o1[2] = [.tasks(correct: 0, total: 0)]
        #expect(LessonScoring.stars(for: s01, outcomes: o1) == 0)  // // 0 tasks = not completed
    }

    @Test func explainOnlyLessonMaxOneStar() {
        let lesson = Lesson(id: "s0.1", title: "Reading only", strands: [.reading],
                            steps: [.explain(ExplainCard(title: "t", paragraphs: ["p"]))])
        #expect(LessonScoring.maxStars(for: lesson) == 1)
        #expect(LessonScoring.stars(for: lesson, outcomes: [:]) == 0)
        #expect(LessonScoring.stars(for: lesson, outcomes: [0: [.viewed]]) == 1)
        let empty = Lesson(id: "s0.2", title: "empty", strands: [], steps: [])
        #expect(LessonScoring.stars(for: empty, outcomes: [:]) == 0)
    }

    @Test func overnightCheck() {
        let cal = gregorian()
        let records: [(date: Date, success: Bool)] = [
            (day(2026, 10, 1, 10), true),
            (day(2026, 10, 1, 22), true),  // // The same day does not count
        ]
        #expect(!OvernightCheck.passed(records, calendar: cal))
        // Next day: first attempt fails, second succeeds → not passed (practice).
        let warmedUp = records + [(day(2026, 10, 2, 9), false), (day(2026, 10, 2, 9, 5), true)]
        #expect(!OvernightCheck.passed(warmedUp, calendar: cal))
        let cold = warmedUp + [(day(2026, 10, 3, 8), true)]
        #expect(OvernightCheck.passedAt(cold, calendar: cal) == day(2026, 10, 3, 8))
        #expect(!OvernightCheck.passed([], calendar: cal))
        // Calendar day in the time zone: 11:30 p.m. and 12:30 a.m. Berlin time are different days.
        let midnight: [(date: Date, success: Bool)] = [(day(2026, 10, 4, 23, 30), true), (day(2026, 10, 5, 0, 30), true)]
        #expect(OvernightCheck.passed(midnight, calendar: cal))
        #expect(!OvernightCheck.passed(midnight, calendar: gregorian(TimeZone(identifier: "America/New_York") ?? .gmt)))
    }

    @Test func mastery() {
        let cal = gregorian()
        let eval = MasteryEvaluator(calendar: cal)
        let sections = [0...3, 4...7]
        #expect(eval.level(attempts: [], sections: sections, measureCount: 8) == .none)
        let s1 = attempt(hits: 18, early: 2, tempo: 80, measures: 0...3, at: day(2026, 10, 1, 10))
        let s2 = attempt(hits: 18, early: 2, tempo: 80, measures: 4...7, at: day(2026, 10, 1, 11))
        #expect(eval.level(attempts: [s1], sections: sections, measureCount: 8) == .none)
        #expect(eval.level(attempts: [s1, s2], sections: sections, measureCount: 8) == .bronze)
        // Silver: run-through ≥ 90% at 100% speed.
        let run = attempt(.runThrough, hits: 19, missed: 1, at: day(2026, 10, 1, 12))
        let silver = eval.status(attempts: [s1, s2, run], sections: sections, measureCount: 8)
        #expect(silver.level == .silver && silver.overnightCheckPending)
        #expect(silver.nextRequirement?.contains("96%") == true)
        // Gold on the same day: no.
        let sameDay = attempt(.runThrough, hits: 50, at: day(2026, 10, 1, 20))
        #expect(eval.level(attempts: [s1, s2, run, sameDay], sections: sections, measureCount: 8) == .silver)
        // Next day, but only after practicing first: no.
        let warm = attempt(hits: 5, measures: 0...1, at: day(2026, 10, 2, 9))
        let afterWarm = attempt(.runThrough, hits: 50, at: day(2026, 10, 2, 9, 10))
        #expect(eval.level(attempts: [s1, s2, run, warm, afterWarm], sections: sections, measureCount: 8) == .silver)
        // Cold the day after tomorrow ≥ 96%: Gold.
        let cold = attempt(.runThrough, hits: 49, missed: 1, at: day(2026, 10, 3, 8))
        let gold = eval.status(attempts: [s1, s2, run, warm, afterWarm, cold], sections: sections, measureCount: 8)
        #expect(gold.level == .gold && gold.nextRequirement == nil)
        // A slower run-through does not count for silver.
        let slow = attempt(.runThrough, hits: 20, tempo: 90, at: day(2026, 10, 1, 12))
        #expect(eval.level(attempts: [s1, s2, slow], sections: sections, measureCount: 8) == .bronze)
        // Only one section practiced: no run-through.
        let partial = attempt(.runThrough, hits: 20, measures: 0...3, at: day(2026, 10, 1, 12))
        #expect(eval.level(attempts: [s1, s2, partial], sections: sections, measureCount: 8) == .bronze)
    }
}
