import Testing
import Foundation
@testable import MusicCore

/// Help: Score list → Score → Timeline, comparison as (midi, onset, duration).
private func q(_ n: Int, _ d: Int = 1) -> Fraction { Fraction(n, d) }

private func note(_ midi: Int, _ onset: Fraction, _ duration: Fraction, staff: Int? = nil, finger: Int? = nil) -> BuilderNote {
    BuilderNote(midi: midi, onset: onset, duration: duration, staff: staff, finger: finger)
}

private struct Played: Hashable, CustomStringConvertible {
    var midi: Int
    var onset: Fraction
    var duration: Fraction
    var description: String { "\(midi)@\(onset)+\(duration)" }
}

private func played(_ score: Score) -> [Played] {
    Timeline(score: score).notes.map { Played(midi: $0.midi, onset: $0.onset, duration: $0.duration) }
        .sorted { ($0.onset, $0.midi) < ($1.onset, $1.midi) }
}

private func expected(_ notes: [BuilderNote]) -> [Played] {
    notes.map { Played(midi: $0.midi, onset: $0.onset, duration: $0.duration) }
        .sorted { ($0.onset, $0.midi) < ($1.onset, $1.midi) }
}

/// Every voice must be continuous, every bar line must begin with an event, and IDs must be clear.
private func checkInvariants(_ score: Score, sourceLocation: SourceLocation = #_sourceLocation) {
    var ids = Set<Int>()
    for staff in score.staves {
        for voice in staff.voices {
            var pos = Fraction.zero
            for ev in voice.events {
                #expect(ev.offset == pos, "Gap/overlap at \(ev.offset) instead of \(pos)", sourceLocation: sourceLocation)
                pos = ev.end
                #expect(ids.insert(ev.id).inserted, "duplicate ID \(ev.id)", sourceLocation: sourceLocation)
                // No event exceeds a bar line.
                if let mi = score.measureIndex(at: ev.offset) {
                    #expect(ev.end <= score.measures[mi].end, "Event at \(ev.offset) extends past the bar line",
                            sourceLocation: sourceLocation)
                }
            }
            #expect(pos == score.duration, "Voice ends at \(pos) instead of \(score.duration)", sourceLocation: sourceLocation)
        }
    }
}

@Suite("ScoreBuilder")
struct ScoreBuilderTests {
    @Test func emptyInputGivesOneMeasureWithWholeRest() {
        let s = ScoreBuilder.build(title: "Empty", notes: [])
        #expect(s.measures.count == 1)
        #expect(s.staves.count == 2)
        #expect(s.staves[0].voices.count == 1)
        #expect(s.staves[0].voices[0].events.count == 1)
        #expect(s.staves[0].voices[0].events[0].isRest)
        #expect(s.staves[0].voices[0].events[0].value == .whole)
        checkInvariants(s)
    }

    @Test func simpleMelodyAndSplitPoint() {
        let notes = [note(60, q(0), q(1, 4)), note(62, q(1, 4), q(1, 4)), note(64, q(1, 2), q(1, 2)),
                     note(48, q(0), q(1))]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        #expect(s.measures.count == 1)
        let rh = s.staves[0].voices[0].events
        #expect(rh.map(\.value) == [.quarter, .quarter, .half])
        let lh = s.staves[1].voices[0].events
        #expect(lh.count == 1 && lh[0].notes.first?.pitch.midi == 48 && lh[0].value == .whole)
        #expect(s.staves[1].clefs.first?.clef == .bass)
        #expect(s.staves[1].hand == .left)
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }

    @Test func explicitStaffOverridesSplitPoint() {
        let notes = [note(55, q(0), q(1, 4), staff: 0), note(65, q(0), q(1, 4), staff: 1)]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        #expect(s.staves[0].voices[0].events[0].notes.map(\.pitch.midi) == [55])
        #expect(s.staves[1].voices[0].events[0].notes.map(\.pitch.midi) == [65])
    }

    @Test func chordsAreBundled() {
        let notes = [note(60, q(0), q(1, 2), finger: 1), note(64, q(0), q(1, 2), finger: 3), note(67, q(0), q(1, 2), finger: 5)]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        let first = s.staves[0].voices[0].events[0]
        #expect(first.notes.map(\.pitch.midi) == [60, 64, 67])
        #expect(first.notes.map(\.finger) == [1, 3, 5])
        #expect(first.value == .half)
        #expect(s.staves[0].voices.count == 1)
    }

