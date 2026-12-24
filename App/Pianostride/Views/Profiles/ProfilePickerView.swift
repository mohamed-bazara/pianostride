import Persistence
import SwiftUI

/// "Who is practicing today?" – Profile selection at startup like in Chrome (only with multiple profiles and
/// "Ask at startup," see `ProfileLaunch.shouldAsk`). Nothing is opened until the selection is made: no
/// database, no microphone.
struct ProfilePickerView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var errorText: String?

    var body: some View {
        let profiles = model.profiles
        VStack(spacing: Theme.Space.xl) {
            Text("Who Is Practicing Today?")
                .font(Theme.Typo.display)
                .foregroundStyle(Theme.Palette.ink)
            HStack(alignment: .top, spacing: Theme.Space.l) {
                ForEach(profiles.list.profiles) { entry in
                    Button { choose(entry) } label: {
                        ProfileTile(title: entry.name) { ProfileAvatarView(entry: entry, size: 96) }
                    }
                    .buttonStyle(ProfileTileStyle())
                    .accessibilityLabel("Practice as \(entry.name)")
                }
                if profiles.list.canAddProfile {
                    Button { adding = true } label: {
                        ProfileTile(title: "Add Profile", secondary: true) {
                            Circle()
                                .strokeBorder(Theme.Palette.lineStrong, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                                .overlay(Image(systemName: "plus").font(.system(size: 34, weight: .medium)).foregroundStyle(Theme.Palette.inkSoft))
                                .frame(width: 96, height: 96)
                        }
                    }
                    .buttonStyle(ProfileTileStyle())
                    .accessibilityLabel("Add Profile")
                }
            }
            .disabled(profiles.isRelaunching)
            Toggle("Ask at launch", isOn: Binding(
                get: { profiles.list.askOnLaunch },
                set: { ask in run { try profiles.setAskOnLaunch(ask) } }))
                .toggleStyle(.calmSwitch)
                .font(Theme.Typo.meta)
                .foregroundStyle(Theme.Palette.inkSoft)
                .fixedSize()
                .help("Off: Pianostride opens the most recently chosen profile right at launch. You can switch at the bottom of the sidebar.")
            if profiles.isRelaunching {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Pianostride is relaunching with this profile …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            if let text = errorText ?? profiles.errorText {
                InfoBanner(kind: .warning, text: text).frame(maxWidth: 520)
            }
        }
        .padding(Theme.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Palette.page)
        .sheet(isPresented: $adding) {
            ProfileNameSheet(title: "New Profile", confirmTitle: "Create", name: "") { name in
                try model.profiles.add(name: name)
            }
        }
    }

    /// The already opened profile starts immediately; another starts the app again
    /// (`ProfileService.switchTo`).
    private func choose(_ entry: ProfileEntry) {
        errorText = nil
        if entry.id == model.profiles.currentID {
            model.profiles.keepCurrentSelected()
            model.finishProfileChoice()
        } else {
            run { try model.profiles.switchTo(entry.id) }
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { errorText = error.localizedDescription }
    }
}

/// Tile of choice: large picture, name underneath.
private struct ProfileTile<Picture: View>: View {
    var title: String
    var secondary = false
    @ViewBuilder var image: Picture

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            image
            Text(title)
                .font(Theme.Typo.heading)
                .foregroundStyle(secondary ? Theme.Palette.inkSoft : Theme.Palette.ink)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(width: 132)
        .padding(Theme.Space.m)
        .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// Quiet highlight when swiping and clicking (no blue system button).
private struct ProfileTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Tile(configuration: configuration) }

    private struct Tile: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .fill(hovering || configuration.isPressed ? Theme.Palette.card : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .strokeBorder(hovering || configuration.isPressed ? Theme.Palette.line : Color.clear))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .onHover { hovering = $0 }
        }
    }
}

/// Small sheet for a profile name (create or rename). Errors – empty, duplicate, already five profiles –
/// appear directly below; the sheet then remains open.
struct ProfileNameSheet: View {
    var title: String
    var confirmTitle: String
    var onConfirm: (String) throws -> Void
    @State private var name: String
    @State private var errorText: String?
    @Environment(\.dismiss) private var dismiss

    init(title: String, confirmTitle: String, name: String, onConfirm: @escaping (String) throws -> Void) {
        self.title = title
        self.confirmTitle = confirmTitle
        self.onConfirm = onConfirm
        _name = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit(confirm)
                .accessibilityLabel("Profile name")
            if let errorText {
                Text(errorText).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.wrongInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.twSecondary)
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: confirm)
                    .buttonStyle(.twPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 348)
        .twSheet()
    }

    private func confirm() {
        do {
            try onConfirm(name)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
