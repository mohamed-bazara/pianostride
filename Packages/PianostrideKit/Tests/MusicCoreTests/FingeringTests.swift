import Testing
import Foundation
@testable import MusicCore

/// Fingerings of the sounding events in order (single notes as one number per event).
private func fingers(_ score: Score, staff: Int = 0, voice: Int = 0, hand: Hand? = nil) -> [[Int]] {
    let h = hand ?? score.staves[staff].hand
    let s = FingeringSuggester.suggest(for: score, staff: staff, voice: voice, hand: h)
    return score.staves[staff].voices[voice].events.compactMap { s[$0.id] }
}

private func melody(_ score: Score, staff: Int = 0, hand: Hand? = nil) -> [Int] {
    fingers(score, staff: staff, hand: hand).map { $0.first ?? 0 }
}

@Suite("Fingering: five-finger positions and position shifts")
struct FingeringPositionTests {
    @Test func odeToJoyInCPosition() {
        let score = TB.score("E4/4 E4/4 F4/4 G4/4 | G4/4 F4/4 E4/4 D4/4 | C4/4 C4/4 D4/4 E4/4 | E4/4. D4/8 D4/2")
        #expect(melody(score) == [3, 3, 4, 5, 5, 4, 3, 2, 1, 1, 2, 3, 3, 2, 2])
    }

    @Test func leftHandFivePosition() {
        let score = TB.score("r/1 | r/1", lh: "C3/4 D3/4 E3/4 F3/4 | G3/4 F3/4 E3/4 D3/4")
        #expect(melody(score, staff: 1) == [5, 4, 3, 2, 1, 2, 3, 4])
    }

    @Test func gPositionAndMinorPosition() {
        let g = TB.score("G4/4 A4/4 B4/4 C5/4 | D5/4 C5/4 B4/4 A4/4 | G4/1")
        #expect(melody(g) == [1, 2, 3, 4, 5, 4, 3, 2, 1])
        let dMinor = TB.score("D4/4 E4/4 F4/4 G4/4 | A4/2 D4/2")
        #expect(melody(dMinor) == [1, 2, 3, 4, 5, 1])
    }

    @Test func positionChangeAtRest() {
        let score = TB.score("C4/4 D4/4 E4/4 F4/4 | G4/2 r/2 | A4/4 B4/4 C5/4 D5/4 | E5/1")
        #expect(melody(score) == [1, 2, 3, 4, 5, 1, 2, 3, 4, 5])
    }

    @Test func positionChangeAtLeap() {
        let score = TB.score("C4/8 D4/8 E4/8 F4/8 G4/8 C5/8 D5/8 E5/8 | F5/4 G5/4 E5/2")
        let f = melody(score)
        #expect(Array(f.prefix(5)) == [1, 2, 3, 4, 5])
        #expect(f[5] == 1)  // // The new situation begins at the jump, not in the middle of the phrase.
        #expect(Array(f.suffix(5)) == [2, 3, 4, 5, 3])
    }

    @Test func longMelodyNeedsOneCrossing() {
        // Six notes upward do not fit into a position: exactly one position change, no same finger on
        // neighboring keys, no thumb upward after the little finger.
        let score = TB.score("C4/4 D4/4 E4/4 F4/4 | G4/4 A4/4 G4/4 F4/4 | E4/1")
        let f = melody(score)
        #expect(f.count == 9)
        for i in 1..<f.count { #expect(f[i] != f[i - 1], "same finger at \(i)") }
        #expect(f.max() ?? 0 <= 5 && f.min() ?? 0 >= 1)
        let notes = TB.soundingMIDIs(score).map { $0[0] }
        // Within a position, the following applies: higher tone ↔ higher finger (right hand).
        var changes = 0
        for i in 1..<f.count where (notes[i] - notes[i - 1]).signum() != (f[i] - f[i - 1]).signum() { changes += 1 }
        #expect(changes == 1)
    }

    @Test func thumbAvoidsBlackKeys() {
        let score = TB.score("F#4/4 G4/4 A4/4 G4/4 | F#4/1", key: KeySignature(fifths: 1))
        let f = melody(score)
        #expect(f.first != 1)
        #expect(f == [2, 3, 4, 3, 2])
        // Left hand as well.
        let left = TB.score("r/1", lh: "Bb2/4 A2/4 G2/4 A2/4", key: KeySignature(fifths: -1))
        #expect(melody(left, staff: 1).first != 1)
    }

    @Test func tiedNoteKeepsFinger() {
        let score = TB.score("C4/4 D4/4 E4/2~ | E4/4 F4/4 G4/2")
        let f = melody(score)
        #expect(f[2] == f[3])
        #expect(f == [1, 2, 3, 3, 4, 5])
    }

    @Test func repeatedNotesKeepFinger() {
        let score = TB.score("G4/8 G4/8 G4/8 G4/8 A4/4 G4/4")
        let f = melody(score)
        #expect(Set(f.prefix(4)).count == 1)
    }
}

@Suite("Fingering: chords, scales, given fingerings")
struct FingeringChordScaleTests {
    @Test func triadsRightHand() {
        let score = TB.score("C4+E4+G4/2 E4+G4+C5/2 | G4+C5+E5/1")
        #expect(fingers(score) == [[1, 3, 5], [1, 2, 5], [1, 3, 5]])
    }

