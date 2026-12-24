import MusicCore
import Notation
import SwiftUI

/// Highlighting a key on the on-screen keyboard.
enum KeyMark: Equatable {
    /// This key is to be played next (optional with hand for the color).
    case next(Hand?)
    case correct
    case wrong
    /// The app is currently listening to this key (gray highlight, like "what the app is listening to").
    case heard
    /// Any highlighting (e.g., flashcard "all Cs").
    case highlight
    /// Quiet marking (e.g., tones of a scale): The key retains its color, and a petrol dot indicates it.
    case dot
}

/// What the names of the keys are on the keys.
enum KeyLabelMode: Equatable {
    case none
    /// Only the Cs (orientation), middle C highlighted.
    case cOnly
    /// All white keys (German note names).
    case allWhite
}

/// 61-key on-screen keyboard of the PSR-F52 (C2–C7).
///
/// Why Canvas instead of a view per key? 61 keys with markings are redrawn up to 30 times per second while
/// playing (pressed keys, feedback). A single Canvas pass is significantly cheaper than 61 views with their
/// own layout. The geometry (including the hit test) comes from `Notation.KeyboardGeometry`, so falling notes
/// and the keyboard align exactly on top of each other.
struct PianoKeyboardView: View {
    var range: ClosedRange<Int> = KeyboardRange.range
    var marks: [Int: KeyMark] = [:]
    var fingerings: [Int: Int] = [:]
    var labels: KeyLabelMode = .cOnly
    var naming: PitchNaming = .standard
    /// Click a key (e.g., to listen). nil = not clickable.
    var onPress: ((Int) -> Void)?

    @Environment(\.colorScheme) private var scheme
    /// Settings → Display → Colorize hands.
    @AppStorage(SettingsKeys.colorByHand) private var colorByHand = true

