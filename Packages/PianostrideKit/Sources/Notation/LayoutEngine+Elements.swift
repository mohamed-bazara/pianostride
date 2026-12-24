import CoreGraphics
import Foundation
import MusicCore

/// Horizontal alignment of texts.
enum TextAlign { case left, center, right }

/// Building blocks for drawing elements. All coordinates in points, y downward.
extension LayoutEngine {
    /// y of a staff position relative to the top line (0 = bottom line, 8 = top).
    func staffY(_ position: CGFloat) -> CGFloat { (8 - position) * sp / 2 }

    func staffY(_ position: Int) -> CGFloat { staffY(CGFloat(position)) }

    /// Glyph with SMuFL origin at (`x`, `y`). `scale` reduces size (e.g., tuple numbers), `stretch` distorts
    /// (accidental).
    func glyph(_ g: SMuFLGlyph, x: CGFloat, y: CGFloat, role: ElementRole, scale: CGFloat = 1,
               stretch: CGSize = CGSize(width: 1, height: 1), eventID: Int? = nil, note: NoteKey? = nil,
               staff: Int? = nil, hand: Hand? = nil) -> LayoutElement {
        let m = font.metrics(g)
        let s = sp * scale
        let bounds = CGRect(x: x + m.southWest.x * s * stretch.width,
                            y: y - m.northEast.y * s * stretch.height,
                            width: m.width * s * stretch.width,
                            height: m.height * s * stretch.height)
        return LayoutElement(shape: .glyph(g, origin: CGPoint(x: x, y: y), staffSpace: s, stretch: stretch),
                             role: role, bounds: bounds, eventID: eventID, note: note, staffIndex: staff, hand: hand)
    }

    /// Straight line; `thickness` in points.
    func line(from a: CGPoint, to b: CGPoint, thickness: CGFloat, role: ElementRole, eventID: Int? = nil,
              staff: Int? = nil, hand: Hand? = nil) -> LayoutElement {
        let h = thickness / 2
        let bounds = CGRect(x: min(a.x, b.x) - (a.x == b.x ? h : 0), y: min(a.y, b.y) - (a.y == b.y ? h : 0),
                            width: abs(b.x - a.x) + (a.x == b.x ? thickness : 0),
                            height: abs(b.y - a.y) + (a.y == b.y ? thickness : 0))
        return LayoutElement(shape: .line(from: a, to: b, thickness: thickness), role: role, bounds: bounds,
                             eventID: eventID, staffIndex: staff, hand: hand)
    }

    func polygon(_ points: [CGPoint], role: ElementRole, eventID: Int? = nil, related: [Int] = [],
                 staff: Int? = nil, hand: Hand? = nil) -> LayoutElement {
        let xs = points.map(\.x), ys = points.map(\.y)
        let bounds = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0,
                            width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
        return LayoutElement(shape: .polygon(points), role: role, bounds: bounds, eventID: eventID,
                             relatedEventIDs: related, staffIndex: staff, hand: hand)
    }

    /// Text with baseline; `x` is left edge, center, or right edge depending on `align`.
    func text(_ string: String, font tf: TextFont, size: CGFloat, x: CGFloat, baseline: CGFloat,
              align: TextAlign = .left, role: ElementRole, eventID: Int? = nil, note: NoteKey? = nil,
              staff: Int? = nil, hand: Hand? = nil, inverted: Bool = false) -> LayoutElement {
        let shaped = font.shape(string, font: tf, size: size)
        let ox: CGFloat
        switch align {
        case .left: ox = x
        case .center: ox = x - shaped.width / 2
        case .right: ox = x - shaped.width
        }
        let bounds = CGRect(x: ox, y: baseline - shaped.ascent, width: shaped.width,
                            height: shaped.ascent + shaped.descent)
        return LayoutElement(shape: .text(string, font: tf, size: size, origin: CGPoint(x: ox, y: baseline)),
                             role: role, bounds: bounds, eventID: eventID, note: note, staffIndex: staff,
                             hand: hand, inverted: inverted)
    }

    /// Width of a series of numbers (time signature, Tuplets) in sp, at scaling 1.
    func digitsWidth(_ glyphs: [SMuFLGlyph]) -> CGFloat {
        guard let last = glyphs.last else { return 0 }
        let advances = glyphs.dropLast().reduce(CGFloat(0)) { $0 + font.metrics($1).advance }
        return advances + font.metrics(last).northEast.x
    }

    /// Digit sequence horizontally centered around `centerX`.
    func digitElements(_ glyphs: [SMuFLGlyph], centerX: CGFloat, y: CGFloat, role: ElementRole, scale: CGFloat = 1,
                       eventID: Int? = nil, related: [Int] = [], staff: Int? = nil) -> [LayoutElement] {
        var x = centerX - digitsWidth(glyphs) * sp * scale / 2
        var out: [LayoutElement] = []
        for g in glyphs {
            var e = glyph(g, x: x, y: y, role: role, scale: scale, eventID: eventID, staff: staff)
            e.relatedEventIDs = related
            out.append(e)
            x += font.metrics(g).advance * sp * scale
        }
        return out
    }

    /// Tie as a filled crescent between two points. `up` = curved upwards.
    ///
    /// Why a filled area instead of a stroked curve? An engraved tie is thin at the ends and thick in the
    /// middle (`tieEndpointThickness` → `tieMidpointThickness`); that only works with two curves (outer and
    /// inner) that together form an area.
    func tie(from a: CGPoint, to b: CGPoint, up: Bool, eventID: Int?, related: [Int], staff: Int?,
             hand: Hand?) -> LayoutElement {
        let dx = max(b.x - a.x, sp * 0.5)
        let dir: CGFloat = up ? -1 : 1
        let height = min(max(0.35 * sp, dx * 0.12), 1.0 * sp)
        let mid = eng.tieMidpointThickness * sp
        let end = eng.tieEndpointThickness * sp
        // For a cubic Bézier curve, the peak is at 3/4 of the control point height.
        let outer = (height + mid / 2) / 0.75
        let inner = (height - mid / 2) / 0.75
        let a1 = CGPoint(x: a.x, y: a.y + dir * end / 2)
        let b1 = CGPoint(x: b.x, y: b.y + dir * end / 2)
        let a2 = CGPoint(x: a.x, y: a.y - dir * end / 2)
        let b2 = CGPoint(x: b.x, y: b.y - dir * end / 2)
        let segments: [PathSegment] = [
            .move(a1),
            .curve(b1, control1: CGPoint(x: a.x + dx * 0.25, y: a1.y + dir * outer),
                   control2: CGPoint(x: b.x - dx * 0.25, y: b1.y + dir * outer)),
            .line(b2),
            .curve(a2, control1: CGPoint(x: b.x - dx * 0.25, y: b2.y + dir * inner),
                   control2: CGPoint(x: a.x + dx * 0.25, y: a2.y + dir * inner)),
            .close,
        ]
        let top = up ? min(a.y, b.y) - height - mid : min(a.y, b.y) - end
        let bottom = up ? max(a.y, b.y) + end : max(a.y, b.y) + height + mid
        return LayoutElement(shape: .path(segments), role: .tie,
                             bounds: CGRect(x: a.x, y: top, width: b.x - a.x, height: bottom - top),
                             eventID: eventID, relatedEventIDs: related, staffIndex: staff, hand: hand)
    }
}
