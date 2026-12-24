import SwiftUI

/// Lessons, players, and training games in the entire app window (`AppModel.activities`), without a side bar
/// or toolbar. If multiple appear on top of each other (Lesson → Player of a step), the bottom one is
/// retained—invisible, without clicks, shortcuts, or user guides—so that your state (step, microphone, “Are
/// you still there?”) remains unchanged when you return.
struct ActivityHost: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let topID = model.activity?.id
        ZStack {
            ForEach(model.activities) { activity in
                let isTop = activity.id == topID
                ActivityScreen(activity: activity)
                    .opacity(isTop ? 1 : 0)
                    .allowsHitTesting(isTop)
                    .disabled(!isTop)
                    .accessibilityHidden(!isTop)
                    .zIndex(isTop ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// An activity. Lessons, players, and games bring their own header bar (left “‹ End”, title “wrong”; “Back”
/// only for paths within a single page) – no second bar above it (Cleanup rule 1: no duplicate titles).
/// Closing reports the result exactly once as before (players: `requestExit`/`done`, games: `onDisappear`).
struct ActivityScreen: View {
    let activity: PresentedActivity

    var body: some View {
        switch activity.content {
        case .lesson(let launch):
            LessonView(launch: launch)
        case .practice(let request, let onFinish):
            PracticePlayerView(request: request, onFinish: onFinish)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .game(let game, let onFinish):
            TrainingGameView(game: game, onFinish: onFinish)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// “‹ Back” as a quiet button with a surface area (pure SwiftUI, so Snapshots can show it).
struct ActivityBackButton: View {
    var title: String
    var help: String?
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(hovering ? 0.10 : 0.06), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? title)
        .accessibilityLabel(title)
    }
}
