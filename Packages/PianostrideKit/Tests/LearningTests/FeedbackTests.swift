import Foundation
import Testing
@testable import Learning
import MusicCore

/// Build, try, note by note.
struct AttemptBuilder {
    var outcomes: [NoteOutcome] = []
    var nextEvent = 1

    mutating func hit(_ midi: Int, measure: Int, hand: Hand = .right, deviation: Double = 0.01,
                      result: NoteResult = .hit, event: Int? = nil) {
        outcomes.append(NoteOutcome(expectedMIDI: midi, playedMIDI: midi, result: result, deviation: deviation,
                                    measureIndex: measure, hand: hand, eventID: event ?? nextEvent))
        nextEvent += 1
    }

    mutating func wrong(expected: Int, played: Int, measure: Int, hand: Hand = .right, event: Int? = nil) {
        let id = event ?? nextEvent
        outcomes.append(NoteOutcome(expectedMIDI: expected, playedMIDI: played, result: .wrong, measureIndex: measure,
                                    hand: hand, eventID: id))
        outcomes.append(NoteOutcome(expectedMIDI: expected, playedMIDI: nil, result: .missed, measureIndex: measure,
                                    hand: hand, eventID: id))
        nextEvent += 1
    }

    func attempt(_ mode: PracticeMode = .tempo, tempo: Double = 100, hands: HandSelection = .both,
                 at date: Date = day(2026, 10, 1), duration: TimeInterval = 60) -> AttemptResult {
        AttemptResult(mode: mode, hands: hands, tempoPercent: tempo, outcomes: outcomes, startedAt: date, duration: duration)
    }

    /// Fill all measures with clean hits.
    mutating func clean(measures: ClosedRange<Int>, notesPerMeasure: Int = 4, hand: Hand = .right) {
        for m in measures { for i in 0..<notesPerMeasure { hit(60 + i, measure: m, hand: hand) } }
    }
}

@Suite("Tips after the run-through")
struct FeedbackTests {
    let engine = FeedbackEngine()

    @Test func timingClusterInOneMeasure() {
        var b = AttemptBuilder()
        b.clean(measures: 0...1)
        // Measure 3 (Index 2): E twice too early.
        b.hit(64, measure: 2, deviation: -0.12, result: .early)
        b.hit(62, measure: 2)
        b.hit(64, measure: 2, deviation: -0.11, result: .early)
        b.clean(measures: 3...5)
        let hints = engine.hints(for: b.attempt(), context: FeedbackContext(measureCount: 6))
        let h = hints.first { $0.rule == .timingCluster }
        #expect(h?.message == "In measure 3, the E came too early twice. Practice measures 3–4 in a loop at 70%.")
        #expect(h?.action == .loop(measures: 2...3, tempoPercent: 70))
    }

    @Test func confusionUsesEnglishNames() {
        var b = AttemptBuilder()
        b.clean(measures: 0...3)
        b.wrong(expected: 67, played: 65, measure: 1)
        b.wrong(expected: 67, played: 65, measure: 3)
        let hints = engine.hints(for: b.attempt(.wait), context: FeedbackContext(measureCount: 4))
        let h = hints.first { $0.rule == .confusion }
        #expect(h?.message == "You mixed up G and F (2 times): Note Flash with these notes (2 min).")
        #expect(h?.action == .noteFlash(midis: [65, 67]))
        // B and B♭ named in English (docs/GLOSSARY.md: no H, no “B” for B♭).
        var c = AttemptBuilder()
        c.clean(measures: 0...1)
        c.wrong(expected: 71, played: 70, measure: 0)
        c.wrong(expected: 71, played: 70, measure: 1)
        let message = engine.hints(for: c.attempt(.wait), context: FeedbackContext(key: KeySignature(fifths: -1))).first { $0.rule == .confusion }?.message
        #expect(message?.hasPrefix("You mixed up B and B♭") == true, "\(message ?? "–")")
        #expect(message?.contains("H") == false)
    }

