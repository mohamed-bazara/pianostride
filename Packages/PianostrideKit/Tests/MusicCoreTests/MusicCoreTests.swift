import Testing
import Foundation
@testable import MusicCore

@Suite("Fractions")
struct FractionTests {
    @Test func arithmeticIsExact() {
        let triplet = Fraction(1, 12)
        #expect(triplet * 3 == Fraction(1, 4))
        #expect(Fraction(3, 8) + Fraction(1, 8) == Fraction(1, 2))
        #expect(Fraction(2, -4) == Fraction(-1, 2))
        #expect(Fraction(1, 3) < Fraction(1, 2))
    }

    @Test func codableAsString() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = .withoutEscapingSlashes
        let data = try enc.encode([Fraction(3, 8)])
        #expect(String(data: data, encoding: .utf8) == "[\"3/8\"]")
        let back = try JSONDecoder().decode([Fraction].self, from: data)
        #expect(back == [Fraction(3, 8)])
    }
}

@Suite("Pitches")
struct PitchTests {
    @Test func middleCIsMIDI60() {
        #expect(SpelledPitch(.c, octave: 4).midi == 60)
        #expect(SpelledPitch(.a, octave: 4).midi == 69)
        #expect(SpelledPitch(.b, -1, octave: 3).midi == 58)
    }

    @Test func parsing() {
        #expect(SpelledPitch("F#3")?.midi == 54)
        #expect(SpelledPitch("Bb2")?.midi == 46)
        #expect(SpelledPitch("C4") == SpelledPitch(.c, octave: 4))
        #expect(SpelledPitch("X4") == nil)
    }

    @Test func internationalNamesAreStandard() {
        let e = PitchNaming.standard
        #expect(e == .international)
        #expect(e.letterName(SpelledPitch(.b, octave: 4)) == "B")
        #expect(e.letterName(SpelledPitch(.b, -1, octave: 4)) == "B♭")
        #expect(e.letterName(SpelledPitch(.e, -1, octave: 4)) == "E♭")
        #expect(e.letterName(SpelledPitch(.c, 1, octave: 4)) == "C♯")
        #expect(e.letterName(SpelledPitch(.f, 2, octave: 4)) == "F𝄪")
        #expect(e.name(SpelledPitch(.c, octave: 4)) == "C4")
        #expect(SpelledPitch(.f, 1, octave: 3).description == "F♯3")
    }

    @Test func legacyGermanNamesStillReadable() {
        let n = PitchNaming.german
        #expect(n.letterName(SpelledPitch(.b, octave: 4)) == "H")
        #expect(n.letterName(SpelledPitch(.b, -1, octave: 4)) == "B")
        #expect(n.letterName(SpelledPitch(.e, -1, octave: 4)) == "Es")
        #expect(n.letterName(SpelledPitch(.a, -1, octave: 4)) == "As")
        #expect(n.letterName(SpelledPitch(.f, 1, octave: 4)) == "Fis")
        #expect(n.letterName(SpelledPitch(.d, -1, octave: 4)) == "Des")
        #expect(PitchNaming.yamahaOctave(SpelledPitch(.c, octave: 4)) == 3)
    }

    @Test func keyboardRange() {
        #expect(KeyboardRange.keyCount == 61)
        #expect(KeyboardRange.isBlackKey(61))
        #expect(!KeyboardRange.isBlackKey(60))
        #expect(abs(KeyboardRange.frequency(midi: 69) - 440) < 1e-9)
    }
}

@Suite("Note values and signatures")
struct ValueTests {
    @Test func dottedAndTriplets() {
        #expect(NoteValue(.quarter, dots: 1).duration == Fraction(3, 8))
        #expect(NoteValue(.half, dots: 2).duration == Fraction(7, 8))
        #expect(NoteValue(.eighth, tuplet: .triplet).duration == Fraction(1, 12))
        #expect(NoteValue.exact(Fraction(3, 8)) == NoteValue(.quarter, dots: 1))
        #expect(NoteValue.decompose(Fraction(5, 8)).map(\.duration) == [Fraction(1, 2), Fraction(1, 8)])
    }

    @Test func keySignatures() {
        #expect(KeySignature(fifths: 1).alter(for: .f) == 1)
        #expect(KeySignature(fifths: -1).alter(for: .b) == -1)
        #expect(KeySignature(fifths: 0).displayName == "C major")
        #expect(KeySignature(fifths: 0, mode: .minor).displayName == "A minor")
        #expect(KeySignature(fifths: -3).displayName == "E♭ major")
        #expect(KeySignature(fifths: 2, mode: .minor).displayName == "B minor")
        #expect(KeySignature(fifths: 6).displayName == "F♯ major")
        #expect(KeySignature(fifths: 3, mode: .minor).displayName == "F♯ minor")
        #expect(KeySignature(fifths: -2).description == "B♭ major")
        // Deprecated callers get the same English names.
        #expect(KeySignature(fifths: 0, mode: .minor).displayName == "A minor")
        #expect(Clef.treble.displayName == "Treble Clef")
        #expect(Clef.bass.displayName == "Bass Clef")
        #expect(NoteValue(.half, dots: 1).description == "Dotted Half Note")
        #expect(NoteValue(.eighth, tuplet: .triplet).description == "Eighth Note (3:2)")
        #expect(BaseValue.quarter.restName == "Quarter Rest")
    }

