import CoreGraphics
import Foundation

/// sRGB color without CoreGraphics object.
///
/// Why not use `CGColor` directly? `CGColor` is not a type type (not `Equatable`/`Codable`) and is cumbersome
/// in strict Swift 6 concurrency; however, styles are passed between threads, compared, and stored if
/// necessary. The renderer only converts them when drawing.
public struct NotationColor: Sendable, Hashable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// From 0xRRGGBB.
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, alpha: alpha)
    }

    public func withAlpha(_ a: Double) -> NotationColor {
        NotationColor(red: red, green: green, blue: blue, alpha: a)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    public static let white = NotationColor(hex: 0xFFFFFF)
    public static let black = NotationColor(hex: 0x000000)
}

/// The meaning of highlighting. The app assigns roles to events/note headings, and the renderer selects the
/// color—so the meaning remains independent of the color scheme.
public enum HighlightRole: String, Sendable, Hashable, CaseIterable, Codable {
    case normal
    /// Play now (Cursor).
    case current
    case correct
    case wrong
    /// Next up (preview in waiting mode).
    case next
    /// Hidden hand / not practiced part.
    case dimmed
}

/// Towards the y-axis of the target context.
public enum YAxisDirection: Sendable, Hashable {
    /// y grows downward (mirrored contexts: `NSView.isFlipped`, SwiftUI `Canvas`).
    case down
    /// y grows upward (PDF, `CGBitmapContext`, unmirrored `NSView`).
    case up
}

/// Color scheme of the score.
public struct NotationStyle: Sendable, Hashable {
    /// `nil` = transparent (background comes from the view).
    public var background: NotationColor?
    public var ink: NotationColor
    public var staffLines: NotationColor
    /// Measure numbers, page numbers.
    public var secondaryText: NotationColor
    public var chordSymbols: NotationColor
    public var current: NotationColor
    public var correct: NotationColor
    public var wrong: NotationColor
    public var next: NotationColor
    /// Blank area behind the current event (`nil` = none).
    public var currentBackground: NotationColor?
    /// Opacity of dimmed elements.
    public var dimmedAlpha: Double
    public var rightHand: NotationColor
    public var leftHand: NotationColor
    /// Note name in the filled-in note head.
    public var textOnFilledHead: NotationColor

    public init(background: NotationColor?, ink: NotationColor, staffLines: NotationColor,
                secondaryText: NotationColor, chordSymbols: NotationColor, current: NotationColor,
                correct: NotationColor, wrong: NotationColor, next: NotationColor,
                currentBackground: NotationColor?, dimmedAlpha: Double, rightHand: NotationColor,
                leftHand: NotationColor, textOnFilledHead: NotationColor) {
        self.background = background
        self.ink = ink
        self.staffLines = staffLines
        self.secondaryText = secondaryText
        self.chordSymbols = chordSymbols
        self.current = current
        self.correct = correct
        self.wrong = wrong
        self.next = next
        self.currentBackground = currentBackground
        self.dimmedAlpha = dimmedAlpha
        self.rightHand = rightHand
        self.leftHand = leftHand
        self.textOnFilledHead = textOnFilledHead
    }

    public func color(for role: HighlightRole) -> NotationColor? {
        switch role {
        case .normal, .dimmed: return nil
        case .current: return current
        case .correct: return correct
        case .wrong: return wrong
        case .next: return next
        }
    }

    /// Light scheme (screen), design profile “Ivory & Petrol” (docs/DESIGN.md): Ink and note lines warm,
    /// background = card color, current = Petrol, correct/incorrect as in the app. `next` (in the games
    /// “almost correct”, formerly orange) = brass, so it distinguishes itself from “current”. Right hand =
    /// Petrol, left hand = amber as on the on-screen keyboard; the current event can also be recognized by
    /// the Petrol surface behind it and the cursor. The renderer does not use `next` with hand colors (brass
    /// ≈ amber), but rather a ring in `current`.
    public static let light = NotationStyle(
        background: NotationColor(hex: 0xFFFDF9), ink: NotationColor(hex: 0x1E1C19),
        staffLines: NotationColor(hex: 0x4F4A43), secondaryText: NotationColor(hex: 0x6A6258),
        chordSymbols: NotationColor(hex: 0x1E1C19), current: NotationColor(hex: 0x1F6E78),
        correct: NotationColor(hex: 0x2E8B57), wrong: NotationColor(hex: 0xC2453A),
        next: NotationColor(hex: 0xB08A3E), currentBackground: NotationColor(hex: 0x1F6E78, alpha: 0.12),
        dimmedAlpha: 0.3, rightHand: NotationColor(hex: 0x1F6E78), leftHand: NotationColor(hex: 0xB7791F),
        textOnFilledHead: NotationColor(hex: 0xFFFFFF))

    /// Dark scheme: light, warm ink on the dark card color, signal colors from the palette.
    public static let dark = NotationStyle(
        background: NotationColor(hex: 0x20262A), ink: NotationColor(hex: 0xEEE8DC),
        staffLines: NotationColor(hex: 0xA39B8E), secondaryText: NotationColor(hex: 0xA39B8E),
        chordSymbols: NotationColor(hex: 0xEEE8DC), current: NotationColor(hex: 0x5DB7C2),
        correct: NotationColor(hex: 0x5BC08A), wrong: NotationColor(hex: 0xEB7A6E),
        next: NotationColor(hex: 0xD9B26A), currentBackground: NotationColor(hex: 0x5DB7C2, alpha: 0.18),
        dimmedAlpha: 0.35, rightHand: NotationColor(hex: 0x5DB7C2), leftHand: NotationColor(hex: 0xE2A855),
        textOnFilledHead: NotationColor(hex: 0x15181A))

    /// Print/PDF: pure black on white.
    public static let print = NotationStyle(
        background: NotationColor(hex: 0xFFFFFF), ink: .black, staffLines: .black,
        secondaryText: NotationColor(hex: 0x333333), chordSymbols: .black, current: .black, correct: .black,
        wrong: .black, next: .black, currentBackground: nil, dimmedAlpha: 0.4, rightHand: .black,
        leftHand: .black, textOnFilledHead: .white)
}
