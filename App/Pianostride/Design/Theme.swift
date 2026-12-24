import AppKit
import SwiftUI

/// Design tokens of the app - Design profile "Ivory & Petrol" (binding: docs/DESIGN.md).
///
/// Why custom area, text and button colors instead of system colors? On macOS the system accent color
/// replaces `.accentColor`/`.tint` (except for “Multicolor”). The character of the app therefore comes from
/// `Theme.Palette`; feedback colors (correct, wrong, next key, hand colors) are identical in the score, the
/// on-screen keyboard, the falling notes and the statistics.
///
/// The new work uses `Theme.Palette` and `Theme.Typo`. The older names further down (`Theme.correct`,
/// `Theme.upcoming`, `Theme.warm` …) remain as aliases on the palette so that nothing breaks.
enum Theme {
    // MARK: Color profile

    enum Palette {
        // Areas
        /// Side background (ivory / ebony night).
        static let page = Color(light: 0xF6F2EA, dark: 0x15181A)
        static let sidebar = Color(light: 0xEDE7DB, dark: 0x1B1F22)
        /// Sidebar text (not selected).
        static let sidebarInk = Color(light: 0x3E3A34, dark: 0xC9C2B6)
        static let card = Color(light: 0xFFFDF9, dark: 0x20262A)
        /// Increased area: Popover, hover, selected segment.
        static let raised = Color(light: 0xFFFFFF, dark: 0x262D32)
        /// Lines, borders (cards, dividers).
        static let line = Color(light: 0xE4DCCD, dark: 0x2E363B)
        /// Stronger line: frame of second buttons and input fields.
        static let lineStrong = Color(light: 0xD3C8B5, dark: 0x3F494F)
        /// Track of empty progress bars and segment switches.
        static let track = Color(light: 0xE9E2D5, dark: 0x2E363B)
        /// Selected segment on the `track`: white in light mode, clearly lighter than the track in dark mode
        /// (`raised` would be darker than the track there and hardly visible).
        static let segmentSelected = Color(light: 0xFFFFFF, dark: 0x46525A)
        /// Very light filling (Hover, chips without condition) - transparent, fits on the side and card.
        static let fill = Color(light: 0x1E1C19, dark: 0xEEE8DC, lightAlpha: 0.05, darkAlpha: 0.06)

        // Text
        static let ink = Color(light: 0x1E1C19, dark: 0xEEE8DC)
        /// Secondary - at most one line per card.
        static let inkSoft = Color(light: 0x6A6258, dark: 0xA39B8E)
        /// Only for deactivated.
        static let inkFaint = Color(light: 0x9A9184, dark: 0x6F6A62)
        /// Text of disabled buttons: pale, but still readable with ≥ 3 : 1 on `track`, page and card.
        static let inkDisabled = Color(light: 0x807769, dark: 0x8A847A)

        // Petrol: main button, selection, next key
        static let brand = Color(light: 0x1F6E78, dark: 0x5DB7C2)
        static let onBrand = Color(light: 0xFFFFFF, dark: 0x0E2226)
        /// Petrol surface (12% light / 18% dark).
        static let brandSoft = Color(light: 0x1F6E78, dark: 0x5DB7C2, lightAlpha: 0.12, darkAlpha: 0.18)

        // Brass: stars, medals, reward
        static let brass = Color(light: 0xB08A3E, dark: 0xD9B26A)
        static let brassSoft = Color(light: 0xB08A3E, dark: 0xD9B26A, lightAlpha: 0.14, darkAlpha: 0.18)

        // Capture: Area of red capture buttons. Darker than `wrong`, so that white text has at least 4.5:1
        // contrast with the dark background (`wrong` dark: only 2.7:1).
        static let record = Color(light: 0xC23A4D, dark: 0xB83A4A)
        static let onRecord = Color(light: 0xFFFFFF, dark: 0xFFFFFF)

        // Due: something is waiting for the user (weekly check, refresh) – warm ochre, no error red
        static let attention = Color(light: 0xA4561E, dark: 0xE89A5C)
        static let attentionSoft = Color(light: 0xC2702E, dark: 0xE89A5C, lightAlpha: 0.13, darkAlpha: 0.18)

        // Feedback (always with ✓/✕)
        static let correct = Color(light: 0x2E8B57, dark: 0x5BC08A)
        static let correctInk = Color(light: 0x22744A, dark: 0x7BD3A2)
        static let correctSoft = Color(light: 0xDCEFE3, dark: 0x1F3A2C)
        static let wrong = Color(light: 0xC2453A, dark: 0xEB7A6E)
        static let wrongInk = Color(light: 0xA8382E, dark: 0xF29B90)
        static let wrongSoft = Color(light: 0xF6DEDA, dark: 0x3E2422)
        /// Belongs (neutral).
        static let heard = Color(light: 0x8A8378, dark: 0x9C958A)

