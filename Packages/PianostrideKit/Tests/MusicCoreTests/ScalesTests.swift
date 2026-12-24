import Testing
import Foundation
@testable import MusicCore

private func names(_ pitches: [SpelledPitch]) -> [String] { pitches.map { PitchNaming.standard.letterName($0) } }

@Suite("Scales")
struct ScaleTests {
    @Test func cMajorOneOctave() {
        let s = Scale(tonic: TB.p("C4"), type: .major)
        #expect(names(s.notes()) == ["C", "D", "E", "F", "G", "A", "B", "C"])
        #expect(s.notes().map(\.midi) == [60, 62, 64, 65, 67, 69, 71, 72])
        #expect(s.displayName == "C major Scale")
    }

    @Test func fMajorUsesBFlat() {
        let notes = Scale(tonic: TB.p("F4"), type: .major).notes()
        #expect(names(notes) == ["F", "G", "A", "B♭", "C", "D", "E", "F"])
        #expect(notes[3] == SpelledPitch(.b, -1, octave: 4))
        #expect(notes[4].octave == 5)
    }

    @Test func bHarmonicMinorUsesASharp() {
        let s = Scale(tonic: TB.p("B3"), type: .harmonicMinor)
        #expect(names(s.notes()) == ["B", "C♯", "D", "E", "F♯", "G", "A♯", "B"])
        #expect(s.notes()[6] == SpelledPitch(.a, 1, octave: 4))
        #expect(s.displayName == "B harmonic minor Scale")
        #expect(Scale(tonic: TB.p("A3"), type: .minorPentatonic).displayName == "A minor pentatonic Scale")
    }

    @Test func keysWithManyAccidentals() {
        #expect(names(Scale(tonic: TB.p("F#4"), type: .major).notes())
            == ["F♯", "G♯", "A♯", "B", "C♯", "D♯", "E♯", "F♯"])
        #expect(names(Scale(tonic: TB.p("Db4"), type: .major).notes())
            == ["D♭", "E♭", "F", "G♭", "A♭", "B♭", "C", "D♭"])
        #expect(names(Scale(tonic: TB.p("C#4"), type: .major).notes())
            == ["C♯", "D♯", "E♯", "F♯", "G♯", "A♯", "B♯", "C♯"])
        // G♯ harmonic minor needs a double sharp (F♯).
        let gis = Scale(tonic: TB.p("G#3"), type: .harmonicMinor).notes()
        #expect(gis[6] == SpelledPitch(.f, 2, octave: 4))
        #expect(gis.map(\.midi) == [56, 58, 59, 61, 63, 64, 67, 68])
    }

    @Test func naturalMinorAndPentatonics() {
        #expect(names(Scale(tonic: TB.p("A3"), type: .naturalMinor).notes())
            == ["A", "B", "C", "D", "E", "F", "G", "A"])
        #expect(names(Scale(tonic: TB.p("C4"), type: .majorPentatonic).notes()) == ["C", "D", "E", "G", "A", "C"])
        #expect(names(Scale(tonic: TB.p("A3"), type: .minorPentatonic).notes()) == ["A", "C", "D", "E", "G", "A"])
        #expect(names(Scale(tonic: TB.p("A3"), type: .blues).notes()) == ["A", "C", "D", "E♭", "E", "G", "A"])
    }

    @Test func directionsAndOctaves() {
        let s = Scale(tonic: TB.p("G3"), type: .major)
        let two = s.notes(octaves: 2)
        #expect(two.count == 15)
        #expect(two.first == TB.p("G3") && two.last == TB.p("G5"))
        #expect(two[6] == TB.p("F#4"))
        #expect(s.notes(direction: .descending) == Array(s.notes().reversed()))
        let both = s.notes(direction: .ascendingDescending)
        #expect(both.count == 15)
        #expect(both.first == both.last)
        #expect(both[7] == TB.p("G4"))
        #expect(s.notes(octaves: 0).isEmpty)
    }

    @Test func chromaticScale() {
        let up = Scale(tonic: TB.p("C4"), type: .chromatic).notes()
        #expect(up.count == 13)
        #expect(up.map(\.midi) == Array(60...72))
        #expect(up[1] == TB.p("C#4"))
        let down = Scale(tonic: TB.p("C4"), type: .chromatic).notes(direction: .descending)
        #expect(down[1] == TB.p("B4") && down[2] == TB.p("Bb4"))
    }

    @Test func containsAndPitchClasses() {
        let s = Scale(tonic: TB.p("D4"), type: .major)
        #expect(s.contains(TB.p("F#2")))
        #expect(s.contains(TB.p("Gb5")))  // enharmonically equal
        #expect(!s.contains(TB.p("F4")))
        #expect(s.pitchClasses == [2, 4, 6, 7, 9, 11, 1])
    }
}

