import Learning
import MusicCore
import SwiftUI

/// Snapshot scenes of this section for tools/snapshot-ui.sh (light/dark mode visibility check). Note:
/// ImageRenderer does not render ScrollView/NSView content – in snapshot mode (`@Environment(\.isSnapshot)`)
/// static variants are shown.
extension SnapshotRunner {
    static var trainingScenes: [Scene] {
        [
            Scene(name: "training-overview", section: .training, view: AnyView(TrainingView())),
            Scene(name: "training-note-flash", section: .training,
                  view: AnyView(NoteFlashGameView(sample: .sample(running: true)))),
            Scene(name: "training-note-flash-evaluation", section: .training,
                  view: AnyView(NoteFlashGameView(sample: .sample(running: false)))),
            Scene(name: "training-ear", section: .training, view: AnyView(EarGameView(sample: .sample()))),
            Scene(name: "training-ear-solution", section: .training, view: AnyView(EarGameView(sample: .sampleResolved()))),
            Scene(name: "training-ear-wrong", section: .training, view: AnyView(EarGameView(sample: .sampleWrong()))),
            Scene(name: "training-rhythm", section: .training, view: AnyView(RhythmGameView(sample: .sample()))),
            Scene(name: "training-rhythm-count-in", section: .training,
                  view: AnyView(RhythmGameView(sample: .sampleRunning(progress: -0.5)))),
            Scene(name: "training-rhythm-middle", section: .training,
                  view: AnyView(RhythmGameView(sample: .sampleRunning(progress: 0.45)))),
            Scene(name: "training-rhythm-play-back", section: .training, view: AnyView(RhythmGameView(sample: .sampleEcho()))),
            Scene(name: "training-chord-flash", section: .training, view: AnyView(ChordFlashGameView(sample: .sample()))),
            Scene(name: "training-technique-legato", section: .training,
                  view: AnyView(ScalesGameView(sample: .sampleArticulation()))),
            Scene(name: "training-note-flash-settings", section: .training,
                  view: AnyView(SheetBackdrop { TrainingSettingsSheet(game: .noteFlash, improvisePreset: .constant(0),
                                                                     onCancel: {}, onPlay: {}) })),
            Scene(name: "training-note-flash-custom-range", section: .training,
                  view: AnyView(SheetBackdrop {
                      VStack(alignment: .leading, spacing: Theme.Space.l) {
                          NoteFlashSettings(config: .constant(NoteFlashConfig(clef: .treble, accidentals: .sharps, customRange: 57...81)))
                      }
                      .padding(Theme.Space.xl)
                      .frame(width: 620)
                  })),
            Scene(name: "training-accompaniment", section: .training,
                  view: AnyView(AccompanyGameView(sample: .sample()))),
            Scene(name: "training-accompaniment-settings", section: .training,
                  view: AnyView(SheetBackdrop { TrainingSettingsSheet(game: .accompany, improvisePreset: .constant(0),
                                                                     onCancel: {}, onPlay: {}) })),
            Scene(name: "training-improvisation", section: .training,
                  view: AnyView(ImproviseGameView(sample: .samplePlaying()))),
            Scene(name: "training-improvisation-evaluation", section: .training,
                  view: AnyView(ImproviseGameView(sample: .sampleFinished()))),
        ]
    }
}

/// Shows a sheet in the middle over a darkened background - for snapshots only.
private struct SheetBackdrop<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
            content
                .background(Theme.Palette.page, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
