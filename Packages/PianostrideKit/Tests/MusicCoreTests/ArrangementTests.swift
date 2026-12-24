import Testing
import Foundation
@testable import MusicCore

private func pitches(_ score: Score, staff: Int = 0, voice: Int = 0) -> [[SpelledPitch]] {
    score.staves[staff].voices[voice].events.filter { !$0.isRest }.map { $0.notes.map(\.pitch) }
}

/// Two measures piano set: measure 1 C major, measure 2 half G major, half C major.
private func pianoPiece() -> Score {
    TB.score("E5+C5/4 F5+D5/4 E5+C5/2 | D5/8 D5/8 B4/8 B4/8 C5/2",
             lh: "C3/8 G3/8 E3/8 G3/8 C3/8 G3/8 E3/8 G3/8 | G2/8 D3/8 B2/8 D3/8 C3/8 G3/8 E3/8 G3/8")
}

@Suite("Arrangement: transposing and octave shifts")
struct TransposeTests {
    private func cMajorPiece() -> Score {
        var s = TB.score("C4/4 E4/4 F#4/4 Bb4/4 | G4/1", lh: "C3/1 | G2/1")
        s.staves[0].voices[0].events[0].chordSymbol = "C"
        s.staves[0].voices[0].events[1].chordSymbol = "Am"
        s.staves[0].voices[0].events[4].chordSymbol = "G7"
        s.staves[1].voices[0].events[0].chordSymbol = "C/E"
        return s
    }

    @Test func upAWholeToneToDMajor() {
        let t = ScoreTransform.transposed(cMajorPiece(), semitones: 2)
        #expect(t.measures.allSatisfy { $0.key == KeySignature(fifths: 2) })
        #expect(pitches(t).flatMap { $0 } == ["D4", "F#4", "G#4", "C5", "A4"].map(TB.p))
        #expect(pitches(t, staff: 1).flatMap { $0 } == ["D3", "A2"].map(TB.p))
        #expect(t.staves[0].voices[0].events.compactMap(\.chordSymbol) == ["D", "Bm", "A7"])
        #expect(t.staves[1].voices[0].events[0].chordSymbol == "D/F#")
        // IDs, values and measures remain.
        #expect(t.staves[0].voices[0].events.map(\.id) == cMajorPiece().staves[0].voices[0].events.map(\.id))
        #expect(ScoreValidator.validate(t).isValid)
    }

    @Test func upASemitoneToDFlatMajor() {
        let t = ScoreTransform.transposed(cMajorPiece(), semitones: 1)
        #expect(t.initialKey == KeySignature(fifths: -5))
        // Melodic tones that are not in the tonic walk logically with: Fis (raised 4th) → G, B (lowered 7th)
        // → Cs.
        #expect(pitches(t).flatMap { $0 } == ["Db4", "F4", "G4", "Cb5", "Ab4"].map(TB.p))
        #expect(t.staves[0].voices[0].events.compactMap(\.chordSymbol) == ["Db", "Bbm", "Ab7"])
    }

    @Test func downASemitoneToBMajor() {
        let t = ScoreTransform.transposed(cMajorPiece(), semitones: -1)
        #expect(t.initialKey == KeySignature(fifths: 5))
        // Fis (raised 4th in C) becomes Eis (raised 4th in H), not F.
        #expect(pitches(t).flatMap { $0 } == ["B3", "D#4", "E#4", "A4", "F#4"].map(TB.p))
        #expect(pitches(t, staff: 1).flatMap { $0 } == ["B2", "F#2"].map(TB.p))
    }

    /// Individual symbols (workshop editor) move just like in `transposed(_:semitones:)`.
    @Test func singleChordSymbolMatchesScoreTransposition() {
        let c = KeySignature.cMajor
        #expect(ScoreTransform.transposedChordSymbol("C", from: c, to: KeySignature(fifths: 2), semitones: 2) == "D")
        #expect(ScoreTransform.transposedChordSymbol("Am", from: c, to: KeySignature(fifths: 2), semitones: 2) == "Bm")
        #expect(ScoreTransform.transposedChordSymbol("C/E", from: c, to: KeySignature(fifths: 2), semitones: 2) == "D/F#")
        #expect(ScoreTransform.transposedChordSymbol("G7", from: c, to: KeySignature(fifths: -5), semitones: 1) == "Ab7")
        #expect(ScoreTransform.transposedChordSymbol("C", from: c, to: c, semitones: 0) == "C")
        // Unreadable: unchanged.
        #expect(ScoreTransform.transposedChordSymbol("N.C.", from: c, to: KeySignature(fifths: 2), semitones: 2) == "N.C.")
        // Same result as transposing the entire score.
        let whole = ScoreTransform.transposed(cMajorPiece(), semitones: 2)
        let single = cMajorPiece().staves[0].voices[0].events.compactMap(\.chordSymbol).map {
            ScoreTransform.transposedChordSymbol($0, from: c, to: whole.initialKey, semitones: 2)
        }
        #expect(single == whole.staves[0].voices[0].events.compactMap(\.chordSymbol))
    }