    @Test func clefPositions() {
        #expect(Clef.treble.staffPosition(of: SpelledPitch(.e, octave: 4)) == 0)
        #expect(Clef.treble.staffPosition(of: SpelledPitch(.c, octave: 4)) == -2)
        #expect(Clef.bass.staffPosition(of: SpelledPitch(.c, octave: 4)) == 10)
    }

    @Test func compoundMeterPulse() {
        #expect(TimeSignature(6, 8).pulse == Fraction(3, 8))
        #expect(TimeSignature(6, 8).pulsesPerMeasure == 2)
        #expect(TimeSignature(3, 4).pulsesPerMeasure == 3)
    }
}

@Suite("Theory")
struct TheoryTests {
    @Test func chordParsingAndVoicing() throws {
        let am = try #require(Chord(symbol: "Am"))
        #expect(am.voicing(octave: 4).map(\.midi) == [69, 72, 76])
        let fsharpm7 = try #require(Chord(symbol: "F#m7"))
        #expect(fsharpm7.voicing(octave: 3).map { PitchNaming.standard.letterName($0) } == ["F♯", "A", "C♯", "E"])
        var c = try #require(Chord(symbol: "C"))
        c.inversion = 1
        #expect(c.voicing(octave: 4).map(\.midi) == [64, 67, 72])
        let slash = try #require(Chord(symbol: "C/E"))
        #expect(slash.voicing(octave: 4).first?.midi == 52)
        #expect(Chord(symbol: "Bb")?.voicing(octave: 3).map { PitchNaming.standard.letterName($0) } == ["B♭", "D", "F"])
    }

    @Test func romanNumerals() {
        let key = KeySignature(fifths: 0)
        #expect([1, 5, 6, 4].map { RomanNumeral.chord(degree: $0, in: key).symbol } == ["C", "G", "Am", "F"])
        let g = KeySignature(fifths: 1)
        #expect(RomanNumeral.chord(degree: 7, in: g).symbol == "F#dim")
    }
}

@Suite("Timeline")
struct TimelineTests {
    func simpleScore() -> Score {
        var s = Score.empty(title: "Test", measures: 2, tempo: Tempo(bpm: 120))
        let q = NoteValue.quarter
        s.staves[0].voices[0].events = [
            VoiceEvent(id: 1, offset: .zero, value: q, notes: [NoteHead(SpelledPitch(.c, octave: 4), finger: 1)]),
            VoiceEvent(id: 2, offset: Fraction(1, 4), value: q, notes: [NoteHead(SpelledPitch(.d, octave: 4))]),
            VoiceEvent(id: 3, offset: Fraction(1, 2), value: .half, notes: [NoteHead(SpelledPitch(.e, octave: 4), tieStart: true)]),
            VoiceEvent(id: 4, offset: Fraction(1), value: .whole, notes: [NoteHead(SpelledPitch(.e, octave: 4), tieStop: true)]),
        ]
        s.staves[1].voices[0].events = [
            VoiceEvent(id: 5, offset: .zero, value: .whole, notes: [NoteHead(SpelledPitch(.c, octave: 3)), NoteHead(SpelledPitch(.g, octave: 3))]),
            VoiceEvent(id: 6, offset: Fraction(1), value: .whole),
        ]
        return s
    }

    @Test func tiesMergeAndStepsGroup() {
        let t = Timeline(score: simpleScore())
        // C4, D4, E4 (connected by the bar line) + C3/G3 = 5 notes
        #expect(t.notes.count == 5)
        let e = t.notes.first { $0.midi == 64 }
        #expect(e?.duration == Fraction(3, 2))
        #expect(abs((e?.durationSeconds ?? 0) - 3.0) < 1e-9) // // 6 beats per minute at 120 bpm
        #expect(t.steps.first?.midiSet == [48, 55, 60])
        #expect(abs(t.totalSeconds - 4.0) < 1e-9)
    }

    @Test func handFilter() {
        let t = Timeline(score: simpleScore(), hands: .left)
        #expect(t.notes.map(\.midi).sorted() == [48, 55])
    }

    @Test func tempoMapRoundTrip() {
        let map = TempoMap([TempoChange(offset: .zero, tempo: Tempo(bpm: 60)),
                            TempoChange(offset: Fraction(1), tempo: Tempo(bpm: 120))])
        #expect(abs(map.seconds(at: Fraction(1)) - 4) < 1e-9)
        #expect(abs(map.seconds(at: Fraction(2)) - 6) < 1e-9)
        #expect(abs(map.position(atSeconds: 5) - 1.5) < 1e-9)
    }
}