    @Test func triadsLeftHand() {
        let score = TB.score("r/1 | r/1", lh: "C3+E3+G3/2 E3+G3+C4/2 | G2+C3+E3/1")
        #expect(fingers(score, staff: 1) == [[5, 3, 1], [5, 3, 1], [5, 2, 1]])
    }

    @Test func dyadsAndOctaves() {
        let score = TB.score("C4+C5/2 E4+G4/2")
        let f = fingers(score)
        #expect(f[0] == [1, 5])
        #expect(f[1].count == 2 && f[1][0] < f[1][1])
    }

    @Test func cMajorScaleUsesTable() {
        let up = TB.score("C4/8 D4/8 E4/8 F4/8 G4/8 A4/8 B4/8 C5/8 | C5/1")
        #expect(Array(melody(up).prefix(8)) == [1, 2, 3, 1, 2, 3, 4, 5])
        let left = TB.score("r/1 | r/1", lh: "C3/8 D3/8 E3/8 F3/8 G3/8 A3/8 B3/8 C4/8 | C4/1")
        #expect(Array(melody(left, staff: 1).prefix(8)) == [5, 4, 3, 2, 1, 3, 2, 1])
    }

    @Test func scaleUpAndDown() {
        let score = TB.score("C4/8 D4/8 E4/8 F4/8 G4/8 A4/8 B4/8 C5/8 | B4/8 A4/8 G4/8 F4/8 E4/8 D4/8 C4/4")
        #expect(melody(score) == [1, 2, 3, 1, 2, 3, 4, 5, 4, 3, 2, 1, 3, 2, 1])
    }

    @Test func otherTableScales() {
        let f = TB.score("F4/8 G4/8 A4/8 Bb4/8 C5/8 D5/8 E5/8 F5/8 | F5/1", key: KeySignature(fifths: -1))
        #expect(Array(melody(f).prefix(8)) == [1, 2, 3, 4, 1, 2, 3, 4])
        let a = TB.score("A3/8 B3/8 C4/8 D4/8 E4/8 F4/8 G#4/8 A4/8 | A4/1", key: KeySignature(fifths: 0, mode: .minor))
        #expect(Array(melody(a).prefix(8)) == [1, 2, 3, 1, 2, 3, 4, 5])
        let two = TB.score("G3/16 A3/16 B3/16 C4/16 D4/16 E4/16 F#4/16 G4/16 A4/16 B4/16 C5/16 D5/16 E5/16 F#5/16 G5/8 | G5/1",
                           key: KeySignature(fifths: 1))
        #expect(Array(melody(two).prefix(15)) == [1, 2, 3, 1, 2, 3, 4, 1, 2, 3, 1, 2, 3, 4, 5])
    }

    @Test func existingFingeringIsNeverOverwritten() {
        let score = TB.score("C4@2/4 D4/4 E4/4 F4@5/4")
        let f = melody(score)
        #expect(f == [2, 3, 4, 5])
        // Even absurd requirements remain in place; the neighbors adapt.
        let odd = TB.score("C4/4 D4@1/4 E4/4 F4/4")
        let g = melody(odd)
        #expect(g[1] == 1)
        #expect(g[2] == 2 && g[3] == 3)
        // Specifications in the chord.
        let chord = TB.score("C4@2+E4+G4/1")
        #expect(fingers(chord) == [[2, 4, 5]])
    }

