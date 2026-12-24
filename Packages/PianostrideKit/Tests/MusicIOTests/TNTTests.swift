import Testing
import Foundation
@testable import MusicCore
@testable import MusicIO

private let cuckoo = """
# Cuckoo, Cuckoo – first accompaniment with triads
title: Cuckoo
composer: Folk song
key: F
time: 3/4
tempo: 96

RH: "F" C5h:5 A4q:3 | C5h A4q | "C" G4q A4q Bb4q:4 | "F" A4h G4q |
LH: [F3:5 A3:3 C4:1]h. | [F3 A3 C4]h. | [E3:5 G3:3 C4:1]h. | [F3 A3 C4]h. |
"""

@Suite("Reading TNT")
struct TNTParseTests {
    @Test func headerStavesAndEvents() throws {
        let s = try TNT.parse(cuckoo)
        #expect(s.title == "Cuckoo" && s.composer == "Folk song")
        #expect(s.initialKey == KeySignature(fifths: -1))
        #expect(s.initialTime == TimeSignature(3, 4))
        #expect(s.initialTempo == Tempo(bpm: 96))
        #expect(s.measures.count == 4)
        #expect(s.staves.count == 2 && s.staves[0].hand == .right && s.staves[1].clefs[0].clef == .bass)
        let rh = s.staves[0].voices[0].events
        #expect(rh[0].notes[0].pitch == SpelledPitch(.c, octave: 5) && rh[0].value == .half && rh[0].notes[0].finger == 5)
        #expect(rh.first { $0.notes.first?.pitch == SpelledPitch(.b, -1, octave: 4) }?.notes[0].finger == 4)
        #expect(chordSymbols(s) == ["F", "C", "F"])
        let lh = s.staves[1].voices[0].events
        #expect(lh[0].notes.map(\.finger) == [5, 3, 1])
        #expect(lh[0].value == NoteValue(.half, dots: 1))
        #expect(Timeline(score: s).steps.count == 9)
        checkInvariants(s)
    }

    @Test func docExampleParses() throws {
        // Example from the documentation of `TNT`.
        let s = try TNT.parse("""
        title: Cuckoo
        key: F
        time: 3/4
        tempo: 96
        RH: "F" C5h:5 A4q:3 | C5h A4q | G4q A4q Bb4q:4 | "C" A4h G4q |
        LH: [F3 A3]h. | [F3 A3]h. | [E3 G3 C4]h. | [E3 G3 C4]h. |
        """)
        #expect(s.measures.count == 4 && Timeline(score: s).notes.count == 9 + 10)
    }