@Suite("Scale fingerings")
struct ScaleFingeringTests {
    @Test func standardMajorScales() {
        for tonic in ["C4", "G4", "D4", "A4", "E4"] {
            let s = Scale(tonic: TB.p(tonic), type: .major)
            #expect(s.standardFingering(hand: .right) == [1, 2, 3, 1, 2, 3, 4, 5], "\(tonic) right")
            #expect(s.standardFingering(hand: .left) == [5, 4, 3, 2, 1, 3, 2, 1], "\(tonic) left")
        }
    }

    @Test func specialCases() {
        #expect(Scale(tonic: TB.p("B3"), type: .major).standardFingering(hand: .left) == [4, 3, 2, 1, 4, 3, 2, 1])
        #expect(Scale(tonic: TB.p("B3"), type: .major).standardFingering(hand: .right) == [1, 2, 3, 1, 2, 3, 4, 5])
        #expect(Scale(tonic: TB.p("F4"), type: .major).standardFingering(hand: .right) == [1, 2, 3, 4, 1, 2, 3, 4])
        #expect(Scale(tonic: TB.p("F3"), type: .major).standardFingering(hand: .left) == [5, 4, 3, 2, 1, 3, 2, 1])
    }

    @Test func minorScales() {
        for tonic in ["A3", "E4", "D4"] {
            for type in [ScaleType.naturalMinor, .harmonicMinor] {
                let s = Scale(tonic: TB.p(tonic), type: type)
                #expect(s.standardFingering(hand: .right) == [1, 2, 3, 1, 2, 3, 4, 5])
                #expect(s.standardFingering(hand: .left) == [5, 4, 3, 2, 1, 3, 2, 1])
            }
        }
    }

    @Test func unknownScalesHaveNoFingering() {
        #expect(Scale(tonic: TB.p("Eb4"), type: .major).standardFingering(hand: .right) == nil)
        #expect(Scale(tonic: TB.p("C4"), type: .naturalMinor).standardFingering(hand: .right) == nil)
        #expect(Scale(tonic: TB.p("C4"), type: .blues).standardFingering(hand: .left) == nil)
        #expect(Scale(tonic: TB.p("C4"), type: .major).standardFingering(hand: .right, octaves: 0) == nil)
    }

    @Test func multipleOctavesAndDirections() {
        let c = Scale(tonic: TB.p("C4"), type: .major)
        #expect(c.standardFingering(hand: .right, octaves: 2)
            == [1, 2, 3, 1, 2, 3, 4, 1, 2, 3, 1, 2, 3, 4, 5])
        #expect(c.standardFingering(hand: .left, octaves: 2)
            == [5, 4, 3, 2, 1, 3, 2, 1, 4, 3, 2, 1, 3, 2, 1])
        #expect(c.standardFingering(hand: .right, direction: .descending) == [5, 4, 3, 2, 1, 3, 2, 1])
        let both = c.standardFingering(hand: .right, direction: .ascendingDescending)
        #expect(both == [1, 2, 3, 1, 2, 3, 4, 5, 4, 3, 2, 1, 3, 2, 1])
        // Length always fits the tones.
        #expect(c.standardFingering(hand: .left, octaves: 3)?.count == c.notes(octaves: 3).count)
        #expect(Scale(tonic: TB.p("B3"), type: .major).standardFingering(hand: .left, octaves: 2)
            == [4, 3, 2, 1, 4, 3, 2, 1, 3, 2, 1, 4, 3, 2, 1])
    }
}

@Suite("Five-finger positions")
struct PentascaleTests {
    @Test func allTwelveMajorAndMinor() {
        let major = Pentascale.all(mode: .major)
        let minor = Pentascale.all(mode: .minor)
        #expect(major.count == 12 && minor.count == 12)
        #expect(Set(major.map { $0.tonic.midi % 12 }).count == 12)
        for p in major {
            #expect(p.notes.count == 5)
            #expect(p.notes.map { $0.midi - p.tonic.midi } == [0, 2, 4, 5, 7], "\(p)")
            // Each stage stands on its own letter, no double characters.
            #expect(p.notes.map(\.diatonicIndex) == (0..<5).map { p.tonic.diatonicIndex + $0 })
            #expect(p.notes.allSatisfy { abs($0.alter) <= 1 }, "\(p)")
        }
        for p in minor {
            #expect(p.notes.map { $0.midi - p.tonic.midi } == [0, 2, 3, 5, 7], "\(p)")
            #expect(p.notes.allSatisfy { abs($0.alter) <= 1 }, "\(p)")
        }
    }