    @Test func overlappingNotesGoToSecondVoice() {
        // Held half + two quarters on top.
        let notes = [note(64, q(0), q(1, 2)), note(67, q(0), q(1, 4)), note(69, q(1, 4), q(1, 4))]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        #expect(s.staves[0].voices.count == 2)
        #expect(played(s) == expected(notes))
        // Voice 2 has notes in the same measure → their pauses are visible.
        let v2 = s.staves[0].voices[1].events
        #expect(v2.contains { !$0.isRest })
        #expect(v2.filter(\.isRest).allSatisfy { !$0.invisible })
        checkInvariants(s)
    }

    @Test func secondVoiceRestsInvisibleInEmptyMeasures() {
        let notes = [note(64, q(0), q(1, 2)), note(67, q(0), q(1, 4)), note(69, q(1, 4), q(1, 4)),
                     note(72, q(1), q(1))]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        let v2 = s.staves[0].voices[1].events
        let secondMeasure = v2.filter { $0.offset >= q(1) }
        #expect(!secondMeasure.isEmpty && secondMeasure.allSatisfy { $0.isRest && $0.invisible })
    }

    @Test func notesAcrossBarlinesAreTied() {
        // Half on beat 4 → quarter + tied quarters.
        let notes = [note(60, q(0), q(3, 4)), note(62, q(3, 4), q(1, 2)), note(64, q(5, 4), q(3, 4))]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        #expect(s.measures.count == 2)
        let ev = s.staves[0].voices[0].events
        #expect(ev[1].offset == q(3, 4) && ev[1].value == .quarter && ev[1].notes[0].tieStart)
        #expect(ev[2].offset == q(1) && ev[2].value == .quarter && ev[2].notes[0].tieStop)
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }

    @Test func longNoteOverSeveralMeasures() {
        let notes = [note(60, q(1, 4), q(9, 4))]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        #expect(s.measures.count == 3)
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }

    @Test func gapsAreFilledWithRestsRespectingBeats() {
        // Note on beat 2 as an eighth; the rest must show beats.
        let notes = [note(60, q(1, 4), q(1, 8))]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        let ev = s.staves[0].voices[0].events
        #expect(ev[0].isRest && ev[0].value == .quarter)
        #expect(!ev[1].isRest && ev[1].value == .eighth)
        // Eight-eighths break until beat 3, then half break.
        #expect(ev[2].isRest && ev[2].value == .eighth && ev[2].offset == q(3, 8))
        #expect(ev[3].isRest && ev[3].value == .half && ev[3].offset == q(1, 2))
        checkInvariants(s)
    }

    @Test func pickupMeasure() {
        let notes = [note(67, q(0), q(1, 4)), note(72, q(1, 4), q(1)), note(71, q(5, 4), q(1, 2))]
        let s = ScoreBuilder.build(title: "Auftakt", notes: notes, pickup: q(1, 4))
        #expect(s.measures[0].number == 0)
        #expect(s.measures[0].actualDuration == q(1, 4))
        #expect(s.measures[0].duration == q(1, 4))
        #expect(s.measures[1].number == 1 && s.measures[1].offset == q(1, 4))
        #expect(s.measures.last?.barlineEnd == .final)
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }

    @Test func tripletsAreRecognized() {
        let notes = [note(60, q(0), q(1, 12)), note(62, q(1, 12), q(1, 12)), note(64, q(1, 6), q(1, 12)),
                     note(65, q(1, 4), q(3, 4))]
        let s = ScoreBuilder.build(title: "Triplet", notes: notes)
        let ev = s.staves[0].voices[0].events
        #expect(ev.prefix(3).allSatisfy { $0.value == NoteValue(.eighth, tuplet: .triplet) })
        #expect(ev[3].value == NoteValue(.half, dots: 1))
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }

    @Test func quarterTripletsOverTwoBeats() {
        let notes = [note(60, q(0), q(1, 6)), note(62, q(1, 6), q(1, 6)), note(64, q(1, 3), q(1, 6)),
                     note(65, q(1, 2), q(1, 2))]
        let s = ScoreBuilder.build(title: "Triplet", notes: notes)
        let ev = s.staves[0].voices[0].events
        #expect(ev.prefix(3).allSatisfy { $0.value == NoteValue(.quarter, tuplet: .triplet) })
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }

