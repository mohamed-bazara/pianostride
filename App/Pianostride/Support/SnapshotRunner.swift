import AppKit
import SwiftUI

/// Developer tool: renders areas of the app as PNG (light/dark) and ends the app.
///
/// Why is that? Photographing foreign windows requires a screen capture permission (ScreenCaptureKit;
/// CGWindowListCreateImage is disabled in the macOS 27 SDK), and `cacheDisplay` does not capture
/// glass/material planes. `ImageRenderer`, on the other hand, reliably renders SwiftUI content (including
/// Canvas) — the status bar is shown as a simple workaround for this. Active only with `--snapshot <Ordner>`
/// (tools/snapshot-ui.sh).
@MainActor
enum SnapshotRunner {
    static var outputDirectory: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }

    static var isActive: Bool { outputDirectory != nil }
    static var dark: Bool { CommandLine.arguments.contains("--dark") }

    struct Scene {
        var name: String
        var section: AppSection
        var view: AnyView
        /// In the entire window without a custom side bar (Lesson, Player, Game: `ActivityHost`).
        var fullWindow = false
        /// Own size (e.g., window minimum size); nil = standard size.
        var size: CGSize? = nil
    }

    static func run(model: AppModel, scenes: [Scene], size: CGSize = CGSize(width: 1280, height: 820)) {
        guard let dir = outputDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            for scene in scenes {
                let sceneSize = scene.size ?? size
                let page = scene.fullWindow
                    ? AnyView(scene.view.background(Theme.Palette.page).tint(Theme.Palette.brand))
                    : AnyView(SnapshotFrame(section: scene.section) { scene.view })
                let framed = page
                    .environment(model)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.isSnapshot, true)
                    .frame(width: sceneSize.width, height: sceneSize.height)
                let renderer = ImageRenderer(content: framed)
                renderer.scale = 2
                if let cg = renderer.cgImage {
                    let rep = NSBitmapImageRep(cgImage: cg)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: dir.appendingPathComponent("\(scene.name).png"))
                }
            }
            NSApp.terminate(nil)
        }
    }
}

/// Rebuilding of the window (own side frame + content) for snapshots.
private struct SnapshotFrame<Content: View>: View {
    var section: AppSection
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) {
            AppSidebar(selection: .constant(section), topInset: 36)
                .frame(width: 220)
            TwDivider(axis: .vertical)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.Palette.page)
        }
        .tint(Theme.Palette.brand)
    }
}
