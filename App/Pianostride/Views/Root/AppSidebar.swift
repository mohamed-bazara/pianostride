import SwiftUI

/// Own side bar (docs/DESIGN.md): Ivory surface, symbol + name, selection as petrol pill, profile at the
/// bottom.
///
/// Why no system `List`? Its selection follows the system accent color and its background is a material that
/// ImageRenderer (visual check by snapshots) does not draw. This bar is pure SwiftUI, looks the same in the
/// app and in snapshots and stays usable: click, ⌘1–⌘7 (View menu), ↑/↓ when it has the focus, VoiceOver
/// (buttons with “selected”).
struct AppSidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: AppSection
    /// For snapshots: Space for the window buttons at the top because there's no real window around them.
    var topInset: CGFloat = 0
    @FocusState private var focused: Bool

    static let groups: [(title: String?, items: [AppSection])] = [
        (nil, [.today, .path, .library, .training]),
        ("Yours", [.workshop, .dashboard]),
        (nil, [.setup]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                ForEach(Self.groups.indices, id: \.self) { g in
                    group(Self.groups[g].title, Self.groups[g].items)
                }
            }
            .padding(.horizontal, Theme.Space.s)
            .padding(.top, topInset + Theme.Space.s)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(by: 1) }
            .onKeyPress(.upArrow) { move(by: -1) }
            // If an exercise fills the window, you must not change the area invisibly using ↑/↓.
            .onChange(of: model.activity == nil) { _, idle in if !idle { focused = false } }
            Spacer(minLength: Theme.Space.l)
            TwDivider().padding(.horizontal, Theme.Space.m)
            ProfileSidebarMenu()
                .foregroundStyle(Theme.Palette.sidebarInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Palette.sidebar.ignoresSafeArea())
    }

    private func group(_ title: String?, _ items: [AppSection]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.Palette.inkSoft)
                    .padding(.leading, 12)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(items) { item in
                SidebarRow(section: item, selected: item == selection) {
                    selection = item
                    focused = true
                }
            }
        }
    }

    private func move(by step: Int) -> KeyPress.Result {
        guard model.activity == nil else { return .ignored }
        let order = Self.groups.flatMap(\.items)
        guard let i = order.firstIndex(of: selection) else { return .ignored }
        let next = min(max(0, i + step), order.count - 1)
        selection = order[next]
        return .handled
    }
}

/// A line of the footer: Symbol + Name; chosen as Petrol pill with `onBrand` text.
private struct SidebarRow: View {
    var section: AppSection
    var selected: Bool
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(selected ? Theme.Palette.onBrand : Theme.Palette.inkSoft)
                Text(section.title)
                    .font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.Palette.onBrand : Theme.Palette.sidebarInk)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("\(section.title) (⌘\(String(section.shortcut.character)))")
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private var fill: Color {
        if selected { return Theme.Palette.brand }
        return hovered ? Theme.Palette.fill : .clear
    }
}