    @Test func spellingFollowsKey() {
        #expect(ScoreBuilder.spelling(forMIDI: 70, in: KeySignature(fifths: -1)) == SpelledPitch(.b, -1, octave: 4))
        #expect(ScoreBuilder.spelling(forMIDI: 66, in: KeySignature(fifths: 1)) == SpelledPitch(.f, 1, octave: 4))
        #expect(ScoreBuilder.spelling(forMIDI: 68, in: KeySignature(fifths: 0, mode: .minor)) == SpelledPitch(.g, 1, octave: 4))
        #expect(ScoreBuilder.spelling(forMIDI: 61, in: KeySignature(fifths: -1, mode: .minor)) == SpelledPitch(.c, 1, octave: 4))
        #expect(ScoreBuilder.spelling(forMIDI: 61, in: KeySignature(fifths: -3)) == SpelledPitch(.d, -1, octave: 4))
        // Ces in G major: Octave correct (Ces5 sounds like H4).
        #expect(ScoreBuilder.spelling(forMIDI: 71, in: KeySignature(fifths: -7)) == SpelledPitch(.c, -1, octave: 5))
        #expect(ScoreBuilder.spelling(forMIDI: 60, in: KeySignature(fifths: 7)) == SpelledPitch(.b, 1, octave: 3))
        let s = ScoreBuilder.build(title: "F", notes: [note(70, q(0), q(1))], key: KeySignature(fifths: -1))
        #expect(s.staves[0].voices[0].events[0].notes[0].pitch == SpelledPitch(.b, -1, octave: 4))
    }

    @Test func explicitSpellingIsKept() {
        let n = BuilderNote(pitch: SpelledPitch(.g, -1, octave: 4), onset: q(0), duration: q(1))
        let s = ScoreBuilder.build(title: "T", notes: [n], key: KeySignature(fifths: 2))
        #expect(s.staves[0].voices[0].events[0].notes[0].pitch == SpelledPitch(.g, -1, octave: 4))
    }

    @Test func chordSymbolsAttachToEvents() {
        let notes = [note(60, q(0), q(1)), note(65, q(1), q(1))]
        let s = ScoreBuilder.build(title: "T", notes: notes, chordSymbols: [(q(0), "C"), (q(1, 2), "Am"), (q(1), "F")])
        let ev = s.staves[0].voices[0].events
        #expect(ev.first { $0.offset == q(0) }?.chordSymbol == "C")
        #expect(ev.first { $0.offset == q(1, 2) }?.chordSymbol == "Am")
        #expect(ev.first { $0.offset == q(1) }?.chordSymbol == "F")
        // The whole thing was split for the symbol, but sounds unchanged.
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }

    @Test func singleStaffChoosesClefByRange() {
        let low = ScoreBuilder.build(title: "T", notes: [note(43, q(0), q(1)), note(48, q(1), q(1))], grandStaff: false)
        #expect(low.staves.count == 1 && low.staves[0].clefs[0].clef == .bass && low.staves[0].hand == .left)
        let high = ScoreBuilder.build(title: "T", notes: [note(72, q(0), q(1))], grandStaff: false)
        #expect(high.staves[0].clefs[0].clef == .treble && high.staves[0].hand == .right)
    }

    @Test func invalidInputIsDropped() {
        let notes = [note(60, q(0), q(0)), note(200, q(0), q(1, 4)), note(60, q(-1, 4), q(1, 4)),
                     BuilderNote(midi: 62, onset: q(0), duration: q(1, 4), finger: 9)]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        let heads = s.allNotes()
        #expect(heads.count == 1)
        #expect(heads.first?.note.finger == nil)
    }

    @Test func eventIDsAreUniqueAndStable() {
        let notes = (0..<16).map { note(60 + $0 % 5, q($0, 8), q(1, 8)) } + [note(48, q(0), q(2))]
        let a = ScoreBuilder.build(title: "T", notes: notes)
        let b = ScoreBuilder.build(title: "T", notes: notes)
        #expect(a == b)
        checkInvariants(a)
    }