    @Test func tritoneAndKeysWithManyAccidentals() {
        #expect(ScoreTransform.transposed(TB.score("C4/1"), semitones: 6).initialKey == KeySignature(fifths: -6))
        #expect(ScoreTransform.transposed(TB.score("G4/1", key: KeySignature(fifths: 1)), semitones: 6).initialKey
            == KeySignature(fifths: -5))
        // F-Dur (6 sharps) a half tone lower → F-major.
        let fis = TB.score("F#4/4 A#4/4 E#4/4 C#5/4", key: KeySignature(fifths: 6))
        let f = ScoreTransform.transposed(fis, semitones: -1)
        #expect(f.initialKey == KeySignature(fifths: -1))
        #expect(pitches(f).flatMap { $0 } == ["F4", "A4", "E4", "C5"].map(TB.p))
    }

    @Test func minorKeysKeepMode() {
        let a = TB.score("A4/4 G#4/4 B4/4 C5/4", key: KeySignature(fifths: 0, mode: .minor))
        let b = ScoreTransform.transposed(a, semitones: 2)
        #expect(b.initialKey == KeySignature(fifths: 2, mode: .minor))
        #expect(pitches(b).flatMap { $0 } == ["B4", "A#4", "C#5", "D5"].map(TB.p))
    }

    @Test func octavesKeepSpellingTiesAndFingers() {
        var s = TB.score("C#4@2/2~ C#4/2", key: KeySignature(fifths: 2))
        s.staves[0].voices[0].events[0].dynamic = .mf
        let up = ScoreTransform.transposed(s, semitones: 12)
        #expect(up.initialKey == s.initialKey)
        #expect(pitches(up).flatMap { $0 } == ["C#5", "C#5"].map(TB.p))
        #expect(up.staves[0].voices[0].events[0].notes[0].tieStart)
        #expect(up.staves[0].voices[0].events[1].notes[0].tieStop)
        #expect(up.staves[0].voices[0].events[0].notes[0].finger == 2)
        #expect(up.staves[0].voices[0].events[0].dynamic == .mf)
        #expect(ScoreTransform.transposed(s, semitones: 0) == s)
        let down = ScoreTransform.transposed(s, semitones: -24)
        #expect(pitches(down).flatMap { $0 } == ["C#2", "C#2"].map(TB.p))
    }

    @Test func octaveShiftOneStaff() throws {
        let s = pianoPiece()
        let shifted = try ScoreTransform.octaveShifted(s, staff: 1, octaves: -1)
        #expect(TB.soundingMIDIs(shifted, staff: 1) == TB.soundingMIDIs(s, staff: 1).map { $0.map { $0 - 12 } })
        #expect(shifted.staves[0] == s.staves[0])
        #expect(try ScoreTransform.octaveShifted(s, staff: 0, octaves: 0) == s)
        #expect(throws: ScoreTransformError.staffNotFound(index: 3, staffCount: 2)) {
            try ScoreTransform.octaveShifted(s, staff: 3, octaves: 1)
        }
        let message = ScoreTransformError.staffNotFound(index: 3, staffCount: 2).errorDescription
        #expect(message == "There is no staff 4 – the score has 2 staves.")
    }
}

@Suite("Arrangement: fit to the keyboard")
struct FitKeyboardTests {
    @Test func alreadyFittingIsUnchanged() {
        let s = pianoPiece()
        let (fitted, hints) = ScoreTransform.fittedToKeyboard(s)
        #expect(fitted == s)
        #expect(hints.isEmpty)
    }

    @Test func wholeHandIsShiftedFirst() {
        let s = TB.score("D7/4 E7/4 F7/4 G7/4", lh: "C3/1")
        let (fitted, hints) = ScoreTransform.fittedToKeyboard(s)
        #expect(TB.soundingMIDIs(fitted).map { $0[0] } == [86, 88, 89, 91])
        #expect(fitted.staves[1] == s.staves[1])
        #expect(hints.count == 1)
        #expect(hints.first?.contains("one octave down") == true)
        #expect(ScoreValidator.validate(fitted).fitsKeyboard)
    }

