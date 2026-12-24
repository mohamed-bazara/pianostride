import SwiftUI

// Small, uniform controls on the player bar.
//
// Why use custom controls instead of system controls? The bar is narrow (up to ten settings per row) and is
// intended to look subtle: the same height, the same rounded corners, and the state displayed on a subtle
// accent surface. Additionally, ImageRenderer (snapshot preview) does not render any AppKit controls—these
// components are pure SwiftUI. Menus remain true macOS menus (keyboard navigation, VoiceOver) and only show
// their label in the snapshot.

enum ChipMetrics {
    static let height: CGFloat = 28
    static let corner: CGFloat = 7
    static let selectedFill = Theme.Palette.raised
}

/// Button style "chip": compact, rounded, optionally illuminated or highlighted.
struct ChipButtonStyle: ButtonStyle {
    var isOn = false
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(isOn: isOn, prominent: prominent, pressed: configuration.isPressed) { configuration.label }
    }
}

struct ChipBody<Label: View>: View {
    var isOn = false
    var prominent = false
    var pressed = false
    @ViewBuilder var label: Label
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        label
            .font(.system(size: 13, weight: isOn || prominent ? .semibold : .medium, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(minWidth: ChipMetrics.height, minHeight: ChipMetrics.height)
            .foregroundStyle(prominent ? Theme.Palette.onBrand : isOn ? Theme.Palette.brand : Theme.Palette.ink)
            .background(fill, in: RoundedRectangle(cornerRadius: ChipMetrics.corner, style: .continuous))
            .opacity(isEnabled ? (pressed ? 0.72 : 1) : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: ChipMetrics.corner, style: .continuous))
            .fixedSize()
    }

    private var fill: Color {
        if prominent { return Theme.Palette.brand }
        return isOn ? Theme.Palette.brandSoft : Theme.Palette.fill
    }
}

/// Segmented selection from chips (hands, view) - wrapper for `TwSegmented`.
struct ChipSegmented<Value: Hashable>: View {
    struct Option {
        var value: Value
        var title: String?
        var symbol: String?
        var help: String
    }

    var options: [Option]
    var selection: Value
    var enabled = true
    var onSelect: (Value) -> Void

    var body: some View {
        TwSegmented(options.map { .init($0.value, $0.title, symbol: $0.symbol, help: $0.help) },
                    selection: selection, size: .small, onSelect: onSelect)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.55)
    }
}

/// Menu with chip label. In snapshot mode, only the label (menus are AppKit).
struct ChipMenu<Label: View, Content: View>: View {
    var help: String
    var isOn = false
    @ViewBuilder var content: Content
    @ViewBuilder var label: Label
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        if isSnapshot {
            ChipBody(isOn: isOn) { chipLabel }
        } else {
            Menu { content } label: { ChipBody(isOn: isOn) { chipLabel } }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(help)
                .accessibilityLabel(help)
        }
    }

    private var chipLabel: some View {
        HStack(spacing: 5) {
            label
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.Palette.inkSoft)
        }
    }
}

/// Vertical separator between groups of the strip.
struct BarDivider: View {
    var body: some View {
        TwDivider(axis: .vertical).frame(height: 20)
    }
}
