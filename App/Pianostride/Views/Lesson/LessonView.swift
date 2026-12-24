import Content
import Learning
import MusicCore
import MusicIO
import SwiftUI

/// Lesson in the whole window (`ActivityHost`): progress bar, step by step, evaluation.
struct LessonView: View {
    let launch: LessonLaunch
    @Environment(AppModel.self) private var model

    var body: some View {
        let learning = model.learning
        if let lesson = learning.lesson(launch.lessonID) {
            LessonFlowView(flow: LessonFlowModel(lesson: lesson, stage: learning.stage(containing: lesson.id), launch: launch))
        } else {
            VStack(spacing: Theme.Space.l) {
                EmptyState(symbol: "questionmark.folder", text: "This lesson doesn't exist (anymore).")
                Button("Close") { learning.presentedLesson = nil }.keyboardShortcut(.cancelAction)
                    .buttonStyle(.twSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Palette.page)
        }
    }
}

/// The process of a lesson (own view, so that the model remains visible over new drawings).
struct LessonFlowView: View {
    @State private var flow: LessonFlowModel
    @State private var confirmClose = false
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    init(flow: LessonFlowModel) {
        _flow = State(initialValue: flow)
    }

    var body: some View {
        @Bindable var flow = flow
        VStack(spacing: 0) {
            LessonTopBar(flow: flow, onClose: requestClose)
            TwDivider()
            Group {
                // In the snapshot as in the ScrollView: The content only gets the space above the footer.
                if isSnapshot { content.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped() } else { ScrollView { content } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if flow.phase == .step {
                TwDivider()
                LessonBottomBar(flow: flow)
            } else if flow.phase == .result, flow.result != nil {
                // As with the steps: The actions are fixed below, even if the evaluation is long.
                TwDivider()
                LessonResultActions(flow: flow)
            }
        }
        // The lesson does not respond to the question “Are you still there?” or even to short commands.
        .disabled(flow.idleSecondsLeft != nil)
        .healthNoticeInset()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .wegSnapshotTop()
        .background(Theme.Palette.page)
        .overlay {
            if let left = flow.idleSecondsLeft {
                LessonIdleQuestion(secondsLeft: left, total: flow.idleCountdown,
                                   onContinue: { flow.continueAfterIdle() }, onLeave: close)
            }
        }
        // The player and games move a step across the entire window over the lesson; the lesson remains
        // underneath and gets the result back (`flow.handle`).
        .onChange(of: flow.practiceRequest?.id) { _, id in
            guard id != nil, !isSnapshot, let request = flow.practiceRequest else { return }
            let index = flow.stepIndex ?? 0
            model.startPractice(request) { outcome in flow.handle(outcome, stepIndex: index) }
        }
        .onChange(of: flow.gameSheet?.id) { _, id in
            guard id != nil, !isSnapshot, let sheet = flow.gameSheet else { return }
            model.startGame(sheet.game) { outcome in flow.handle(outcome, stepIndex: sheet.stepIndex) }
        }
        .confirmationDialog("End Lesson?", isPresented: $confirmClose) {
            Button("End", role: .destructive) { close() }
            Button("Keep Practicing", role: .cancel) {}
        } message: {
            Text("The steps of this lesson are only evaluated and saved at the end. Next time you will start from the beginning again.")
        }
        .onDisappear { releaseMicrophone() }
        .task { await watchIdle() }
    }

    /// measure for “Are you still there?” (`IdleWatch`). If the question goes unanswered, the lesson is left
    /// as if with the close button (×), but without a follow-up question. It is only evaluated and saved at
    /// the end of a lesson (`LessonFlowModel.finish`); therefore, the attempt is neither counted as completed
    /// nor as aborted or incorrect—as if it had not been started.
    ///
    /// Only counted while Pianostride is in front (active app): The question would be displayed in the
    /// background out of sight, and the lesson would end without you seeing it. Back in front, a new quiet
    /// phase begins, and the question comes as usual after 10 seconds without pressing a key. The microphone
    /// remains on.
    private func watchIdle() async {
        guard !isSnapshot else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let blocked = confirmClose || !model.audio.isListening || !NSApplication.shared.isActive
            if flow.tickIdle(now: Date(), blocked: blocked) {
                close()
                return
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            switch flow.phase {
            case .step:
                if let index = flow.stepIndex, let step = flow.step {
                    LessonStepView(flow: flow, step: step, index: index)
                        .id("\(index)-\(flow.stepGeneration)")
                }
            case .saving:
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Evaluating …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
                .frame(maxWidth: .infinity, minHeight: 300)
            case .result:
                LessonResultView(flow: flow)
            }
            if let error = flow.error {
                InfoBanner(kind: .warning, text: error)
            }
        }
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.vertical, Theme.Space.xl)
        .frame(maxWidth: 940)
        .frame(maxWidth: .infinity)
    }

    /// Close the microphone when this lesson has started it (or taken over from the previous one). If a new
    /// lesson replaces it (“Continue: …”), the new one starts immediately: then it takes over and closes it
    /// when it leaves (the order of appearance and disappearance does not matter).
    private func releaseMicrophone() {
        guard !isSnapshot else { return }
        let learning = model.learning
        guard flow.startedListening || learning.lessonMicrophoneHandedOver else { return }
        if let next = learning.presentedLesson, next.id != flow.launch.id {
            learning.lessonMicrophoneHandedOver = true
        } else {
            learning.lessonMicrophoneHandedOver = false
            model.audio.stopListening()
        }
    }

    private func requestClose() {
        let progressed = (0..<flow.stepCount).contains { flow.evaluation(at: $0).attempts > 0 && $0 > 0 }
        if flow.phase == .step && progressed { confirmClose = true } else { close() }
    }

    private func close() {
        model.learning.presentedLesson = nil
    }
}

// MARK: - Header and footer

private struct LessonTopBar: View {
    var flow: LessonFlowModel
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .center, spacing: Theme.Space.m) {
                ActivityBackButton(title: "End", help: "End lesson (esc)", action: onClose)
                    .keyboardShortcut(.cancelAction)
                VStack(alignment: .leading, spacing: 1) {
                    Text(caption).font(Theme.Typo.small.weight(.medium)).foregroundStyle(Theme.Palette.brand)
                    Text(flow.lesson.title).font(Theme.Typo.titleSmall)
                        .foregroundStyle(Theme.Palette.ink)
                }
                Spacer()
                if flow.phase == .step, let i = flow.stepIndex {
                    Text("Step \(i + 1) of \(flow.stepCount)")
                        .font(Theme.Typo.meta).monospacedDigit().foregroundStyle(Theme.Palette.inkSoft)
                } else if flow.phase == .result {
                    Text("Evaluation").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            HStack(spacing: 4) {
                ForEach(0..<flow.stepCount, id: \.self) { i in
                    Capsule()
                        .fill(segmentColor(i))
                        .frame(height: 5)
                        .help(flow.lesson.steps[i].title)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Lesson progress")
            .accessibilityValue("Step \((flow.stepIndex ?? flow.stepCount - 1) + 1) of \(flow.stepCount)")
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.l)
        .padding(.bottom, Theme.Space.m)
    }

    private var caption: String {
        var parts: [String] = []
        if flow.isSkipTest { parts.append("Skip Test") }
        if let stage = flow.stage {
            parts.append("Stage \(stage.number)")
            if let i = stage.lessons.firstIndex(where: { $0.id == flow.lesson.id }) {
                parts.append(flow.lesson.isStageFinal ? "Finale" : "Lesson \(i + 1)")
            }
        }
        return parts.joined(separator: " · ")
    }

    private func segmentColor(_ i: Int) -> Color {
        if flow.phase != .step { return flow.evaluation(at: i).completed ? Theme.Palette.brand : Theme.Palette.lineStrong }
        let current = flow.stepIndex ?? 0
        if i == current { return Theme.Palette.brand.opacity(flow.evaluation(at: i).completed ? 1 : 0.45) }
        if i < current || flow.evaluation(at: i).completed { return Theme.Palette.brand }
        return Theme.Palette.track
    }
}

private struct LessonBottomBar: View {
    var flow: LessonFlowModel
    @Environment(AppModel.self) private var model

    var body: some View {
        let index = flow.stepIndex ?? 0
        let step = flow.step
        let evaluation = flow.evaluation(at: index)
        HStack(spacing: Theme.Space.m) {
            Button { flow.back() } label: { Label("Back", systemImage: "chevron.left") }
                .buttonStyle(.twQuiet)
                .disabled(index == 0)
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .help("Previous step (⌘←)")
            if evaluation.attempts > 0, step?.type != .explain, step?.type != .setup {
                Button { flow.repeatStep() } label: { Label("Repeat", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.twSecondary)
                    .help("Repeat this step – the best attempt counts")
            }
            Spacer()
            statusText(step: step, evaluation: evaluation)
            if let step, !step.isRequired, !evaluation.completed {
                Button("Skip") { flow.skip() }.buttonStyle(.twQuiet)
            }
            if flow.isPlaceholder && flow.isLastStep {
                Text("This lesson is coming soon – it is not scored yet.").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                Button { model.learning.presentedLesson = nil } label: {
                    Label("Close", systemImage: "xmark").padding(.horizontal, Theme.Space.s)
                }
                .buttonStyle(.twPrimary)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
            } else {
            Button {
                flow.next(learning: model.learning)
            } label: {
                Label(flow.isLastStep ? "Evaluate" : "Continue", systemImage: flow.isLastStep ? "checkmark" : "chevron.right")
                    .labelStyle(WegTrailingIconLabelStyle())
                    .padding(.horizontal, Theme.Space.s)
            }
            // Petrol only when it can continue – until then the main button belongs to the step.
            .buttonStyle(.tw(flow.canAdvance ? .primary : .secondary))
            .controlSize(.large)
            .disabled(!flow.canAdvance)
            .keyboardShortcut(.return, modifiers: .command)
            .help(flow.canAdvance ? "Continue (⌘↩)" : "Complete this step first")
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.m)
    }

    @ViewBuilder
    private func statusText(step: LessonStep?, evaluation: StepEvaluation) -> some View {
        if evaluation.completed {
            Label("Completed", systemImage: "checkmark.circle.fill")
                .font(Theme.Typo.meta.weight(.semibold)).foregroundStyle(Theme.Palette.correctInk)
        } else if step?.isRequired == true, evaluation.attempts > 0 {
            Text("Not passed yet – try again.").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
        } else if step?.isRequired == false {
            Text("Optional").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
        }
    }
}

/// Text on the left, symbol on the right ("Next ›").
struct WegTrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
        }
    }
}

// MARK: - Evaluation

struct LessonResultView: View {
    var flow: LessonFlowModel
    @Environment(AppModel.self) private var model
    @ReduceMotion private var reduceMotion
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var revealed = false

