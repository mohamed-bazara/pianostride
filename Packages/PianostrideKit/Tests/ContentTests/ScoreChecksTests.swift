import Foundation
import Testing
@testable import Content
import MusicCore
import MusicIO

@Suite("Score check")
struct ScoreChecksTests {
    func problems(_ tnt: String) throws -> [String] { ScoreChecks.problems(in: try TNT.parse(tnt)) }

    @Test func validEdgeCasesPass() throws {
        // Pickup with a complementary final measure, triplets, a tie across the bar line, two voices.
        #expect(try problems("time: 3/4\npickup: 1/4\nRH: G4q | C5h. | C5h |.").isEmpty)
        #expect(try problems("RH: {3 C4e D4e E4e} F4q G4h | C4w |.").isEmpty)
        #expect(try problems("RH: C4h G4q C4q~ | C4h E4h |.").isEmpty)
        #expect(try problems("RH: E4h F4h | G4w |.\nRH2: C4w | B3w |.\nLH: C3w | G2w |.").isEmpty)
    }

    @Test func emptyScoreIsReported() {
        #expect(ScoreChecks.problems(in: Score.empty(title: "Empty", measures: 0)) == ["The score has no measures."])
        #expect(ScoreChecks.problems(in: Score.empty(title: "Empty", measures: 2)).contains("The score contains no notes."))
    }

    /// A one-time score (4/4) with the given events of the right hand.
    func score(_ events: [VoiceEvent], measures: Int = 1) -> Score {
        var s = Score.empty(title: "Test", measures: measures, grandStaff: false)
        s.staves[0].voices = [Voice(events: events)]
        return s
    }

    func note(_ id: Int, _ offset: Fraction, _ value: NoteValue, _ pitch: String, finger: Int? = nil,
              tieStart: Bool = false, tieStop: Bool = false) -> VoiceEvent {
        let p = SpelledPitch(pitch) ?? SpelledPitch(.c, octave: 4)
        return VoiceEvent(id: id, offset: offset, value: value,
                          notes: [NoteHead(p, tieStart: tieStart, tieStop: tieStop, finger: finger)])
    }

    @Test func rangeFingeringAndBarSumsAreChecked() {
        let found = ScoreChecks.problems(in: score([
            note(1, .zero, .half, "C8", finger: 6),
            note(2, Fraction(1, 2), .quarter, "C4"),
        ]))
        #expect(found.contains { $0.contains("outside the 61 keys") })
        #expect(found.contains { $0.contains("there is no finger 6") })
        #expect(found.contains { $0.contains("sum 3/4 instead of 4/4") })
    }

    @Test func gapsOverlapsAndBarlineCrossingsAreChecked() {
        let gap = ScoreChecks.problems(in: score([
            note(1, .zero, .half, "C4"), note(2, Fraction(3, 4), .quarter, "D4"),
        ]))
        #expect(gap.contains { $0.hasPrefix("Gap") })
        let crossing = ScoreChecks.problems(in: score([
            note(1, .zero, NoteValue(.half, dots: 1), "C4"), note(2, Fraction(3, 4), .half, "D4"),
            note(3, Fraction(5, 4), NoteValue(.half, dots: 1), "E4"),
        ], measures: 2))
        #expect(crossing.contains { $0.contains("past the bar line") })
        let overlap = ScoreChecks.problems(in: score([
            note(1, .zero, .whole, "C4"), note(2, Fraction(1, 2), .half, "D4"),
        ]))
        #expect(overlap.contains { $0.hasPrefix("Overlap") })
    }

    @Test func tiesNeedATarget() {
        let open = ScoreChecks.problems(in: score([
            note(1, .zero, .half, "C4", tieStart: true), note(2, Fraction(1, 2), .half, "D4"),
        ]))
        #expect(open.contains { $0.contains("has no target") })
        let orphan = ScoreChecks.problems(in: score([
            note(1, .zero, .half, "C4"), note(2, Fraction(1, 2), .half, "C4", tieStop: true),
        ]))
        #expect(orphan.contains { $0.contains("without a start") })
    }

    @Test func incompleteMiddleMeasureIsReported() {
        var s = score([note(1, .zero, .whole, "C4"), note(2, Fraction(1), .half, "D4"), note(3, Fraction(3, 2), .whole, "E4")],
                      measures: 3)
        s.measures[1].actualDuration = Fraction(1, 2)
        s.measures[2].offset = Fraction(3, 2)
        #expect(ScoreChecks.problems(in: s).contains { $0.contains("Measure 2 is incomplete") })
    }
}
