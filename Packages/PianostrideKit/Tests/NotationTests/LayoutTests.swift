import CoreGraphics
import Foundation
import MusicCore
import Testing
@testable import Notation

private func p(_ s: String) -> SpelledPitch {
    guard let pitch = SpelledPitch(s) else { fatalError("Invalid test pitch \(s)") }
    return pitch
}

private func accidentalGlyphs(_ layout: LayoutResult, event id: Int) -> [SMuFLGlyph] {
    layout.elements(role: .accidental, event: id).compactMap {
        if case let .glyph(g, _, _, _) = $0.shape { return g }
        return nil
    }
}

/// Number of beam groups (main beams; sub-beams belong to the same group).
private func beamGroups(_ layout: LayoutResult) -> Set<[Int]> {
    Set(layout.elements(role: .beam).map(\.relatedEventIDs))
}

@Suite("Font and SMuFL metadata")
struct FontTests {
    @Test func bravuraLoadsFromBundle() throws {
        let font = try MusicFont.loadBravura()
        #expect(font.isAvailable)
        #expect(font.loadError == nil)
        #expect(font.metadata.fontName == "Bravura")
        #expect(font.engraving.stemThickness == 0.12)
        #expect(font.engraving.staffLineThickness == 0.13)
        #expect(font.engraving.beamThickness == 0.5)
        #expect(font.engraving.legerLineExtension == 0.4)
        let up = try #require(font.anchor("stemUpSE", of: .noteheadBlack))
        let down = try #require(font.anchor("stemDownNW", of: .noteheadBlack))
        #expect(up.x > 1 && up.y > 0)
        #expect(down.x == 0 && down.y < 0)
        #expect(MusicFont.bravura.loadError == nil)
    }

    /// Every row of the code point table must match the font: The glyph frame according to the font matches
    /// the frame in the metadata (detects typos in the code point).
    @Test func codepointsMatchMetadata() throws {
        let font = try MusicFont.loadBravura()
        for g in SMuFLGlyph.allCases {
            let meta = try #require(font.metadata.glyphs[g], "Metadata missing for \(g)")
            let box = try #require(font.fontBoundingBox(g), "Glyph \(g) is missing from the font")
            #expect(abs(box.minX - meta.southWest.x) < 0.05, "\(g): left \(box.minX) ≠ \(meta.southWest.x)")
            #expect(abs(box.maxX - meta.northEast.x) < 0.05, "\(g): right \(box.maxX) ≠ \(meta.northEast.x)")
            #expect(abs(box.minY - meta.southWest.y) < 0.05, "\(g): bottom \(box.minY) ≠ \(meta.southWest.y)")
            #expect(abs(box.maxY - meta.northEast.y) < 0.05, "\(g): top \(box.maxY) ≠ \(meta.northEast.y)")
            #expect(font.path(for: g) != nil)
        }
    }

    @Test func invalidMetadataThrowsReadableError() {
        #expect(throws: NotationError.self) { try SMuFLMetadata(data: Data("[1,2]".utf8)) }
        #expect(throws: NotationError.metadataInvalid("Required field “fontName” is missing")) {
            try SMuFLMetadata(data: Data("{}".utf8))
        }
        let missing = URL(fileURLWithPath: "/does/not/exist/meta.json")
        #expect(throws: NotationError.resourceMissing("meta.json")) {
            try MusicFont(fontURL: missing, metadataURL: missing)
        }
        #expect(NotationError.emptyLayout.errorDescription?.contains("nothing to draw") == true)
    }
}

@Suite("Engraving: pitch, ledger lines, accidentals")
struct PitchLayoutTests {
    @Test func middleCInTrebleHasExactlyOneLedgerLine() {
        let score = TestScore.treble("C4/4 E4/4 A3/4 C6/4")
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        #expect(layout.elements(role: .ledgerLine, event: ids[0]).count == 1)
        #expect(layout.notePlacements[NoteKey(eventID: ids[0], pitch: p("C4"))]?.ledgerLines == 1)
        #expect(layout.notePlacements[NoteKey(eventID: ids[0], pitch: p("C4"))]?.staffPosition == -2)
        #expect(layout.elements(role: .ledgerLine, event: ids[1]).isEmpty)
        #expect(layout.elements(role: .ledgerLine, event: ids[2]).count == 2)
        #expect(layout.elements(role: .ledgerLine, event: ids[3]).count == 2)
    }

