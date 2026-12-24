import Persistence
import SwiftUI

/// Active profile at the bottom of the sidebar: image and name; a click shows the other profiles to switch
/// and "Manage profiles ...".
///
/// Why a popover instead of `Menu`? A macOS menu only shows text and an icon on the button—your own profile
/// picture and the pictures of other profiles were lost, and that's exactly what you recognize.
struct ProfileSidebarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var showMenu = false
    @State private var pendingSwitch: ProfileEntry?

    var body: some View {
        let profiles = model.profiles
        let current = profiles.current
        // The demand depends on the surrounding stack, not on the button with the popover: This way, the
        // closing popover and the dialog do not get in the way.
        VStack(spacing: 0) {
            Button { showMenu.toggle() } label: {
                HStack(spacing: Theme.Space.s) {
                    ProfileAvatarView(entry: current, size: 26)
                    Text(current.name).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
                .padding(.horizontal, Theme.Space.s)
                .padding(.vertical, Theme.Space.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Do not select anything during a restart (a second switch started another instance), and only
            // after the end of data work (restore, reset, delete, backup).
            .disabled(!profiles.dataWork.isIdle)
            .padding(.horizontal, Theme.Space.s)
            .padding(.vertical, Theme.Space.s)
            .accessibilityLabel("Profile: \(current.name)")
            .accessibilityHint("Switch profile or manage profiles")
            .help(profiles.busyText ?? "Switch or manage profiles")
            .popover(isPresented: $showMenu, arrowEdge: .top) {
                menu(current: current, others: profiles.list.profiles.filter { $0.id != current.id })
            }
        }
        // Main window: a failed restart appears here too (the settings show it as a notice).
        .profileSwitchConfirmation($pendingSwitch, showsRelaunchErrors: true)
    }

    private func menu(current: ProfileEntry, others: [ProfileEntry]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if !others.isEmpty {
                Text("Switch To").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    .padding(.horizontal, Theme.Space.s)
                ForEach(others) { entry in
                    Button {
                        showMenu = false
                        // Ask only after closing the pop-up (avoid two windows at the same time).
                        Task { @MainActor in pendingSwitch = entry }
                    } label: {
                        HStack(spacing: Theme.Space.s) {
                            ProfileAvatarView(entry: entry, size: 24)
                            Text(entry.name).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Theme.Space.s)
                        .padding(.vertical, Theme.Space.xs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Switch to \(entry.name)")
                }
                TwDivider().padding(.vertical, Theme.Space.xs)
            }
            Button {
                showMenu = false
                ProfileSettingsLink.open(openSettings)
            } label: {
                Label("Manage Profiles …", systemImage: "person.2")
                    .padding(.horizontal, Theme.Space.s)
                    .padding(.vertical, Theme.Space.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(Theme.Space.s)
        .frame(width: 230)
    }
}

/// Open the settings in the "Profiles" section.
enum ProfileSettingsLink {
    @MainActor
    static func open(_ openSettings: OpenSettingsAction) {
        UserDefaults.standard.set(SettingsTab.profiles.rawValue, forKey: SettingsTab.storageKey)
        openSettings()
    }
}

extension View {
    /// Request before profile change: The app restarts, and an ongoing exercise ends.
    func profileSwitchConfirmation(_ pending: Binding<ProfileEntry?>, showsRelaunchErrors: Bool = false) -> some View {
        modifier(ProfileSwitchConfirmation(pending: pending, showsRelaunchErrors: showsRelaunchErrors))
    }
}

private struct ProfileSwitchConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var pending: ProfileEntry?
    var showsRelaunchErrors: Bool
    @State private var errorText: String?

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Switch to “\(pending?.name ?? "")”?",
                                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                                titleVisibility: .visible, presenting: pending) { entry in
                Button("Switch") {
                    do { try model.profiles.switchTo(entry.id) } catch { errorText = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) { pending = nil }
            } message: { entry in
                Text("Pianostride relaunches and opens the progress of \(entry.name). Whatever you are practicing right now ends.")
            }
            .alert("Can't Switch Profiles", isPresented: Binding(
                get: { errorText != nil || (showsRelaunchErrors && model.profiles.errorText != nil) },
                set: { if !$0 { errorText = nil; model.profiles.clearError() } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? model.profiles.errorText ?? "")
            }
    }
}