    @Test func existingFingeringBeatsScaleTable() {
        // Different fingering in the run: table is not forced.
        let score = TB.score("C4/8 D4/8 E4/8 F4@4/8 G4/8 A4/8 B4/8 C5/8 | C5/1")
        let f = melody(score)
        #expect(f[3] == 4)
    }

    @Test func appliedWritesOnlyMissingFingers() {
        let score = TB.score("C4@3/4 D4/4 E4/4 F4/4", lh: "C3+E3+G3/1")
        let out = FingeringSuggester.appliedToAllStaves(score)
        let rh = out.staves[0].voices[0].events.map { $0.notes[0].finger }
        #expect(rh[0] == 3)
        #expect(rh.allSatisfy { $0 != nil })
        let lh = out.staves[1].voices[0].events[0].notes.map(\.finger)
        #expect(lh == [5, 3, 1])
        // Otherwise everything remains the same.
        var stripped = out
        for si in stripped.staves.indices {
            for ei in stripped.staves[si].voices[0].events.indices {
                for ni in stripped.staves[si].voices[0].events[ei].notes.indices {
                    stripped.staves[si].voices[0].events[ei].notes[ni].finger = score.staves[si].voices[0].events[ei].notes[ni].finger
                }
            }
        }
        #expect(stripped == score)
    }

    @Test func edgeCases() {
        let empty = Score.empty(title: "empty", measures: 2)
        #expect(FingeringSuggester.suggest(for: empty, staff: 0, hand: .right).isEmpty)
        #expect(FingeringSuggester.suggest(for: empty, staff: 5, hand: .right).isEmpty)
        #expect(FingeringSuggester.suggest(for: empty, staff: 0, voice: 3, hand: .right).isEmpty)
        #expect(FingeringSuggester.applied(to: empty, staff: 9) == empty)

        // More than five different tones: no suggestion, rest of the voice still.
        let cluster = TB.score("C4+D4+E4+F4+G4+A4/2 C4/2")
        let s = FingeringSuggester.suggest(for: cluster, staff: 0, hand: .right)
        #expect(s[1] == nil)
        #expect(s[2] != nil)

        // The same finger gets the double pitch in the chord.
        let dup = TB.score("C4+E4+E4/1")
        let d = FingeringSuggester.suggest(for: dup, staff: 0, hand: .right)[1]
        #expect(d?.count == 3)
        #expect(d.map { $0[1] == $0[2] } == true)

        // Noteheads of the other hand do not count.
        var cross = TB.score("C4+E4+G4/1")
        cross.staves[0].voices[0].events[0].notes[0].hand = .left
        #expect(FingeringSuggester.suggest(for: cross, staff: 0, hand: .right)[1]?.count == 2)

        // Trioles and pickups do not disturb.
        let pickup = TB.score("G3/4 | C4/8t D4/8t E4/8t F4/4 G4/2", time: TimeSignature(4, 4), pickup: Fraction(1, 4))
        let p = melody(pickup)
        #expect(p.count == 6)
        #expect(p.allSatisfy { (1...5).contains($0) })
    }

    @Test func everyFingerIsValidOnARealisticPiece() {
        let score = TB.score("E4/8 F#4/8 G4/4 B4/4 D5/4 | C5/8 B4/8 A4/4 F#4/2 | G4/4 A4/4 B4/4 G4/4 | D5/1",
                             lh: "G2+B2+D3/1 | D3+F#3+A3/1 | E3+G3+B3/2 C3+E3+G3/2 | G2+D3/1",
                             key: KeySignature(fifths: 1))
        for staff in 0..<2 {
            let f = fingers(score, staff: staff)
            #expect(f.count == score.staves[staff].voices[0].events.filter { !$0.isRest }.count)
            for chord in f {
                #expect(chord.allSatisfy { (1...5).contains($0) })
                // Chords: Fingers strictly monotonous (right ascending, left descending).
                let sorted = staff == 0 ? chord.sorted() : chord.sorted(by: >)
                #expect(chord == sorted && Set(chord).count == chord.count)
            }
        }
    }
}