    @Test func pitchSyntax() throws {
        let s = try TNT.parse("RH: C4q F#3e. Bb4s:2 H4q E##4e Dbb4e | C-1w |")
        let heads = s.staves[0].voices[0].events.compactMap { $0.notes.first }
        #expect(heads.map(\.pitch) == [SpelledPitch(.c, octave: 4), SpelledPitch(.f, 1, octave: 3), SpelledPitch(.b, -1, octave: 4),
                                       SpelledPitch(.b, octave: 4), SpelledPitch(.e, 2, octave: 4), SpelledPitch(.d, -2, octave: 4),
                                       SpelledPitch(.c, octave: -1)])
        #expect(heads[2].finger == 2)
        #expect(s.staves.count == 1 && s.staves[0].clefs[0].clef == .treble)
        // Only LH → a staff in the bass clef.
        let l = try TNT.parse("LH: C3w |")
        #expect(l.staves.count == 1 && l.staves[0].hand == .left && l.staves[0].clefs[0].clef == .bass)
    }

    @Test func durationsInheritAndImplicitBarlines() throws {
        // Without a duration, the previous one applies; a full measure without "|" ends automatically.
        let s = try TNT.parse("RH: C4e D4 E4 F4 G4q A4 B4h C5")
        #expect(s.measures.count == 2)
        #expect(sounding(s).map(\.duration) == [fr(1, 8), fr(1, 8), fr(1, 8), fr(1, 8), fr(1, 4), fr(1, 4), fr(1, 2), fr(1, 2)])
        checkInvariants(s)
    }

    @Test func tiesAcrossBarlineAndChords() throws {
        let s = try TNT.parse("RH: rh C4h~ | C4q [E4~ G4]h. | E4q rq rh |")
        let tl = Timeline(score: s)
        #expect(tl.notes.map(\.midi) == [60, 64, 67])
        #expect(tl.notes[0].duration == fr(3, 4))
        #expect(tl.notes[1].duration == fr(1))
        #expect(tl.notes[2].duration == fr(3, 4))
    }

    @Test func pickupRestsAndShortFinalMeasure() throws {
        let text = """
        time: 3/4
        pickup: 1/4
        RH: G4q | C5h. | R | C5h |.
        LH: R | C3h. | G2h. | C3h |.
        """
        let s = try TNT.parse(text)
        #expect(s.measures.map(\.number) == [0, 1, 2, 3])
        #expect(s.measures[0].duration == fr(1, 4))
        #expect(s.measures[3].duration == fr(1, 2))
        #expect(s.measures[3].barlineEnd == .final)
        let rest = s.staves[0].voices[0].events.first { $0.offset == fr(1) }
        #expect(rest?.isRest == true && rest?.value == NoteValue(.half, dots: 1))
        #expect(s.staves[1].voices[0].events[0].value == .quarter)
        checkInvariants(s)
    }

    @Test func tuplets() throws {
        let s = try TNT.parse("RH: {3 C4e D4e E4e} {5 G4s A4s G4s F4s E4s} {3 C4q D4q E4q} |")
        let ev = s.staves[0].voices[0].events
        #expect(ev.prefix(3).allSatisfy { $0.value == NoteValue(.eighth, tuplet: .triplet) })
        #expect(ev[3].value.tuplet == Tuplet(actual: 5, normal: 4))
        #expect(ev.last?.value == NoteValue(.quarter, tuplet: .triplet))
        #expect(sounding(s).map(\.onset).prefix(3) == [fr(0), fr(1, 12), fr(1, 6)])
        let duole = try TNT.parse("time: 6/8\nRH: {2:3 C4e D4e} E4q. |")
        #expect(duole.staves[0].voices[0].events[0].value.tuplet == Tuplet(actual: 2, normal: 3))
        checkInvariants(s)
    }

    @Test func secondVoiceAndInvisibleRests() throws {
        let text = """
        RH:  E5h D5h | C5w |
        RH2: G4w     | R   |
        LH:  C3w     | xh G2h |
        """
        let s = try TNT.parse(text)
        #expect(s.staves[0].voices.count == 2)
        let v2 = s.staves[0].voices[1].events
        #expect(v2[0].notes.first?.pitch.midi == 67)
        #expect(v2[1].isRest && v2[1].invisible)
        #expect(s.staves[1].voices[0].events[1].invisible)
        checkInvariants(s)
    }

    @Test func inlineCommandsBarlinesSymbolsDynamics() throws {
        let text = """
        title: Changes
        tempo: 60 q.
        time: 6/8
        RH: !p "C" C5q. G4q. || %time=3/4 %key=G %tempo=100 F#4q !f G4q A4q :| |: %clef=bass C3h. |.
        """
        let s = try TNT.parse(text)
        #expect(s.tempos.first?.tempo == Tempo(bpm: 60, beatUnit: fr(3, 8)))
        #expect(s.tempos.last == TempoChange(offset: fr(3, 4), tempo: Tempo(bpm: 100)))
        #expect(s.measures.map(\.time) == [TimeSignature(6, 8), TimeSignature(3, 4), TimeSignature(3, 4)])
        #expect(s.measures[1].key.fifths == 1)
        #expect(s.measures.map(\.barlineEnd) == [.double, .repeatEnd, .final])
        #expect(s.staves[0].clefs == [ClefChange(offset: .zero, clef: .treble), ClefChange(offset: fr(3, 2), clef: .bass)])
        let ev = s.staves[0].voices[0].events
        #expect(ev[0].dynamic == .p && ev[0].chordSymbol == "C")
        #expect(ev.first { $0.offset == fr(1) }?.dynamic == .f)
        let tl = Timeline(score: s)
        #expect(tl.notes.first?.velocity == Dynamic.p.velocity)
        #expect(tl.notes.first { $0.midi == 67 && $0.onset == fr(1) }?.velocity == Dynamic.f.velocity)
        // Quarter note = 60 → 6/8 beat lasts 2 s, then 3/4 at quarter note = 100.
        #expect(abs(tl.seconds(at: fr(3, 4)) - 2.0) < 1e-9)
        #expect(abs(tl.totalSeconds - (2.0 + 6 * 0.6)) < 1e-9)
    }

    @Test func commentsAndWhitespace() throws {
        let text = "\u{FEFF}# Header comment\r\ntitle: Etüde #1\r\n\r\n   RH: C4w | # Comment at the end\r\n# RH: D4w |\r\n"
        let s = try TNT.parse(text)
        #expect(s.title == "Etüde #1")
        #expect(s.measures.count == 1)
        #expect(sounding(s).map(\.midi) == [60])
    }

    struct ErrorCase: CustomStringConvertible, Sendable {
        var text: String
        var line: Int
        var column: Int
        var fragment: String
        var description: String { fragment }
    }

    static let errorCases: [ErrorCase] = [
        ErrorCase(text: "RH: C4q D4q E4q |", line: 1, column: 17, fragment: "too short"),
        ErrorCase(text: "RH: C4h D4q E4h |", line: 1, column: 13, fragment: "too long"),
        ErrorCase(text: "RH: C4q~ D4q rh |", line: 1, column: 5, fragment: "Tie “~” without"),
        ErrorCase(text: "RH: C4h~ rh |", line: 1, column: 5, fragment: "ends on a rest"),
        ErrorCase(text: "RH: X4q", line: 1, column: 5, fragment: "Unexpected character"),
        ErrorCase(text: "RH: c4q", line: 1, column: 5, fragment: "capitals"),
        ErrorCase(text: "RH: C4q:7", line: 1, column: 9, fragment: "Fingering"),
        ErrorCase(text: "RH: Cq", line: 1, column: 6, fragment: "Octave is missing"),
        ErrorCase(text: "title: x\nkey: Q", line: 2, column: 6, fragment: "Unknown key"),
        ErrorCase(text: "foo: bar", line: 1, column: 1, fragment: "header line"),
        ErrorCase(text: "RH: [C4 E4 G4q", line: 1, column: 14, fragment: "duration goes after the bracket"),
        ErrorCase(text: "RH: [C4 E4", line: 1, column: 5, fragment: "bracket"),
        ErrorCase(text: "RH: {3 C4e D4e E4e", line: 1, column: 5, fragment: "Tuplet without"),
        ErrorCase(text: "RH: C4e }", line: 1, column: 9, fragment: "without an opening"),
        ErrorCase(text: "RH: \"Am C4q", line: 1, column: 5, fragment: "quotation mark"),
        ErrorCase(text: "RH: !xyz C4q", line: 1, column: 5, fragment: "dynamics"),
        ErrorCase(text: "RH: C4h %time=3/4 C4h", line: 1, column: 9, fragment: "bar line"),
        ErrorCase(text: "", line: 1, column: 1, fragment: "No voice line"),
        ErrorCase(text: "pickup: 1\nRH: C4w", line: 1, column: 9, fragment: "pickup"),
        ErrorCase(text: "RH: C4w | | D4w", line: 1, column: 11, fragment: "Empty measure"),
        ErrorCase(text: "RH: %foo=1 C4w", line: 1, column: 5, fragment: "Unknown command"),
        ErrorCase(text: "RH: C4qD4q", line: 1, column: 8, fragment: "spaces"),
        ErrorCase(text: "RH: C4w | D4h |\nRH: E4w |", line: 1, column: 15, fragment: "too short"),
        ErrorCase(text: "RH: C4h R |", line: 1, column: 9, fragment: "beginning of a measure"),
        ErrorCase(text: "RH: \"C\" |", line: 1, column: 5, fragment: "Chord symbol"),
        ErrorCase(text: "RH: C4q D4q\nC4q", line: 2, column: 1, fragment: "prefix"),
        ErrorCase(text: "time: 5/3\nRH: C4q", line: 1, column: 7, fragment: "time signature"),
        ErrorCase(text: "tempo: fast\nRH: C4q", line: 1, column: 8, fragment: "tempo"),
        ErrorCase(text: "RH: %time=3/4 C4h.\nLH: %time=2/4 C3h", line: 2, column: 5, fragment: "Contradictory"),
    ]

    @Test(arguments: errorCases)
    func errorsCarryPosition(_ c: ErrorCase) {
        do {
            _ = try TNT.parse(c.text)
            Issue.record("No error for “\(c.text)”")
        } catch let e as TNTError {
            #expect(e.line == c.line && e.column == c.column, "\(e.line):\(e.column) \(e.message)")
            #expect(e.message.contains(c.fragment), "\(e.message)")
            #expect(e.localizedDescription.hasPrefix("Line \(c.line), column \(c.column):"))
        } catch {
            Issue.record("Wrong error type: \(error)")
        }
    }
}

