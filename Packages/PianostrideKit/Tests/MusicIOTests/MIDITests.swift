import Testing
import Foundation
@testable import MusicCore
@testable import MusicIO

/// Build MIDI bytes by hand (independent of your own writer).
private enum SMF {
    static func vlq(_ v: Int) -> [UInt8] { MIDIFileWriter.vlq(v) }
    static func header(format: Int, tracks: Int, ppq: Int) -> [UInt8] {
        Array("MThd".utf8) + [0, 0, 0, 6, 0, UInt8(format), 0, UInt8(tracks), UInt8(ppq >> 8), UInt8(ppq & 0xFF)]
    }
    static func track(_ body: [UInt8]) -> [UInt8] {
        let n = body.count
        return Array("MTrk".utf8) + [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + body
    }
    static let endOfTrack: [UInt8] = [0x00, 0xFF, 0x2F, 0x00]
}

@Suite("MIDI")
struct MIDITests {
    /// Format 0, PPQ 96, Running Status, Note-On with Velocity 0, SysEx, Meta events.
    func format0Bytes() -> Data {
        var body: [UInt8] = []
        body += [0x00, 0xFF, 0x03, 0x04] + Array("Song".utf8)            // Track name
        body += [0x00, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20]                // 500000 µs = 120 BPM
        body += [0x00, 0xFF, 0x58, 0x04, 0x03, 0x02, 0x18, 0x08]          // 3/4
        body += [0x00, 0xFF, 0x59, 0x02, 0xFF, 0x00]                      // // F major (1 b)
        body += [0x00, 0xF0, 0x05, 0x7E, 0x7F, 0x09, 0x01, 0xF7]          // SysEx (GM an)
        body += [0x00, 0x90, 60, 80]                                       // C4 an
        body += SMF.vlq(96) + [64, 70]                                     // Running Status: E4 an
        body += [0x00, 60, 0]                                              // // C4 out (vel 0)
        body += SMF.vlq(96) + [64, 0]                                      // // E4 out
        body += [0x00, 70, 90]                                             // B♭4 an (Running Status)
        body += [0x00, 0xB0, 64, 127]                                      // sustain pedal (ignored)
        body += SMF.vlq(95) + [0x80, 70, 0]                                // // B♭4 out, 1 beat too early
        body += SMF.endOfTrack
        return Data(SMF.header(format: 0, tracks: 1, ppq: 96) + SMF.track(body))
    }

    @Test func readsFormat0WithRunningStatus() throws {
        let f = try MIDIFileReader.read(data: format0Bytes())
        #expect(f.format == 0 && f.ticksPerQuarter == 96 && f.tracks.count == 1)
        #expect(f.tracks[0].name == "Song")
        #expect(f.tempos == [MIDIFile.TempoEvent(tick: 0, microsecondsPerQuarter: 500_000)])
        #expect(f.timeSignatures.first?.numerator == 3 && f.timeSignatures.first?.denominator == 4)
        #expect(f.keySignatures.first?.fifths == -1)
        let notes = f.tracks[0].notes
        #expect(notes.map(\.midi) == [60, 64, 70])
        #expect(notes.map(\.startTick) == [0, 96, 192])
        #expect(notes.map(\.endTick) == [96, 192, 287])
        #expect(notes.map(\.velocity) == [80, 70, 90])
    }

    @Test func format0ToScore() throws {
        let s = try MIDIFileReader.read(data: format0Bytes()).toScore()
        #expect(s.title == "Song")
        #expect(s.initialTime == TimeSignature(3, 4))
        #expect(s.initialKey.fifths == -1)
        #expect(s.initialTempo == Tempo(bpm: 120))
        #expect(s.staves.count == 1)  // // All notes above the split point
        let notes = sounding(s)
        // 287 ticks are rounded to 288 (= quarter); B♭ is written as B♭ in F major.
        #expect(notes.map(\.duration) == [fr(1, 4), fr(1, 4), fr(1, 4)])
        #expect(notes.map(\.onset) == [fr(0), fr(1, 4), fr(1, 2)])
        #expect(s.staves[0].voices[0].events.first { $0.offset == fr(1, 2) }?.notes.first?.pitch == SpelledPitch(.b, -1, octave: 4))
        checkInvariants(s)
    }

