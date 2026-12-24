import Testing
import Foundation
@testable import MusicCore
@testable import MusicIO

@Suite("Reading MusicXML")
struct MusicXMLReaderTests {
    @Test func pickupTripletTieTempoDynamics() throws {
        let s = try MusicXMLReader.read(data: Fixture.data("pickup-triplet.musicxml"))
        #expect(s.title == "Pickup & Triplet")
        #expect(s.composer == "Test Composer")
        #expect(s.measures.count == 4)
        #expect(s.measures[0].number == 0 && s.measures[0].duration == fr(1, 4))
        #expect(s.measures[1].offset == fr(1, 4) && s.measures[1].number == 1)
        #expect(s.measures.last?.barlineEnd == .final)
        #expect(s.initialKey.fifths == 1)
        #expect(s.initialTempo == Tempo(bpm: 100))
        #expect(s.staves.count == 1 && s.staves[0].hand == .right && s.staves[0].clefs[0].clef == .treble)

        let notes = sounding(s)
        #expect(notes == [
            Sounding(midi: 62, onset: fr(0), duration: fr(1, 4), hand: .right, finger: 1),
            Sounding(midi: 67, onset: fr(1, 4), duration: fr(1, 12), hand: .right),
            Sounding(midi: 69, onset: fr(1, 3), duration: fr(1, 12), hand: .right),
            Sounding(midi: 71, onset: fr(5, 12), duration: fr(1, 12), hand: .right),
            Sounding(midi: 72, onset: fr(1, 2), duration: fr(1, 4), hand: .right),
            Sounding(midi: 74, onset: fr(3, 4), duration: fr(1, 2), hand: .right),
            Sounding(midi: 67, onset: fr(5, 4), duration: fr(3, 2), hand: .right),
        ])
        let events = s.staves[0].voices[0].events
        #expect(events[0].dynamic == .mf)
        #expect(events[1].value == NoteValue(.eighth, tuplet: .triplet))
        #expect(events[1].chordSymbol == "G")
        // Timeline in seconds: Quarter = 0.6 s at 100 BPM.
        let tl = Timeline(score: s)
        #expect(abs(tl.notes[1].onsetSeconds - 0.6) < 1e-9)
        #expect(abs(tl.totalSeconds - 13 * 0.6) < 1e-9)
        #expect(tl.notes.last?.velocity == Dynamic.mf.velocity)
        checkInvariants(s)
    }

    @Test func pianoWithBackupVoicesChordsAndHarmony() throws {
        let s = try MusicXMLReader.read(data: Fixture.data("piano-two-staves.musicxml"))
        #expect(s.title == "Two Staves")
        #expect(s.staves.count == 2)
        #expect(s.staves[0].hand == .right && s.staves[1].hand == .left)
        #expect(s.staves[1].clefs[0].clef == .bass)
        #expect(s.staves[0].voices.count == 2)
        let chord = try #require(s.staves[0].voices[0].events.first { $0.notes.count == 3 })
        #expect(chord.notes.map(\.pitch.midi) == [64, 67, 72])
        #expect(chord.notes.map(\.finger) == [1, 2, 5])
        #expect(chord.offset == fr(1, 4) && chord.value == .half)
        #expect(chordSymbols(s) == ["C", "C/E", "F#m", "G7", "Am7", "Dsus4"])
        // The gap through <forward> is filled with invisible pauses.
        let gap = s.staves[0].voices[0].events.filter { $0.offset >= fr(5, 2) }
        #expect(!gap.isEmpty && gap.allSatisfy { $0.isRest && $0.invisible })
        // The second voice is invisible outside of measure 2.
        let v2 = s.staves[0].voices[1].events
        #expect(v2.filter { $0.offset < fr(1) }.allSatisfy { $0.invisible })
        #expect(v2.contains { $0.offset == fr(1) && $0.notes.first?.pitch.midi == 67 })
        // Dynamics of the lower system.
        #expect(s.staves[1].voices[0].events.first { $0.offset == fr(1) }?.dynamic == .p)
        #expect(s.measures[2].barlineEnd == .double)

        let tl = Timeline(score: s)
        #expect(tl.notes.filter { $0.hand == .left }.map(\.midi) == [48, 43, 45])
        #expect(tl.steps.first?.midiSet == [72, 48])
        #expect(tl.notes.count == 11)
        checkInvariants(s)
    }

    @Test func twoPartsBecomeTwoStaves() throws {
        let s = try MusicXMLReader.read(data: Fixture.data("two-parts.musicxml"))
        #expect(s.staves.count == 2)
        #expect(s.staves[0].hand == .right && s.staves[0].clefs[0].clef == .treble)
        #expect(s.staves[1].hand == .left && s.staves[1].clefs[0].clef == .bass)
        #expect(s.initialTime == TimeSignature(3, 4))
        #expect(s.initialKey.fifths == -1)
        #expect(s.initialTempo == Tempo(bpm: 72))
        let bb = s.staves[0].voices[0].events.last
        #expect(bb?.notes.first?.pitch == SpelledPitch(.b, -1, octave: 4))
        #expect(bb?.value == NoteValue(.half, dots: 1))
        let rest = s.staves[1].voices[0].events.last
        #expect(rest?.isRest == true && rest?.value == NoteValue(.half, dots: 1) && rest?.invisible == false)
        checkInvariants(s)
    }

    @Test func errors() {
        #expect(throws: MusicIOError.self) { try MusicXMLReader.read(data: Data("<score-partwise><part".utf8)) }
        #expect(throws: MusicIOError.self) { try MusicXMLReader.read(data: Data("<score-timewise/>".utf8)) }
        #expect(throws: MusicIOError.self) { try MusicXMLReader.read(data: Data("<html/>".utf8)) }
        #expect(throws: MusicIOError.self) { try MusicXMLReader.read(data: Data("<score-partwise/>".utf8)) }
        do {
            _ = try MusicXMLReader.read(data: Data("<score-timewise/>".utf8))
        } catch {
            #expect(error.localizedDescription.contains("timewise"))
        }
    }

    @Test func hostileNumbersDoNotCrash() throws {
        let xml = """
        <score-partwise><part-list><score-part id="P1"/></part-list><part id="P1"><measure number="1">
        <attributes><divisions>99999999999999</divisions></attributes>
        <note><pitch><step>C</step><alter>1e300</alter><octave>4</octave></pitch><duration>1e30</duration><type>whole</type></note>
        <note><pitch><step>D</step><octave>99999</octave></pitch><duration>NaN</duration></note>
        <forward><duration>-5</duration></forward>
        <direction><direction-type><metronome><beat-unit>quarter</beat-unit><per-minute>abc</per-minute></metronome></direction-type></direction>
        </measure></part></score-partwise>
        """
        let s = try MusicXMLReader.read(data: Data(xml.utf8))
        #expect(Timeline(score: s).notes.allSatisfy { (0...127).contains($0.midi) })
        checkInvariants(s)
    }

    @Test func emptyPartGivesRestMeasure() throws {
        let xml = """
        <score-partwise><part-list><score-part id="P1"/></part-list><part id="P1"><measure number="1">
        <attributes><divisions>1</divisions><time><beats>3</beats><beat-type>4</beat-type></time></attributes>
        </measure></part></score-partwise>
        """
        let s = try MusicXMLReader.read(data: Data(xml.utf8))
        #expect(s.measures.count == 1 && s.measures[0].duration == fr(3, 4))
        #expect(Timeline(score: s).notes.isEmpty)
        checkInvariants(s)
    }
}

