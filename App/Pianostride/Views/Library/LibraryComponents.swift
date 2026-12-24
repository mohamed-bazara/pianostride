import Persistence
import SwiftUI

// Building blocks of the Library.
//
// Why use custom buttons, fields, and progress bars instead of system controls? ImageRenderer (snapshot
// preview) does not render AppKit controls. These components are pure SwiftUI and look the same in the app
// and in the snapshot. Menus remain real macOS menus (keyboard navigation, VoiceOver) and only show their
// label in the snapshot.

/// Button style of the Library: compact, rounded; `prominent` = main action.
struct LibraryButtonStyle: ButtonStyle {
    enum Kind { case prominent, normal, quiet, link, destructive }
    var kind: Kind = .normal
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        LibraryButtonBody(kind: kind, large: large, pressed: configuration.isPressed) { configuration.label }
    }
}

/// Wrapper for `TwButtonBody`: prominent = `.primary`, normal = `.secondary`, quiet/link/destructive are
/// named the same.
struct LibraryButtonBody<Label: View>: View {
    var kind: LibraryButtonStyle.Kind
    var large = false
    var pressed = false
    @ViewBuilder var label: Label

    var body: some View {
        TwButtonBody(kind: twKind, size: large ? .large : .small, pressed: pressed) { label }
    }

    private var twKind: TwButtonStyle.Kind {
        switch kind {
        case .prominent: return .primary
        case .normal: return .secondary
        case .quiet: return .quiet
        case .link: return .link
        case .destructive: return .destructive
        }
    }
}

/// Small label (stage, test status, type) - cover for `TwBadge`.
struct LibraryBadge: View {
    var text: String
    var symbol: String?
    var tint: Color = .secondary

    var body: some View {
        TwBadge(text: text, symbol: symbol, tone: tint == .secondary ? .neutral : .custom(tint))
    }
}

/// Medal as a round badge.
struct MedalBadge: View {
    var medal: Medal
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            Circle().fill(medal == .noMedal ? Theme.Palette.fill : medal.tint.opacity(0.16))
            Image(systemName: medal.symbol)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(medal == .noMedal ? Theme.Palette.inkFaint : medal.tint)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(medal == .noMedal ? "No medal yet" : "\(medal.displayName) medal")
    }
}

/// Progress bars - wrapper for `TwProgressBar`.
struct LibraryProgressBar: View {
    var value: Double
    var tint: Color = Theme.Palette.brand
    var height: CGFloat = 6

    var body: some View {
        TwProgressBar(value: value, tint: tint, height: height)
    }
}

/// Input field with its own area (static in the snapshot).
struct LibraryTextField: View {
    var title: String
    var prompt: String
    @Binding var text: String
    var symbol: String?
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).foregroundStyle(Theme.Palette.inkSoft) }
            if isSnapshot {
                Text(text.isEmpty ? prompt : text)
                    .foregroundStyle(text.isEmpty ? Theme.Palette.inkFaint : Theme.Palette.ink)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(title, text: $text, prompt: Text(prompt))
                    .textFieldStyle(.plain)
            }
        }
        .font(Theme.Typo.body)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .foregroundStyle(Theme.Palette.ink)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.Palette.lineStrong))
        .accessibilityLabel(title)
    }
}

/// Checkbox switch (pure SwiftUI).
struct LibraryCheckbox: View {
    var title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isOn ? Theme.Palette.brand : Theme.Palette.inkSoft)
                    .font(Theme.Typo.body)
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Segmented selection - Wrapper for `TwSegmented`.
struct LibrarySegmented<Value: Hashable>: View {
    var options: [(Value, String, String?)]
    @Binding var selection: Value

    var body: some View {
        TwSegmented(options.map { .init($0.0, $0.1, symbol: $0.2) }, selection: $selection)
    }
}

/// Menu with chip label (only the label in the snapshot).
struct LibraryMenu<Content: View>: View {
    var title: String
    var symbol: String?
    var active = false
    /// Large like `LibraryButtonStyle(large: true)` (frame button) - for rows with large buttons.
    var large = false
    @ViewBuilder var content: Content
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        if isSnapshot {
            label
        } else {
            Menu { content } label: { label }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
        }
    }

    @ViewBuilder
    private var label: some View {
        if large {
            LibraryButtonBody(kind: .normal, large: true) {
                HStack(spacing: 6) {
                    if let symbol { Image(systemName: symbol) }
                    Text(title)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
        } else {
            chipLabel
        }
    }

    private var chipLabel: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(title)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.Palette.inkSoft)
        }
        .font(.system(size: 13, weight: active ? .semibold : .medium, design: .rounded))
        .foregroundStyle(active ? Theme.Palette.brand : Theme.Palette.ink)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(active ? Theme.Palette.brandSoft : Theme.Palette.fill,
                    in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Section title with optional additional text on the right - `SectionTitle` wrapper.
struct LibrarySectionHeader<Trailing: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        SectionTitle(title: title, subtitle: subtitle) { trailing }
    }
}

extension LibrarySectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Grid with a fixed number of columns (static, so it renders in the snapshot as well).
struct LibraryGrid<Item: Identifiable, Cell: View>: View {
    var items: [Item]
    var columns: Int = 3
    var spacing: CGFloat = Theme.Space.l
    @ViewBuilder var cell: (Item) -> Cell

    var body: some View {
        let rows = stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: spacing) {
                    // minWidth 0: all columns the same width, so that the columns flow from row to row.
                    ForEach(row) { item in
                        cell(item).frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    ForEach(0..<(columns - row.count), id: \.self) { _ in Color.clear.frame(minWidth: 0, maxWidth: .infinity, maxHeight: 1) }
                }
                // Cards of equal height per row.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