    @Test func leftHandSystematicallyLate() {
        var b = AttemptBuilder()
        for m in 0..<4 {
            b.hit(72, measure: m, hand: .right, deviation: 0.0)
            b.hit(74, measure: m, hand: .right, deviation: 0.01)
            b.hit(48, measure: m, hand: .left, deviation: 0.09)
            b.hit(55, measure: m, hand: .left, deviation: 0.07)
        }
        let hints = engine.hints(for: b.attempt(hands: .both))
        let h = hints.first { $0.rule == .handLag }
        #expect(h?.action == .handsSeparately(.left))
        #expect(h?.message.contains("The left hand is often later than the right (avg. 75 ms)") == true)
        // Only one hand practiced: no statement.
        #expect(engine.hints(for: b.attempt(hands: .right)).allSatisfy { $0.rule != .handLag })
    }

    @Test func fatigueAfterTwentyFiveMinutes() {
        let start = day(2026, 10, 1, 18)
        let earlier = (0..<3).map { i in attempt(hits: 19, missed: 1, at: start.addingTimeInterval(Double(i) * 300)) }
        let late = attempt(hits: 14, missed: 6, at: start.addingTimeInterval(27 * 60))
        let ctx = FeedbackContext(sessionStart: start, sessionAttempts: earlier)
        let hints = engine.hints(for: late, context: ctx)
        #expect(hints.first?.rule == .fatigue)
        #expect(hints.first?.action == .takeBreak)
        #expect(hints.first?.message.hasPrefix("After 25 minutes mistakes are increasing") == true)
        // Just after 27 minutes: no fatigue warning.
        let fine = attempt(hits: 19, missed: 1, at: start.addingTimeInterval(27 * 60))
        #expect(engine.hints(for: fine, context: ctx).allSatisfy { $0.rule != .fatigue })
        // Never under 25 minutes.
        let early = attempt(hits: 10, missed: 10, at: start.addingTimeInterval(10 * 60))
        #expect(engine.hints(for: early, context: ctx).allSatisfy { $0.rule != .fatigue })
    }

