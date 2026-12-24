import CoreGraphics
import Foundation
import MusicCore

/// Unique key of a notehead: event + notated pitch.
public struct NoteKey: Hashable, Sendable, Codable, CustomStringConvertible {
    public var eventID: Int
    public var pitch: SpelledPitch

    public init(eventID: Int, pitch: SpelledPitch) {
        self.eventID = eventID
        self.pitch = pitch
    }

    public var description: String { "\(eventID)/\(pitch)" }
}

/// What a sign element belongs to (coloring, filter, tests).
public enum ElementRole: String, Sendable, Hashable, CaseIterable, Codable {
    case staffLine, ledgerLine, barline, brace, clef, keySignature, timeSignature
    case notehead, accidental, stem, flag, beam, augmentationDot, rest, tie
    case tupletNumber, tupletBracket, fingering, noteName, chordSymbol, dynamic, measureNumber
    case title, subtitle, repeatDot, pageNumber
}

/// A segment of a filled path (ties).
public enum PathSegment: Sendable, Equatable {
    case move(CGPoint)
    case line(CGPoint)
    case curve(CGPoint, control1: CGPoint, control2: CGPoint)
    case close
}

/// A sign element in document coordinates (point, y increases downwards).
///
/// Why a flat symbol list instead of a tree? The renderer only needs to iterate and select colors per image;
/// highlighting does not change the geometry. The association with events (`eventID`, `note`) makes coloring
/// and hit testing independent of drawing.
public struct LayoutElement: Sendable {
    public enum Shape: Sendable {
        /// SMuFL glyph; `origin` = SMuFL origin (baseline left), `staffSpace` = size in points per staff
        /// space, `stretch` = additional scaling (brace).
        case glyph(SMuFLGlyph, origin: CGPoint, staffSpace: CGFloat, stretch: CGSize)
        case line(from: CGPoint, to: CGPoint, thickness: CGFloat)
        case polygon([CGPoint])
        case path([PathSegment])
        /// Text; `origin` = baseline left.
        case text(String, font: TextFont, size: CGFloat, origin: CGPoint)
    }

    public var shape: Shape
    public var role: ElementRole
    /// Bounding box (for collisions, page breaks, hit testing).
    public var bounds: CGRect
    public var eventID: Int?
    public var note: NoteKey?
    /// Other events involved (beam, tuplet bracket, end of a tie).
    public var relatedEventIDs: [Int]
    public var staffIndex: Int?
    public var hand: Hand?
    /// Draw the text in the filled-in note head in a contrasting color.
    public var inverted: Bool

    public init(shape: Shape, role: ElementRole, bounds: CGRect, eventID: Int? = nil, note: NoteKey? = nil,
                relatedEventIDs: [Int] = [], staffIndex: Int? = nil, hand: Hand? = nil, inverted: Bool = false) {
        self.shape = shape
        self.role = role
        self.bounds = bounds
        self.eventID = eventID
        self.note = note
        self.relatedEventIDs = relatedEventIDs
        self.staffIndex = staffIndex
        self.hand = hand
        self.inverted = inverted
    }

    /// Moves the element (systems are set locally and then placed).
    func offsetBy(dx: CGFloat, dy: CGFloat) -> LayoutElement {
        var e = self
        func p(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x + dx, y: q.y + dy) }
        switch shape {
        case let .glyph(g, origin, sp, stretch): e.shape = .glyph(g, origin: p(origin), staffSpace: sp, stretch: stretch)
        case let .line(a, b, t): e.shape = .line(from: p(a), to: p(b), thickness: t)
        case let .polygon(pts): e.shape = .polygon(pts.map(p))
        case let .path(segs):
            e.shape = .path(segs.map {
                switch $0 {
                case .move(let a): return .move(p(a))
                case .line(let a): return .line(p(a))
                case let .curve(a, c1, c2): return .curve(p(a), control1: p(c1), control2: p(c2))
                case .close: return .close
                }
            })
        case let .text(s, f, size, origin): e.shape = .text(s, font: f, size: size, origin: p(origin))
        }
        e.bounds = bounds.offsetBy(dx: dx, dy: dy)
        return e
    }
}