    @Test func singleOutliersAreFolded() {
        // Capacity over 61 keys: Completely sliding doesn't work, so only A1 is folded.
        let s = TB.score("C4/1", lh: "A1/4 C3/4 E3/4 B6/4")
        let (fitted, hints) = ScoreTransform.fittedToKeyboard(s)
        #expect(TB.soundingMIDIs(fitted, staff: 1).map { $0[0] } == [45, 48, 52, 95])
        #expect(hints.count == 1)
        #expect(hints.first?.contains("1 note moved individually by an octave (measure 1)") == true)
    }

    @Test func foldedDuplicatesAreRemovedWithHint() {
        let s = TB.score("C4/1", lh: "C1+C2+E2/2 C7/2")
        let (fitted, hints) = ScoreTransform.fittedToKeyboard(s)
        #expect(TB.soundingMIDIs(fitted, staff: 1) == [[36, 40], [96]])
        #expect(hints.contains { $0.contains("C1 removed because C2 is already in the chord") })
    }

    @Test func narrowRangeRemovesWithHint() {
        let s = TB.score("C4/4 A4/4 D4/4 E4/4")
        let (fitted, hints) = ScoreTransform.fittedToKeyboard(s, range: 60...65)
        #expect(TB.midis(fitted) == [[60], [], [62], [64]])
        #expect(hints.contains { $0.contains("doesn't fit") && $0.contains("in any octave") })
        #expect(ScoreValidator.validate(fitted, keyboard: 60...65).fitsKeyboard)
        #expect(ScoreValidator.validate(fitted).isValid)
    }

    @Test func tiesSurviveFolding() {
        let s = TB.score("C4/1 | C4/1", lh: "A1/1~ | A1/1")
        let (fitted, _) = ScoreTransform.fittedToKeyboard(s)
        let lh = fitted.staves[1].voices[0].events
        #expect(lh.map { $0.notes[0].pitch.midi } == [45, 45])
        #expect(lh[0].notes[0].tieStart && lh[1].notes[0].tieStop)
    }
}

@Suite("Arrangement: simplify")
struct SimplifyTests {
    @Test func melodyOnly() {
        let m = ScoreTransform.simplified(pianoPiece(), level: .melodyOnly)
        #expect(m.staves.count == 1)
        #expect(m.staves[0].hand == .right)
        #expect(TB.soundingMIDIs(m).map { $0.count } == Array(repeating: 1, count: 8))
        #expect(TB.soundingMIDIs(m).map { $0[0] } == [76, 77, 76, 74, 74, 71, 71, 72])
        #expect(ScoreValidator.validate(m).isValid)
    }

    @Test func melodyPicksTheHighestVoice() {
        // Voices swapped: voice 2 is on top.
        let s = TB.score("C4/2 D4/2", rh2: "E5/2 F5/2", lh: "C3/1")
        let m = ScoreTransform.simplified(s, level: .melodyOnly)
        #expect(TB.soundingMIDIs(m).map { $0[0] } == [76, 77])
    }

    @Test func rightHandOnly() {
        let s = pianoPiece()
        let r = ScoreTransform.simplified(s, level: .rightHandOnly)
        #expect(r.staves.count == 1)
        #expect(r.staves[0] == s.staves[0])
    }

    @Test func melodyAndBass() {
        let mb = ScoreTransform.simplified(pianoPiece(), level: .melodyAndBass)
        #expect(mb.staves.count == 2)
        let lh = mb.staves[1].voices[0].events
        #expect(lh.map { $0.notes.map(\.pitch.midi) } == [[48], [43], [48]])
        #expect(lh.map(\.value) == [.whole, .half, .half])
        #expect(lh.allSatisfy { $0.notes.allSatisfy { ScoreTransform.bassRange.contains($0.pitch.midi) } })
        #expect(ScoreValidator.validate(mb).isValid)
    }

    @Test func blockChordsInsteadOfAccompaniment() {
        let s = pianoPiece()
        let c = ScoreTransform.simplified(s, level: .chordsInsteadOfAccompaniment)
        #expect(c.staves.count == 2)
        #expect(c.staves[0] == s.staves[0])
        let lh = c.staves[1].voices[0].events
        #expect(lh.map { $0.notes.map(\.pitch.midi) } == [[48, 52, 55], [50, 55, 59], [52, 55, 60]])
        #expect(lh.map(\.chordSymbol) == ["C", "G", "C"])
        #expect(lh.allSatisfy { $0.notes.allSatisfy { (48...60).contains($0.pitch.midi) } })
        let r = ScoreValidator.validate(c)
        #expect(r.isValid, "\(r.issues)")
    }