@Suite("Writing TNT")
struct TNTFormatTests {
    static let richExample = """
    title: Everything in It
    composer: Test
    arranger: Pianostride
    key: Dm
    time: 4/4
    tempo: 72
    pickup: 1/4

    RH: !mp A4q:5 | "Dm" D5q.:4 C#5e D5h~ | D5q {3 E5e F5e G5e} "A7" A5h | x2 %tempo=60 [D5:1 F5:3 A5:5]w :|
    RH2: rq | F4w | E4h C#4h | R :|
    LH: rq | D3w | A2w | %clef=treble D4w :|
    """

    @Test func roundTripTypicalScores() throws {
        for text in [cuckoo, Self.richExample.replacingOccurrences(of: "x2 ", with: "")] {
            let score = try TNT.parse(text)
            let formatted = TNT.format(score)
            let back = try TNT.parse(formatted)
            #expect(back == score, "\(formatted)")
            #expect(TNT.format(back) == formatted)
        }
    }

    @Test func roundTripBuilderAndImportedScores() throws {
        let notes: [BuilderNote] = [
            BuilderNote(midi: 67, onset: fr(0), duration: fr(1, 4), finger: 5),
            BuilderNote(midi: 72, onset: fr(1, 4), duration: fr(1, 12)),
            BuilderNote(midi: 74, onset: fr(1, 3), duration: fr(1, 12)),
            BuilderNote(midi: 76, onset: fr(5, 12), duration: fr(1, 12)),
            BuilderNote(midi: 77, onset: fr(1, 2), duration: fr(1)),
            BuilderNote(midi: 72, onset: fr(1, 2), duration: fr(1, 4)),
            BuilderNote(midi: 48, onset: fr(1, 4), duration: fr(3, 2)),
            BuilderNote(midi: 55, onset: fr(7, 4), duration: fr(1, 4)),
        ]
        let built = ScoreBuilder.build(title: "Built", notes: notes, key: KeySignature(fifths: 3), pickup: fr(1, 4),
                                       chordSymbols: [(fr(1, 4), "A"), (fr(5, 4), "E7")])
        var scores = [built]
        scores.append(try MusicXMLReader.read(data: Fixture.data("pickup-triplet.musicxml")))
        scores.append(try MusicXMLReader.read(data: Fixture.data("piano-two-staves.musicxml")))
        scores.append(try MusicXMLReader.read(data: Fixture.data("two-parts.musicxml")))
        for score in scores {
            let text = TNT.format(score)
            let back = try TNT.parse(text)
            #expect(back == score, "\(text)")
        }
    }