    @Test func spellingAndNames() {
        let d = Pentascale(tonic: TB.p("D4"), mode: .major)
        #expect(names(d.notes) == ["D", "E", "F♯", "G", "A"])
        #expect(d.displayName == "D Position")
        let c = Pentascale(tonic: TB.p("C4"), mode: .minor)
        #expect(names(c.notes) == ["C", "D", "E♭", "F", "G"])
        #expect(Pentascale(tonic: TB.p("F#4"), mode: .minor).displayName == "F♯ minor Position")
        #expect(Pentascale(tonic: TB.p("Bb3"), mode: .major).displayName == "B♭ Position")
        #expect(d.fingering(hand: .right) == [1, 2, 3, 4, 5])
        #expect(d.fingering(hand: .left) == [5, 4, 3, 2, 1])
    }
}

@Suite("Intervals")
struct IntervalNameTests {
    @Test func basicQualities() {
        func name(_ a: String, _ b: String) -> String { IntervalName.between(TB.p(a), TB.p(b)).displayName }
        #expect(name("C4", "E4") == "Major Third")
        #expect(name("E4", "G4") == "Minor Third")
        #expect(name("C4", "G4") == "Perfect Fifth")
        #expect(name("C4", "F4") == "Perfect Fourth")
        #expect(name("C4", "F#4") == "Augmented Fourth")
        #expect(name("C4", "Gb4") == "Diminished Fifth")
        #expect(name("B3", "F4") == "Diminished Fifth")
        #expect(name("F4", "B4") == "Augmented Fourth")
        #expect(name("C4", "C5") == "Perfect Octave")
        #expect(name("C4", "C4") == "Perfect Unison")
        #expect(name("C4", "C#4") == "Augmented Unison")
        #expect(name("C4", "Db4") == "Minor Second")
        #expect(name("C4", "D#4") == "Augmented Second")
        #expect(name("C4", "Bb4") == "Minor Seventh")
        #expect(name("C4", "B4") == "Major Seventh")
        #expect(name("C#4", "Bb4") == "Diminished Seventh")
        #expect(name("A4", "F5") == "Minor Sixth")
    }

    @Test func tupleAndDirection() {
        let t = IntervalName.between(TB.p("G4"), TB.p("C4"))
        #expect(t.number == 5)
        #expect(t.quality == .perfect)
        #expect(t.displayName == "Perfect Fifth")
        let i = IntervalName(from: TB.p("G4"), to: TB.p("C4"))
        #expect(i.isDescending)
        #expect(i.semitones == 7)
        #expect(i.shortName == "P5")
        #expect(IntervalName(from: TB.p("C4"), to: TB.p("E4")).shortName == "M3")
        #expect(IntervalName.between(TB.p("G4"), TB.p("C5")).displayName == "Perfect Fourth")
        #expect(!IntervalName(from: TB.p("C4"), to: TB.p("D4")).isDescending)
    }

    @Test func compoundIntervals() {
        let tenth = IntervalName(from: TB.p("C4"), to: TB.p("E5"))
        #expect(tenth.number == 10)
        #expect(tenth.displayName == "Major Tenth")
        #expect(tenth.isCompound)
        #expect(tenth.simpleNumber == 3)
        #expect(IntervalName.between(TB.p("C3"), TB.p("C5")).displayName == "Perfect Double Octave")
        #expect(IntervalName.between(TB.p("C3"), TB.p("D5")).displayName == "Major Second + 2 Octaves")
        #expect(IntervalName.between(TB.p("C4"), TB.p("Eb5")).displayName == "Minor Tenth")
        #expect(IntervalName.between(TB.p("C4"), TB.p("G5")).quality == .perfect)
    }
}

@Suite("Chord names")
struct ChordNameTests {
    @Test func displayNames() {
        #expect(Chord(root: .a, quality: .minor).displayName == "A minor")
        #expect(Chord(root: .g, quality: .dominant7).displayName == "G Dominant 7th")
        #expect(Chord(root: .c, quality: .major).displayName == "C major")
        #expect(Chord(root: .b, alter: -1, quality: .major).displayName == "B♭ major")
        #expect(Chord(root: .b, quality: .diminished).displayName == "B diminished")
        #expect(Chord(root: .f, alter: 1, quality: .minor).displayName == "F♯ minor")
        #expect(Chord(root: .e, alter: -1, quality: .major7).displayName == "E♭ Major 7th")
        #expect(Chord(symbol: "C/E")?.displayName == "C major with E in the bass")
        // The old name is just an alias.
        #expect(Chord(root: .a, quality: .minor).displayName == "A minor")
    }

    @Test func inversionNames() {
        #expect(Chord(root: .c, quality: .major).inversionName == "Root Position")
        #expect(Chord(root: .c, quality: .major, inversion: 1).inversionName == "1st Inversion")
        #expect(Chord(root: .c, quality: .major, inversion: 2).inversionName == "2nd Inversion")
        #expect(Chord(root: .g, quality: .dominant7, inversion: 3).inversionName == "3rd Inversion")
    }
}

