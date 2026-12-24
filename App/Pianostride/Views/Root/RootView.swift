import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    /// Notice “Data not opened” acknowledged (it appears once per window).
    @State private var dataErrorSeen = false

    var body: some View {
        // Multiple profiles: first "Who's practicing today?", then the app (see
        // `AppModel.awaitingProfileChoice`).
        if model.awaitingProfileChoice {
            ProfilePickerView()
        } else if model.waitingForOtherInstance {
            OtherInstanceWaitView()
        } else {
            // Lesson, player, and games in the entire window (`ActivityHost`). The areas remain below (state,
            // navigation, no `onDisappear`), but are invisible, without clicks, keyboard shortcuts, and
            // tooltips; the window's toolbar disappears for that time.
            let inActivity = model.activity != nil
            ZStack {
                main
                    .opacity(inActivity ? 0 : 1)
                    .allowsHitTesting(!inActivity)
                    .disabled(inActivity)
                    .accessibilityHidden(inActivity)
                if inActivity {
                    ActivityHost()
                }
            }
            .toolbar(inActivity ? .hidden : .automatic, for: .windowToolbar)
        }
    }

    private var main: some View {
        @Bindable var model = model
        @Bindable var onboarding = model.onboarding
        return NavigationSplitView {
            // Custom sidebar (ivory, petrol pill, profile at the bottom) – see AppSidebar.swift.
            AppSidebar(selection: $model.selectedSection)
                .navigationSplitViewColumnWidth(min: 190, ideal: 214, max: 260)
        } detail: {
            Self.detail(for: model.selectedSection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Palette.page)
                // Break notice once centrally for all areas (not per page).
                .healthNoticeInset()
                // Window title remains "Pianostride": The section title is already displayed as a serif title
                // on the page.
                .navigationTitle("Pianostride")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { model.showHeardKeys.toggle() } label: {
                            Label("Heard", systemImage: model.audio.isListening ? "ear.fill" : "ear")
                        }
                        .help("What the app hears right now (⌘⇧H)")
                        .popover(isPresented: $model.showHeardKeys, arrowEdge: .bottom) { HeardKeysPanel() }
                    }
                }
        }
        .sheet(isPresented: $onboarding.isPresented) { OnboardingFlowView().environment(model) }
        // If the database cannot be opened, the app will only continue running in memory. This must never
        // happen silently: Otherwise, you practice for days and nothing is saved.
        .alert("Your data could not be opened", isPresented: Binding(
            get: { model.data.error != nil && !dataErrorSeen },
            set: { if !$0 { dataErrorSeen = true } })) {
            Button("Quit Pianostride") { NSApplication.shared.terminate(nil) }
            Button("Continue Without Saving", role: .cancel) { dataErrorSeen = true }
        } message: {
            Text("What you practice now will not be saved. Your saved data and the backups stay unchanged.\n\n"
                + "Error: \(model.data.error ?? "")\n\nHelp: docs/RESTORE.md in the project folder.")
        }
    }

    @ViewBuilder
    static func detail(for section: AppSection) -> some View {
        switch section {
        case .today: TodayView()
        case .path: PathView()
        case .library: LibraryView()
        case .training: TrainingView()
        case .workshop: WorkshopView()
        case .dashboard: DashboardView()
        case .setup: SetupView()
        }
    }
}

/// The start waits until another keyboard input instance releases the data
/// (`AppModel.waitingForOtherInstance`) – just a moment after a restart. If it takes longer, here is what to
/// do.
private struct OtherInstanceWaitView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            ProgressView()
            Text("Starting Pianostride …").font(.title2.weight(.semibold))
            if model.otherInstanceStillRunning {
                Text("Pianostride is open a second time, for example after switching profiles. This window only opens your data once the other one has quit – so two never work on it at the same time and nothing gets deleted. Please quit the other Pianostride (⌘Q); it then continues here by itself.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520)
                Button("Quit This Pianostride") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(Theme.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