    var body: some View {
        if let result = flow.result {
            let summary = flow.summary
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                headline(result: result, summary: summary)
                tiles(result: result, summary: summary)
                if let summary, !summary.newCardTitles.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        HStack(spacing: Theme.Space.xs) {
                            Label("New Flash Cards", systemImage: "rectangle.stack.badge.plus").font(Theme.Typo.heading)
                                .foregroundStyle(Theme.Palette.ink)
                            InfoTip(text: "From now on they will be mixed into your review.")
                        }
                        HStack(spacing: Theme.Space.s) {
                            ForEach(summary.newCardTitles, id: \.self) { WegChip(text: $0, symbol: "music.note", tint: Theme.Palette.brand) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                }
                stepList(result: result)
                if let failure = summary?.savingFailed {
                    InfoBanner(kind: .warning, text: "Saving didn't work: \(failure)")
                }
            }
            .onAppear {
                if reduceMotion || isSnapshot { revealed = true } else {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.7).delay(0.15)) { revealed = true }
                }
            }
        }
    }

    private func headline(result: LessonResult, summary: LessonSaveSummary?) -> some View {
        let passed = result.stars >= 1
        return VStack(spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                ForEach(0..<result.maxStars, id: \.self) { i in
                    Image(systemName: i < result.stars ? "star.fill" : "star")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(i < result.stars ? Theme.Palette.brass : Theme.Palette.inkFaint.opacity(0.6))
                        .scaleEffect(revealed || i >= result.stars ? 1 : 0.4)
                        .opacity(revealed || i >= result.stars ? 1 : 0)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(result.stars) of \(result.maxStars) stars")
            Text(title(result: result, summary: summary)).font(Theme.Typo.display).foregroundStyle(Theme.Palette.ink)
                .multilineTextAlignment(.center)
            Text(subtitle(result: result, summary: summary))
                .font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.s) {
                if result.improved && result.previousStars > 0 { WegChip(text: "New Best", symbol: "arrow.up", tint: Theme.correct) }
                if summary?.consolidated == true { WegChip(text: "Overnight Check Passed", symbol: "moon.stars", tint: Theme.correct) }
                if summary?.dailyPlanCompleted == true { WegChip(text: "Daily Plan Completed", symbol: "sun.max", tint: Theme.warm) }
                if result.previousStars > result.stars {
                    // The big stars show this passage; the best result remains preserved.
                    WegChip(text: "Your best stays \(String(repeating: "★", count: result.previousStars))", symbol: "clock.arrow.circlepath")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Space.s)
    }

    private func title(result: LessonResult, summary: LessonSaveSummary?) -> String {
        if let passed = summary?.skipTestPassed {
            return passed ? "Test Passed" : "Not Quite Yet"
        }
        if result.completesStage { return "Stage Completed" }
        return result.stars >= 1 ? "Lesson Completed" : "Not Passed Yet"
    }

    private func subtitle(result: LessonResult, summary: LessonSaveSummary?) -> String {
        if let passed = summary?.skipTestPassed {
            return passed ? "With ★★ the whole stage counts as completed. The next stage is open."
                          : "The skip test requires ★★. The lessons of this stage will get you there."
        }
        if result.stars == 0 {
            let open = result.stepEvaluations.indices.filter { flow.lesson.steps[$0].isRequired && !result.stepEvaluations[$0].completed }
            if open.isEmpty { return "Take your time and try again." }
            return "Open: " + open.map { "“\(flow.lesson.steps[$0].title)”" }.joined(separator: ", ")
        }
        if result.stars < result.maxStars {
            let timed = flow.lesson.steps.contains { Self.isTimed($0) }
            return timed ? "\(flow.lesson.title) – tempo mode gives more stars once notes and timing are secure."
                         : "\(flow.lesson.title) – fewer wrong keys give more stars."
        }
        return flow.lesson.title
    }

    private func tiles(result: LessonResult, summary: LessonSaveSummary?) -> some View {
        HStack(spacing: Theme.Space.m) {
            StatTile(value: "+\(summary?.xpGained ?? result.xp) XP", label: summary?.leveledUp == true ? "Reached level \(summary?.levelAfter ?? 0)" : "for this lesson",
                     symbol: "bolt.fill", tint: Theme.warm)
            if let stage = summary?.unlockedStageTitle {
                StatTile(value: "New Stage", label: stage, symbol: "flag.checkered", tint: Theme.correct)
            } else if let lesson = summary?.unlockedLessonTitle {
                StatTile(value: "Unlocked", label: lesson, symbol: "lock.open.fill", tint: Theme.correct)
            } else {
                StatTile(value: "\(result.bestStars) of \(result.maxStars)", label: "your best (stars)",
                         symbol: "star.fill", tint: Theme.warm)
            }
            let done = result.stepEvaluations.filter(\.completed).count
            StatTile(value: "\(done) of \(result.stepEvaluations.count)", label: "Steps completed",
                     symbol: "checklist", tint: Theme.Palette.brand)
        }
    }

    private func stepList(result: LessonResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(flow.lesson.steps.enumerated()), id: \.offset) { i, step in
                let e = result.stepEvaluations[i]
                if i > 0 { TwDivider().padding(.leading, 40) }
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: WegStyle.symbol(step.type))
                        .foregroundStyle(Theme.Palette.inkSoft).frame(width: 24)
                    Text(step.title).lineLimit(1).foregroundStyle(Theme.Palette.ink)
                    if !step.isRequired { Text("optional").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft) }
                    Spacer()
                    if let stars = e.stars, e.attempts > 0, Self.isTimed(step) {
                        StarRow(stars: stars)
                    } else if let score = e.score {
                        Text("\(Int((score * 100).rounded()))%").monospacedDigit().foregroundStyle(Theme.Palette.inkSoft)
                    }
                    Image(systemName: e.completed ? "checkmark.circle.fill" : (e.attempts > 0 ? "xmark.circle" : "minus.circle"))
                        .foregroundStyle(e.completed ? Theme.Palette.correct : (e.attempts > 0 ? Theme.Palette.wrong : Theme.Palette.inkFaint))
                        .accessibilityLabel(e.completed ? "completed" : (e.attempts > 0 ? "not passed" : "skipped"))
                }
                .font(Theme.Typo.meta)
                .padding(.vertical, Theme.Space.s)
            }
        }
        .card()
    }

    private static func isTimed(_ step: LessonStep) -> Bool {
        switch step {
        case .play(let p): return p.mode.isTimed
        case .accompany: return true
        default: return false
        }
    }
}