@Suite("Chord recognition")
struct ChordDetectionTests {
    private func detect(_ pcs: Set<Int>, bass: Int? = nil, key: KeySignature = .cMajor) -> String? {
        ChordDetector.detect(pitchClasses: pcs, bass: bass, key: key)?.symbol
    }

    @Test func triadsAndSevenths() {
        #expect(detect([0, 4, 7]) == "C")
        #expect(detect([9, 0, 4]) == "Am")
        #expect(detect([11, 2, 5]) == "Bdim")
        #expect(detect([0, 4, 8], bass: 0) == "Caug")
        #expect(detect([7, 11, 2, 5]) == "G7")
        #expect(detect([0, 4, 7, 11]) == "Cmaj7")
        #expect(detect([2, 5, 9, 0], bass: 2) == "Dm7")
        #expect(detect([0, 7]) == "C5")
        #expect(detect([0, 5, 7], bass: 0) == "Csus4")
        #expect(detect([0, 2, 7], bass: 0) == "Csus2")
        #expect(detect([7, 0, 2], bass: 7) == "Gsus4")
    }

    @Test func inversionsFromBass() {
        let first = ChordDetector.detect(pitchClasses: [0, 4, 7], bass: 64)
        #expect(first?.symbol == "C" && first?.inversion == 1)
        #expect(first?.inversionName == "1st Inversion")
        #expect(ChordDetector.detect(pitchClasses: [0, 4, 7], bass: 7)?.inversion == 2)
        #expect(ChordDetector.detect(pitchClasses: [7, 11, 2, 5], bass: 5)?.inversion == 3)
        // Base tone outside the chord → Slash chord.
        #expect(detect([0, 4, 7], bass: 2) == "C/D")
    }

    @Test func incompleteChords() {
        // Only root note + third: major or minor, not excessively/excessively reduced.
        #expect(detect([0, 4], bass: 0) == "C")
        #expect(detect([9, 0], bass: 9) == "Am")
        // Seventh chord without the fifth.
        #expect(detect([7, 11, 5], bass: 7) == "G7")
        // A single tone is not a chord, nor is a cluster.
        #expect(detect([0]) == nil)
        #expect(detect([]) == nil)
        #expect(detect([0, 1, 2, 3]) == nil)
    }

    @Test func spellingFollowsKey() {
        let fMajor = KeySignature(fifths: -1)
        #expect(detect([10, 2, 5], key: fMajor) == "Bb")
        #expect(detect([10, 2, 5], key: KeySignature(fifths: 2)) == "A#")
        // Dominant with the leading tone in A minor: E major with G♯.
        let aMinor = KeySignature(fifths: 0, mode: .minor)
        #expect(detect([4, 8, 11], key: aMinor) == "E")
        #expect(ChordDetector.detect(pitchClasses: [8, 11, 2], bass: 8, key: aMinor)?.rootStep == .g)
    }

    @Test func detectChordsInScore() {
        // Measure 1: C major (LH root note + RH melody), measure 2: half G7, half C.
        let score = TB.score("E4/4 G4/4 C5/2 | D4/2 E4/2",
                             lh: "C3+E3+G3/1 | G2+B2+F3/2 C3+E3+G3/2")
        let perMeasure = ChordDetector.detectChords(in: score, granularity: .measure)
        #expect(perMeasure.first?.chord.symbol == "C")
        #expect(perMeasure.first?.offset == .zero)
        let halves = ChordDetector.detectChords(in: score, granularity: .halfMeasure)
        #expect(halves.map(\.chord.symbol) == ["C", "C", "G7", "C"])
        #expect(halves.map(\.offset) == [Fraction(0), Fraction(1, 2), Fraction(1), Fraction(3, 2)])
        let beats = ChordDetector.detectChords(in: score, granularity: .beat)
        #expect(beats.count == 8)
    }

    @Test func emptyAndOddMeters() {
        #expect(ChordDetector.detectChords(in: Score.empty(title: "empty", measures: 2), granularity: .beat).isEmpty)
        // 3/4: Beat halves would be pointless → one window per measure.
        let waltz = TB.score("E4/4 G4/4 C5/4", lh: "C3/2.", time: TimeSignature(3, 4))
        let halves = ChordDetector.detectChords(in: waltz, granularity: .halfMeasure)
        #expect(halves.count == 1)
        #expect(halves.first?.chord.symbol == "C")
        // 6/8: two dotted quarters as beats.
        let six = TB.score("C4+E4+G4/4. G3+B3+D4/4.", time: TimeSignature(6, 8))
        #expect(ChordDetector.detectChords(in: six, granularity: .beat).map(\.chord.symbol) == ["C", "G"])
    }
}
