import CoreGraphics
import Foundation
import MusicCore
import Testing
@testable import Notation

/// Reads a pixel of a bitmap context (row 0 = top image edge).
private struct Pixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        self.width = width
        self.height = height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        bytes = buffer
    }

    /// Color at the document point (point coordinates, y downward) at scale `scale`.
    func color(at p: CGPoint, scale: CGFloat) -> (r: Int, g: Int, b: Int) {
        let x = min(width - 1, max(0, Int(p.x * scale)))
        let y = min(height - 1, max(0, Int(p.y * scale)))
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }
}

private func close(_ c: (r: Int, g: Int, b: Int), _ n: NotationColor, tolerance: Int = 40) -> Bool {
    abs(c.r - Int(n.red * 255)) + abs(c.g - Int(n.green * 255)) + abs(c.b - Int(n.blue * 255)) <= tolerance
}

@Suite("Renderer and PDF")
struct RendererTests {
    static let score = TestScore.make(staves: [.init(.treble, nil, "C5/4 E5/4 G5/4 C6/4"),
                                               .init(.bass, nil, "C3/1")])

    @Test func noteheadIsDrawnAtItsLayoutPositionWithHighlightColor() throws {
        let layout = NotationLayout.layout(score: Self.score)
        let ids = layout.eventIDs(Self.score)
        let style = NotationStyle.light
        let image = try #require(NotationRenderer.image(layout, scale: 2, style: style,
                                                        highlights: [ids[1]: .wrong, ids[2]: .correct]))
        let px = try #require(Pixels(image))
        let e5 = try #require(layout.notePlacements[NoteKey(eventID: ids[1], pitch: SpelledPitch(.e, octave: 5))])
        let g5 = try #require(layout.notePlacements[NoteKey(eventID: ids[2], pitch: SpelledPitch(.g, octave: 5))])
        let c5 = try #require(layout.notePlacements[NoteKey(eventID: ids[0], pitch: SpelledPitch(.c, octave: 5))])
        #expect(close(px.color(at: e5.center, scale: 2), style.wrong))
        #expect(close(px.color(at: g5.center, scale: 2), style.correct))
        #expect(close(px.color(at: c5.center, scale: 2), style.ink))
        // Nothing is drawn between two note systems.
        let sys = layout.systems[0]
        let gap = CGPoint(x: sys.staffFrames[0].midX + 3, y: (sys.staffFrames[0].maxY + sys.staffFrames[1].minY) / 2)
        #expect(close(px.color(at: gap, scale: 2), style.background ?? .white))
    }

    @Test func noteHighlightWinsOverEventHighlight() throws {
        let score = TestScore.treble("C4+E4+G4/1")
        let layout = NotationLayout.layout(score: score)
        let id = layout.eventIDs(score)[0]
        let e4 = NoteKey(eventID: id, pitch: SpelledPitch(.e, octave: 4))
        let g4 = NoteKey(eventID: id, pitch: SpelledPitch(.g, octave: 4))
        let style = NotationStyle.light
        let image = try #require(NotationRenderer.image(layout, scale: 3, style: style, highlights: [id: .correct],
                                                        noteHighlights: [e4: .wrong]))
        let px = try #require(Pixels(image))
        // The entire note is hollow: look at the edge of the head (to the left of the center).
        func rim(_ key: NoteKey) throws -> CGPoint {
            let n = try #require(layout.notePlacements[key])
            let el = try #require(layout.elements(role: .notehead).first { $0.note == key })
            return CGPoint(x: el.bounds.minX + 0.12 * layout.staffSpace, y: n.center.y)
        }
        #expect(close(px.color(at: try rim(e4), scale: 3), style.wrong, tolerance: 90))
        #expect(close(px.color(at: try rim(g4), scale: 3), style.correct, tolerance: 90))
    }

    @Test func flippedAndUnflippedContextsProduceTheSameImage() throws {
        let layout = NotationLayout.layout(score: Self.score)
        let w = Int(layout.size.width), h = Int(layout.size.height)
        func render(flipped: Bool) throws -> [UInt8] {
            var buffer = [UInt8](repeating: 0, count: w * h * 4)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            buffer.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                if flipped {
                    // Like a mirrored NSView: origin in the top left corner.
                    ctx.translateBy(x: 0, y: CGFloat(h))
                    ctx.scaleBy(x: 1, y: -1)
                    NotationRenderer.draw(layout, in: ctx, yAxis: .down)
                } else {
                    NotationRenderer.draw(layout, in: ctx, yAxis: .up)
                }
            }
            return buffer
        }
        let a = try render(flipped: true)
        let b = try render(flipped: false)
        var differing = 0
        for i in stride(from: 0, to: a.count, by: 4) where abs(Int(a[i]) - Int(b[i])) > 60 { differing += 1 }
        #expect(Double(differing) / Double(w * h) < 0.002)
    }

    @Test func visibleRectSkipsElementsOutside() throws {
        var o = LayoutOptions()
        o.measuresPerSystem = 1
        let score = TestScore.treble("C5/4 r/2. | D5/4 r/2. | E5/4 r/2. | F5/4 r/2.")
        let layout = NotationLayout.layout(score: score, options: o)
        #expect(layout.systems.count == 4)
        let firstOnly = layout.systems[0].frame
        let w = Int(layout.size.width), h = Int(layout.size.height)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NotationRenderer.draw(layout, in: ctx, style: .light, yAxis: .up, visibleRect: firstOnly)
        let image = try #require(ctx.makeImage())
        let px = try #require(Pixels(image))
        let last = try #require(layout.notePlacements.values.first { $0.systemIndex == 3 })
        let first = try #require(layout.notePlacements.values.first { $0.systemIndex == 0 })
        #expect(close(px.color(at: first.center, scale: 1), NotationStyle.light.ink, tolerance: 120))
        // Not drawn outside (transparent = 0).
        #expect(px.color(at: last.center, scale: 1) == (0, 0, 0))
    }

    @Test func styleColorsResolveByRoleAndHand() {
        let style = NotationStyle.light
        let head = LayoutElement(shape: .polygon([]), role: .notehead, bounds: .zero, eventID: 1, hand: .left)
        #expect(NotationRenderer.resolveColor(head, role: nil, style: style, colorByHand: true) == style.leftHand)
        #expect(NotationRenderer.resolveColor(head, role: nil, style: style, colorByHand: false) == style.ink)
        #expect(NotationRenderer.resolveColor(head, role: .current, style: style, colorByHand: true) == style.current)
        // "Next" keeps the hand color with hand paints (brass looked like the left hand).
        #expect(NotationRenderer.resolveColor(head, role: .next, style: style, colorByHand: true) == style.leftHand)
        #expect(NotationRenderer.resolveColor(head, role: .next, style: style, colorByHand: false) == style.next)
        let dimmed = NotationRenderer.resolveColor(head, role: .dimmed, style: style, colorByHand: false)
        #expect(dimmed.alpha < 0.5)
        let line = LayoutElement(shape: .polygon([]), role: .staffLine, bounds: .zero)
        #expect(NotationRenderer.resolveColor(line, role: nil, style: .dark, colorByHand: true) == NotationStyle.dark.staffLines)
        // Common elements (bars) only if all the involved events are marked the same way.
        let beam = LayoutElement(shape: .polygon([]), role: .beam, bounds: .zero, eventID: 1, relatedEventIDs: [1, 2])
        #expect(NotationRenderer.highlightRole(of: beam, highlights: [1: .correct], noteHighlights: [:]) == nil)
        #expect(NotationRenderer.highlightRole(of: beam, highlights: [1: .correct, 2: .correct], noteHighlights: [:]) == .correct)
    }

    @Test func pdfExportProducesA4Pages() throws {
        let data = try PDFExporter.export(score: SnapshotTests.cPosition)
        #expect(data.count > 1000)
        #expect(data.prefix(4) == Data("%PDF".utf8))
        let provider = try #require(CGDataProvider(data: data as CFData))
        let doc = try #require(CGPDFDocument(provider))
        #expect(doc.numberOfPages == 1)
        let page = try #require(doc.page(at: 1))
        let box = page.getBoxRect(.mediaBox)
        #expect(abs(box.width - 595.276) < 0.5 && abs(box.height - 841.89) < 0.5)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pianostride-test-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try PDFExporter.export(score: SnapshotTests.grandStaff, to: url)
        let written = try Data(contentsOf: url)
        #expect(written.count > 1000)
        #expect(written.prefix(4) == Data("%PDF".utf8))

        let bad = URL(fileURLWithPath: "/does/not/exist/folder/x.pdf")
        #expect(throws: NotationError.self) { try PDFExporter.export(score: SnapshotTests.grandStaff, to: bad) }
    }

    @Test func pdfHasOnePagePerLayoutPage() throws {
        let long = TestScore.treble(Array(repeating: "C5/4 D5/4 E5/4 F5/4 |", count: 80).joined(separator: " "))
        let layout = NotationLayout.layout(score: long, options: .pdf)
        #expect(layout.pages.count >= 2)
        let data = try PDFExporter.export(layout: layout, title: "Long")
        let provider = try #require(CGDataProvider(data: data as CFData))
        let doc = try #require(CGPDFDocument(provider))
        #expect(doc.numberOfPages == layout.pages.count)
        // Each page has systems that are located within the page; page numbers from two pages.
        for page in layout.pages {
            #expect(!page.systemIndices.isEmpty)
            for s in page.systemIndices { #expect(page.frame.contains(layout.systems[s].frame)) }
            #expect(page.elements.contains { $0.role == .pageNumber })
        }
    }

    @Test func emptyLayoutCannotBeExported() {
        let empty = LayoutResult(options: .pdf, font: .bravura, staffSpace: 6, size: .zero, pages: [], systems: [],
                                 eventPlacements: [:], notePlacements: [:])
        #expect(throws: NotationError.emptyLayout) { try PDFExporter.export(layout: empty) }
        #expect(NotationRenderer.image(empty) == nil)
    }
}
