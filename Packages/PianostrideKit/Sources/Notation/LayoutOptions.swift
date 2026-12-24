import CoreGraphics
import Foundation
import MusicCore

/// Edges in points.
public struct LayoutInsets: Sendable, Equatable {
    public var top: CGFloat
    public var left: CGFloat
    public var bottom: CGFloat
    public var right: CGFloat

    public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    public init(all value: CGFloat) { self.init(top: value, left: value, bottom: value, right: value) }
}

/// Page format for printing/PDF.
public struct PageFormat: Sendable, Equatable {
    /// Side size in points (1/72 inch).
    public var size: CGSize
    public var margins: LayoutInsets

    public init(size: CGSize, margins: LayoutInsets) {
        self.size = size
        self.margins = margins
    }

    /// DIN A4 portrait (210 × 297 mm) with a 15 mm border.
    public static let a4 = PageFormat(size: CGSize(width: 595.276, height: 841.89), margins: LayoutInsets(all: 42.52))
    /// US Letter portrait.
    public static let letter = PageFormat(size: CGSize(width: 612, height: 792), margins: LayoutInsets(all: 42.52))
}

/// Where German note names appear as a learning aid.
public enum NoteNameMode: String, Sendable, Equatable, CaseIterable, Codable {
    case none
    /// Name inside the notehead (letter in a contrasting color).
    case inNotehead
    /// Name on a line below the system.
    case belowNote
}

/// Where the measure numbers are.
public enum MeasureNumberMode: String, Sendable, Equatable, CaseIterable, Codable {
    case none, systemStart, everyMeasure
}

/// Emergency note settings. Lengths without units in staff spaces (`sp`), otherwise a period.
public struct LayoutOptions: Sendable, Equatable {
    /// Total width in points (screen). The page width applies with `pageFormat`.
    public var width: CGFloat = 800
    /// The distance between two note lines in points determines the overall size.
    public var staffSpace: CGFloat = 9
    /// Margins in points (screen). Its margins apply with `pageFormat`.
    public var margins = LayoutInsets(all: 20)
    /// Fixed number of lines per system; `nil` = automatic line break by width.
    public var measuresPerSystem: Int?
    /// Minimum width of a measure (sp), so that short measures do not shrink together.
    public var minimumMeasureWidth: CGFloat = 10
    /// Distance between systems (sp, from the bottom extension to the top of the next).
    public var systemSpacing: CGFloat = 4
    /// Minimum distance between the systems of a large system (sp, bottom line at the top → top line at the
    /// bottom).
    public var staffSpacing: CGFloat = 7
    /// Stretching of the horizontal distances (1 = standard; beginners may prefer it more airy).
    public var spacingFactor: CGFloat = 1
    public var showTitle = true
    public var showFingerings = true
    public var noteNames: NoteNameMode = .none
    /// Spelling of note names (standard German: C D E F G A H, Cis, B ...).
    public var noteNaming: PitchNaming = .standard
    public var showChordSymbols = true
    public var showDynamics = true
    public var measureNumbers: MeasureNumberMode = .systemStart
    /// Color noteheads by hand (RH/LH color from `NotationStyle`).
    public var colorByHand = false
    /// Page format (PDF/Print). `nil` = an endlessly long screen page.
    public var pageFormat: PageFormat?
    /// Spacing between pages in the document coordinate system (point), only with `pageFormat`.
    public var pageGap: CGFloat = 24
    /// Stretch the last system to full width, even if it is short.
    public var justifyLastSystem = false
    /// Automatically set the period when the last measure has a normal bar line.
    public var automaticFinalBarline = true
    /// One-line staff for pure rhythms: only the middle line, no clef. All noteheads sit on the middle line,
    /// whatever pitch they carry (so the score may name the key that really sounds, e.g. C4).
    public var singleLineStaff = false

    public init() {}

    /// Standard for the screen view.
    public static let screen = LayoutOptions()

    /// Standard for PDF export (A4, slightly smaller notes, title included).
    public static var pdf: LayoutOptions {
        var o = LayoutOptions()
        o.pageFormat = .a4
        o.staffSpace = 6.2
        return o
    }

    /// Standard for the Note Flash: a big note.
    public static var noteFlash: LayoutOptions {
        var o = LayoutOptions()
        o.width = 320
        o.staffSpace = 16
        o.margins = LayoutInsets(all: 12)
        o.showTitle = false
        o.measureNumbers = .none
        return o
    }

    /// Standard for small note examples (explanatory cards).
    public static var snippet: LayoutOptions {
        var o = LayoutOptions()
        o.width = 600
        o.staffSpace = 10
        o.margins = LayoutInsets(all: 10)
        o.showTitle = false
        o.measureNumbers = .none
        o.automaticFinalBarline = false
        return o
    }
}
