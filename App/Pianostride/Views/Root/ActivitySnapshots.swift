import Content
import Learning
import SwiftUI

/// Snapshot scenes "across the entire window" (`ActivityHost`): Lesson, player, and game without sidebars, in
/// standard size and in window minimum size (1100×760: nothing may be cropped).
extension SnapshotRunner {
    static var activityScenes: [Scene] {
        var scenes: [Scene] = []
        let minimum = CGSize(width: 1100, height: 760)
        if let curriculum = try? ContentLibrary.bundled.curriculum(), let lesson = curriculum.lesson(id: "s1.2") {
            for (name, step, size) in [("window-lesson", 2, CGSize?.none), ("window-lesson-small", 2, minimum),
                                       ("window-lesson-listen", 5, nil)] {
                let flow = LessonFlowModel(lesson: lesson, stage: curriculum.stage(containing: lesson.id),
                                           launch: LessonLaunch(lessonID: lesson.id))
                flow.jump(to: step)
                scenes.append(Scene(name: name, section: .path, view: AnyView(LessonFlowView(flow: flow)),
                                    fullWindow: true, size: size))
            }
        }
        // Players and players bring their headboard with them themselves ("‹ End“ left).
        if let score = PlayerSamples.ode {
            for (name, size) in [("window-player", CGSize?.none), ("window-player-small", minimum)] {
                scenes.append(Scene(name: name, section: .library, view: AnyView(PlayerSamples.waitMode(score)),
                                    fullWindow: true, size: size))
            }
            scenes.append(Scene(name: "window-player-falling", section: .library,
                                view: AnyView(PlayerSamples.falling(score)), fullWindow: true, size: minimum))
        }
        scenes.append(Scene(name: "window-game", section: .training,
                            view: AnyView(NoteFlashGameView(sample: .sample(running: true))),
                            fullWindow: true, size: minimum))
        return scenes
    }
}

extension SnapshotRunner.Scene {
    /// As the scene appears in the app: lessons, players, and games across the entire window without a side
    /// bar (`ActivityHost`); overviews and settings sheets with a side bar.
    var asShownInApp: Self {
        var scene = self
        let isGame = name.hasPrefix("training-") && !name.contains("overview") && !name.contains("settings")
        if name.hasPrefix("lesson-") || name.hasPrefix("player-") || isGame { scene.fullWindow = true }
        return scene
    }
}