/// Bottom bar of the evaluation (Close, Again, Next) - fixed at the bottom like `LessonBottomBar`.
private struct LessonResultActions: View {
    var flow: LessonFlowModel
    @Environment(AppModel.self) private var model

    var body: some View {
        if let result = flow.result {
            actions(result: result, summary: flow.summary)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, Theme.Space.m)
        }
    }

    /// What the blue main button does after a successful lesson.
    private enum Continuation {
        /// Start next lesson (from the daily plan: with its block, so that it is checked off).
        case next(Lesson, LessonLaunch.Purpose)
        /// Daily plan: no further lesson planned – back to "Today".
        case finished
        case none
    }

    private func makeContinuation(next: Lesson?) -> Continuation {
        let learning = model.learning
        guard case .daily(let blockID) = flow.launch.purpose else {
            return next.map { .next($0, .normal) } ?? .none
        }
        // From the daily plan: only continue if the plan still includes a lesson today.
        guard let block = learning.openDailyLessonBlock(excluding: blockID) else { return .finished }
        // Prefer the lesson of the building block; is it (still) locked or the just played one, the next one
        // in the learning path (when displaying, `save` may not have yet recorded the unblocking).
        if case .lesson(let id)? = block.target, id != flow.lesson.id, let planned = learning.lesson(id),
           learning.isUnlocked(planned) || planned.id == next?.id {
            return .next(planned, .daily(blockID: block.id))
        }
        return next.map { .next($0, .daily(blockID: block.id)) } ?? .finished
    }

    private func actions(result: LessonResult, summary: LessonSaveSummary?) -> some View {
        let learning = model.learning
        let next = summary?.nextLesson ?? learning.curriculum?.lesson(after: flow.lesson.id)
        let passed = result.stars >= 1 && summary?.skipTestPassed != false
        let continuation: Continuation = passed ? makeContinuation(next: next) : .none
        let finishesDay = if case .finished = continuation { true } else { false }
        return HStack(spacing: Theme.Space.m) {
            // For "Done" (closes automatically), a closing button “wrong” would be double.
            if !finishesDay {
                Button("Close") { learning.presentedLesson = nil }
                    .buttonStyle(.twSecondary).controlSize(.large)
            }
            if passed {
                Button { learning.start(lessonID: flow.lesson.id) } label: { Label("Again", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.twQuiet).controlSize(.large)
            }
            Spacer()
            if case .next(let lesson, let purpose) = continuation {
                Button { learning.start(lessonID: lesson.id, purpose: purpose) } label: {
                    Label("Next: \(lesson.title)", systemImage: "chevron.right").labelStyle(WegTrailingIconLabelStyle())
                        .padding(.horizontal, Theme.Space.s)
                }
                .buttonStyle(.twPrimary).controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
            } else if finishesDay {
                Button {
                    learning.presentedLesson = nil
                    model.selectedSection = .today
                } label: {
                    Label("Done", systemImage: "checkmark").padding(.horizontal, Theme.Space.s)
                }
                .buttonStyle(.twPrimary).controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Close the lesson and return to the daily plan")
            } else {
                Button { learning.start(lessonID: flow.lesson.id, purpose: flow.launch.purpose) } label: {
                    Label("Again", systemImage: "arrow.counterclockwise").padding(.horizontal, Theme.Space.s)
                }
                .buttonStyle(.twPrimary).controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}
