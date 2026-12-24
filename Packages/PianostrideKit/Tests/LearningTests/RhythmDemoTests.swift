import Foundation
import MusicCore
import Testing
@testable import Learning

/// Playing along in the rhythm game: What sounds must correspond to what is being evaluated.
@Suite("Rhythm demo")
struct RhythmDemoTests {
    private func pattern(_ values: [(NoteValue, rest: Bool, tied: Bool)], time: TimeSignature = .common, bars: Int) -> RhythmPattern {
        var offset = Fraction.zero
        var events: [RhythmEvent] = []
        for v in values {
            events.append(RhythmEvent(offset: offset, value: v.0, isRest: v.rest, tied: v.tied))
            offset += v.0.duration
        }
        return RhythmPattern(level: 1, time: time, bars: bars, events: events)
    }

    /// A half note at 60 bpm lasts ≈ 1.94 s (2 s minus the gap to the new start), not 0.18 s.
    @Test func halfNoteIsHeldInTheDemo() throws {
        let p = pattern([(.half, false, false), (.quarter, false, false), (.quarter, false, false)], bars: 1)
        let notes = RhythmDemo.notes(for: p, tempo: Tempo(bpm: 60))
        try #require(notes.count == 3)
        #expect(abs(notes[0].duration - 1.94) < 1e-9)
        #expect(abs(notes[1].duration - 0.94) < 1e-9)
        // Assignments = evaluated strikes.
        #expect(notes.map(\.time) == p.onsetTimes(tempo: Tempo(bpm: 60)))
        // Each note ends before the next (a new strike on the same key is audible).
        for (a, b) in zip(notes, notes.dropFirst()) { #expect(a.time + a.duration < b.time) }
    }

    /// Tie: The continuation is not played, the tone sounds over both values - exactly the length whose
    /// duration is being evaluated (`soundingDurations`).
    @Test func tiedNotesSoundAsOneHeldNote() throws {
        let p = pattern([(.quarter, false, false), (.half, false, false), (.quarter, false, true),
                         (.whole, false, false)], bars: 2)
        let tempo = Tempo(bpm: 60)
        let notes = RhythmDemo.notes(for: p, tempo: tempo)
        #expect(notes.map(\.time) == p.onsetTimes(tempo: tempo))
        try #require(notes.count == 3)
        #expect(abs(notes[1].duration - (3 - RhythmDemo.rearticulationGap)) < 1e-9)
        let durations = p.soundingDurations(tempo: tempo)
        for (n, d) in zip(notes, durations) { #expect(n.duration <= d && n.duration > d - 0.07) }
        // The held length is sufficient for the hold rule (hold until "value minus one beat").
        let required = try #require(RhythmHoldRule().requiredHold(duration: durations[1], beat: 1))
        #expect(notes[1].duration >= required)
    }

    /// Pause ends the tone; very short values retain at least three-quarters of their length.
    @Test func restsAndShortNotes() throws {
        let p = pattern([(.quarter, false, false), (.quarter, true, false),
                         (NoteValue(.sixteenth), false, false), (NoteValue(.sixteenth), false, false),
                         (NoteValue(.eighth), false, false), (.half, false, false)], bars: 1)
        let tempo = Tempo(bpm: 120)
        let notes = RhythmDemo.notes(for: p, tempo: tempo)
        try #require(notes.count == 5)
        #expect(abs(notes[0].duration - 0.44) < 1e-9)
        #expect(notes[1].duration >= 0.125 * 0.75 - 1e-9 && notes[1].duration < 0.125)
    }

    /// Key: the first sounding note of the lesson ("C4h C4q ..." → MIDI 60), otherwise C4.
    @Test func demoPitchComesFromTheLessonPattern() {
        let p = pattern([(.half, false, false), (.quarter, false, false), (.quarter, false, false)], bars: 1)
        let c4 = p.score(pitch: SpelledPitch(.c, octave: 4))
        #expect(RhythmDemo.pitch(of: c4).midi == 60)
        let g4 = p.score(pitch: SpelledPitch(.g, octave: 4))
        #expect(RhythmDemo.pitch(of: g4) == SpelledPitch(.g, octave: 4))
        #expect(RhythmDemo.pitch(of: nil).midi == 60)
        // Pause at the beginning: the first *sounding* note counts.
        let withRest = pattern([(.quarter, true, false), (.quarter, false, false), (.half, false, false)], bars: 1)
            .score(pitch: SpelledPitch(.d, octave: 4))
        #expect(RhythmDemo.pitch(of: withRest) == SpelledPitch(.d, octave: 4))
        // Generated patterns: C4 is under the highest key with a hold rating (83).
        #expect(RhythmDemo.defaultPitch.midi == 60)
    }

    @Test func countInAndTempoForBeginners() {
        #expect(RhythmDemo.countInMeasures(level: 1, mode: .read) == 2)
        #expect(RhythmDemo.countInMeasures(level: 3, mode: .read) == 2)
        #expect(RhythmDemo.countInMeasures(level: 5, mode: .read) == 1)
        #expect(RhythmDemo.countInMeasures(level: 6, mode: .listenAndRepeat) == 2)
        #expect((60...66).contains(RhythmDemo.defaultBPM(level: 1)))
        #expect((60...66).contains(RhythmDemo.defaultBPM(level: 2)))
        #expect(RhythmDemo.defaultBPM(level: 4) == 80)
    }

    /// The position bar has a position while listening: negative during the count-in, then by time.
    @Test func cursorRunsDuringTheDemo() throws {
        let tempo = Tempo(bpm: 60) // // One whole note = 4 s
        let inCountIn = try #require(RhythmDemo.cursorPosition(elapsed: -2, duration: 8, secondsPerWhole: tempo.secondsPerWhole))
        #expect(abs(inCountIn + 0.5) < 1e-9)
        #expect(abs((RhythmDemo.cursorPosition(elapsed: 6, duration: 8, secondsPerWhole: 4) ?? 0) - 1.5) < 1e-9)
        #expect(abs((RhythmDemo.cursorPosition(elapsed: 20, duration: 8, secondsPerWhole: 4) ?? 0) - 2) < 1e-9)
        #expect(RhythmDemo.cursorPosition(elapsed: 1, duration: 8, secondsPerWhole: 0) == nil)
    }

    /// Count along: two count-in measures, then "measure 1 · 1 2 3 4"...; nothing else after the pattern.
    @Test func beatCounter() {
        func c(_ t: Double) -> RhythmDemo.Count? {
            RhythmDemo.count(elapsed: t, pulseSeconds: 1, pulsesPerMeasure: 4, bars: 2, countInMeasures: 2)
        }
        #expect(c(-8.5) == nil)
        #expect(c(-8) == RhythmDemo.Count(inCountIn: true, measure: 1, beat: 1))
        #expect(c(-3.5) == RhythmDemo.Count(inCountIn: true, measure: 2, beat: 1))
        #expect(c(-0.2) == RhythmDemo.Count(inCountIn: true, measure: 2, beat: 4))
        #expect(c(0) == RhythmDemo.Count(inCountIn: false, measure: 1, beat: 1))
        #expect(c(5.9) == RhythmDemo.Count(inCountIn: false, measure: 2, beat: 2))
        #expect(c(8) == nil)
    }
}