    @Test func format1TracksBecomeHandsAndPickup() throws {
        let ppq = 480
        var conductor: [UInt8] = []
        conductor += [0x00, 0xFF, 0x58, 0x04, 0x01, 0x02, 0x18, 0x08]          // 1/4 (pickup)
        conductor += SMF.vlq(ppq) + [0xFF, 0x58, 0x04, 0x04, 0x02, 0x18, 0x08]  // // then 4/4
        conductor += SMF.vlq(ppq * 2) + [0xFF, 0x51, 0x03, 0x09, 0x27, 0xC0]    // 600000 µs = 100 BPM
        conductor += SMF.endOfTrack
        // Track “Links” (left) first, so that the assignment by name is tested.
        var left: [UInt8] = [0x00, 0xFF, 0x03, 0x04] + Array("Left".utf8)
        left += SMF.vlq(ppq) + [0x91, 48, 64] + SMF.vlq(ppq * 4) + [0x81, 48, 0]
        left += SMF.endOfTrack
        var right: [UInt8] = [0x00, 0xFF, 0x03, 0x05] + Array("Right".utf8)
        right += [0x00, 0x90, 67, 80] + SMF.vlq(ppq) + [0x80, 67, 0]
        // Triplet: 160 ticks per note.
        right += [0x00, 0x90, 72, 80] + SMF.vlq(160) + [0x80, 72, 0]
        right += [0x00, 0x90, 74, 80] + SMF.vlq(160) + [0x80, 74, 0]
        right += [0x00, 0x90, 76, 80] + SMF.vlq(160) + [0x80, 76, 0]
        right += [0x00, 0x90, 77, 80] + SMF.vlq(ppq * 3) + [0x80, 77, 0]
        // Drumming on Channel 10 is being ignored.
        right += [0x00, 0x99, 36, 100] + SMF.vlq(10) + [0x89, 36, 0]
        right += SMF.endOfTrack
        let data = Data(SMF.header(format: 1, tracks: 3, ppq: ppq) + SMF.track(conductor) + SMF.track(left) + SMF.track(right))
        let s = try MIDIFileReader.read(data: data).toScore(title: "Two Hands")
        #expect(s.title == "Two Hands")
        #expect(s.staves.count == 2)
        #expect(s.measures[0].duration == fr(1, 4) && s.measures[0].number == 0)
        #expect(s.measures[1].time == .common)
        #expect(s.tempos.map(\.tempo.bpm) == [120, 100])
        #expect(s.tempos[1].offset == fr(3, 4))
        let notes = sounding(s)
        #expect(notes.filter { $0.hand == .left }.map(\.midi) == [48])
        #expect(notes.filter { $0.hand == .right }.map(\.midi) == [67, 72, 74, 76, 77])
        #expect(notes.first { $0.midi == 74 }?.onset == fr(1, 3))
        let triplet = s.staves[0].voices[0].events.first { $0.offset == fr(1, 4) }
        #expect(triplet?.value == NoteValue(.eighth, tuplet: .triplet))
        checkInvariants(s)
    }

    @Test func writerRoundTrip() throws {
        let original = try MusicXMLReader.read(data: Fixture.data("piano-two-staves.musicxml"))
        let data = MIDIFileWriter.write(original)
        #expect(data.prefix(4) == Data("MThd".utf8))
        let file = try MIDIFileReader.read(data: data)
        #expect(file.format == 1 && file.ticksPerQuarter == 480)
        #expect(file.tracks.map(\.name) == ["Two Staves", "Right Hand", "Left Hand"])
        let back = file.toScore()
        let strip = { (s: Score) in sounding(s).map { Sounding(midi: $0.midi, onset: $0.onset, duration: $0.duration, hand: $0.hand) } }
        #expect(strip(back) == strip(original))
        #expect(back.measures.map(\.offset) == original.measures.map(\.offset))
    }

