import Content
import Learning
import SwiftUI

/// Snapshot scenes of this section for tools/snapshot-ui.sh (light/dark mode visibility check). Note:
/// ImageRenderer does not render ScrollView/NSView content – in snapshot mode (`@Environment(\.isSnapshot)`)
/// static variants are shown. The example learning state (stage 0 completed, stage 1 in progress) comes from
/// `LearningCoordinator` in snapshot mode.
extension SnapshotRunner {
    static var pathScenes: [Scene] {
        var scenes: [Scene] = [
            Scene(name: "path-map", section: .path, view: AnyView(PathView())),
            Scene(name: "path-stage-1", section: .path, view: AnyView(PathView(selectedStageID: "s1"))),
            Scene(name: "path-stage-4", section: .path, view: AnyView(PathView(selectedStageID: "s4"))),
            Scene(name: "today", section: .today, view: AnyView(TodayView())),
        ]
        let steps: [(name: String, lesson: String, step: Int)] = [
            ("lesson-explanation", "s1.1", 2),
            ("lesson-listen", "s1.2", 5),
            ("lesson-play", "s1.2", 2),
            ("lesson-game", "s1.2", 1),
            ("lesson-keys", "s0.3", 1),
            ("lesson-quiz", "s0.2", 3),
            ("lesson-settings", "s0.1", 1),
        ]
        guard let curriculum = try? ContentLibrary.bundled.curriculum() else { return scenes }
        for s in steps {
            guard let lesson = curriculum.lesson(id: s.lesson) else { continue }
            let flow = LessonFlowModel(lesson: lesson, stage: curriculum.stage(containing: lesson.id),
                                       launch: LessonLaunch(lessonID: lesson.id))
            flow.jump(to: s.step)
            scenes.append(Scene(name: s.name, section: .path, view: AnyView(LessonFlowView(flow: flow))))
        }
        if let lesson = curriculum.lesson(id: "s1.2") {
            let flow = LessonFlowModel(lesson: lesson, stage: curriculum.stage(containing: lesson.id),
                                       launch: LessonLaunch(lessonID: lesson.id))
            var progress = ProgressModel()
            for id in ["s0.1", "s0.2", "s0.3", "s0.4", "s0.5", "s0.6", "s0.7", "s0.8", "s1.1"] {
                var p = LessonProgress()
                p.stars = 2
                p.attempts = 1
                progress.lessons[id] = p
            }
            flow.showSampleResult(progress: progress, curriculum: curriculum) { r in
                LessonSaveSummary(nextLesson: curriculum.lesson(after: lesson.id),
                                  unlockedLessonTitle: r.unlockedLessonID.flatMap { curriculum.lesson(id: $0)?.title },
                                  unlockedStageTitle: nil, newCardTitles: r.newCards.map(\.title), xpGained: r.xp,
                                  levelBefore: 5, levelAfter: 6, skipTestPassed: nil, consolidated: false)
            }
            scenes.append(Scene(name: "lesson-result", section: .path, view: AnyView(LessonFlowView(flow: flow))))
        }
        return scenes
    }
}