    @Test func middleCInBassHasOneLedgerLineAbove() throws {
        let score = TestScore.make(staves: [.init(.bass, nil, "C4/4 E2/4 C2/4 G2/4")])
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        let staff = try #require(layout.systems.first?.staffFrames.first)
        let c4 = layout.elements(role: .ledgerLine, event: ids[0])
        #expect(c4.count == 1)
        #expect(c4.allSatisfy { $0.bounds.maxY < staff.minY })
        #expect(layout.elements(role: .ledgerLine, event: ids[1]).count == 1)
        #expect(layout.elements(role: .ledgerLine, event: ids[2]).count == 2)
        #expect(layout.elements(role: .ledgerLine, event: ids[3]).isEmpty)
    }

    @Test func fSharpInGMajorHasNoAccidental() {
        let score = TestScore.treble("F#4/4 F#5/4 G4/2", key: KeySignature(fifths: 1))
        let layout = NotationLayout.layout(score: score)
        #expect(layout.elements(role: .accidental).isEmpty)
        #expect(layout.glyphs(.accidentalSharp).filter { $0.role == .keySignature }.count == 1)
    }

    @Test func accidentalsLastUntilBarlineAndNaturalCancels() {
        let score = TestScore.treble("F#4/4 F4/4 F#5/4 F5/4 | F#4/4 F#4/4 F4/2")
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        #expect(accidentalGlyphs(layout, event: ids[0]) == [.accidentalSharp])
        #expect(accidentalGlyphs(layout, event: ids[1]) == [.accidentalNatural])
        // Different octave: its own accidental.
        #expect(accidentalGlyphs(layout, event: ids[2]) == [.accidentalSharp])
        #expect(accidentalGlyphs(layout, event: ids[3]) == [.accidentalNatural])
        // New measure: Cross again, then it applies until the end of the measure.
        #expect(accidentalGlyphs(layout, event: ids[4]) == [.accidentalSharp])
        #expect(accidentalGlyphs(layout, event: ids[5]).isEmpty)
        #expect(accidentalGlyphs(layout, event: ids[6]) == [.accidentalNatural])
    }

    @Test func keyAlterationsAndCautionaryAccidentals() {
        // E-flat: E♭ needs a resolution sign, E after that again b; the forced leading tone remains.
        let score = TestScore.treble("E4/4 Eb4/4 Ab4/4 ^Ab4/4", key: KeySignature(fifths: -3))
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        #expect(accidentalGlyphs(layout, event: ids[0]) == [.accidentalNatural])
        #expect(accidentalGlyphs(layout, event: ids[1]) == [.accidentalFlat])
        #expect(accidentalGlyphs(layout, event: ids[2]).isEmpty)
        #expect(accidentalGlyphs(layout, event: ids[3]) == [.accidentalFlat])
    }

    @Test func tiedNoteAcrossBarlineHasNoAccidental() {
        let score = TestScore.treble("C4/2 F#4/2~ | F#4/2 F#4/2")
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        #expect(accidentalGlyphs(layout, event: ids[1]) == [.accidentalSharp])
        #expect(accidentalGlyphs(layout, event: ids[2]).isEmpty)
        // The transferred note does not determine the condition: the following Fis needs its cross.
        #expect(accidentalGlyphs(layout, event: ids[3]) == [.accidentalSharp])
    }

    @Test func accidentalsDoNotOverlapNoteheads() {
        let score = TestScore.treble("C#4+E4+G#4/2 Bb4+Db5+F5/2")
        let layout = NotationLayout.layout(score: score)
        let heads = layout.elements(role: .notehead)
        for acc in layout.elements(role: .accidental) {
            for h in heads where h.eventID == acc.eventID {
                #expect(acc.bounds.maxX <= h.bounds.minX + 0.01, "Accidental touches the notehead")
            }
            for other in layout.elements(role: .accidental) where other.eventID == acc.eventID && other.note != acc.note {
                #expect(!acc.bounds.insetBy(dx: 0.3, dy: 0.3).intersects(other.bounds.insetBy(dx: 0.3, dy: 0.3)),
                        "Accidentals overlap")
            }
        }
    }

    @Test func secondInChordIsDisplaced() throws {
        let score = TestScore.treble("C4+D4/4 F4+G4+A4/4 r/2")
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        let c = try #require(layout.notePlacements[NoteKey(eventID: ids[0], pitch: p("C4"))])
        let d = try #require(layout.notePlacements[NoteKey(eventID: ids[0], pitch: p("D4"))])
        #expect(d.center.x > c.center.x + layout.staffSpace * 0.8)
        let f = try #require(layout.notePlacements[NoteKey(eventID: ids[1], pitch: p("F4"))])
        let g = try #require(layout.notePlacements[NoteKey(eventID: ids[1], pitch: p("G4"))])
        let a = try #require(layout.notePlacements[NoteKey(eventID: ids[1], pitch: p("A4"))])
        #expect(f.center.x == a.center.x)
        #expect(g.center.x > f.center.x)
    }

    @Test func germanNoteNamesBelowNotes() {
        var o = LayoutOptions()
        o.noteNames = .belowNote
        let score = TestScore.treble("B4/4 Bb4/4 C#5/4 Eb5/4")
        let layout = NotationLayout.layout(score: score, options: o)
        let names = layout.elements(role: .noteName).compactMap { e -> String? in
            if case let .text(s, _, _, _) = e.shape { return s }
            return nil
        }
        #expect(names.sorted() == ["B", "B♭", "C♯", "E♭"])  // see docs/GLOSSARY.md
        let staffBottom = layout.systems[0].staffFrames[0].maxY
        #expect(layout.elements(role: .noteName).allSatisfy { $0.bounds.minY > staffBottom })
        o.noteNames = .inNotehead
        let inHead = NotationLayout.layout(score: score, options: o)
        let filled = inHead.elements(role: .noteName).filter(\.inverted)
        #expect(filled.count == 4)
    }
}