    @Test func writerPickupTempoFactorAndTriplets() throws {
        let notes = [BuilderNote(midi: 67, onset: fr(0), duration: fr(1, 8)),
                     BuilderNote(midi: 72, onset: fr(1, 8), duration: fr(1, 12)),
                     BuilderNote(midi: 74, onset: fr(5, 24), duration: fr(1, 12)),
                     BuilderNote(midi: 76, onset: fr(7, 24), duration: fr(1, 12)),
                     BuilderNote(midi: 50, onset: fr(1, 8), duration: fr(3, 8))]
        let s = ScoreBuilder.build(title: "6/8", notes: notes, time: TimeSignature(6, 8), key: KeySignature(fifths: 2),
                                   tempo: Tempo(bpm: 60, beatUnit: fr(3, 8)), pickup: fr(1, 8))
        let file = try MIDIFileReader.read(data: MIDIFileWriter.write(s, tempoFactor: 0.5))
        // Quarter note = 60 → Quarter note = 90, half tempo → 45 BPM.
        #expect(abs((file.tempos.first?.bpm ?? 0) - 45) < 0.01)
        #expect(file.timeSignatures.map(\.numerator) == [1, 6])
        let back = file.toScore()
        #expect(back.measures[0].duration == fr(1, 8))
        #expect(back.initialTime == TimeSignature(6, 8))
        #expect(back.initialKey.fifths == 2)
        #expect(sounding(back).map(\.onset) == sounding(s).map(\.onset))
        #expect(sounding(back).map(\.duration) == sounding(s).map(\.duration))
    }

    @Test func errorsAndEdgeCases() throws {
        #expect(throws: MusicIOError.self) { try MIDIFileReader.read(data: Data("RIFF....".utf8)) }
        #expect(throws: MusicIOError.self) { try MIDIFileReader.read(data: Data()) }
        // SMPTE time base
        let smpte = Data(Array("MThd".utf8) + [0, 0, 0, 6, 0, 0, 0, 1, 0xE7, 0x28])
        #expect(throws: MusicIOError.self) { try MIDIFileReader.read(data: smpte) }
        // Running status without status byte
        let bad = Data(SMF.header(format: 0, tracks: 1, ppq: 96) + SMF.track([0x00, 60, 80] + SMF.endOfTrack))
        #expect(throws: MusicIOError.self) { try MIDIFileReader.read(data: bad) }
        // Track cut off in the middle of the event → Error instead of half the data.
        var cut = SMF.header(format: 0, tracks: 1, ppq: 96) + SMF.track([0x00, 0x90, 60, 80, 0x60, 0x90, 62, 80])
        cut.removeLast(1)
        #expect(throws: MusicIOError.self) { try MIDIFileReader.read(data: Data(cut)) }
        // No trace
        #expect(throws: MusicIOError.self) { try MIDIFileReader.read(data: Data(SMF.header(format: 0, tracks: 0, ppq: 96))) }
        // Missing note-off → ends at the end of the track; empty file → empty score.
        let open = Data(SMF.header(format: 0, tracks: 1, ppq: 96) + SMF.track([0x00, 0x90, 60, 80] + SMF.vlq(192) + [0xFF, 0x2F, 0x00]))
        let f = try MIDIFileReader.read(data: open)
        #expect(f.tracks[0].notes.first?.endTick == 192)
        let empty = try MIDIFileReader.read(data: Data(SMF.header(format: 0, tracks: 1, ppq: 96) + SMF.track(SMF.endOfTrack))).toScore()
        #expect(empty.measures.count == 1 && Timeline(score: empty).notes.isEmpty)
        // A new note-on without a note-off ends the first note.
        let restrike = Data(SMF.header(format: 0, tracks: 1, ppq: 96)
                            + SMF.track([0x00, 0x90, 60, 80] + SMF.vlq(96) + [60, 80] + SMF.vlq(96) + [60, 0] + SMF.endOfTrack))
        #expect(try MIDIFileReader.read(data: restrike).tracks[0].notes.map(\.endTick) == [96, 192])
    }

    @Test func handHints() {
        #expect(MIDIFile.handHint("Piano RH") == 0)
        #expect(MIDIFile.handHint("Left Hand") == 1)
        #expect(MIDIFile.handHint("Bass") == 1)
        #expect(MIDIFile.handHint("Piano") == nil)
        #expect(MIDIFile.handHint(nil) == nil)
    }
}
