import Foundation
import MusicCore
import Testing
@testable import Learning

/// Rhythm: Hold down long notes (Earlier versions: For a Whole Note, a short tap was enough for full value).
@Suite("Rhythm – holding")
struct RhythmHoldTests {
    /// Whole note, two quarter notes over a tie (= half note), half note, pause.
    static let pattern = RhythmPattern(level: 1, time: .common, bars: 2, events: [
        RhythmEvent(offset: .zero, value: .whole),
        RhythmEvent(offset: Fraction(1, 1), value: .quarter),
        RhythmEvent(offset: Fraction(5, 4), value: .quarter, tied: true),
        RhythmEvent(offset: Fraction(3, 2), value: .quarter),
        RhythmEvent(offset: Fraction(7, 4), value: .quarter, isRest: true),
    ])

    @Test func soundingDurationsIncludeTies() {
        let d = Self.pattern.soundingDurations(tempo: Tempo(bpm: 60))
        #expect(d == [4, 2, 1])
        #expect(Self.pattern.onsetTimes(tempo: Tempo(bpm: 60)).count == d.count)
    }

    /// Note value minus one beat, at least half; quarter notes are not graded.
    @Test func requiredHoldIsLenient() {
        let rule = RhythmHoldRule()
        #expect(rule.requiredHold(duration: 4, beat: 1) == 3)
        #expect(rule.requiredHold(duration: 2, beat: 1) == 1)
        #expect(rule.requiredHold(duration: 3, beat: 1) == 2)
        #expect(rule.requiredHold(duration: 1, beat: 1) == nil)
        #expect(rule.requiredHold(duration: 1.5, beat: 1) == nil)
    }

    /// Early release costs half the proportion of the note, a hit remains a hit.
    @Test func earlyReleaseCostsHalfANote() {
        let e = RhythmEvaluator(window: 0.18).evaluate(expected: [0, 4, 6], taps: [0, 4, 6])
        #expect(e.score > 0.99)
        let judged = e.applyingHolds([0: (.releasedEarly, 0.3), 1: (.held, 1)])
        #expect(judged.earlyReleases == 1)
        #expect(judged.holdsJudged == 2)
        #expect(abs(judged.score - (e.score - 0.5 / 3)) < 1e-9)
        #expect(judged.beats.filter { $0.played != nil }.count == 3)
        #expect(judged.beats[0].holdSeconds == 0.3)
        // 1 − 0.5/3 ≈ 0.83: still passed; two notes dropped too early (≈ 0.67) no longer.
        #expect(judged.passed)
        let twice = e.applyingHolds([0: (.releasedEarly, 0.3), 1: (.releasedEarly, 0.4)])
        #expect(abs(twice.score - (e.score - 1.0 / 3)) < 1e-9)
        #expect(!twice.passed)
    }

    /// Missed notes do not receive a passing note.
    @Test func missedNotesAreNotJudged() {
        let e = RhythmEvaluator(window: 0.18).evaluate(expected: [0, 4], taps: [0])
        let judged = e.applyingHolds([1: (.releasedEarly, 0.2)])
        #expect(judged.earlyReleases == 0)
        #expect(judged.score == e.score)
    }
}