    @Test func existingChordSymbolsWin() {
        var s = TB.score("C5/1 | C5/1", lh: "C3/1 | C3/1")
        s.staves[0].voices[0].events[0].chordSymbol = "Am"
        s.staves[0].voices[0].events[1].chordSymbol = "F"
        let c = ScoreTransform.simplified(s, level: .chordsInsteadOfAccompaniment)
        let lh = c.staves[1].voices[0].events
        #expect(lh.map(\.chordSymbol) == ["Am", "F"])
        #expect(Set(lh[0].notes.map { $0.pitch.midi % 12 }) == [9, 0, 4])
        #expect(Set(lh[1].notes.map { $0.pitch.midi % 12 }) == [5, 9, 0])
    }

    @Test func fewerNotes() {
        let f = ScoreTransform.simplified(pianoPiece(), level: .fewerNotes)
        #expect(f.staves.count == 2)
        let rh = f.staves[0].voices[0].events
        #expect(rh.map { $0.notes.map(\.pitch.midi) } == [[76], [77], [76], [74], [71], [72]])
        #expect(rh.map(\.value) == [.quarter, .quarter, .half, .quarter, .quarter, .half])
        #expect(TB.soundingMIDIs(f, staff: 1) == TB.soundingMIDIs(pianoPiece(), staff: 1))
        #expect(ScoreValidator.validate(f).isValid)
        // A unanimous piece does not get an empty second system.
        let single = ScoreTransform.simplified(TB.score("C4/8 C4/8 D4/4 E4/2"), level: .fewerNotes)
        #expect(single.staves.count == 1)
        #expect(TB.midis(single) == [[60], [62], [64]])
    }

    @Test func repetitionsOnlyMergeOnTheBeat() {
        // An eighth-note pair across the beat (syncopation) stays, as do triplets and ties.
        let s = TB.score("C4/8 D4/8 D4/8 E4/8 F4/8t F4/8t F4/8t G4/8~ G4/8")
        let f = ScoreTransform.simplified(s, level: .fewerNotes)
        #expect(f.staves[0].voices[0].events.count == s.staves[0].voices[0].events.count)
    }

    @Test func pickupMeasureRepetitions() {
        // Pickup with two eighths of the same note: beat counted from the start of the beat.
        let s = TB.score("G4/8 G4/8 | C5/4 C5/4 D5/2", pickup: Fraction(1, 4))
        let f = ScoreTransform.simplified(s, level: .fewerNotes)
        #expect(TB.midis(f).first == [67])
        #expect(f.staves[0].voices[0].events.first?.value == .quarter)
        #expect(ScoreValidator.validate(f).isValid)
    }

    @Test func allLevelsStayValidAndKeepIDsUnique() {
        let s = TB.score("E5+C5/4 F5+D5/4 E5+C5/4 r/4 | D5/8 D5/8 B4/8 B4/8 C5/2",
                         rh2: "x/1 | G4/1",
                         lh: "C3+E3+G3/2 r/2 | G2/2 C3/2",
                         pickup: nil)
        for level in SimplificationLevel.allCases {
            let out = ScoreTransform.simplified(s, level: level)
            let r = ScoreValidator.validate(out)
            #expect(r.isValid, "\(level): \(r.issues)")
            #expect(r.issues(of: .duplicateEventID).isEmpty, "\(level)")
            #expect(out.measures == s.measures)
            #expect(!level.displayName.isEmpty)
        }
    }

    @Test func emptyScoreStaysEmpty() {
        let e = Score.empty(title: "empty", measures: 2)
        for level in SimplificationLevel.allCases {
            let out = ScoreTransform.simplified(e, level: level)
            #expect(out.allNotes().isEmpty, "\(level)")
            #expect(ScoreValidator.validate(out).isValid, "\(level)")
        }
        let none = Score(title: "nothing", measures: [], staves: [], tempos: [])
        #expect(ScoreTransform.simplified(none, level: .melodyAndBass).allNotes().isEmpty)
    }
}

@Suite("Arrangement: tempo, excerpt, hands")
struct ExtractTests {
    @Test func tempoScaling() throws {
        let s = TB.score("C4/1", bpm: 80)
        #expect(try ScoreTransform.tempoScaled(s, factor: 0.5).initialTempo.bpm == 40)
        var none = s
        none.tempos = []
        #expect(try ScoreTransform.tempoScaled(none, factor: 0.75).initialTempo.bpm == 60)
        #expect(throws: ScoreTransformError.invalidTempoFactor(0)) { try ScoreTransform.tempoScaled(s, factor: 0) }
        #expect(throws: ScoreTransformError.self) { try ScoreTransform.tempoScaled(s, factor: .nan) }
        #expect(ScoreTransformError.invalidTempoFactor(-1).errorDescription?.contains("greater than 0") == true)
    }