    @Test func formatLooksHandwritten() throws {
        let text = TNT.format(try TNT.parse(cuckoo), measuresPerLine: 2)
        #expect(text.contains("key: F\n"))
        #expect(text.contains("RH: \"F\" C5h:5 A4q:3 | C5h A4q |\nLH: [F3:5 A3:3 C4:1]h. | [F3 A3 C4]h. |"))
        let triplet = TNT.format(try TNT.parse("RH: {3 C4e D4e E4e} F4q rh |"))
        #expect(triplet.contains("RH: {3 C4e D4e E4e} F4q rh |"))
        let tempo = TNT.format(try TNT.parse("tempo: 60 q.\ntime: 6/8\nRH: C4q. %tempo=90 D4q. |"))
        #expect(tempo.contains("tempo: 60 q.\n"))
        #expect(tempo.contains("C4q. %tempo=90 D4q. |"))
    }

    @Test func emptyAndEdgeScores() throws {
        let empty = Score.empty(title: "Empty", measures: 2)
        let text = TNT.format(empty)
        let back = try TNT.parse(text)
        #expect(back.measures.count == 2)
        #expect(Timeline(score: back).notes.isEmpty)
        let none = Score(title: "Nothing", measures: [], staves: [], tempos: [])
        #expect(try TNT.parse(TNT.format(none)).measures.count == 1)
    }
}