/// A measure within a system.
public struct MeasureSlot: Sendable, Equatable {
    /// Index in `Score.measures`.
    public var measureIndex: Int
    public var number: Int
    /// Musical position.
    public var offset: Fraction
    public var duration: Fraction
    /// Left bar line (or end of the system head) and right bar line (document-x).
    public var startX: CGFloat
    public var endX: CGFloat
    /// From here, notes may appear (after key/time signature changes at the beginning of the measure).
    public var contentStartX: CGFloat
}

/// A rhythmic column (all events with the same start time) in the system.
public struct ColumnSlot: Sendable, Equatable {
    public var offset: Fraction
    /// Center of the (unshifted) noteheads (document x).
    public var x: CGFloat
    public var measureIndex: Int
}

/// A system (line) with one or more note systems.
public struct LayoutSystem: Sendable {
    public var index: Int
    public var pageIndex: Int
    /// Outline including all extents (chord symbols, note names …).
    public var frame: CGRect
    /// Per grading system: top to bottom line, system start to end.
    public var staffFrames: [CGRect]
    public var measures: [MeasureSlot]
    public var columns: [ColumnSlot]
    public var elements: [LayoutElement]
    /// Valid keys per note system: (from x, keys), sorted by x.
    public var clefs: [[ClefMark]]
    /// Key at the beginning of the system and change: (from x, key).
    public var keys: [KeyMark]

    public struct ClefMark: Sendable, Equatable {
        public var x: CGFloat
        public var clef: Clef
    }

    public struct KeyMark: Sendable, Equatable {
        public var x: CGFloat
        public var key: KeySignature
    }

    public var measureRange: ClosedRange<Int>? {
        guard let f = measures.first, let l = measures.last else { return nil }
        return f.measureIndex...l.measureIndex
    }
}

/// One page. Pages are laid out one under the other in the document (spacing `LayoutOptions.pageGap`).
public struct LayoutPage: Sendable {
    public var index: Int
    /// Location of the page in the document.
    public var frame: CGRect
    public var systemIndices: Range<Int>
    /// Side elements without system (title, composer).
    public var elements: [LayoutElement]
}

/// Location of an event (note, chord or pause).
public struct EventPlacement: Sendable, Equatable {
    public var eventID: Int
    public var systemIndex: Int
    public var pageIndex: Int
    public var staffIndex: Int
    public var voiceIndex: Int
    public var measureIndex: Int
    public var offset: Fraction
    /// Center of the unshifted notehead or of the rest (document x).
    public var x: CGFloat
    /// Hit box (heads, stem, accidentals, points), slightly enlarged.
    public var frame: CGRect
    public var stemUp: Bool?
    public var isRest: Bool
}

/// Location of an individual note head.
public struct NotePlacement: Sendable, Equatable {
    public var key: NoteKey
    public var systemIndex: Int
    public var staffIndex: Int
    /// 0 = bottom line, 8 = top line, negative = ledger lines below.
    public var staffPosition: Int
    public var center: CGPoint
    /// Head hit box (slightly enlarged).
    public var frame: CGRect
    public var hasAccidental: Bool
    public var ledgerLines: Int
}

/// Result of a hit test.
public struct HitTarget: Sendable, Hashable {
    public var eventID: Int
    /// Hit note head; `nil` if only the event (stem, pause, environment) was hit.
    public var note: NoteKey?
    public var systemIndex: Int
    public var staffIndex: Int
    public var voiceIndex: Int
    public var measureIndex: Int
}

/// Result of `staffPosition(forY:)`: line/space and the appropriate pitch.
public struct StaffPositionHit: Sendable, Equatable {
    public var systemIndex: Int
    public var staffIndex: Int
    /// 0 = bottom line; odd = space.
    public var position: Int
    public var clef: Clef
    /// Letter name without accidental.
    public var naturalPitch: SpelledPitch
    /// With the indication of the key signature (in G major, the F line becomes F#).
    public var pitchInKey: SpelledPitch
}
