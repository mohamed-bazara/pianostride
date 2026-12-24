import SwiftUI

// Common building blocks of the design profile "Ivory & Petrol" (docs/DESIGN.md).
//
// Everything here is pure SwiftUI: ImageRenderer (snapshot view inspection, tools/snapshot-ui.sh) does not
// draw any AppKit controls (system switches, segmented pickers, menus). The older components of the areas
// (`LibraryButtonStyle`, `ChipButtonStyle`, `WegSegmented`, `LibraryProgressBar` …) are thin wrappers around
// the components here.

// MARK: - Card

/// Rounded card: `card` area, `line` border, corner 14 — the basic building block of overview pages.
struct CardModifier: ViewModifier {
    var padding: CGFloat = Theme.Space.l
    var fill: Color = Theme.Palette.card

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
    }
}

extension View {
    func card(padding: CGFloat = Theme.Space.l) -> some View { modifier(CardModifier(padding: padding)) }
    /// Card with its own area (e.g., `Theme.Palette.brandSoft` for a highlighted card).
    func card(padding: CGFloat = Theme.Space.l, fill: Color) -> some View {
        modifier(CardModifier(padding: padding, fill: fill))
    }
}

// MARK: - Divider

/// Hairline (1 pt) in `Palette.line` – instead of `Divider()`, whose system gray looks cold ivory. In menus,
/// `Divider()` remains (macOS draws the separator there).
struct TwDivider: View {
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(Theme.Palette.line)
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
            .accessibilityHidden(true)
    }
}

// MARK: - Popup sheet

extension View {
    /// Frame of a pop-up sheet (`.sheet`): a shared sheet area (`card`) extending to the edges instead of the
    /// gray system window – it stands out brightly or darkly from the side below it –, Petrol as a tint for
    /// remaining system control elements. Set at the root of the sheet (after `.frame(width:)`). `surface:
    /// Theme.Palette.page` only for window-filling flows with their own cards (first launch).
    func twSheet(surface: Color = Theme.Palette.card) -> some View {
        self
            .background(surface)
            .presentationBackground(surface)
            .tint(Theme.Palette.brand)
    }
}

// MARK: - Side head and side

/// Page header: Serif title (`Typo.display`), at most one short subtitle line, optional ⓘ and an action on
/// the right.
struct PageHeader<Trailing: View>: View {
    var title: String
    var subtitle: String?
    /// Explanation behind an ⓘ next to the title (instead of permanent gray text).
    var info: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(title)
                        .font(Theme.Typo.display)
                        .foregroundStyle(Theme.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let info { InfoTip(text: info) }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.Palette.inkSoft)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Theme.Space.m)
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, info: String? = nil) {
        self.init(title: title, subtitle: subtitle, info: info) { EmptyView() }
    }
}

/// Snapshot mode (ImageRenderer cannot render scroll views).
extension EnvironmentValues {
    @Entry var isSnapshot: Bool = false
}

/// Uniform side frame: side color, scrollable, centered, limited width for readability.
struct Page<Content: View, Trailing: View>: View {
    var title: String
    var subtitle: String?
    var info: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        Group {
            if isSnapshot {
                inner
            } else {
                ScrollView { inner }
            }
        }
        .background(Theme.Palette.page)
    }

    private var inner: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            PageHeader(title: title, subtitle: subtitle, info: info) { trailing }
            content
        }
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.vertical, Theme.Space.xl)
        .frame(maxWidth: Theme.contentMaxWidth)
        .frame(maxWidth: .infinity)
    }
}

extension Page where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, info: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, info: info, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Section title

/// Section header within a page: optional symbol (Petrol), title (`Typo.title`), at most one `inkSoft` line,
/// optional ⓘ and a little to the right.
struct SectionTitle<Trailing: View>: View {
    var title: String
    var symbol: String?
    var subtitle: String?
    var info: String?
    /// `.title` (Serif 22) for page sections, `.heading` (SF 16) for smaller groups.
    var style: Style = .title
    @ViewBuilder var trailing: Trailing

    enum Style { case title, heading }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: style == .title ? 17 : 14, weight: .semibold))
                    .foregroundStyle(Theme.Palette.brand)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(title)
                        .font(style == .title ? Theme.Typo.title : Theme.Typo.heading)
                        .foregroundStyle(Theme.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let info { InfoTip(text: info) }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Space.m)
            trailing
        }
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(title: String, symbol: String? = nil, subtitle: String? = nil, info: String? = nil, style: Style = .title) {
        self.init(title: title, symbol: symbol, subtitle: subtitle, info: info, style: style) { EmptyView() }
    }
}