@Suite("Engraving: rhythm, stems, beams")
struct RhythmLayoutTests {
    @Test func fourEighthsIn44GetOneBeam() {
        let layout = NotationLayout.layout(score: TestScore.treble("C5/8 D5/8 E5/8 F5/8 G4/2"))
        #expect(beamGroups(layout).count == 1)
        #expect(beamGroups(layout).first?.count == 4)
        #expect(layout.elements(role: .flag).isEmpty)
    }

    @Test func eightEighthsIn44GetTwoBeams() {
        let layout = NotationLayout.layout(score: TestScore.treble("C5/8 D5/8 E5/8 F5/8 G5/8 A5/8 B5/8 C6/8"))
        #expect(beamGroups(layout).count == 2)
        #expect(beamGroups(layout).allSatisfy { $0.count == 4 })
    }

    @Test func beamingFollowsBeats() {
        let threeFour = NotationLayout.layout(score: TestScore.treble("C5/8 D5/8 E5/8 F5/8 G5/8 A5/8",
                                                                      time: TimeSignature(3, 4)))
        #expect(beamGroups(threeFour).count == 3)
        let sixEight = NotationLayout.layout(score: TestScore.treble("C5/8 D5/8 E5/8 F5/8 G5/8 A5/8",
                                                                     time: TimeSignature(6, 8)))
        #expect(beamGroups(sixEight).count == 2)
        #expect(beamGroups(sixEight).allSatisfy { $0.count == 3 })
        let twoFour = NotationLayout.layout(score: TestScore.treble("C5/8 D5/8 E5/8 F5/8", time: TimeSignature(2, 4)))
        #expect(beamGroups(twoFour).count == 2)
        // The pause interrupts the beam; individual eighths get a flag.
        let rest = NotationLayout.layout(score: TestScore.treble("C5/8 r/8 E5/8 F5/8 G4/2"))
        #expect(beamGroups(rest).count == 1)
        #expect(rest.elements(role: .flag).count == 1)
        // Sixteenth: two beam levels, one group.
        let sixteenths = NotationLayout.layout(score: TestScore.treble("C5/16 D5/16 E5/16 F5/16 G4/2."))
        #expect(beamGroups(sixteenths).count == 1)
        #expect(sixteenths.elements(role: .beam).count == 2)
    }

    @Test func stemDirectionFollowsMiddleLine() {
        let score = TestScore.treble("A4/4 B4/4 C4+G5/4 D5+E4/4")
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        #expect(layout.eventPlacements[ids[0]]?.stemUp == true)
        #expect(layout.eventPlacements[ids[1]]?.stemUp == false)
        #expect(layout.eventPlacements[ids[2]]?.stemUp == true)
        #expect(layout.eventPlacements[ids[3]]?.stemUp == true)
    }