@Suite("Writing MusicXML")
struct MusicXMLWriterTests {
    @Test(arguments: ["pickup-triplet.musicxml", "piano-two-staves.musicxml", "two-parts.musicxml"])
    func roundTripFixtures(name: String) throws {
        let original = try MusicXMLReader.read(data: Fixture.data(name))
        let xml = MusicXMLWriter.write(original)
        let back = try MusicXMLReader.read(data: xml)
        #expect(sounding(back) == sounding(original))
        #expect(back.measures == original.measures)
        #expect(chordSymbols(back) == chordSymbols(original))
        #expect(back.tempos == original.tempos)
        #expect(back.title == original.title)
        #expect(back.staves.map(\.clefs) == original.staves.map(\.clefs))
        let dyn = { (s: Score) in s.staves.flatMap { $0.voices.flatMap { $0.events.compactMap(\.dynamic) } } }
        #expect(dyn(back) == dyn(original))
        // Voices including rests and note values stay identical.
        #expect(back.staves == original.staves)
        checkInvariants(back)
    }

    @Test func builderScoreRoundTrip() throws {
        let notes: [BuilderNote] = [
            BuilderNote(midi: 67, onset: fr(0), duration: fr(1, 4), finger: 5),
            BuilderNote(midi: 72, onset: fr(1, 4), duration: fr(1, 12)),
            BuilderNote(midi: 74, onset: fr(1, 3), duration: fr(1, 12)),
            BuilderNote(midi: 76, onset: fr(5, 12), duration: fr(1, 12)),
            BuilderNote(midi: 77, onset: fr(1, 2), duration: fr(1, 2)),
            BuilderNote(midi: 79, onset: fr(1), duration: fr(1, 2)),
            BuilderNote(midi: 76, onset: fr(1), duration: fr(1, 4)),
            BuilderNote(midi: 48, onset: fr(1, 4), duration: fr(3, 2)),
            BuilderNote(midi: 43, onset: fr(7, 4), duration: fr(1, 4)),
        ]
        let s = ScoreBuilder.build(title: "Round Trip <1>", notes: notes, key: KeySignature(fifths: -2, mode: .minor),
                                   tempo: Tempo(bpm: 60, beatUnit: fr(3, 8)), pickup: fr(1, 4),
                                   chordSymbols: [(fr(1, 4), "Cm"), (fr(1, 2), "Bbmaj7/D"), (fr(5, 4), "C6")],
                                   tempoChanges: [TempoChange(offset: fr(1), tempo: Tempo(bpm: 72))])
        let xml = MusicXMLWriter.string(s)
        #expect(xml.contains("<score-partwise version=\"4.0\">"))
        #expect(xml.contains("<staves>2</staves>"))
        #expect(xml.contains("Round Trip &lt;1&gt;"))
        #expect(xml.contains("<fingering>5</fingering>"))
        #expect(xml.contains("<beat-unit-dot/>"))
        let back = try MusicXMLReader.read(data: Data(xml.utf8))
        #expect(back == s)
    }

