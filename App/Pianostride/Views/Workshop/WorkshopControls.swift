import SwiftUI

// Small, self-drawn control elements for workshop, progress and settings.
//
// Why not always use the AppKit control elements (segmented picker, stepper, toggle)? They are NSView-based
// and appear in the snapshot images (ImageRenderer) only as placeholders. These SwiftUI variants look the
// same in the app and in the Inspector, follow the system colors (accent color, light/dark), and remain
// controllable via the keyboard and VoiceOver.

/// Segmented selection across the full width - cover for `TwSegmented`.
struct ChoiceBar<Value: Hashable>: View {
    var options: [(value: Value, title: String)]
    @Binding var selection: Value
    var compact = false

    var body: some View {
        TwSegmented(options.map { .init($0.value, $0.title) }, selection: $selection, fillWidth: true,
                    size: compact ? .small : .regular)
    }
}

/// "− Value +" instead of stepper.
struct PlusMinusStepper: View {
    var label: String
    var canDecrease = true
    var canIncrease = true
    var decrease: () -> Void
    var increase: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: decrease) { Image(systemName: "minus").frame(width: 26, height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .disabled(!canDecrease)
                .accessibilityLabel("Less")
            Text(label)
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 52)
                .padding(.horizontal, 4)
            Button(action: increase) { Image(systemName: "plus").frame(width: 26, height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .disabled(!canIncrease)
                .accessibilityLabel("More")
        }
        .font(Theme.Typo.meta)
        .background(Theme.Palette.fill, in: Capsule())
        .accessibilityElement(children: .contain)
    }
}

/// Switch in macOS style, hand drawn (switch only).
struct CalmSwitch: View {
    @Binding var isOn: Bool
    var accessibilityTitle: String

    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule()
                .fill(isOn ? Theme.Palette.brand : Theme.Palette.track)
                .frame(width: 34, height: 20)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(isOn ? "an" : "off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Slide control, self-drawn (drag, click, arrow keys over VoiceOver).
struct CalmSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 0
    var accessibilityTitle: String
    var valueText: String
    /// Reports the start (`true`) and end (`false`) of the pull, for example for a test tone when releasing.
    var onEditingChanged: ((Bool) -> Void)?

    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let span = range.upperBound - range.lowerBound
            let fraction = span > 0 ? (min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound) / span : 0
            let knob: CGFloat = 18
            let x = (geo.size.width - knob) * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.track).frame(height: 4)
                Capsule().fill(Theme.Palette.brand).frame(width: x + knob / 2, height: 4)
                Circle()
                    .fill(Theme.Palette.raised)
                    .overlay(Circle().strokeBorder(Theme.Palette.lineStrong))
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(x: x)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if !dragging { dragging = true; onEditingChanged?(true) }
                let f = min(1, max(0, (g.location.x - knob / 2) / max(1, geo.size.width - knob)))
                set(range.lowerBound + span * f)
            }.onEnded { _ in
                dragging = false
                onEditingChanged?(false)
            })
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            let delta = step > 0 ? step : (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: set(value + delta)
            case .decrement: set(value - delta)
            @unknown default: break
            }
        }
    }

    private func set(_ v: Double) {
        var x = min(range.upperBound, max(range.lowerBound, v))
        if step > 0 { x = (x / step).rounded() * step }
        if x != value { value = x }
    }
}

/// Toggle style: Label on the left, switch on the right (as in system settings).
struct CalmSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Space.s) {
            configuration.label
            Spacer(minLength: Theme.Space.s)
            CalmSwitch(isOn: configuration.$isOn, accessibilityTitle: "")
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityValue(configuration.isOn ? "an" : "off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

extension ToggleStyle where Self == CalmSwitchStyle {
    static var calmSwitch: CalmSwitchStyle { CalmSwitchStyle() }
}

/// Snapshot: Align the content at the top and trim at the bottom (instead of running through the middle).
private struct WorkshopSnapshotTop: ViewModifier {
    @Environment(\.isSnapshot) private var isSnapshot

    func body(content: Content) -> some View {
        if isSnapshot {
            GeometryReader { geo in
                content.fixedSize(horizontal: false, vertical: true)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .clipped()
        } else {
            content
        }
    }
}

extension View {
    func workshopSnapshotTop() -> some View { modifier(WorkshopSnapshotTop()) }
}