    var body: some View {
        GeometryReader { geo in
            let g = KeyboardGeometry(range: range, width: geo.size.width, height: geo.size.height)
            Canvas { ctx, _ in draw(g, in: &ctx) }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in
                    if let onPress, let midi = g.key(at: value.location) { onPress(midi) }
                })
                .accessibilityElement()
                .accessibilityLabel("On-screen keyboard with \(g.whiteKeys.count + g.blackKeys.count) keys")
        }
    }

    private func fill(for mark: KeyMark?, black: Bool) -> Color {
        switch mark {
        case .next(let hand):
            guard colorByHand else { return Theme.upcoming }
            switch hand {
            case .left: return Theme.leftHand
            case .right: return Theme.rightHand
            case .none: return Theme.upcoming
            }
        case .correct: return Theme.correct
        case .wrong: return Theme.wrong
        case .heard: return black ? Theme.Palette.heard.opacity(0.8) : Theme.Palette.heard.opacity(0.5)
        case .highlight: return Theme.warm
        case .dot, nil: return black ? Theme.Palette.ebonyKey : Theme.Palette.ivoryKey
        }
    }

    private func draw(_ g: KeyboardGeometry, in ctx: inout GraphicsContext) {
        let border = Theme.Palette.keyLine
        for key in g.whiteKeys {
            let r = key.frame.insetBy(dx: 0.5, dy: 0)
            let shape = Path(roundedRect: r, cornerRadii: RectangleCornerRadii(bottomLeading: 4, bottomTrailing: 4))
            // First the key (ivory), then the marking - "belongs" is semi-transparent.
            if marks[key.midi] == .heard { ctx.fill(shape, with: .color(Theme.Palette.ivoryKey)) }
            ctx.fill(shape, with: .color(fill(for: marks[key.midi], black: false)))
            ctx.stroke(shape, with: .color(border), lineWidth: 0.75)
            if marks[key.midi] == .dot { dot(in: r, black: false, on: &ctx) }
            label(for: key, in: &ctx, geometry: g)
        }
        for key in g.blackKeys {
            let r = key.frame
            let shape = Path(roundedRect: r, cornerRadii: RectangleCornerRadii(bottomLeading: 2.5, bottomTrailing: 2.5))
            if marks[key.midi] == .heard { ctx.fill(shape, with: .color(Theme.Palette.ebonyKey)) }
            ctx.fill(shape, with: .color(fill(for: marks[key.midi], black: true)))
            // Light shine for plasticity.
            let shine = Path(roundedRect: r.insetBy(dx: r.width * 0.18, dy: 0).offsetBy(dx: 0, dy: 1)
                .divided(atDistance: r.height * 0.85, from: .minYEdge).slice, cornerRadius: 1.5)
            ctx.fill(shine, with: .color(.white.opacity(0.06)))
            if marks[key.midi] == .dot { dot(in: r, black: true, on: &ctx) }
            if let f = fingerings[key.midi] { finger(f, in: r, on: &ctx, black: true) }
        }
    }

    private func label(for key: KeyboardGeometry.Key, in ctx: inout GraphicsContext, geometry g: KeyboardGeometry) {
        let r = key.frame
        if let f = fingerings[key.midi] { finger(f, in: r, on: &ctx, black: false) }
        let pc = ((key.midi % 12) + 12) % 12
        let show: Bool
        switch labels {
        case .none: show = false
        case .cOnly: show = pc == 0
        case .allWhite: show = true
        }
        guard show, r.width >= 9 else { return }
        let pitch = SpelledPitch.spelling(forMIDI: key.midi)
        let isMiddleC = key.midi == KeyboardRange.middleC
        let name = labels == .cOnly ? naming.name(pitch) : naming.letterName(pitch)
        let fontSize = min(11, r.width * 0.42)
        // Label the keys with color-coded markings in a contrasting color (light: white, dark: Petrol Night),
        // otherwise the name would be invisible. White keys are also light in dark mode → dark font. On amber
        // (left-hand) and brass, white is only suitable for a ratio of about 3:1 → dark ink (over 4.5:1). A
        // dot (`.dot`) does not color the key, so the normal labeling remains there.
        let marked = marks[key.midi] != nil && marks[key.midi] != .heard && marks[key.midi] != .dot
        let onMark = warmFill(marks[key.midi]) ? Theme.Palette.onBrass : Theme.Palette.onBrand
        let color: Color = marked ? onMark : (isMiddleC ? Theme.Palette.keyBrand : Theme.Palette.keyLabel)
        let text = Text(name).font(.system(size: fontSize, weight: isMiddleC ? .bold : .medium))
            .foregroundStyle(color)
        ctx.draw(text, at: CGPoint(x: r.midX, y: r.maxY - fontSize * 0.9))
        if isMiddleC {
            let dot = CGRect(x: r.midX - 2.5, y: r.maxY - fontSize * 2.1, width: 5, height: 5)
            ctx.fill(Path(ellipseIn: dot), with: .color(marked ? onMark : Theme.Palette.keyBrand))
        }
    }

    /// Marking with a warm surface (amber of the left hand or brass).
    private func warmFill(_ mark: KeyMark?) -> Bool {
        switch mark {
        case .next(.left): return colorByHand
        case .highlight: return true
        default: return false
        }
    }

    /// Petrol-colored dot with an ivory border (visible on white and black keys) above the key name.
    private func dot(in r: CGRect, black: Bool, on ctx: inout GraphicsContext) {
        let size = max(6, min(r.width * (black ? 0.55 : 0.4), 10))
        let y = black ? r.maxY - size - 5 : r.maxY - r.height * 0.36
        let c = CGRect(x: r.midX - size / 2, y: y, width: size, height: size)
        ctx.fill(Path(ellipseIn: c), with: .color(Theme.Palette.brand))
        ctx.stroke(Path(ellipseIn: c), with: .color(Theme.Palette.ivoryKey), lineWidth: 1.5)
    }

    private func finger(_ f: Int, in r: CGRect, on ctx: inout GraphicsContext, black: Bool) {
        let size = min(r.width * 0.8, 18)
        let c = CGRect(x: r.midX - size / 2, y: r.maxY - size - (black ? 4 : size * 1.4), width: size, height: size)
        // Ivory with a key line and dark numeral: readable on any key color (formerly brass, which almost
        // disappeared on the amber keys of the left hand).
        ctx.fill(Path(ellipseIn: c), with: .color(Theme.Palette.ivoryKey))
        ctx.stroke(Path(ellipseIn: c), with: .color(Theme.Palette.keyLine), lineWidth: 1)
        ctx.draw(Text("\(f)").font(.system(size: size * 0.62, weight: .bold)).foregroundStyle(Theme.Palette.ebonyKey),
                 at: CGPoint(x: c.midX, y: c.midY))
    }
}