// MARK: - Buttons

/// Button style of the design profile. Abbreviations: `.twPrimary` (Petrol, one on each side), `.twSecondary`
/// (frame), `.twQuiet` (text only); everything else via `.tw(_:size:)`.
struct TwButtonStyle: ButtonStyle {
    enum Kind {
        /// Petrol area, `onBrand` text - the main button on one side.
        case primary
        /// Card surface with frame.
        case secondary
        /// Text only (ink), area only when passing over.
        case quiet
        /// Only text in Petrol (reference, "More ...").
        case link
        /// Delete, Reset: Red with light area.
        case destructive
        /// As text: without side padding and without area, ink; when overlaid with petrol. It stands flush
        /// with, among other things, text (e.g., the setting line of a playing card) and may be cut off.
        case inline
        /// Like `.inline`, but in Petrol – reference grouped in or under text ("Skip first start").
        case inlineLink
        /// Start/stop recording: `Palette.record` area, white text (light to dark ≥ 4.5 : 1).
        case record
    }

    enum Size {
        /// 28 pt high (lists, bars).
        case small
        /// 32 pt high.
        case regular
        /// 38 pt high (end actions, main button on one side).
        case large
    }

    var kind: Kind = .secondary
    /// `nil` = from `.controlSize(…)` in the environment (`.large` → large, `.small`/`.mini` → small), so
    /// that `.buttonStyle(.twPrimary).controlSize(.large)` works like the system button.
    var size: Size?

    func makeBody(configuration: Configuration) -> some View {
        TwButtonBody(kind: kind, size: size, pressed: configuration.isPressed) { configuration.label }
    }
}

extension ButtonStyle where Self == TwButtonStyle {
    static var twPrimary: TwButtonStyle { TwButtonStyle(kind: .primary) }
    static var twSecondary: TwButtonStyle { TwButtonStyle(kind: .secondary) }
    static var twQuiet: TwButtonStyle { TwButtonStyle(kind: .quiet) }
    static func tw(_ kind: TwButtonStyle.Kind, size: TwButtonStyle.Size? = nil) -> TwButtonStyle {
        TwButtonStyle(kind: kind, size: size)
    }
}

/// Displaying a `TwButtonStyle` button (also for labels that should look like buttons).
struct TwButtonBody<Label: View>: View {
    var kind: TwButtonStyle.Kind
    /// `nil` = from the `controlSize` of the environment.
    var size: TwButtonStyle.Size? = nil
    var pressed = false
    @ViewBuilder var label: Label
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @State private var hovered = false

    private var resolvedSize: TwButtonStyle.Size {
        if let size { return size }
        switch controlSize {
        case .mini, .small: return .small
        case .large, .extraLarge: return .large
        default: return .regular
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        label
            .font(font)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: height)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay {
                if kind == .secondary && isEnabled { shape.strokeBorder(Theme.Palette.lineStrong) }
            }
            // Disabled: pale text on `track` instead of translucent (petrol on petrol was unreadable).
            .opacity(isEnabled && pressed ? 0.72 : 1)
            .contentShape(shape)
            .onHover { hovered = $0 }
            // Text-like buttons may be allowed to be truncated in width (use the label's
            // lineLimit/truncationMode).
            .fixedSize(horizontal: !isInline, vertical: true)
    }

    private var isInline: Bool { kind == .inline || kind == .inlineLink }

    private var height: CGFloat {
        switch resolvedSize {
        case .small: return 28
        case .regular: return 32
        case .large: return 38
        }
    }

    private var corner: CGFloat { resolvedSize == .large ? 10 : 8 }

    private var horizontalPadding: CGFloat {
        if isInline { return 0 }
        if kind == .link { return resolvedSize == .small ? 4 : 6 }
        switch resolvedSize {
        case .small: return 11
        case .regular: return 14
        case .large: return 18
        }
    }

    private var font: Font {
        switch resolvedSize {
        case .small: return .system(size: 13, weight: .semibold, design: .rounded)
        case .regular: return Theme.Typo.button
        case .large: return .system(size: 15, weight: .semibold, design: .rounded)
        }
    }

    private var foreground: Color {
        guard isEnabled else { return Theme.Palette.inkDisabled }
        switch kind {
        case .primary: return Theme.Palette.onBrand
        case .record: return Theme.Palette.onRecord
        case .secondary, .quiet: return Theme.Palette.ink
        case .link: return Theme.Palette.brand
        case .destructive: return Theme.Palette.wrongInk
        case .inline: return hovered && isEnabled ? Theme.Palette.brand : Theme.Palette.ink
        case .inlineLink: return hovered && isEnabled ? Theme.Palette.brand.opacity(0.8) : Theme.Palette.brand
        }
    }

