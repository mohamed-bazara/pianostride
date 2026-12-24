import Learning
import SwiftUI

/// The learning path ("path"): stages 0–8 as stations, lessons per stage, "Continue" and "I can already".
struct PathView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedStageID: String?

    init(selectedStageID: String? = nil) {
        _selectedStageID = State(initialValue: selectedStageID)
    }

    var body: some View {
        // The lesson opens in the entire window (`ActivityHost`), not just as a sheet.
        content
            .wegSnapshotTop()
    }

    @ViewBuilder
    private var content: some View {
        let learning = model.learning
        if let stage = selectedStageID.flatMap({ id in learning.stages.first { $0.id == id } }) {
            StageDetailView(stage: stage, onBack: { selectedStageID = nil }, onSelectStage: { selectedStageID = $0 })
        } else {
            Page(title: "Path", subtitle: "From the first note to your own repertoire",
                 info: "Nine stages, each with lessons and a final piece. ★★ in the finale unlocks the next stage. Locked content can still be opened.") {
                if learning.stages.isEmpty {
                    PathLoadingState(error: learning.loadError)
                } else {
                    NextStepCard()
                    StageMap(onSelect: { selectedStageID = $0 })
                }
            }
        }
    }
}

/// Loading or error state, as long as the learning path is not available.
private struct PathLoadingState: View {
    var error: String?

