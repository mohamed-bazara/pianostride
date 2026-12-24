import CoreGraphics
import Foundation
import ImageIO

/// Draws a `LayoutResult` into any `CGContext` (View, Bitmap, PDF).
///
/// The renderer does no layout: it iterates over the finished list of glyphs, picks the color per element
/// (highlight → hand color → ink) and fills outlines. That is why changing the current note at 120 Hz only
/// costs a redraw, not a new layout.
public enum NotationRenderer {
    /// - Parameters:
    ///   - page: Draw page (origin = corner of the page); `nil` = entire document in document coordinates
    ///     (screen).
    ///   - Highlights: Role per `VoiceEvent.id` (colors head, stem, accidentals ...).
    ///   - noteHighlights: Role per note head; has priority over `highlights` (e.g., a wrong chord tone).
    ///   - yAxis: Direction of the y-axis of the context; internally mirrored with `.up`.
    ///   - visibleRect: draw only elements in this rectangle (document or page coordinates).
    public static func draw(_ layout: LayoutResult, page: Int? = nil, in ctx: CGContext,
                            style: NotationStyle = .light, highlights: [Int: HighlightRole] = [:],
                            noteHighlights: [NoteKey: HighlightRole] = [:], yAxis: YAxisDirection = .down,
                            visibleRect: CGRect? = nil) {
        let frame: CGRect
        if let page {
            guard layout.pages.indices.contains(page) else { return }
            frame = layout.pages[page].frame
        } else {
            frame = CGRect(origin: .zero, size: layout.size)
        }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if yAxis == .up {
            ctx.translateBy(x: 0, y: frame.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.translateBy(x: -frame.minX, y: -frame.minY)
        let visible = visibleRect.map { $0.offsetBy(dx: frame.minX, dy: frame.minY) }

        if let bg = style.background {
            ctx.setFillColor(bg.cgColor)
            ctx.fill(visible ?? frame)
        }

        if let cb = style.currentBackground {
            ctx.setFillColor(cb.cgColor)
            for (id, role) in highlights where role == .current {
                guard let p = layout.eventPlacements[id], page == nil || p.pageIndex == page else { continue }
                let r = p.frame.insetBy(dx: -0.2 * layout.staffSpace, dy: -0.4 * layout.staffSpace)
                let radius = min(r.width, r.height, layout.staffSpace * 1.2) / 2
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
                ctx.fillPath()
            }
        }

        // With hand paints, "next" remains in the color of its hand (brass would look like the left hand) and
        // instead gets a petrol ring - clearly different in outline from the area of "currently".
        if layout.options.colorByHand {
            let nextIDs = Set(highlights.filter { $0.value == .next }.map(\.key))
                .union(noteHighlights.filter { $0.value == .next }.map(\.key.eventID))
            ctx.setStrokeColor(style.current.withAlpha(style.current.alpha * 0.9).cgColor)
            ctx.setLineWidth(max(1, 0.16 * layout.staffSpace))
            for id in nextIDs {
                guard let p = layout.eventPlacements[id], page == nil || p.pageIndex == page else { continue }
                let r = p.frame.insetBy(dx: -0.3 * layout.staffSpace, dy: -0.5 * layout.staffSpace)
                let radius = min(r.width, r.height, layout.staffSpace * 1.4) / 2
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
                ctx.strokePath()
            }
        }

        let margin = layout.staffSpace * 2
        for element in layout.elements(onPage: page) {
            if let v = visible, !element.bounds.insetBy(dx: -margin, dy: -margin).intersects(v) { continue }
            let role = highlightRole(of: element, highlights: highlights, noteHighlights: noteHighlights)
            let color = resolveColor(element, role: role, style: style, colorByHand: layout.options.colorByHand)
            draw(element, color: color.cgColor, font: layout.font, in: ctx)
        }
    }

    // MARK: Colors

    static func highlightRole(of e: LayoutElement, highlights: [Int: HighlightRole],
                              noteHighlights: [NoteKey: HighlightRole]) -> HighlightRole? {
        if let n = e.note, let r = noteHighlights[n] { return r }
        switch e.role {
        case .beam, .tupletNumber, .tupletBracket, .tie:
            // Only color common elements when all the involved events are marked the same way.
            let ids = e.relatedEventIDs.isEmpty ? (e.eventID.map { [$0] } ?? []) : e.relatedEventIDs
            let roles = ids.compactMap { highlights[$0] }
            guard roles.count == ids.count, let first = roles.first, roles.allSatisfy({ $0 == first }) else { return nil }
            return first
        default:
            return e.eventID.flatMap { highlights[$0] }
        }
    }

    private static let handColoredRoles: Set<ElementRole> = [
        .notehead, .stem, .flag, .beam, .accidental, .augmentationDot, .fingering, .noteName, .ledgerLine,
    ]

    static func resolveColor(_ e: LayoutElement, role: HighlightRole?, style: NotationStyle,
                             colorByHand: Bool) -> NotationColor {
        var base: NotationColor
        switch e.role {
        case .staffLine, .ledgerLine: base = style.staffLines
        case .measureNumber, .pageNumber: base = style.secondaryText
        case .chordSymbol: base = style.chordSymbols
        default: base = style.ink
        }
        if colorByHand, let hand = e.hand, handColoredRoles.contains(e.role) {
            base = hand == .right ? style.rightHand : style.leftHand
        }
        // "Next" does not change color with hand paints (ring instead of color, see `draw`).
        if let role, !(colorByHand && role == .next), let c = style.color(for: role) { base = c }
        if e.inverted { base = style.textOnFilledHead }
        if role == .dimmed { base = base.withAlpha(base.alpha * style.dimmedAlpha) }
        return base
    }

    // MARK: Shapes

    static func draw(_ e: LayoutElement, color: CGColor, font: MusicFont, in ctx: CGContext) {
        switch e.shape {
        case let .glyph(g, origin, staffSpace, stretch):
            guard let path = font.path(for: g) else { return }
            ctx.saveGState()
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.scaleBy(x: staffSpace * stretch.width, y: -staffSpace * stretch.height)
            ctx.addPath(path)
            ctx.setFillColor(color)
            ctx.fillPath()
            ctx.restoreGState()
        case let .line(a, b, thickness):
            ctx.setStrokeColor(color)
            ctx.setLineWidth(thickness)
            ctx.setLineCap(.butt)
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.strokePath()
        case let .polygon(points):
            guard points.count >= 3 else { return }
            ctx.setFillColor(color)
            ctx.addLines(between: points)
            ctx.closePath()
            ctx.fillPath()
        case let .path(segments):
            let path = CGMutablePath()
            for s in segments {
                switch s {
                case .move(let p): path.move(to: p)
                case .line(let p): path.addLine(to: p)
                case let .curve(p, c1, c2): path.addCurve(to: p, control1: c1, control2: c2)
                case .close: path.closeSubpath()
                }
            }
            ctx.setFillColor(color)
            ctx.addPath(path)
            ctx.fillPath()
        case let .text(string, tf, size, origin):
            let shaped = font.shape(string, font: tf, size: size)
            ctx.saveGState()
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.scaleBy(x: 1, y: -1)
            ctx.addPath(shaped.path)
            ctx.setFillColor(color)
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    // MARK: Bitmap

    /// Renders to a bitmap (sRGB, pre-multiplied). `scale` = pixel per point (2 = Retina).
    public static func image(_ layout: LayoutResult, page: Int? = nil, scale: CGFloat = 2,
                             style: NotationStyle = .light, highlights: [Int: HighlightRole] = [:],
                             noteHighlights: [NoteKey: HighlightRole] = [:]) -> CGImage? {
        let size: CGSize
        if let page {
            guard layout.pages.indices.contains(page) else { return nil }
            size = layout.pages[page].frame.size
        } else {
            size = layout.size
        }
        let w = Int((size.width * scale).rounded(.up))
        let h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, w * h < 400_000_000,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldAntialias(true)
        draw(layout, page: page, in: ctx, style: style, highlights: highlights, noteHighlights: noteHighlights, yAxis: .up)
        return ctx.makeImage()
    }

    /// PNG data (e.g., for preview images and snapshot tests).
    public static func pngData(_ layout: LayoutResult, page: Int? = nil, scale: CGFloat = 2,
                               style: NotationStyle = .light, highlights: [Int: HighlightRole] = [:],
                               noteHighlights: [NoteKey: HighlightRole] = [:]) -> Data? {
        guard let image = image(layout, page: page, scale: scale, style: style, highlights: highlights,
                                noteHighlights: noteHighlights) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