        // piano
        static let ivoryKey = Color(light: 0xFFFDF7, dark: 0xEEE8DC)
        static let keyLine = Color(light: 0xD8D0C2, dark: 0x9C958A)
        static let ebonyKey = Color(light: 0x1E1C19, dark: 0x0B0C0D)
        /// Labeling on white keys (keys are also bright in dark mode → always dark text).
        static let keyLabel = Color(light: 0x6A6258, dark: 0x5A534A)
        /// Petrol on white keys (Middle C): dark petrol even in dark mode, otherwise too light.
        static let keyBrand = Color(light: 0x1F6E78, dark: 0x1A5C64)
        /// Text on brass (fingering circles).
        static let onBrass = Color(light: 0x1E1C19, dark: 0x1E1C19)
        static let rightHand = brand
        static let leftHand = Color(light: 0xB7791F, dark: 0xE2A855)
    }

    // MARK: Font profile (macOS system fonts only; musical notation remains Bravura)

    enum Typo {
        /// Page title: New York 30 pt semibold.
        static let display = Font.system(size: 30, weight: .semibold, design: .serif)
        /// Section and chapter titles: New York 22 pt semibold.
        static let title = Font.system(size: 22, weight: .semibold, design: .serif)
        /// Small serif title in header (Lesson, game next to 38-pt icon tile, brand in initial launch): New
        /// York 18 pt semibold.
        static let titleSmall = Font.system(size: 18, weight: .semibold, design: .serif)
        /// Card title: SF Pro 16 pt semibold.
        static let heading = Font.system(size: 16, weight: .semibold)
        /// Body text: SF Pro 15 pt.
        static let body = Font.system(size: 15)
        /// Secondary (Meta), with `Palette.inkSoft`: SF Pro 13 pt.
        static let meta = Font.system(size: 13)
        /// Smallest font (minimum): SF Pro 12 pt.
        static let small = Font.system(size: 12)
        /// Numbers (points, BPM, time): SF Rounded bold, equally wide numbers, 17 pt.
        static let number = Font.system(size: 17, weight: .bold, design: .rounded).monospacedDigit()
        /// Buttons: SF Rounded 14 pt semibold.
        static let button = Font.system(size: 14, weight: .semibold, design: .rounded)

        /// Numbers in your own size (e.g., large score 34 pt).
        static func number(size: CGFloat) -> Font {
            Font.system(size: size, weight: .bold, design: .rounded).monospacedDigit()
        }
    }

    // MARK: Older semantic names (aliases on the palette)

    static let correct = Palette.correct
    static let wrong = Palette.wrong
    /// Next key / current = Petrol.
    static let upcoming = Palette.brand
    static let heard = Palette.heard
    static let rightHand = Palette.rightHand
    static let leftHand = Palette.leftHand
    /// Warm reward/highlight color = brass.
    static let warm = Palette.brass
    static let gold = Palette.brass
    static let silver = Color(light: 0x8E8A83, dark: 0xBDB7AD)
    static let bronze = Color(light: 0xA2683D, dark: 0xD08F5E)

    // Strands of the learning path (calm, distinct tones, suitable for ivory)
    static let strandReading = Color(light: 0x3E6DB5, dark: 0x86A9E6)
    static let strandRhythm = Color(light: 0xB65A3C, dark: 0xE38D6E)
    static let strandTechnique = Color(light: 0x6A5BB0, dark: 0xA597EC)
    static let strandEar = Color(light: 0x4E8B5F, dark: 0x86C79A)
    static let strandHarmony = Color(light: 0xB7791F, dark: 0xE2A855)
    static let strandCreative = Color(light: 0xAE4F82, dark: 0xE387B8)

    // Areas
    static let cardBackground = Palette.card
    static let subtleFill = Palette.fill
    static let hairline = Palette.line
    /// Record color (old name; new work uses `.buttonStyle(.tw(.record))`).
    static let recordButton = Palette.record

    // MARK: Dimensions
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 36
    }

    static let corner: CGFloat = 14
    static let smallCorner: CGFloat = 8
    static let contentMaxWidth: CGFloat = 980
}

extension Color {
    /// Color with light/dark variant (hex RGB), optionally with its own coverage depending on the variant.
    init(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
