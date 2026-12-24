import CoreGraphics
import Foundation
import ImageIO
import MusicCore
import Testing
@testable import Notation

/// Renders typical scores as PNG (CGBitmapContext) for a visual check.
///
/// Deliberately NO pixel comparison with reference images: Core text rasterization changes minimally between
/// macOS versions, and a rigid comparison would then turn red without any real error. The images are written
/// and roughly inspected (size, not blank, ink present); the typesetting quality is judged by a human.
/// Location: `PIANOSTRIDE_SNAPSHOT_DIR` or temporary folder.
@Suite("Notation-Snapshots", .serialized)
struct SnapshotTests {
    static func write(_ name: String, _ layout: LayoutResult, style: NotationStyle = .light,
                      highlights: [Int: HighlightRole] = [:], noteHighlights: [NoteKey: HighlightRole] = [:],
                      page: Int? = nil) throws -> CGImage {
        let image = try #require(NotationRenderer.image(layout, page: page, scale: 2, style: style,
                                                        highlights: highlights, noteHighlights: noteHighlights))
        let dir = SnapshotDirectory.url
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).png")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        #expect(image.width > 100 && image.height > 50)
        #expect(inkFraction(image, background: style.background ?? .white) > 0.005, "Image \(name) is empty")
        return image
    }

    /// The proportion of pixels that differ significantly from the background.
    static func inkFraction(_ image: CGImage, background: NotationColor) -> Double {
        let w = image.width, h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        let br = Int(background.red * 255), bg = Int(background.green * 255), bb = Int(background.blue * 255)
        var count = 0
        var i = 0
        while i < w * h * 4 {
            if abs(Int(px[i]) - br) + abs(Int(px[i + 1]) - bg) + abs(Int(px[i + 2]) - bb) > 120 { count += 1 }
            i += 4
        }
        return Double(count) / Double(w * h)
    }

    // (a) C position melody with fingerings and note names under the notes.
    static let cPosition = TestScore.make(
        title: "Ode to Joy (C Position)", time: .common,
        staves: [.init(.treble, nil,
                       "E4:3/4 E4/4 F4:4/4 G4:5/4 | G4/4 F4/4 E4/4 D4:2/4 | C4:1/4 C4/4 D4/4 E4/4 | E4/4. D4/8 D4/2 | "
                       + "E4:3/4 E4/4 F4/4 G4/4 | G4/4 F4/4 E4/4 D4/4 | C4/4 C4/4 D4/4 E4/4 | D4/4. C4/8 C4/2")],
        composer: "L. v. Beethoven")

    @Test("a) C position with fingerings")
    func cPositionWithFingerings() throws {
        var o = LayoutOptions()
        o.width = 720
        o.noteNames = .belowNote
        o.measureNumbers = .systemStart
        let layout = NotationLayout.layout(score: Self.cPosition, options: o)
        #expect(layout.fontWarning == nil)
        #expect(layout.systems.count == 2)
        _ = try Self.write("a-c-position-fingering", layout)
        var o2 = o
        o2.noteNames = .inNotehead
        o2.staffSpace = 12
        o2.width = 900
        _ = try Self.write("a2-note-names-in-noteheads", NotationLayout.layout(score: Self.cPosition, options: o2))
    }

    // (b) Large system with chords in the left hand.
    static let grandStaff = TestScore.make(
        title: "Accompaniment with chords", time: TimeSignature(3, 4), key: KeySignature(fifths: 1),
        staves: [
            .init(.treble, nil, "{G}B4:3/4 D5/4 B4/4 | {C}C5:4/2 E5/4 | {D7}D5/4 C5/4 A4/4 | {G}G4:1/2. | "
                  + "{Em}G4/4 B4/4 E5/4 | {Am}E5/4 C5/4 A4/4 | {D}F#4/4 A4/4 D5/4 | {G}G4/2."),
            .init(.bass, nil, "G2:5+B2:3+D3:1/2. | G2+C3+E3/2. | F#2+A2+C3+D3/2. | G2+B2+D3/2. | "
                  + "E2+G2+B2/2. | E2+A2+C3/2. | D3+F#3+A3/4 r/4 D3/4 | G2+D3/2."),
        ])

    @Test("b) Grand staff with chords")
    func grandStaffChords() throws {
        var o = LayoutOptions()
        o.width = 760
        o.colorByHand = true
        let layout = NotationLayout.layout(score: Self.grandStaff, options: o)
        #expect(layout.systems.allSatisfy { $0.staffFrames.count == 2 })
        _ = try Self.write("b-grand-staff-chords", layout)
    }

    // (c) Eighths, bars, accents, trills, pauses, time changes.
    static let rhythm = TestScore.make(
        title: "Rhythmus", time: .common, timeChanges: [3: TimeSignature(6, 8), 4: TimeSignature(3, 4)],
        staves: [.init(.treble, nil,
                       "C5/8 D5/8 E5/8 F5/8 G5/8 A5/8 B5/8 C6/8 | E4/4. F4/8 G4/8t A4/8t B4/8t r/4 | "
                       + "C5/16 D5/16 E5/16 F5/16 G5/8. A5/16 C5/4t D5/4t E5/4t | "
                       + "C5/8 D5/8 E5/8 F5/4. | G4/8 r/8 A4/8 B4/8 C5/4~ | C5/2 r/4 | r/2.")])

    @Test("c) Beams, dots, triplets, rests")
    func rhythmFigures() throws {
        var o = LayoutOptions()
        o.width = 900
        o.staffSpace = 10
        o.measureNumbers = .everyMeasure
        _ = try Self.write("c-rhythmus", NotationLayout.layout(score: Self.rhythm, options: o))
    }

    // (d) Key signatures, accidentals and clef symbols, key changes.
    static let keys = TestScore.make(
        title: "Keys", time: .common, key: KeySignature(fifths: 1),
        keyChanges: [2: KeySignature(fifths: -3), 4: .cMajor, 5: KeySignature(fifths: 4)],
        staves: [
            .init(.treble, nil, "F#4/4 F4/4 G4/4 F#4/4 | F5/4 C#5/4 C5/4 ^C5/4 | Eb4/4 E4/4 Ab4/4 Bb4/4 | "
                  + "Bb4+D5/2 B4/4 Bb4/4 | F4/4 F#4/4 Bb4/4 B4/4 | E4+G#4+B4/1"),
            .init(.bass, nil, "G2/1 | D3/1 | Eb3/1 | Ab2/2 Bb2/2 | C3/1 | E3+B3/1"),
        ])

    @Test("d) Keys with accidentals and naturals")
    func keySignatures() throws {
        var o = LayoutOptions()
        o.width = 820
        _ = try Self.write("d-keys", NotationLayout.layout(score: Self.keys, options: o))
    }

    // (e) ledger lines up and down, in both keys.
    static let ledgers = TestScore.make(
        title: "Ledger lines", time: .common,
        staves: [
            .init(.treble, nil, "A3/4 B3/4 C4/4 D4/4 | A5/4 B5/4 C6/4 E6/4 | C6+E6+G6/2 A3+C4+E4/2 | G6/8 E6/8 C6/8 A5/8 F3/2"),
            .init(.bass, nil, "C2/4 E2/4 G2/4 B1/4 | C4/4 E4/4 G4/4 B4/4 | C2+E2+G2/2 C4+E4/2 | E4/8 C4/8 A3/8 F3/8 C2/2"),
        ])

    @Test("e) Ledger lines high/low")
    func ledgerLines() throws {
        var o = LayoutOptions()
        o.width = 820
        _ = try Self.write("e-ledger-lines", NotationLayout.layout(score: Self.ledgers, options: o))
    }

    // (f) Note Flash single note.
    @Test("f) Note Flash single note")
    func noteFlash() throws {
        let a = NotationLayout.singleNote(pitch: SpelledPitch(.f, 1, octave: 5), clef: .treble, key: KeySignature(fifths: 1))
        _ = try Self.write("f1-note-flash-f-sharp-g-major", a)
        let b = NotationLayout.singleNote(pitch: SpelledPitch(.c, 0, octave: 4), clef: .bass)
        _ = try Self.write("f2-note-flash-c4-bass", b)
        let c = NotationLayout.singleNote(pitch: SpelledPitch(.b, -1, octave: 3), clef: .treble, value: .quarter)
        _ = try Self.write("f3-note-flash-b3-quarter", c)
    }

    // (g) Two voices (voice 1 stems up, voice 2 stems down), with a collision of a second.
    static let twoVoices = TestScore.make(
        title: "Two voices", time: .common,
        staves: [
            .init(.treble, nil, "E5/4 D5/4 C5/2 | G5/8 F5/8 E5/8 D5/8 C5/2 | E5/2. D5/4 | C5/1",
                  "C4/2 D5/4 E4/4 | E4/4 r/4 G4/2 | G4/4 A4/4 B4/2 | E4/2 F4/2"),
            .init(.bass, nil, "C3/1 | C3/2 G2/2 | C3/2 G2/2 | C3/1", "x/1 | x/1 | x/1 | G2/2 C2/2"),
        ])

    @Test("g) Two-voice writing")
    func twoVoiceSetting() throws {
        var o = LayoutOptions()
        o.width = 820
        _ = try Self.write("g-two-voices", NotationLayout.layout(score: Self.twoVoices, options: o))
    }

    // (h) Dark color scheme with highlights.
    @Test("h) Dark theme with highlights")
    func darkWithHighlights() throws {
        var o = LayoutOptions()
        o.width = 760
        let score = Self.grandStaff
        let layout = NotationLayout.layout(score: score, options: o)
        let rh = score.staves[0].voices[0].events.map(\.id)
        let lh = score.staves[1].voices[0].events.map(\.id)
        var hl: [Int: HighlightRole] = [:]
        hl[rh[0]] = .correct
        hl[rh[1]] = .correct
        hl[rh[2]] = .wrong
        hl[rh[3]] = .current
        hl[lh[1]] = .current
        hl[rh[4]] = .next
        for id in lh.dropFirst(4) { hl[id] = .dimmed }
        var notes: [NoteKey: HighlightRole] = [:]
        if let ev = score.staves[1].voices[0].events.first, let n = ev.notes.last {
            notes[NoteKey(eventID: ev.id, pitch: n.pitch)] = .wrong
        }
        _ = try Self.write("h-dark-highlights", layout, style: .dark, highlights: hl, noteHighlights: notes)
    }

    // (i) Mixed: pickup, key change, repetition, dynamics, chords with accidentals and ties, wide, long
    // beams, second voice with pauses.
    static let mixed: Score = {
        var s = TestScore.make(
            title: "Mixed example", time: TimeSignature(3, 4), key: KeySignature(fifths: -1), pickup: Fraction(1, 4),
            staves: [
                .init(.treble, nil, "!mpC5/8 D5/8 | {F}F5/4. E5/8 D5/8 C5/8 | {Bb}Bb4+D5/2~ Bb4+D5/8 C#5/8 | "
                      + "{C7}C4/8 G4/8 E5/8 C6/8 Bb5/8 G5/8 | {F}A5/16 G5/16 F5/16 E5/16 F5/4 r/4 | "
                      + "!fF4+A4+C5+F5/2.",
                      "x/4 | A4/2 r/4 | F4/4 r/4 E4/4 | E4/2. | r/4 C5/4 Bb4/4 | x/2."),
                .init(.bass, nil, "r/4 | !pF2/4 C3+F3+A3/4 C3+F3+A3/4 | Bb2/4 D3+F3/4 D3+F3/4 | "
                      + "C3/4 E3+G3+Bb3/4 G4/8 E4/8 | F3/4 A3/4 C4/4 | F2+C3/2."),
            ])
        s.measures[2].barlineEnd = .repeatStart
        s.measures[4].barlineEnd = .repeatEnd
        // Left hand switches to measure 4 (index 3) from beat 3 into the violin clef and back.
        let m3 = s.measures[3].offset
        s.staves[1].clefs.append(ClefChange(offset: m3 + Fraction(1, 2), clef: .treble))
        s.staves[1].clefs.append(ClefChange(offset: s.measures[4].offset, clef: .bass))
        return s
    }()

    @Test("i) Mixed example")
    func mixedFeatures() throws {
        var o = LayoutOptions()
        o.width = 900
        o.measureNumbers = .everyMeasure
        _ = try Self.write("i-mixed", NotationLayout.layout(score: Self.mixed, options: o))
        o.width = 520
        _ = try Self.write("i2-mixed-narrow", NotationLayout.layout(score: Self.mixed, options: o))
    }

    // (j) Time signatures and special cases: 2/2, 5/4, 12/8, 3/8, double sharp/flat, 32nd notes,
    // sixteenth-note triplets, quintuplet, a tie across the line break.
    static let oddMeters: Score = {
        var s = TestScore.make(
            title: "Time signatures and special cases", time: TimeSignature(2, 2),
            timeChanges: [1: TimeSignature(5, 4), 2: TimeSignature(12, 8), 3: TimeSignature(3, 8), 4: .common],
            staves: [.init(.treble, nil,
                           "C5/4 D5/4 E5/8 F5/8 G5/8 A5/8 | C5/4 D5/4 E5/4 F5/8 G5/8 A5/4 | "
                           + "C5/8 D5/8 E5/8 F5/4. G5/8 A5/8 B5/8 C6/4. | F##4/16 G4/16 Abb4/8 Bbb4/8 | "
                           + "C5/32 D5/32 E5/32 F5/32 G5/8 A4/16t B4/16t C5/16t D5/8 G4/16 A4/16 B4/16 C5/16 E5/4~ | "
                           + "E5/2 r/2")])
        // The four sixteenths on beat 3 of measure 5 (index 4) become the quintet (G A H C D).
        let m = s.measures[4].offset + Fraction(1, 2)
        var events = s.staves[0].voices[0].events
        if let first = events.firstIndex(where: { $0.offset == m }), first + 3 < events.count {
            let quint = NoteValue(.sixteenth, tuplet: Tuplet(actual: 5, normal: 4))
            var extra = events[first + 3]
            extra.id = 9000
            extra.notes = [NoteHead(SpelledPitch(.d, octave: 5))]
            events.insert(extra, at: first + 4)
            for k in 0..<5 {
                events[first + k].value = quint
                events[first + k].offset = m + quint.duration * k
            }
        }
        s.staves[0].voices[0].events = events
        return s
    }()

    @Test("j) Time signatures and special cases")
    func oddMetersAndSpecialCases() throws {
        var o = LayoutOptions()
        o.width = 820
        o.measureNumbers = .everyMeasure
        let layout = NotationLayout.layout(score: Self.oddMeters, options: o)
        #expect(layout.systems.count >= 2)
        _ = try Self.write("j-time-signatures-special-cases", layout)
    }

    // PDF page as an image (page layout, title, page numbers).
    @Test("PDF page as an image")
    func pdfPage() throws {
        var long = Self.cPosition
        long.title = "Long Piece"
        let events = long.staves[0].voices[0].events
        let span = long.duration
        var all = events
        var measures = long.measures
        for rep in 1..<12 {
            let shift = span * rep
            all += events.map { var e = $0; e.id += 1000 * rep; e.offset += shift; return e }
            measures += long.measures.map {
                var m = $0; m.offset += shift; m.number += long.measures.count * rep; return m
            }
        }
        long.staves[0].voices[0].events = all
        long.measures = measures
        var o = LayoutOptions.pdf
        o.staffSpace = 7
        let layout = NotationLayout.layout(score: long, options: o)
        #expect(layout.pages.count >= 2)
        _ = try Self.write("pdf-page-1", layout, style: .print, page: 0)
        _ = try Self.write("pdf-page-2", layout, style: .print, page: 1)
    }
}