    @Test func praiseOnlyForRealAchievement() {
        let great = attempt(hits: 49, missed: 1)
        let first = engine.hints(for: great, context: FeedbackContext(previousBestAccuracy: 0.9))
        #expect(first.first?.rule == .praise)
        #expect(first.first?.message.contains("98% correct notes for the first time") == true)
        // Already earlier ≥ 96%: no further "for the first time".
        #expect(engine.hints(for: great, context: FeedbackContext(previousBestAccuracy: 0.97)).allSatisfy { !$0.isPraise })
        // Average: no praise.
        #expect(engine.hints(for: attempt(hits: 16, missed: 4), context: FeedbackContext(previousBestAccuracy: 0.78))
            .allSatisfy { !$0.isPraise })
        // Significant new performance.
        let better = engine.hints(for: attempt(hits: 18, missed: 2), context: FeedbackContext(previousBestAccuracy: 0.7))
        #expect(better.contains { $0.isPraise && $0.message.contains("New personal best: 90%") })
    }

    @Test func atMostTwoHintsDeterministic() {
        var b = AttemptBuilder()
        b.wrong(expected: 67, played: 65, measure: 0)
        b.wrong(expected: 67, played: 65, measure: 0)
        b.wrong(expected: 64, played: 62, measure: 1)
        b.wrong(expected: 64, played: 63, measure: 1)
        b.wrong(expected: 64, played: 65, measure: 1)
        b.hit(60, measure: 2, deviation: -0.13, result: .early)
        b.hit(60, measure: 2, deviation: -0.13, result: .early)
        b.hit(60, measure: 3)
        let a = b.attempt(tempo: 90)
        let h1 = engine.hints(for: a, context: FeedbackContext(measureCount: 4))
        let h2 = engine.hints(for: a, context: FeedbackContext(measureCount: 4))
        #expect(h1.count == 2)
        #expect(h1 == h2)
        #expect(h1[0].priority >= h1[1].priority)
        #expect(h1[0].rule == .confusion)
        #expect(FeedbackEngine(maxHints: 5).hints(for: a, context: FeedbackContext(measureCount: 4)).count > 2)
    }

    @Test func repeatedNoteAndSlowDown() {
        var b = AttemptBuilder()
        b.clean(measures: 0...0)
        b.wrong(expected: 71, played: 72, measure: 1)
        b.wrong(expected: 71, played: 69, measure: 2)
        b.wrong(expected: 71, played: 67, measure: 3)
        for m in 1...2 { b.outcomes.append(NoteOutcome(expectedMIDI: 62, playedMIDI: nil, result: .missed, measureIndex: m)) }
        let all = FeedbackEngine(maxHints: 6).hints(for: b.attempt(tempo: 80), context: FeedbackContext(measureCount: 4))
        #expect(all.contains { $0.rule == .repeatedNote && $0.action == .noteFlash(midis: [71]) && $0.message.contains("The B was wrong 3 times") }, "\(all.map(\.message))")
        #expect(all.contains { $0.rule == .slowDown && $0.action == .slowDown(percent: 65) })
    }

    @Test func thumbCrossingFromFingering() {
        var b = AttemptBuilder()
        var marks: [FingeringMark] = []
        for m in 0..<4 {
            for i in 0..<4 {
                let id = m * 10 + i
                let atThumb = i == 3
                b.hit(60 + i, measure: m, deviation: atThumb ? 0.14 : 0.01, result: atThumb ? .late : .hit, event: id)
                if atThumb { marks.append(FingeringMark(eventID: id, kind: .thumbUnder)) }
            }
        }
        let hints = FeedbackEngine(maxHints: 4).hints(for: b.attempt(), context: FeedbackContext(measureCount: 4, fingeringMarks: marks))
        #expect(hints.contains { $0.rule == .thumbCrossing && $0.action == .thumbUnderExercise })
        // No thumb hypothesis without fingering data.
        #expect(FeedbackEngine(maxHints: 4).hints(for: b.attempt()).allSatisfy { $0.rule != .thumbCrossing })
    }

    @Test func positionShiftErrors() {
        var b = AttemptBuilder()
        var marks: [FingeringMark] = []
        for m in 0..<4 {
            for i in 0..<5 {
                let id = m * 10 + i
                if i == 0 && m > 0 {
                    marks.append(FingeringMark(eventID: id, kind: .positionShift))
                    b.wrong(expected: 67, played: 69 + m, measure: m, event: id)
                } else {
                    b.hit(60 + i, measure: m, event: id)
                }
            }
        }
        let hints = FeedbackEngine(maxHints: 6).hints(for: b.attempt(.wait), context: FeedbackContext(measureCount: 4, fingeringMarks: marks))
        let h = hints.first { $0.rule == .positionShift }
        #expect(h?.action == .checkFingering(measure: 1))
        #expect(h?.message.contains("measure 2") == true)
    }

    @Test func edgeCases() {
        let empty = AttemptResult(mode: .tempo, outcomes: [], startedAt: day(2026, 1, 1), duration: 0)
        #expect(engine.hints(for: empty).isEmpty)
        let silent = attempt(hits: 0, missed: 12)
        let h = engine.hints(for: silent)
        #expect(h.count == 1 && h[0].rule == .nothingHeard)
        // Printed time signatures with pickup (index 0 = measure 0).
        var b = AttemptBuilder()
        b.hit(64, measure: 1, deviation: 0.12, result: .late)
        b.hit(64, measure: 1, deviation: 0.13, result: .late)
        b.hit(62, measure: 2)
        let ctx = FeedbackContext(measureCount: 3, measureNumbers: [0, 1, 2])
        #expect(engine.hints(for: b.attempt(), context: ctx).first { $0.rule == .timingCluster }?.message
            == "In measure 1, the E came too late twice. Practice measures 1–2 in a loop at 70%.")
    }
}
