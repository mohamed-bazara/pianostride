import AppKit
import Learning
import SwiftUI

/// Lesson, practice screen (player), or training game in the entire app window (`ActivityHost`).
///
/// Why no longer a sheet? Sheets are attached to a view: if it is not in the window (library: piece detail
/// open while the sheet hung on the overview), a click does nothing. And an open sheet does not accept new
/// content (previously 450 ms of closing and reopening for “Next: …”). Here the state lives in the model; the
/// page below is preserved (`RootView`).
struct PresentedActivity: Identifiable {
    enum Content {
        case lesson(LessonLaunch)
        case practice(PracticeRequest, onFinish: (PracticeOutcome) -> Void)
        case game(GameLaunch, onFinish: (GameOutcome) -> Void)
    }

    let id: UUID
    let content: Content

    init(id: UUID = UUID(), content: Content) {
        self.id = id
        self.content = content
    }

    var lesson: LessonLaunch? {
        if case .lesson(let launch) = content { return launch }
        return nil
    }

    /// Title in the window's header bar (lessons show their own header bar).
    var title: String {
        switch content {
        case .lesson: return "Lesson"
        case .practice(let request, _): return request.title
        case .game(let game, _): return game.activityTitle
        }
    }

    var subtitle: String? {
        if case .practice(let request, _) = content, let subtitle = request.subtitle, !subtitle.isEmpty { return subtitle }
        return nil
    }
}

extension AppModel {
    /// Top activity (the visible) or null: then the window shows the areas.
    var activity: PresentedActivity? { activities.last }

    /// Practice screen in the entire window. `onFinish` occurs exactly once (player contract) after the
    /// screen is closed.
    func startPractice(_ request: PracticeRequest, onFinish: @escaping (PracticeOutcome) -> Void = { _ in }) {
        let id = UUID()
        push(PresentedActivity(id: id, content: .practice(request) { [weak self] outcome in
            self?.removeActivity(id)
            onFinish(outcome)
        }))
    }

    /// Training game in full window; `onFinish` as with `startPractice`.
    func startGame(_ game: GameLaunch, onFinish: @escaping (GameOutcome) -> Void = { _ in }) {
        let id = UUID()
        push(PresentedActivity(id: id, content: .game(game) { [weak self] outcome in
            self?.removeActivity(id)
            onFinish(outcome)
        }))
    }

    /// Shows a lesson; an already open one is replaced (e.g., "Continue: ..." on the results card).
    func showLesson(_ launch: LessonLaunch) {
        activities.removeAll { $0.lesson != nil }
        push(PresentedActivity(content: .lesson(launch)))
    }

    /// Ends an activity along with everything associated with it. Players and games report their result
    /// themselves (`onDisappear` → cancellation or best result).
    func closeActivity(_ id: PresentedActivity.ID) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities.removeSubrange(index...)
    }

    /// Disables all activities (such as “Open Setup” from a lesson).
    func closeAllActivities() {
        activities.removeAll()
    }

    /// Change area. From a lesson or the player (“To Setup”), all of this closes in the entire window; the
    /// menu commands ⌘1 … ⌘7 do nothing during this time (`AppCommands`).
    func openSection(_ section: AppSection) {
        closeAllActivities()
        selectedSection = section
    }

    private func push(_ activity: PresentedActivity) {
        showHeardKeys = false
        // Take keyboard focus from the hidden side below (side bar ↑/↓, Workshop notes, ⌘V of Library):
        // Previously, the exercise was a separate sheet window, now it shares the window.
        NSApp.keyWindow?.makeFirstResponder(nil)
        activities.append(activity)
    }

    private func removeActivity(_ id: PresentedActivity.ID) {
        activities.removeAll { $0.id == id }
    }
}

extension GameLaunch {
    /// Short title for the header across the entire window (like the cards in training).
    var activityTitle: String {
        switch self {
        case .noteFlash: return TrainingGame.noteFlash.title
        case .ear: return TrainingGame.ear.title
        case .rhythm: return TrainingGame.rhythm.title
        case .chordFlash: return TrainingGame.chordFlash.title
        case .sightReading: return TrainingGame.sightReading.title
        case .scales: return TrainingGame.scales.title
        case .improvise: return TrainingGame.improvise.title
        case .accompany: return TrainingGame.accompany.title
        case .lessonGame(let step): return step.title ?? "Game"
        }
    }
}