    @Test func threeFourAndSixEight() {
        let waltz = ScoreBuilder.build(title: "W", notes: [note(60, q(0), q(3, 4)), note(62, q(3, 4), q(3, 4))],
                                       time: TimeSignature(3, 4))
        #expect(waltz.measures.count == 2)
        #expect(waltz.staves[0].voices[0].events.map(\.value) == [NoteValue(.half, dots: 1), NoteValue(.half, dots: 1)])
        // 6/8: Pause after eighths on 1 → Eighths-quarters pause until the beat, then quarter-by-quarter
        // scoring.
        let jig = ScoreBuilder.build(title: "J", notes: [note(60, q(0), q(1, 8))], time: TimeSignature(6, 8))
        let ev = jig.staves[0].voices[0].events
        #expect(ev.last?.value == NoteValue(.quarter, dots: 1))
        checkInvariants(jig)
    }

    @Test func repeatedPitchOverlapIsTruncated() {
        // Repeated strike of the same key before releasing: the first note ends at the new strike.
        let notes = [note(60, q(0), q(1, 2)), note(60, q(1, 4), q(1, 4))]
        let s = ScoreBuilder.build(title: "T", notes: notes)
        #expect(played(s) == [Played(midi: 60, onset: q(0), duration: q(1, 4)),
                              Played(midi: 60, onset: q(1, 4), duration: q(1, 4))])
    }

    @Test func meterAndTempoChanges() {
        let notes = [note(60, q(0), q(1)), note(62, q(1), q(3, 4)), note(64, q(7, 4), q(3, 4))]
        let s = ScoreBuilder.build(title: "T", notes: notes, meterChanges: [.init(offset: q(1), time: TimeSignature(3, 4), key: KeySignature(fifths: 1))],
                                   tempoChanges: [TempoChange(offset: q(1), tempo: Tempo(bpm: 120))])
        #expect(s.measures.map(\.time) == [.common, TimeSignature(3, 4), TimeSignature(3, 4)])
        #expect(s.measures[1].key.fifths == 1)
        #expect(s.tempos.count == 2)
        #expect(played(s) == expected(notes))
        checkInvariants(s)
    }
}

@Suite("Quantizer")
struct QuantizerTests {
    /// Speed 60 → a quarter = 1 s, a whole = 4 s.
    let tempo = Tempo(bpm: 60)