    private var fill: Color {
        let hover = hovered && isEnabled
        if !isEnabled {
            switch kind {
            case .primary, .record, .secondary, .destructive: return Theme.Palette.track
            case .quiet, .link, .inline, .inlineLink: return .clear
            }
        }
        switch kind {
        case .primary: return hover ? Theme.Palette.brand.opacity(0.88) : Theme.Palette.brand
        case .record: return hover ? Theme.Palette.record.opacity(0.9) : Theme.Palette.record
        case .secondary: return hover ? Theme.Palette.raised : Theme.Palette.card
        case .quiet, .link: return hover ? Theme.Palette.fill : .clear
        case .destructive: return Theme.Palette.wrong.opacity(hover ? 0.16 : 0.10)
        case .inline, .inlineLink: return .clear
        }
    }
}

// MARK: - Segmented control

/// Segmented selection (instead of the AppKit picker): `track` as the track, the selected segment as a
/// lighter area (`Palette.segmentSelected`).
struct TwSegmented<Value: Hashable>: View {
    struct Option {
        var value: Value
        var title: String?
        var symbol: String?
        /// Tooltip and VoiceOver (e.g., for pure icon segments).
        var help: String?

        init(_ value: Value, _ title: String?, symbol: String? = nil, help: String? = nil) {
            self.value = value
            self.title = title
            self.symbol = symbol
            self.help = help
        }
    }

    enum Size { case small, regular, large }

    var options: [Option]
    var selection: Value
    /// Segments take up the full width (otherwise as wide as their content).
    var fillWidth = false
    var size: Size = .regular
    var onSelect: (Value) -> Void

    init(_ options: [Option], selection: Binding<Value>, fillWidth: Bool = false, size: Size = .regular) {
        self.options = options
        self.selection = selection.wrappedValue
        self.fillWidth = fillWidth
        self.size = size
        self.onSelect = { selection.wrappedValue = $0 }
    }

    init(_ options: [Option], selection: Value, fillWidth: Bool = false, size: Size = .regular,
         onSelect: @escaping (Value) -> Void) {
        self.options = options
        self.selection = selection
        self.fillWidth = fillWidth
        self.size = size
        self.onSelect = onSelect
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                let selected = option.value == selection
                Button { onSelect(option.value) } label: {
                    HStack(spacing: 5) {
                        if let s = option.symbol { Image(systemName: s) }
                        // Don't shrink (text ≥ 12 pt): Segments are at least as wide as their title.
                        if let t = option.title { Text(t).lineLimit(1).fixedSize() }
                    }
                    .font(.system(size: size == .small ? 12.5 : 13.5, weight: selected ? .semibold : .medium,
                                  design: .rounded))
                    .padding(.horizontal, size == .small ? 8 : 12)
                    .frame(minWidth: option.title == nil ? height - 4 : (fillWidth ? nil : 44), minHeight: height - 4)
                    .frame(maxWidth: fillWidth ? .infinity : nil)
                    .foregroundStyle(selected ? Theme.Palette.ink : Theme.Palette.inkSoft)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Theme.Palette.segmentSelected)
                                .shadow(color: .black.opacity(0.10), radius: 1, y: 0.5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option.help ?? "")
                .accessibilityLabel(option.help ?? option.title ?? "")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.Palette.track, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .fixedSize(horizontal: !fillWidth, vertical: true)
    }

    private var height: CGFloat {
        switch size {
        case .small: return 26
        case .regular: return 30
        case .large: return 34
        }
    }
}

// MARK: - Progress bar

/// Slim progress bar: `track` as the track, filled with petrol (or a custom color).
struct TwProgressBar: View {
    var value: Double
    var tint: Color = Theme.Palette.brand
    var height: CGFloat = 6
    /// Show at least one full point at a small value.
    var minimumVisible = true

    var body: some View {
        let v = max(0, min(1, value.isFinite ? value : 0))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.track)
                Capsule().fill(tint)
                    .frame(width: max(minimumVisible && v > 0 ? height : 0, geo.size.width * v))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((v * 100).rounded())) percent")
    }
}

// MARK: - Badge