    @Test func extractMeasures() throws {
        var s = TB.score("C4/1 | D4/1 | E4/1~ | E4/1", lh: "C3/1 | G2/1 | C3/1 | C3/1")
        s.staves[0].voices[0].events[0].dynamic = .p
        s.tempos.append(TempoChange(offset: Fraction(2), tempo: Tempo(bpm: 100)))
        s.staves[1].clefs.append(ClefChange(offset: Fraction(1), clef: .treble))
        let x = try ScoreTransform.extractedMeasures(s, range: 1...2)
        #expect(x.measures.map(\.number) == [2, 3])
        #expect(x.measures.map(\.offset) == [Fraction(0), Fraction(1)])
        #expect(TB.midis(x) == [[62], [64]])
        #expect(x.staves[0].voices[0].events.map(\.offset) == [Fraction(0), Fraction(1)])
        // The arch into the cut section is omitted.
        #expect(x.staves[0].voices[0].events[1].notes[0].tieStart == false)
        // Current dynamics, pace and key points at the beginning.
        #expect(x.staves[0].voices[0].events[0].dynamic == .p)
        #expect(x.tempos.map(\.tempo.bpm) == [80, 100])
        #expect(x.tempos.map(\.offset) == [Fraction(0), Fraction(1)])
        #expect(x.staves[1].clef(at: .zero) == .treble)
        #expect(ScoreValidator.validate(x).isValid)
    }

    @Test func extractInvalidRanges() {
        let s = TB.score("C4/1 | D4/1")
        #expect(throws: ScoreTransformError.invalidMeasureRange(1...5, measureCount: 2)) {
            try ScoreTransform.extractedMeasures(s, range: 1...5)
        }
        let empty = Score(title: "empty", measures: [], staves: [], tempos: [])
        #expect(throws: ScoreTransformError.self) { try ScoreTransform.extractedMeasures(empty, range: 0...0) }
        #expect(ScoreTransformError.invalidMeasureRange(0...0, measureCount: 0).errorDescription?.contains("no measures") == true)
        var broken = s
        broken.measures[1].time = TimeSignature(4, 0)
        #expect(throws: ScoreTransformError.invalidMeasure(number: 2)) {
            try ScoreTransform.extractedMeasures(broken, range: 0...1)
        }
    }

    @Test func extractPickupMeasure() throws {
        let s = TB.score("G4/4 | C5/1 | D5/1", pickup: Fraction(1, 4))
        let x = try ScoreTransform.extractedMeasures(s, range: 0...0)
        #expect(x.measures.count == 1)
        #expect(x.measures[0].actualDuration == Fraction(1, 4))
        #expect(TB.midis(x) == [[67]])
        #expect(ScoreValidator.validate(x).isValid)
    }

    @Test func handsSeparated() {
        let s = pianoPiece()
        let left = ScoreTransform.handsSeparated(s, hand: .left)
        #expect(left.staves.count == 1)
        #expect(left.staves[0] == s.staves[1])
        let right = ScoreTransform.handsSeparated(s, hand: .right)
        #expect(right.staves == [s.staves[0]])
    }

    @Test func handsSeparatedRespectsCrossingNotes() {
        var s = TB.score("C5/2 E5/2", lh: "C3/1")
        s.staves[0].voices[0].events[1].notes[0].hand = .left
        let left = ScoreTransform.handsSeparated(s, hand: .left)
        #expect(left.staves.count == 2)
        #expect(TB.midis(left, staff: 0) == [[], [76]])
        let right = ScoreTransform.handsSeparated(s, hand: .right)
        #expect(right.staves.count == 1)
        #expect(TB.midis(right) == [[72], []])
        #expect(ScoreValidator.validate(right).isValid)
    }

    @Test func missingHandGetsEmptyStaff() {
        let s = TB.score("C4/1 | D4/1")
        let left = ScoreTransform.handsSeparated(s, hand: .left)
        #expect(left.staves.count == 1)
        #expect(left.staves[0].hand == .left && left.staves[0].clef(at: .zero) == .bass)
        #expect(left.allNotes().isEmpty)
        #expect(left.staves[0].voices[0].events.map(\.value) == [.whole, .whole])
        #expect(ScoreValidator.validate(left).isValid)
    }
}