    var body: some View {
        if let error {
            InfoBanner(kind: .warning, text: "The learning path could not be loaded: \(error)")
        } else {
            HStack(spacing: Theme.Space.s) {
                ProgressView().controlSize(.small)
                Text("Loading learning path …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
    }
}

// MARK: - Next

/// Featured card with the recommended next lesson (also on "Today").
struct NextStepCard: View {
    @Environment(AppModel.self) private var model
    var title = "Up Next"
    /// ⌘↩ starts the lesson (⌘↩ on "Today" belongs to the daily plan).
    var shortcut = true
    /// Petrol main button; secondary on "Today" (the main button belongs to the daily plan there).
    var prominent = true

    var body: some View {
        let learning = model.learning
        let rec = learning.recommendation
        HStack(alignment: .center, spacing: Theme.Space.l) {
            if let lesson = learning.recommendedLesson, let rec {
                WegIconBadge(symbol: symbol(rec), size: 52)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(caption(rec)).font(Theme.Typo.meta.weight(.semibold)).foregroundStyle(Theme.Palette.brand)
                    Text(lesson.title).font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                    Text(meta(lesson)).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        .help(lesson.goal)
                }
                Spacer(minLength: Theme.Space.l)
                Button {
                    learning.startRecommended()
                } label: {
                    Label("Continue", systemImage: "play.fill").padding(.horizontal, Theme.Space.s)
                }
                .buttonStyle(.tw(prominent ? .primary : .secondary))
                .controlSize(.large)
                .keyboardShortcut(shortcut ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .help(shortcut ? "Start recommended lesson (⌘↩)" : "Start recommended lesson")
            } else {
                WegIconBadge(symbol: "flag.checkered", tint: Theme.correct, size: 52)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Learning path completed").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                    Text("Choose freely from the library or deepen individual lessons.")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
                Spacer()
            }
        }
        .card(padding: Theme.Space.xl)
    }

    private func symbol(_ rec: NextRecommendation) -> String {
        switch rec {
        case .startLesson: return "play"
        case .retryLesson: return "arrow.counterclockwise"
        case .improveStageFinal: return "star.leadinghalf.filled"
        case .overnightCheck: return "moon.stars"
        case .curriculumComplete: return "flag.checkered"
        }
    }

    private func caption(_ rec: NextRecommendation) -> String {
        switch rec {
        case .startLesson: return title
        case .retryLesson: return "Try Again"
        case .improveStageFinal: return "The next stage needs ★★ in the final piece"
        case .overnightCheck: return "Overnight check: play it first thing, without warming up"
        case .curriculumComplete: return "Learning path completed"
        }
    }

    private func meta(_ lesson: Lesson) -> String {
        let learning = model.learning
        var parts: [String] = []
        if let stage = learning.stage(containing: lesson.id),
           let index = stage.lessons.firstIndex(where: { $0.id == lesson.id }) {
            parts.append("Stage \(stage.number)")
            parts.append(lesson.isStageFinal ? "Finale" : "Lesson \(index + 1) of \(stage.lessons.count)")
        }
        parts.append("about \(WegStyle.minutes(lesson.estimatedMinutes))")
        return parts.joined(separator: " · ")
    }
}

// MARK: - Path map

/// Stages as stations of a path (vertical line with progress rings).
private struct StageMap: View {
    @Environment(AppModel.self) private var model
    var onSelect: (String) -> Void

    var body: some View {
        let learning = model.learning
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionTitle(title: "Stations")
            VStack(spacing: 0) {
                ForEach(Array(learning.stages.enumerated()), id: \.element.id) { index, stage in
                    StageStationRow(stage: stage, isLast: index == learning.stages.count - 1,
                                    onSelect: { onSelect(stage.id) })
                }
            }
        }
    }
}

private struct StageStationRow: View {
    @Environment(AppModel.self) private var model
    var stage: Stage
    var isLast: Bool
    var onSelect: () -> Void

    var body: some View {
        let learning = model.learning
        let status = learning.status(of: stage)
        let placeholder = LearningCoordinator.isPlaceholder(stage)
        let done = status == .completed || status == .consolidated
        HStack(alignment: .top, spacing: Theme.Space.l) {
            VStack(spacing: 0) {
                StationNode(number: stage.number, status: status, fraction: learning.completion(of: stage))
                Rectangle()
                    .fill(done ? Theme.Palette.correct.opacity(0.45) : Theme.Palette.line)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
                    .opacity(isLast ? 0 : 1)
            }
            .frame(width: 48)

            Button(action: onSelect) {
                StageCardContent(stage: stage, status: status, placeholder: placeholder)
            }
            .buttonStyle(.plain)
            .padding(.bottom, isLast ? 0 : Theme.Space.m)
            .accessibilityHint("Shows the lessons of this stage")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Station: Progress ring with step number, hook or lock.
struct StationNode: View {
    var number: Int
    var status: StageStatus
    var fraction: Double
    var size: CGFloat = 48

    var body: some View {
        WegProgressRing(fraction: status == .locked ? 0 : max(fraction, status == .completed ? 1 : 0),
                        lineWidth: size > 56 ? 5 : 4, tint: WegStyle.tint(status)) {
            switch status {
            case .completed, .consolidated:
                Image(systemName: status == .consolidated ? "checkmark.seal.fill" : "checkmark")
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(Theme.Palette.correctInk)
            case .locked:
                Image(systemName: "lock.fill").font(.system(size: size * 0.3)).foregroundStyle(Theme.Palette.inkFaint)
            default:
                Text("\(number)").font(Theme.Typo.number(size: size * 0.38))
                    .foregroundStyle(status == .inProgress ? Theme.Palette.brand : Theme.Palette.ink)
            }
        }
        .frame(width: size, height: size)
        .background(Circle().fill(Theme.Palette.card))
        .accessibilityLabel("Stage \(number), \(status.displayName)")
    }
}

private struct StageCardContent: View {
    @Environment(AppModel.self) private var model
    var stage: Stage
    var status: StageStatus
    var placeholder: Bool

    var body: some View {
        let learning = model.learning
        let done = stage.lessons.filter { learning.stars($0.id) >= 1 }.count
        let totals = learning.starTotals(of: stage)
        HStack(alignment: .center, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.s) {
                    Text("Stage \(stage.number)").font(Theme.Typo.small.weight(.semibold))
                        .foregroundStyle(status == .inProgress ? Theme.Palette.brand : Theme.Palette.inkSoft)
                    Spacer(minLength: Theme.Space.s)
                    if placeholder {
                        WegChip(text: "Content to follow", symbol: "hourglass")
                    }
                    WegChip(text: status.displayName, symbol: WegStyle.symbol(status), tint: WegStyle.tint(status))
                }
                Text(stage.title).font(Theme.Typo.heading)
                    .foregroundStyle(status == .locked ? Theme.Palette.inkSoft : Theme.Palette.ink)
                HStack(spacing: Theme.Space.l) {
                    Label("\(done) of \(stage.lessons.count) lessons", systemImage: "list.bullet")
                    Label("\(totals.earned) of \(totals.possible)", systemImage: "star")
                    if let piece = LearningCoordinator.finalPieceID(of: stage), let title = learning.pieceTitle(piece) {
                        Label(title, systemImage: "flag.checkered").lineLimit(1)
                    }
                }
                .font(Theme.Typo.small)
                .foregroundStyle(Theme.Palette.inkSoft)
                .padding(.top, 2)
            }
            Image(systemName: "chevron.right").font(Theme.Typo.meta.weight(.semibold)).foregroundStyle(Theme.Palette.inkFaint)
        }
        .card()
        .contentShape(Rectangle())
        .help(stage.summary)
    }
}

// MARK: - Stage with lessons

private struct StageDetailView: View {
    @Environment(AppModel.self) private var model
    var stage: Stage
    var onBack: () -> Void
    var onSelectStage: (String) -> Void
    @State private var lockedLesson: Lesson?

    var body: some View {
        let learning = model.learning
        let stages = learning.stages
        let index = stages.firstIndex(where: { $0.id == stage.id }) ?? 0
        Page(title: stage.title, subtitle: "Stage \(stage.number)" + (stage.subtitle.isEmpty ? "" : " · \(stage.subtitle)")) {
            HStack {
                Button(action: onBack) { Label("All Stages", systemImage: "chevron.left") }
                    .buttonStyle(.twQuiet)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back to the path map (⌘[)")
                Spacer()
                Button { onSelectStage(stages[index - 1].id) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.twQuiet).disabled(index == 0)
                    .help("Previous Stage").accessibilityLabel("Previous Stage")
                Button { onSelectStage(stages[index + 1].id) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.twQuiet).disabled(index + 1 >= stages.count)
                    .help("Next Stage").accessibilityLabel("Next Stage")
            }
            .padding(.top, -Theme.Space.m)
            StageHeaderCard(stage: stage)
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                SectionTitle(title: "Lessons")
                VStack(spacing: 0) {
                    ForEach(Array(stage.lessons.enumerated()), id: \.element.id) { i, lesson in
                        if i > 0 { TwDivider().padding(.leading, 56) }
                        LessonRow(lesson: lesson, number: i + 1, stage: stage) { open(lesson) }
                    }
                }
                .card(padding: Theme.Space.s)
                StrandLegend().padding(.leading, Theme.Space.s)
            }
        }
        .confirmationDialog(lockedLesson.map { "“\($0.title)” is still locked" } ?? "",
                            isPresented: Binding(get: { lockedLesson != nil }, set: { if !$0 { lockedLesson = nil } }),
                            presenting: lockedLesson) { lesson in
            Button("Open Anyway") { learning.start(lessonID: lesson.id) }
            Button("Cancel", role: .cancel) {}
        } message: { lesson in
            Text(lockHint(for: lesson) + " You can still view and practice the lesson.")
        }
    }

    private func open(_ lesson: Lesson) {
        if model.learning.isUnlocked(lesson) { model.learning.start(lessonID: lesson.id) } else { lockedLesson = lesson }
    }

    private func lockHint(for lesson: Lesson) -> String {
        guard let i = stage.lessons.firstIndex(where: { $0.id == lesson.id }) else { return "" }
        if i > 0 { return "We recommend “\(stage.lessons[i - 1].title)” with at least ★ first." }
        return "We recommend the previous stage first (final piece with ★★)."
    }
}

private struct StageHeaderCard: View {
    @Environment(AppModel.self) private var model
    var stage: Stage

    var body: some View {
        let learning = model.learning
        let status = learning.status(of: stage)
        let placeholder = LearningCoordinator.isPlaceholder(stage)
        let done = stage.lessons.filter { learning.stars($0.id) >= 1 }.count
        let totals = learning.starTotals(of: stage)
        let passed = status == .completed || status == .consolidated
        let nextInStage = stage.lessons.first { learning.stars($0.id) < 1 }
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .top, spacing: Theme.Space.xl) {
                WegProgressRing(fraction: learning.completion(of: stage), lineWidth: 7, tint: WegStyle.tint(status)) {
                    VStack(spacing: 0) {
                        Text("\(Int((learning.completion(of: stage) * 100).rounded()))%")
                            .font(Theme.Typo.number(size: 18)).foregroundStyle(Theme.Palette.ink)
                        Text("completed").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
                .frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    HStack(spacing: Theme.Space.s) {
                        WegChip(text: status.displayName, symbol: WegStyle.symbol(status), tint: WegStyle.tint(status))
                        WegChip(text: "Help \(stage.helpLevel.rawValue)", symbol: "hand.raised")
                        if placeholder { WegChip(text: "Content to follow", symbol: "hourglass") }
                    }
                    Text(stage.summary).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Theme.Space.l) {
                        Label("\(done) of \(stage.lessons.count) lessons with ★", systemImage: "list.bullet")
                        Label("\(totals.earned) of \(totals.possible) stars", systemImage: "star")
                    }
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            if placeholder {
                Label("The exercises of this stage will follow; goals and order are already fixed.", systemImage: "hourglass")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            } else {
                TwDivider()
                HStack(alignment: .center, spacing: Theme.Space.m) {
                    if let next = nextInStage {
                        Button { learning.start(lessonID: next.id) } label: {
                            Label("Continue with “\(next.title)”", systemImage: "play.fill")
                        }
                        .buttonStyle(.twPrimary)
                        .keyboardShortcut(.return, modifiers: .command)
                    } else if let final = stage.finalLesson, !passed {
                        Button { learning.start(lessonID: final.id) } label: {
                            Label("Play the Finale with ★★", systemImage: "flag.checkered")
                        }
                        .buttonStyle(.twPrimary)
                    }
                    if !passed {
                        Button { learning.startSkipTest(for: stage) } label: {
                            Label("I Know This Already", systemImage: "forward.end")
                        }
                        .buttonStyle(.twSecondary)
                        .help("Play the final lesson as a test – with ★★ the whole stage counts as completed")
                        InfoTip(text: "“I Know This Already” plays the final lesson as a test. With ★★ the whole stage counts as completed and the next one opens.",
                                title: "Skip Stage")
                    } else {
                        Label(status == .consolidated ? "Consolidated – played securely the next day too"
                                                      : "Completed. The overnight check follows on a later day.",
                              systemImage: "checkmark.seal")
                            .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.correctInk)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: Theme.Space.xl)
    }
}

private struct LessonRow: View {
    @Environment(AppModel.self) private var model
    var lesson: Lesson
    var number: Int
    var stage: Stage
    var onOpen: () -> Void

    var body: some View {
        let learning = model.learning
        let stars = learning.stars(lesson.id)
        let unlocked = learning.isUnlocked(lesson)
        let recommended = learning.recommendation?.lessonID == lesson.id
        let maxStars = LessonScoring.maxStars(for: lesson)
        let attempted = (learning.lessonProgress(lesson.id)?.attempts ?? 0) > 0
        Button(action: onOpen) {
            HStack(alignment: .center, spacing: Theme.Space.m) {
                marker(stars: stars, unlocked: unlocked, recommended: recommended)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Theme.Space.s) {
                        Text(lesson.title).font(Theme.Typo.body.weight(.semibold))
                            .foregroundStyle(unlocked ? Theme.Palette.ink : Theme.Palette.inkSoft)
                        if lesson.isStageFinal {
                            WegChip(text: "Final Piece", symbol: "flag.checkered", tint: Theme.gold)
                        }
                        if recommended { WegChip(text: "Up Next", symbol: "arrow.right", tint: Theme.Palette.brand) }
                    }
                    // At most two lines: goal; a brass indicator for "started." The lock shows the lock
                    // (explanation in the tooltip and in the dialog when opening).
                    if attempted && stars == 0 && unlocked {
                        Text("Started – no star yet").font(Theme.Typo.small).foregroundStyle(Theme.Palette.brass)
                    } else if !lesson.goal.isEmpty {
                        Text(lesson.goal).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: Theme.Space.m)
                StrandDots(strands: lesson.strands)
                Text(WegStyle.minutes(lesson.estimatedMinutes))
                    .font(Theme.Typo.small).monospacedDigit().foregroundStyle(Theme.Palette.inkSoft)
                    .frame(width: 70, alignment: .trailing)
                Group {
                    if maxStars == 3 {
                        StarRow(stars: stars)
                    } else {
                        Image(systemName: stars >= 1 ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(stars >= 1 ? Theme.Palette.correct : Theme.Palette.inkFaint)
                            .accessibilityLabel(stars >= 1 ? "Done" : "Open")
                    }
                }
                .frame(width: 50, alignment: .trailing)
                Image(systemName: "chevron.right").font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkFaint)
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.vertical, Theme.Space.m)
            .background(recommended ? Theme.Palette.brandSoft : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(unlocked ? lesson.goal
                       : (number > 1 ? "Unlocks with ★ in the previous lesson" : "Unlocks with the previous stage"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(unlocked ? "Start lesson" : "Still locked, can be opened with a notice")
    }

    @ViewBuilder
    private func marker(stars: Int, unlocked: Bool, recommended: Bool) -> some View {
        ZStack {
            if stars >= 1 {
                Circle().fill(Theme.Palette.correctSoft)
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.Palette.correctInk)
            } else if !unlocked {
                Circle().fill(Theme.Palette.fill)
                Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Theme.Palette.inkSoft)
            } else if recommended {
                Circle().fill(Theme.Palette.brand)
                Text("\(number)").font(Theme.Typo.number(size: 13)).foregroundStyle(Theme.Palette.onBrand)
            } else {
                Circle().strokeBorder(Theme.Palette.lineStrong, lineWidth: 1.5)
                Text("\(number)").font(Theme.Typo.number(size: 13)).foregroundStyle(Theme.Palette.ink)
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }
}