/// Small capsule with symbol and text (status, stage, type).
struct TwBadge: View {
    enum Tone {
        /// Gray-neutral (`inkSoft` on `fill`).
        case neutral
        /// Petrol (selection, "next").
        case brand
        /// Brass (reward).
        case reward
        case correct
        case wrong
        /// Ocker: something is due ("weekly check due", "refreshment due").
        case attention
        /// Own color (text in the color, area 12%).
        case custom(Color)
    }

    var text: String
    var symbol: String?
    var tone: Tone = .neutral

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
            Text(text).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(background, in: Capsule())
        .fixedSize()
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return Theme.Palette.inkSoft
        case .brand: return Theme.Palette.brand
        case .reward: return Theme.Palette.brass
        case .correct: return Theme.Palette.correctInk
        case .wrong: return Theme.Palette.wrongInk
        case .attention: return Theme.Palette.attention
        case .custom(let c): return c
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return Theme.Palette.fill
        case .brand: return Theme.Palette.brandSoft
        case .reward: return Theme.Palette.brassSoft
        case .correct: return Theme.Palette.correctSoft
        case .wrong: return Theme.Palette.wrongSoft
        case .attention: return Theme.Palette.attentionSoft
        case .custom(let c): return c.opacity(0.12)
        }
    }
}

// MARK: - ⓘ-Explanation

/// ⓘ button with a popover for explanations that would otherwise be permanent gray text. In snapshot mode
/// only the symbol (popovers are AppKit windows).
struct InfoTip: View {
    var text: String
    var title: String?
    @State private var shown = false
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        if isSnapshot {
            icon
        } else {
            Button { shown.toggle() } label: { icon }
                .buttonStyle(.plain)
                .help(title ?? "Explanation")
                .accessibilityLabel(title ?? "Explanation")
                .accessibilityHint(text)
                .popover(isPresented: $shown, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        if let title { Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink) }
                        Text(text).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Theme.Space.l)
                    .frame(width: 320, alignment: .leading)
                }
        }
    }

    private var icon: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.Palette.inkSoft)
            .contentShape(Circle())
    }
}

// MARK: - Empty page

/// Empty state: symbol, a set, at most one action.
struct EmptyState: View {
    var symbol: String
    var text: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Theme.Palette.inkSoft)
                .accessibilityHidden(true)
            Text(text)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.Palette.inkSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.twSecondary)
            }
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Stars, metrics, notes

/// 0–3 stars (brass).
struct StarRow: View {
    var stars: Int
    var size: CGFloat = 12

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Image(systemName: i < stars ? "star.fill" : "star")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(i < stars ? Theme.Palette.brass : Theme.Palette.inkFaint.opacity(0.6))
            }
        }
        .accessibilityLabel("\(stars) of 3 stars")
    }
}

extension EnvironmentValues {
    /// In a `StatTileRow`: tile fills the row height.
    @Entry var statTileFillsRow: Bool = false
}

/// Rows of tiles of the same width and height: If a label breaks, the neighboring tiles grow with it instead
/// of one tile sticking out of the row.
struct StatTileRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) { content }
            .environment(\.statTileFillsRow, true)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Small metric tile.
struct StatTile: View {
    var value: String
    var label: String
    var symbol: String
    var tint: Color = Theme.Palette.brand
    @Environment(\.statTileFillsRow) private var fillsRow

    var body: some View {
        // In a row stacked vertically so that symbols and values are aligned on a single line, even if a
        // label breaks the alignment.
        HStack(alignment: fillsRow ? .top : .center, spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(Theme.Typo.heading)
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(Theme.Typo.number(size: 20)).foregroundStyle(Theme.Palette.ink)
                Text(label).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: fillsRow ? .infinity : nil, maxHeight: fillsRow ? .infinity : nil, alignment: .topLeading)
        .card(padding: Theme.Space.m)
    }
}

/// Note bar – only for conditions that require something (error, missing approval, calibration needed).
/// Explanations should be included in an `InfoTip`.
struct InfoBanner: View {
    enum Kind { case info, tip, warning }
    var kind: Kind = .info
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.m)
        .background(fill, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
    }

    private var symbol: String {
        switch kind {
        case .info: return "info.circle"
        case .tip: return "lightbulb"
        case .warning: return "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        switch kind {
        case .info: return Theme.Palette.brand
        case .tip: return Theme.Palette.brass
        case .warning: return Theme.Palette.wrongInk
        }
    }

    private var fill: Color {
        switch kind {
        case .info: return Theme.Palette.brandSoft
        case .tip: return Theme.Palette.brassSoft
        case .warning: return Theme.Palette.wrongSoft
        }
    }
}
