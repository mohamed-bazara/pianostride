import AppKit
import SwiftUI

@main
struct PianostrideApp: App {
    @State private var model = AppModel()

    init() {
        // A single main window: the lesson, player, and game are located in `AppModel.activities` and apply
        // to the entire program. A second window or tab would display and run them twice.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        WindowGroup("Pianostride", id: "main") {
            RootView()
                // Petrol also for system control elements; however, the character comes from Theme.Palette
                // (DESIGN.md).
                .tint(Theme.Palette.brand)
                .environment(model)
                // So large that the player doesn't cut anything out of the entire window (control bar, keyboard).
                .frame(minWidth: 1100, minHeight: 760)
                .onAppear {
                    model.launch()
                    SnapshotRunner.run(model: model, scenes: (AppSection.allCases.map { section in
                        SnapshotRunner.Scene(name: "section-\(section.rawValue)", section: section,
                                             view: AnyView(RootView.detail(for: section)))
                    } + [SnapshotRunner.Scene(name: "gallery", section: .setup, view: AnyView(DevGallery()))]
                      + SnapshotRunner.setupScenes + SnapshotRunner.playerScenes + SnapshotRunner.pathScenes
                      + SnapshotRunner.trainingScenes + SnapshotRunner.libraryScenes + SnapshotRunner.workshopScenes
                      + SnapshotRunner.activityScenes).map(\.asShownInApp))
                }
        }
        .defaultSize(width: 1280, height: 820)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Menus and keyboard shortcuts. Areas: ⌘1 … ⌘7 (see FEATURE-SPEC §1).
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        // No "New Window" (⌘N): The app has exactly one main window (see `PianostrideApp.init`).
        CommandGroup(replacing: .newItem) {}
        CommandGroup(after: .sidebar) {
            ForEach(AppSection.allCases) { section in
                Button(section.title) { if model.activity == nil { model.selectedSection = section } }
                    .keyboardShortcut(section.shortcut, modifiers: .command)
                    // While the lesson, player, or game fills the window, the areas do not change.
                    .disabled(model.activity != nil)
            }
            Divider()
            Button("Show Heard Notes") { if model.activity == nil { model.showHeardKeys.toggle() } }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(model.activity != nil)
        }
    }
}