    @Test func snapsSloppyQuarters() {
        let played = [PerformedNote(midi: 60, onset: 0.03, duration: 0.9),
                      PerformedNote(midi: 62, onset: 0.98, duration: 0.85),
                      PerformedNote(midi: 64, onset: 2.05, duration: 1.7)]
        let out = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 8), tempo: tempo))
        #expect(out.map(\.onset) == [q(0), q(1, 4), q(1, 2)])
        // Legato compensation: quarters released too early remain quarters.
        #expect(out.map(\.duration) == [q(1, 4), q(1, 4), q(1, 2)])
    }

    @Test func chordWithinToleranceSharesOnset() {
        // Chord tones 30 ms apart, exactly around the grid center.
        let played = [PerformedNote(midi: 60, onset: 0.115, duration: 1),
                      PerformedNote(midi: 64, onset: 0.13, duration: 1),
                      PerformedNote(midi: 67, onset: 0.145, duration: 1)]
        let out = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 16), tempo: tempo))
        #expect(Set(out.map(\.onset)).count == 1)
    }

    @Test func strengthRefinesGrid() {
        #expect(QuantizeOptions(grid: q(1, 8), strength: 1).effectiveGrid == q(1, 8))
        #expect(QuantizeOptions(grid: q(1, 8), strength: 0.5).effectiveGrid == q(1, 16))
        #expect(QuantizeOptions(grid: q(1, 8), strength: 0.1).effectiveGrid == q(1, 32))
        #expect(QuantizeOptions(grid: q(1, 64), strength: 0).effectiveGrid == q(1, 64))
        #expect(QuantizeOptions(grid: q(1, 12)).effectiveGrid == q(1, 16))
        // Sixteenths at strength 1 / eighth-grid disappear, at 0.5 they remain.
        let played = [PerformedNote(midi: 60, onset: 0, duration: 0.24), PerformedNote(midi: 62, onset: 0.25, duration: 0.7)]
        let coarse = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 8), strength: 1, tempo: tempo, minDuration: .zero))
        let fine = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 8), strength: 0.5, tempo: tempo, minDuration: .zero))
        #expect(fine.map(\.onset) == [q(0), q(1, 16)])
        #expect(coarse[1].onset != q(1, 16))
    }

    @Test func tripletsOnlyWhenAllowedAndClear() {
        let third = 1.0 / 3.0
        let played = (0..<3).map { PerformedNote(midi: 60 + $0, onset: Double($0) * third + 0.01, duration: third * 0.9) }
            + [PerformedNote(midi: 65, onset: 1.0, duration: 0.95)]
        let straight = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 16), tempo: tempo))
        #expect(straight.allSatisfy { ($0.onset / q(1, 16)).denominator == 1 })
        let triplet = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 8), tempo: tempo, allowTriplets: true))
        #expect(triplet.prefix(3).map(\.onset) == [q(0), q(1, 12), q(1, 6)])
        #expect(triplet[3].onset == q(1, 4))
        // The result can be notated: ScoreBuilder writes eighth-note triplets.
        let score = ScoreBuilder.build(title: "T", notes: triplet)
        #expect(score.staves[0].voices[0].events.prefix(3).allSatisfy { $0.value.tuplet == .triplet })
        // Eighth notes do not become triplets even if triplets are allowed.
        let eighths = (0..<4).map { PerformedNote(midi: 60, onset: Double($0) * 0.5 + 0.02, duration: 0.45) }
        let e = Quantizer.quantize(eighths, options: QuantizeOptions(grid: q(1, 8), tempo: tempo, allowTriplets: true))
        #expect(e.map(\.onset) == [q(0), q(1, 8), q(1, 4), q(3, 8)])
    }

    @Test func startTimeAndInvalidInput() {
        let played = [PerformedNote(midi: 60, onset: 2.0, duration: 1),       // Position 0
                      PerformedNote(midi: 61, onset: 1.97, duration: 1),      // just before it → 0
                      PerformedNote(midi: 62, onset: 0.5, duration: 1),       // // Before start → away
                      PerformedNote(midi: 63, onset: .nan, duration: 1),
                      PerformedNote(midi: 300, onset: 3, duration: 1),
                      PerformedNote(midi: 64, onset: 3, duration: 0)]
        let out = Quantizer.quantize(played, options: QuantizeOptions(tempo: tempo, startTime: 2.0))
        #expect(out.map(\.midi) == [60, 61])
        #expect(out.allSatisfy { $0.onset == .zero })
        #expect(Quantizer.quantize([], options: QuantizeOptions()).isEmpty)
    }

    @Test func minDurationExtendsShortNotes() {
        let played = [PerformedNote(midi: 60, onset: 0, duration: 0.02)]
        let out = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 16), tempo: tempo, minDuration: q(1, 8)))
        #expect(out.first?.duration == q(1, 8))
    }

    @Test func endToEndThroughScoreBuilder() {
        // Short melody with accompaniment, played slightly inaccurately, at tempo 90.
        let t = Tempo(bpm: 90)
        let beat = 60.0 / 90.0
        var played: [PerformedNote] = []
        for (i, m) in [60, 62, 64, 65, 67, 65, 64, 62].enumerated() {
            played.append(PerformedNote(midi: m, onset: Double(i) * beat + (i % 2 == 0 ? 0.02 : -0.015), duration: beat * 0.8))
        }
        played.append(PerformedNote(midi: 48, onset: 0.01, duration: beat * 3.8))
        played.append(PerformedNote(midi: 43, onset: 4 * beat - 0.02, duration: beat * 3.9))
        let notes = Quantizer.quantize(played, options: QuantizeOptions(grid: q(1, 8), tempo: t))
        let score = ScoreBuilder.build(title: "Recording", notes: notes, tempo: t)
        #expect(score.measures.count == 2)
        let tl = Timeline(score: score)
        #expect(tl.notes.count == 10)
        #expect(tl.notes.filter { $0.hand == .right }.map(\.duration).allSatisfy { $0 == q(1, 4) })
        #expect(tl.notes.filter { $0.hand == .left }.map(\.duration) == [q(1), q(1)])
    }
}