    @Test func twoVoicesStemUpAndDown() {
        let score = TestScore.make(staves: [.init(.treble, nil, "E4/4 F4/4 G4/2", "C4/2 D5/2")])
        let layout = NotationLayout.layout(score: score)
        for id in layout.eventIDs(score, voice: 0) { #expect(layout.eventPlacements[id]?.stemUp == true) }
        for id in layout.eventIDs(score, voice: 1) { #expect(layout.eventPlacements[id]?.stemUp == false) }
    }

    @Test func stemLengthIsThreeAndAHalfSpacesOrReachesMiddleLine() throws {
        let score = TestScore.treble("E4/4 C6/4 A3/4 G4/4")
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        let sp = layout.staffSpace
        let staff = try #require(layout.systems.first?.staffFrames.first)
        let middle = staff.midY
        func stem(_ id: Int) throws -> LayoutElement { try #require(layout.elements(role: .stem, event: id).first) }
        // E4, stem up: 3.5 spaces above the center of the head.
        let e4 = try #require(layout.notePlacements[NoteKey(eventID: ids[0], pitch: p("E4"))])
        #expect(abs(e4.center.y - (try stem(ids[0])).bounds.minY - 3.5 * sp) < 0.01)
        // C6 (two ledger lines), stem down to the midline.
        #expect(layout.eventPlacements[ids[1]]?.stemUp == false)
        #expect(abs((try stem(ids[1])).bounds.maxY - middle) < 0.01)
        // A3 (under the system), stem up to the midline.
        #expect(abs((try stem(ids[2])).bounds.minY - middle) < 0.01)
        // The stem begins at the note head (anchor stemUpSE): the right edge of the head and stem come
        // together.
        let head = try #require(layout.elements(role: .notehead, event: ids[3]).first)
        #expect(abs((try stem(ids[3])).bounds.maxX - head.bounds.maxX) < 0.05 * sp)
    }

    @Test func dotsSitInSpaces() throws {
        let score = TestScore.treble("C5/4. D5/8 E4/2.")
        let layout = NotationLayout.layout(score: score)
        let ids = layout.eventIDs(score)
        let sp = layout.staffSpace
        let staff = try #require(layout.systems.first?.staffFrames.first)
        let dots = layout.elements(role: .augmentationDot)
        #expect(layout.elements(role: .augmentationDot, event: ids[0]).count == 1)
        #expect(layout.elements(role: .augmentationDot, event: ids[2]).count == 1)
        for d in dots {
            // The midpoint of the point lies in an intermediate space: (y - upper line) / (sp/2) is odd.
            let half = Int(((d.bounds.midY - staff.minY) / (sp / 2)).rounded())
            #expect(half % 2 != 0, "Dot lies on a line")
        }
        let e4Dot = try #require(layout.elements(role: .augmentationDot, event: ids[2]).first)
        #expect(e4Dot.bounds.midY < staff.maxY, "The dot of a line note belongs in the space above")
    }

    @Test func tripletsGetNumberAndBracketWhenUnbeamed() {
        let beamed = NotationLayout.layout(score: TestScore.treble("C5/8t D5/8t E5/8t F5/4 G5/2"))
        #expect(beamed.elements(role: .tupletNumber).count == 1)
        #expect(beamed.elements(role: .tupletBracket).isEmpty)
        let quarters = NotationLayout.layout(score: TestScore.treble("C5/4t D5/4t E5/4t F5/2"))
        #expect(quarters.elements(role: .tupletNumber).count == 1)
        #expect(quarters.elements(role: .tupletBracket).count == 4)
        let withRest = NotationLayout.layout(score: TestScore.treble("C5/8t r/8t E5/8t F5/4 G5/2"))
        #expect(withRest.elements(role: .tupletBracket).count == 4)
    }

    @Test func wholeMeasureRestIsCentered() throws {
        let score = TestScore.make(time: TimeSignature(3, 4), staves: [.init(.treble, nil, "C5/2. | r/2.")])
        let layout = NotationLayout.layout(score: score)
        let restID = layout.eventIDs(score)[1]
        let rest = try #require(layout.elements(role: .rest, event: restID).first)
        if case let .glyph(g, _, _, _) = rest.shape { #expect(g == .restWhole) }
        let frame = try #require(layout.frame(ofMeasure: 1))
        #expect(abs(rest.bounds.midX - frame.midX) < layout.staffSpace * 1.2)
        // Depends on the fourth line.
        let staff = layout.systems[0].staffFrames[0]
        #expect(abs(rest.bounds.minY - (staff.minY + layout.staffSpace)) < 0.1 * layout.staffSpace)
    }

    @Test func tiesWithinAndAcrossSystems() {
        let within = NotationLayout.layout(score: TestScore.treble("C5/2~ C5/2"))
        #expect(within.elements(role: .tie).count == 1)
        var o = LayoutOptions()
        o.measuresPerSystem = 1
        let score = TestScore.treble("E4/2 C5/2~ | C5/1")
        let across = NotationLayout.layout(score: score, options: o)
        #expect(across.systems.count == 2)
        let ties = across.elements(role: .tie)
        #expect(ties.count == 2)
        #expect(Set(ties.compactMap { t in across.systems.firstIndex { $0.frame.intersects(t.bounds) } }).count == 2)
    }

    @Test func horizontalSpacingGrowsWithDuration() throws {
        let score = TestScore.treble("C5/16 C5/16 C5/8 C5/4 C5/2 | C5/1")
        var o = LayoutOptions()
        o.width = 3000
        o.justifyLastSystem = false
        let layout = NotationLayout.layout(score: score, options: o)
        let xs = layout.eventIDs(score).compactMap { layout.xPosition(ofEvent: $0) }
        #expect(xs.count == 6)
        let gaps = zip(xs.dropFirst(), xs).map { $0 - $1 }
        #expect(gaps[1] >= gaps[0] - 0.01)
        #expect(gaps[2] > gaps[1])
        #expect(gaps[3] > gaps[2])
        // Logarithmically: A quarter is not twice as wide as an eighth.
        #expect(gaps[3] < 2 * gaps[2])
    }
}

@Suite("Engraving: systems, line breaks, grand staff")
struct SystemLayoutTests {
    static let longMelody = TestScore.treble(Array(repeating: "C5/4 D5/4 E5/4 F5/4 |", count: 12).joined(separator: " "))

    @Test func lineBreaksAtNarrowWidth() throws {
        var narrow = LayoutOptions()
        narrow.width = 400
        let layout = NotationLayout.layout(score: Self.longMelody, options: narrow)
        #expect(layout.systems.count >= 3)
        var seen: [Int] = []
        for s in layout.systems {
            let r = try #require(s.measureRange)
            seen += Array(r)
            #expect(s.staffFrames[0].maxX <= narrow.width - narrow.margins.right + 0.5)
        }
        #expect(seen == Array(0..<12))
        for m in 0..<12 { #expect(layout.systemIndex(ofMeasure: m) != nil) }
        #expect(layout.systemIndex(ofMeasure: 0) == 0)
        #expect(layout.systemIndex(ofMeasure: 11) == layout.systems.count - 1)
        #expect(layout.systemIndex(ofMeasure: 99) == nil)

        var wide = LayoutOptions()
        wide.width = 4000
        #expect(NotationLayout.layout(score: Self.longMelody, options: wide).systems.count == 1)

        var fixed = LayoutOptions()
        fixed.measuresPerSystem = 4
        let f = NotationLayout.layout(score: Self.longMelody, options: fixed)
        #expect(f.systems.count == 3)
        #expect(f.systems.allSatisfy { $0.measures.count == 4 })
        // Systems lie beneath each other, without overlap.
        for (a, b) in zip(f.systems, f.systems.dropFirst()) { #expect(a.frame.maxY < b.frame.minY) }
    }

    @Test func grandStaffHasTwoStavesBraceAndConnectedBarlines() throws {
        let score = TestScore.make(staves: [.init(.treble, nil, "C5/1 | E5/1"), .init(.bass, nil, "C3/1 | G2/1")])
        let layout = NotationLayout.layout(score: score)
        let sys = try #require(layout.systems.first)
        #expect(sys.staffFrames.count == 2)
        #expect(sys.staffFrames[1].minY - sys.staffFrames[0].maxY >= 7 * layout.staffSpace - 0.01)
        #expect(layout.glyphs(.brace).count == layout.systems.count)
        #expect(layout.glyphs(.gClef).count == 1)
        #expect(layout.glyphs(.fClef).count == 1)
        let barlines = layout.elements(role: .barline)
        #expect(!barlines.isEmpty)
        for b in barlines {
            #expect(b.bounds.minY <= sys.staffFrames[0].minY && b.bounds.maxY >= sys.staffFrames[1].maxY)
        }
        // Final bar line at the end: thin + thick line.
        let last = try #require(sys.measures.last)
        #expect(barlines.filter { abs($0.bounds.maxX - last.endX) < 0.01 }.count == 1)
        #expect(barlines.filter { $0.bounds.maxX > last.endX - layout.staffSpace * 1.2 }.count == 2)
    }

    @Test func timeSignatureOnlyAtStartAndChangeKeyOnEverySystem() throws {
        var o = LayoutOptions()
        o.measuresPerSystem = 2
        let score = TestScore.make(time: .common, key: KeySignature(fifths: 2), timeChanges: [3: TimeSignature(3, 4)],
                                   staves: [.init(.treble, nil, "D5/1 | D5/1 | D5/1 | D5/2.")])
        let layout = NotationLayout.layout(score: score, options: o)
        #expect(layout.systems.count == 2)
        let ts0 = layout.systems[0].elements.filter { $0.role == .timeSignature }
        let ts1 = layout.systems[1].elements.filter { $0.role == .timeSignature }
        #expect(ts0.count == 2) // // "4" over "4"
        #expect(ts1.count == 2) // // "3" over "4" in the middle of the system
        let m3 = try #require(layout.systems[1].measures.first { $0.measureIndex == 3 })
        #expect(ts1.allSatisfy { $0.bounds.minX >= m3.startX })
        for s in layout.systems {
            #expect(s.elements.filter { $0.role == .keySignature }.count == 2)
            #expect(s.elements.filter { $0.role == .clef }.count == 1)
        }
    }

    @Test func changeAtSystemStartGetsCourtesySignatures() throws {
        var o = LayoutOptions()
        o.measuresPerSystem = 2
        let score = TestScore.make(time: .common, keyChanges: [2: KeySignature(fifths: -2)],
                                   timeChanges: [2: TimeSignature(3, 4)],
                                   staves: [.init(.treble, nil, "C5/1 | C5/1 | D5/2. | D5/2.")])
        let layout = NotationLayout.layout(score: score, options: o)
        #expect(layout.systems.count == 2)
        let s0 = layout.systems[0]
        let lastBar = try #require(s0.measures.last?.endX)
        // Warning behind the last bar line: "3/4" and two b.
        let courtesyTime = s0.elements.filter { $0.role == .timeSignature && $0.bounds.minX > lastBar }
        let courtesyKey = s0.elements.filter { $0.role == .keySignature && $0.bounds.minX > lastBar }
        #expect(courtesyTime.count == 2)
        #expect(courtesyKey.count == 2)
        // The note lines extend behind the warning line, the bar line remains in front of it.
        let staffRight = try #require(s0.staffFrames.first?.maxX)
        #expect(courtesyTime.allSatisfy { $0.bounds.maxX <= staffRight + 0.01 })
        #expect(s0.elements.filter { $0.role == .barline }.allSatisfy { $0.bounds.maxX <= lastBar + 0.01 })
        // The second system still starts with key and time signature.
        #expect(layout.systems[1].elements.filter { $0.role == .timeSignature }.count == 2)
        #expect(layout.systems[1].elements.filter { $0.role == .keySignature }.count == 2)
        // No warning without a change.
        let plain = NotationLayout.layout(score: TestScore.treble("C5/1 | C5/1 | C5/1"), options: o)
        let plainBar = try #require(plain.systems[0].measures.last?.endX)
        #expect(plain.systems[0].elements.allSatisfy { $0.role == .staffLine || $0.bounds.minX < plainBar })
    }

    @Test func pickupMeasureIsShorterAndNumberedZero() throws {
        let score = TestScore.make(pickup: Fraction(1, 4), staves: [.init(.treble, nil, "G4/4 | C5/4 D5/4 E5/4 F5/4 | G5/1")])
        var o = LayoutOptions()
        o.measureNumbers = .everyMeasure
        let layout = NotationLayout.layout(score: score, options: o)
        let slots = layout.systems[0].measures
        #expect(slots.count == 3)
        #expect(slots[0].number == 0)
        #expect(slots[0].duration == Fraction(1, 4))
        #expect(slots[0].endX - slots[0].startX < slots[1].endX - slots[1].startX)
        #expect(layout.eventPlacements[layout.eventIDs(score)[1]]?.measureIndex == 1)
    }

    @Test func emptyScoresDoNotCrash() {
        let empty = Score(title: "", measures: [], staves: [], tempos: [])
        let a = NotationLayout.layout(score: empty)
        #expect(a.systems.count == 1)
        #expect(a.hitTest(point: CGPoint(x: 100, y: 50)) == nil)
        #expect(a.offsetForX(system: 0, x: 200).map { $0 >= .zero && $0 < Fraction(1) } == true)
        let b = NotationLayout.layout(score: Score.empty(title: "Empty", measures: 6))
        #expect(b.systems.allSatisfy { $0.staffFrames.count == 2 })
        #expect(b.eventPlacements.isEmpty)
        #expect(!b.elements(role: .staffLine).isEmpty)
        // Invalid time signature (0 beats) and events outside of any measure.
        var odd = TestScore.treble("C5/4 D5/4")
        odd.measures[0].time = TimeSignature(0, 0)
        odd.staves[0].voices[0].events.append(VoiceEvent(id: 99, offset: Fraction(-1, 4), value: .quarter,
                                                         notes: [NoteHead(p("E5"))]))
        let c = NotationLayout.layout(score: odd)
        #expect(c.eventPlacements[99] != nil)
        let pdf = try? PDFExporter.export(score: empty)
        #expect(pdf != nil)
    }

    @Test func malformedValuesDoNotCrash() {
        let broken = [
            VoiceEvent(id: 1, offset: .zero, value: NoteValue(.quarter, tuplet: Tuplet(actual: 0, normal: 2)),
                       notes: [NoteHead(p("C5"))]),
            VoiceEvent(id: 2, offset: Fraction(1, 4), value: NoteValue(.eighth, dots: 99), notes: [NoteHead(p("D5"))]),
            VoiceEvent(id: 3, offset: Fraction(1, 2), value: .quarter,
                       notes: [NoteHead(SpelledPitch(.c, octave: 40), finger: 9)]),
            VoiceEvent(id: 4, offset: Fraction(3, 4), value: .quarter, notes: [NoteHead(SpelledPitch(.c, octave: -20))]),
        ]
        let score = Score(title: "Broken", measures: [], staves: [Staff(clef: .treble, hand: .right,
                                                                         voices: [Voice(events: broken)])], tempos: [])
        let layout = NotationLayout.layout(score: score)
        #expect(layout.eventPlacements.count == 4)
        #expect(layout.elements(role: .fingering).isEmpty)
        #expect(layout.elements(role: .ledgerLine).count < 100)
    }

    @Test func singleLineStaffDrawsOnlyTheMiddleLineAndNoClef() throws {
        var options = LayoutOptions.snippet
        options.singleLineStaff = true
        let single = NotationLayout.layoutSnippet(score: Self.longMelody, measures: 0..<2, options: options)
        let normal = NotationLayout.layoutSnippet(score: Self.longMelody, measures: 0..<2)
        let lines = single.systems.flatMap(\.elements).filter { $0.role == .staffLine }
        let normalCount = normal.systems.flatMap(\.elements).filter { $0.role == .staffLine }.count
        #expect(!lines.isEmpty && lines.count * 5 == normalCount)
        #expect(!single.systems.flatMap(\.elements).contains { $0.role == .clef })
        // One line lies in the middle of the (invisible) five-line system.
        let staff = try #require(single.systems.first?.staffFrames.first)
        #expect(abs(lines[0].bounds.midY - staff.midY) < 0.01)
    }

    @Test func snippetKeepsOriginalIndicesAndFitsContent() throws {
        let layout = NotationLayout.layoutSnippet(score: Self.longMelody, measures: 2..<4)
        let slots = layout.systems.flatMap(\.measures)
        #expect(slots.map(\.measureIndex) == [2, 3])
        #expect(layout.size.width <= LayoutOptions.snippet.width)
        let ids = Set(Self.longMelody.staves[0].voices[0].events.filter {
            $0.offset >= Fraction(2) && $0.offset < Fraction(4)
        }.map(\.id))
        #expect(Set(layout.eventPlacements.keys) == ids)
        #expect(layout.eventPlacements.values.allSatisfy { (2...3).contains($0.measureIndex) })
        #expect(layout.systemIndex(ofMeasure: 2) == 0)
        #expect(layout.systemIndex(ofMeasure: 0) == nil)
        // No underline in the cutout.
        #expect(layout.elements(role: .barline).allSatisfy { $0.bounds.width < layout.staffSpace * 0.3 })
    }
}

@Suite("Note Flash")
struct NoteFlashTests {
    @Test func singleNoteHasNoBarlinesOrTimeSignature() throws {
        let layout = NotationLayout.singleNote(pitch: p("F#5"), clef: .treble)
        #expect(layout.elements(role: .notehead).count == 1)
        #expect(layout.elements(role: .barline).isEmpty)
        #expect(layout.elements(role: .timeSignature).isEmpty)
        #expect(layout.elements(role: .keySignature).isEmpty)
        #expect(accidentalGlyphs(layout, event: NotationLayout.singleNoteEventID) == [.accidentalSharp])
        // The note is located in the middle between the key and the system end.
        let sys = try #require(layout.systems.first)
        let x = try #require(layout.xPosition(ofEvent: NotationLayout.singleNoteEventID))
        let staff = sys.staffFrames[0]
        #expect(abs(staff.maxX - (layout.size.width - LayoutOptions.noteFlash.margins.right)) < 1)
        #expect(x > staff.minX + staff.width * 0.4 && x < staff.maxX - staff.width * 0.15)
    }

    @Test func singleNoteWithKeyUsesKeySignature() {
        let layout = NotationLayout.singleNote(pitch: p("F#5"), clef: .treble, key: KeySignature(fifths: 1))
        #expect(layout.elements(role: .accidental).isEmpty)
        #expect(layout.elements(role: .keySignature).count == 1)
        let flat = NotationLayout.singleNote(pitch: p("F5"), clef: .treble, key: KeySignature(fifths: 1))
        #expect(accidentalGlyphs(flat, event: NotationLayout.singleNoteEventID) == [.accidentalNatural])
    }

    @Test func noteFlashCardsHaveStableGeometry() {
        let a = NotationLayout.singleNote(pitch: p("E4"), clef: .treble)
        let b = NotationLayout.singleNote(pitch: p("A5"), clef: .treble)
        let c = NotationLayout.singleNote(pitch: p("C4"), clef: .bass)
        #expect(a.size == b.size)
        #expect(a.systems[0].staffFrames == b.systems[0].staffFrames)
        #expect(a.systems[0].staffFrames[0].minY == c.systems[0].staffFrames[0].minY)
    }
}

@Suite("Queries: hit test, time, pitch")
struct QueryTests {
    static let score = TestScore.make(
        key: KeySignature(fifths: 1),
        staves: [.init(.treble, nil, "C5/4 E5+G5/4 F#4/8 G4/8 r/4 | B4/1"), .init(.bass, nil, "C3/2 G2/2 | G2/1")])

    @Test func hitTestFindsNoteheadAndEvent() throws {
        let layout = NotationLayout.layout(score: Self.score)
        let ids = layout.eventIDs(Self.score)
        let g5 = try #require(layout.notePlacements[NoteKey(eventID: ids[1], pitch: p("G5"))])
        let hit = try #require(layout.hitTest(point: g5.center))
        #expect(hit.eventID == ids[1])
        #expect(hit.note == NoteKey(eventID: ids[1], pitch: p("G5")))
        #expect(hit.staffIndex == 0 && hit.measureIndex == 0)
        let e5 = try #require(layout.notePlacements[NoteKey(eventID: ids[1], pitch: p("E5"))])
        #expect(layout.hitTest(point: e5.center)?.note?.pitch == p("E5"))
        // Stem center: Event without a head.
        let stem = try #require(layout.elements(role: .stem, event: ids[0]).first)
        let onStem = try #require(layout.hitTest(point: CGPoint(x: stem.bounds.midX, y: stem.bounds.midY)))
        #expect(onStem.eventID == ids[0])
        #expect(onStem.note == nil)
        // Bass note in the lower system.
        let bassID = layout.eventIDs(Self.score, staff: 1)[0]
        let c3 = try #require(layout.notePlacements[NoteKey(eventID: bassID, pitch: p("C3"))])
        #expect(layout.hitTest(point: c3.center)?.staffIndex == 1)
        // Pause.
        let rest = try #require(layout.eventPlacements[ids[4]])
        #expect(layout.hitTest(point: CGPoint(x: rest.x, y: rest.frame.midY))?.eventID == ids[4])
        // Far off.
        #expect(layout.hitTest(point: CGPoint(x: -500, y: -500)) == nil)
        #expect(layout.hitTest(point: CGPoint(x: g5.center.x, y: g5.center.y - 12 * layout.staffSpace)) == nil)
    }

    @Test func xPositionsIncreaseAndMapBackToOffsets() throws {
        let layout = NotationLayout.layout(score: Self.score)
        let ids = layout.eventIDs(Self.score)
        let xs = ids.compactMap { layout.xPosition(ofEvent: $0) }
        #expect(xs.count == ids.count)
        #expect(zip(xs, xs.dropFirst()).allSatisfy { $0 < $1 })
        for ev in Self.score.staves[0].voices[0].events {
            let x = try #require(layout.xPosition(ofEvent: ev.id))
            #expect(layout.offsetForX(system: 0, x: x) == ev.offset)
        }
        // Between two columns: rounded to the grid, within the measure.
        let between = (xs[2] + xs[3]) / 2
        let t = try #require(layout.offsetForX(system: 0, x: between))
        #expect(t >= Fraction(1, 2) && t <= Fraction(5, 8))
        let slot = layout.systems[0].measures[0]
        #expect(layout.offsetForX(system: 0, x: slot.startX + 1) == .zero)
        let nearEnd = try #require(layout.offsetForX(system: 0, x: slot.endX - 1))
        #expect(nearEnd < Fraction(1))
        #expect(layout.offsetForX(system: 9, x: 10) == nil)
        // The cursor follows the columns.
        let cursor = try #require(layout.cursor(at: Fraction(1, 4)))
        #expect(abs(cursor.x - xs[1]) < 0.01)
        #expect(cursor.bottom > cursor.top)
    }

    @Test func staffPositionForYGivesPitchInClefAndKey() throws {
        let layout = NotationLayout.layout(score: Self.score)
        let sys = layout.systems[0]
        let treble = sys.staffFrames[0]
        let sp = layout.staffSpace
        let bottomLine = try #require(layout.staffPosition(forY: treble.maxY))
        #expect(bottomLine.position == 0)
        #expect(bottomLine.naturalPitch == p("E4"))
        let fLine = try #require(layout.staffPosition(forY: treble.minY))
        #expect(fLine.naturalPitch == p("F5"))
        #expect(fLine.pitchInKey == p("F#5"))
        let c4 = try #require(layout.staffPosition(forY: treble.maxY + sp + 0.3))
        #expect(c4.naturalPitch == p("C4"))
        #expect(c4.position == -2)
        let bass = sys.staffFrames[1]
        let g2 = try #require(layout.staffPosition(forY: bass.maxY))
        #expect(g2.staffIndex == 1)
        #expect(g2.clef == .bass)
        #expect(g2.naturalPitch == p("G2"))
        let a3 = try #require(layout.staffPosition(forY: bass.minY))
        #expect(a3.naturalPitch == p("A3"))
    }
}
