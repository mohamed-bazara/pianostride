import MusicCore
import SwiftUI

/// Snapshot scenes for this section for tools/snapshot-ui.sh (light/dark mode visibility check). Note:
/// ImageRenderer does not render ScrollView/NSView content – in snapshot mode (`@Environment(\.isSnapshot)`)
/// static variants are shown. Also contains the scenes for progress (dashboard) and settings.
extension SnapshotRunner {
    static var workshopScenes: [Scene] {
        [
            Scene(name: "workshop-start", section: .workshop, view: AnyView(WorkshopView())),
            Scene(name: "workshop-editor", section: .workshop, view: AnyView(WorkshopEditorView(editor: sampleEditor()))),
            Scene(name: "workshop-step", section: .workshop, view: AnyView(WorkshopEditorView(editor: stepEditor()))),
            Scene(name: "workshop-step-small", section: .workshop, view: AnyView(WorkshopEditorView(editor: stepEditor())),
                  size: CGSize(width: 1100, height: 760)),
            Scene(name: "workshop-recording", section: .workshop,
                  view: AnyView(WorkshopRecordingView(recorder: sampleRecorder(), onStop: {}, onCancel: {}))),
            Scene(name: "progress-overview", section: .dashboard, view: AnyView(DashboardView(preview: .sample(), part: .overview))),
            Scene(name: "progress-assessment", section: .dashboard,
                  view: AnyView(DashboardView(preview: .sample(), part: .insights, sampleSelectedKey: 66))),
            Scene(name: "progress-recordings", section: .dashboard, view: AnyView(DashboardView(preview: .sample(), part: .media))),
            Scene(name: "progress-empty", section: .dashboard, view: AnyView(DashboardView(preview: DashboardData()))),
        ] + SettingsTab.allCases.map { tab in
            Scene(name: "settings-\(tab.rawValue)", section: .setup, view: AnyView(SettingsView(snapshotTab: tab)))
        }
    }

    private static func sampleEditor() -> WorkshopEditor {
        let e = WorkshopEditor(document: WorkshopEditor.sampleDocument())
        let ids = e.document.notes.filter { $0.onset >= .init(1) && $0.onset < .init(3, 2) && $0.staff == 0 }.map(\.id)
        e.selection = Set(ids)
        e.statusMessage = "Saved in the library"
        e.savedLibraryID = "beispiel"
        return e
    }

    private static func stepEditor() -> WorkshopEditor {
        var d = WorkshopDocument()
        d.title = "Melody in G"
        d.key = .init(fifths: 1)
        d.tempoBPM = 72
        d.time = .init(3, 4)
        d.minimumMeasures = 6
        let q = Fraction(1, 4)
        var t = Fraction.zero
        for m in [67, 71, 74, 72, 71, 69, 67] {
            _ = d.add(midi: m, onset: t, duration: q, staff: nil)
            t += q
        }
        let e = WorkshopEditor(document: d)
        e.tool = .insert
        e.stepInputActive = true
        e.inputValue = .eighth
        return e
    }

    private static func sampleRecorder() -> WorkshopRecorder {
        let r = WorkshopRecorder()
        r.settings.tempoBPM = 84
        let notes: [(Int, Double, Double?)] = [
            (60, 7.6, 7.1), (64, 7.0, 6.5), (67, 6.4, 5.9), (72, 5.8, 4.9), (48, 7.6, 4.4), (55, 5.8, 4.6),
            (71, 4.7, 4.3), (69, 4.2, 3.8), (67, 3.7, 3.0), (65, 2.9, 2.4), (64, 2.3, 1.8), (53, 3.0, 1.4),
            (62, 1.7, 1.2), (60, 1.1, nil), (48, 1.1, nil), (55, 0.6, nil),
        ]
        r.showSample(phase: .recording, notes: notes, elapsedSeconds: 42)
        return r
    }
}