    @Test func divisionsAreIntegral() {
        // Sixteenth-fifths quintet (5:4) directly in the model - the scoreBuilder would round it off.
        var s = Score.empty(title: "Quintole", measures: 1, grandStaff: false)
        let quint = NoteValue(.sixteenth, tuplet: Tuplet(actual: 5, normal: 4))
        var events = (0..<5).map { VoiceEvent(id: 0, offset: fr($0, 20), value: quint, notes: [NoteHead(SpelledPitch(.c, octave: 5))]) }
        events.append(VoiceEvent(id: 0, offset: fr(1, 4), value: NoteValue(.half, dots: 1)))
        s.staves[0].voices = [Voice(events: events)]
        ScoreBuilder.assignEventIDs(&s)
        #expect(MusicXMLWriter.computeDivisions(s, staves: s.staves) % 5 == 0)
        #expect(MusicXMLWriter.string(s).contains("<actual-notes>5</actual-notes>"))
        let back = try? MusicXMLReader.read(data: MusicXMLWriter.write(s))
        #expect(back.map(sounding) == sounding(s))
    }

    @Test func emptyScore() throws {
        let s = ScoreBuilder.build(title: "Empty", notes: [])
        let back = try MusicXMLReader.read(data: MusicXMLWriter.write(s))
        #expect(back.measures.count == 1)
        #expect(Timeline(score: back).notes.isEmpty)
        checkInvariants(back)
    }
}
