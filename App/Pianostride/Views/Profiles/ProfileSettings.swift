import AppKit
import Persistence
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Profiles: List with picture, name, and “active”; create, edit, switch. Deliberately simple:
/// Name, picture, Reset, Delete – a family Mac doesn’t need anything more.
struct ProfileSettings: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var editing: ProfileEntry?
    @State private var pendingSwitch: ProfileEntry?
    @State private var message: ProfileMessage?

    var body: some View {
        let profiles = model.profiles
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            SettingsGroup(title: "Profiles", footer: "Every profile has its own progress: learning path, medals, daily plan, training, practice history, own sheet music and recordings. Calibration, audio and appearance apply to all profiles on this Mac.") {
                ForEach(profiles.list.profiles) { entry in
                    ProfileSettingsRow(entry: entry, isCurrent: entry.id == profiles.currentID,
                                       onSwitch: { pendingSwitch = entry }, onEdit: { editing = entry })
                    TwDivider()
                }
                if profiles.list.canAddProfile {
                    Button("Add Profile …") { adding = true }
                        .buttonStyle(.twSecondary)
                } else {
                    Text("There can be at most \(ProfileList.maxProfiles) profiles. Please delete one before adding another.")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            // Do not change or modify anything during a restart (the new instance takes over), but do so only
            // after data processing: Restore writes the profile list again at the end.
            .disabled(!profiles.dataWork.isIdle)
            SettingsGroup(title: "At Launch") {
                SettingsRow(title: "Ask at launch who is practicing",
                            detail: "Shows “Who Is Practicing Today?” when there are several profiles.",
                            info: "Off: Pianostride opens the most recently chosen profile.") {
                    Toggle("Ask at launch", isOn: Binding(
                        get: { profiles.list.askOnLaunch },
                        set: { ask in
                            do { try profiles.setAskOnLaunch(ask) } catch { message = .error(error) }
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            .disabled(!profiles.dataWork.isIdle)
            if let busy = profiles.busyText {
                InfoBanner(kind: .info, text: profiles.isRelaunching ? busy : "\(busy) After that, profiles can be switched and changed again.")
            }
            if let message {
                InfoBanner(kind: message.isError ? .warning : .info, text: message.text)
            }
            if let text = profiles.errorText {
                InfoBanner(kind: .warning, text: text)
            }
        }
        .sheet(isPresented: $adding) {
            ProfileNameSheet(title: "New Profile", confirmTitle: "Create", name: "") { name in
                let entry = try model.profiles.add(name: name)
                message = .info("The profile “\(entry.name)” has been created. Switching relaunches Pianostride.")
            }
        }
        .sheet(item: $editing) { entry in
            ProfileEditorSheet(id: entry.id, report: { message = $0 })
                .environment(model)
        }
        .profileSwitchConfirmation($pendingSwitch)
    }
}

/// Feedback under the list (success or error).
struct ProfileMessage: Equatable {
    var text: String
    var isError: Bool

    static func info(_ text: String) -> ProfileMessage { ProfileMessage(text: text, isError: false) }
    static func error(_ error: any Error) -> ProfileMessage {
        ProfileMessage(text: error.localizedDescription, isError: true)
    }
}

private struct ProfileSettingsRow: View {
    var entry: ProfileEntry
    var isCurrent: Bool
    var onSwitch: () -> Void
    var onEdit: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            ProfileAvatarView(entry: entry, size: 36)
            Text(entry.name).font(Theme.Typo.body.weight(.medium)).foregroundStyle(Theme.Palette.ink).lineLimit(1)
            if isCurrent {
                TwBadge(text: "active", tone: .brand)
            }
            Spacer(minLength: Theme.Space.s)
            if !isCurrent {
                Button("Switch …", action: onSwitch)
                    .buttonStyle(.twSecondary)
                    .help("Pianostride relaunches for this")
                    .accessibilityLabel("Switch to \(entry.name)")
            }
            Button("Edit …", action: onEdit)
                .buttonStyle(.twQuiet)
                .accessibilityLabel("Edit \(entry.name)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isCurrent ? "\(entry.name), active" : entry.name)
    }
}

/// Edit a profile: Name, image (symbol with color or your own image), toggle, reset, delete. Reads the
/// profile live from the list so that changes are immediately visible in the sheet.
private struct ProfileEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: String
    var report: (ProfileMessage) -> Void
    @State private var name = ""
    @State private var color: ProfileColor = .teal
    @State private var confirmReset = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var message: ProfileMessage?
    /// Question inside the sheet itself: a dialog that should only appear after the sheet has closed would
    /// easily get lost on macOS.
    @State private var pendingSwitch: ProfileEntry?

    var body: some View {
        if let entry = model.profiles.list.profile(id) {
            editor(entry)
        } else {
            VStack(spacing: Theme.Space.m) {
                Text("This profile no longer exists.")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Theme.Space.xl)
        }
    }

    private func editor(_ entry: ProfileEntry) -> some View {
        let isCurrent = entry.id == model.profiles.currentID
        return VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(spacing: Theme.Space.m) {
                ProfileAvatarView(entry: entry, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                    Text(isCurrent ? "Currently open" : "Not open").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text("Name").font(Theme.Typo.heading)
                HStack {
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { rename(entry) }
                        .accessibilityLabel("Profile name")
                    Button("Rename") { rename(entry) }
                        .buttonStyle(.twSecondary)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines) == entry.name)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Profile Picture").font(Theme.Typo.heading)
                symbolGrid(entry)
                colorRow(entry)
                HStack(spacing: Theme.Space.s) {
                    Button("Choose Image …") { chooseImage(entry) }
                        .buttonStyle(.twSecondary)
                    InfoTip(text: "A photo or image from your Mac. A smaller copy is made, the original stays.")
                }
            }

            TwDivider()

            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if !isCurrent {
                    HStack(spacing: Theme.Space.s) {
                        Button("Switch to This Profile …") { pendingSwitch = entry }
                            .buttonStyle(.twSecondary)
                        Text("Pianostride relaunches for this.").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
                HStack(spacing: Theme.Space.s) {
                    Button("Reset Progress …", role: .destructive) { confirmReset = true }
                        .buttonStyle(.tw(.destructive))
                    Text("Starts again from zero – with a safety copy.").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
                if entry.isMain {
                    Text("The first profile can't be deleted: it contains the microphone and keyboard calibration for everyone.")
                        .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Button("Delete Profile …", role: .destructive) { confirmDelete = true }
                        .buttonStyle(.tw(.destructive))
                }
            }
            // If data processing is running elsewhere (e.g., daily backup), wait, then switch, reset, and
            // delete.
            .disabled(!model.profiles.dataWork.isIdle)
            if !busy, let text = model.profiles.busyText, !model.profiles.isRelaunching {
                Text(text).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }

            if busy {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Creating safety copy …").foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            if let message {
                InfoBanner(kind: message.isError ? .warning : .info, text: message.text)
            }
            if let text = model.profiles.errorText {
                InfoBanner(kind: .warning, text: text)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 500)
        .twSheet()
        .disabled(busy || model.profiles.isRelaunching)
        .onAppear {
            name = entry.name
            if case .symbol(_, let c) = entry.avatar { color = c }
        }
        .profileSwitchConfirmation($pendingSwitch)
        .confirmationDialog("Reset the progress of “\(entry.name)”?", isPresented: $confirmReset,
                            titleVisibility: .visible) {
            Button("Reset", role: .destructive) { reset(entry) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Learning path, medals, practice history, daily plan and training levels of \(entry.name) start again from zero. "
                + "Own sheet music, recordings and the calibration stay. Pianostride creates a safety copy first "
                + "(Settings → Data → Safety Copies)."
                + (isCurrent ? " Then Pianostride relaunches." : ""))
        }
        .confirmationDialog("Delete profile “\(entry.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) { delete(entry) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The profile disappears from Pianostride along with its progress, its own sheet music and recordings. "
                + "Pianostride creates a safety copy including recordings first (Settings → Data → Safety Copies)."
                + (isCurrent ? " Then Pianostride relaunches with “\(model.profiles.list.main.name)”." : ""))
        }
    }

    private var selectedSymbol: String? {
        guard case .symbol(let s, _)? = model.profiles.list.profile(id)?.avatar else { return nil }
        return s
    }

    private func symbolGrid(_ entry: ProfileEntry) -> some View {
        let selected = selectedSymbol
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(40), spacing: Theme.Space.s), count: 8),
                         alignment: .leading, spacing: Theme.Space.s) {
            ForEach(ProfileAvatar.pickerSymbols, id: \.self) { symbol in
                Button {
                    run { try model.profiles.setSymbol(symbol, color: color, for: entry.id) }
                } label: {
                    SymbolAvatar(symbol: symbol, color: color, size: 34)
                        .overlay(Circle().strokeBorder(Theme.Palette.brand, lineWidth: symbol == selected ? 3 : 0).padding(-4))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Symbol \(ProfileAvatar.symbolTitle(symbol))")
                .accessibilityAddTraits(symbol == selected ? .isSelected : [])
            }
        }
    }

    /// Choose color: With a symbol, it works immediately; with your own image, it only colors the selection
    /// so that a click on a color does not inadvertently replace the photo.
    private func colorRow(_ entry: ProfileEntry) -> some View {
        HStack(spacing: Theme.Space.m) {
            ForEach(ProfileColor.allCases, id: \.self) { c in
                Button {
                    color = c
                    if let symbol = selectedSymbol {
                        run { try model.profiles.setSymbol(symbol, color: c, for: entry.id) }
                    }
                } label: {
                    Circle().fill(c.color)
                        .frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(c == color ? 0.75 : 0), lineWidth: 2).padding(-4))
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Color \(c.title)")
                .accessibilityAddTraits(c == color ? .isSelected : [])
            }
        }
    }

    private func chooseImage(_ entry: ProfileEntry) {
        let panel = NSOpenPanel()
        panel.title = "Choose Profile Picture"
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { try model.profiles.setImage(from: url, for: entry.id) }
    }

    private func rename(_ entry: ProfileEntry) {
        guard run({ try model.profiles.rename(entry.id, to: name) }) else { return }
        name = model.profiles.list.profile(entry.id)?.name ?? name
    }

    private func reset(_ entry: ProfileEntry) {
        busy = true
        message = nil
        Task {
            do {
                let folder = try await model.profiles.resetProgress(of: entry.id)
                message = .info("The progress of “\(entry.name)” has been reset. Safety copy: \(folder.lastPathComponent).")
            } catch {
                message = .error(error)
            }
            busy = false
        }
    }

    private func delete(_ entry: ProfileEntry) {
        do {
            let folder = try model.profiles.delete(entry.id)
            report(.info("The profile “\(entry.name)” has been deleted. Safety copy: \(folder.lastPathComponent)."))
            dismiss()
        } catch {
            message = .error(error)
        }
    }

    @discardableResult
    private func run(_ action: () throws -> Void) -> Bool {
        do {
            try action()
            message = nil
            return true
        } catch {
            message = .error(error)
            return false
        }
    }
}
