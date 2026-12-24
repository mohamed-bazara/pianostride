import Content
import Learning
import MusicCore
import Recognition
import SoundEngine
import SwiftUI

/// Click on the on-screen keyboard in Lessons (“Find keys”, quiz by key): The sound sounds short, and the
/// local mute (`muteUntil`) lasts exactly as long as the central own-sound mask (`SelfSoundMask`: sound +
/// `PianoSound.tailSeconds`). Previously, the lesson only muted for 1.0 s, but the mask discarded it for up
/// to 1.7 s – a strike in between disappeared without any feedback, even though “listen” was displayed (Round
/// 14, F4).
enum ScreenKeyTone {
    static let duration: Double = 0.4
    /// + 0.1 s: The mask counts down from the actual issuance time (issuance delay + buffer), the lock from
    /// the click.
    static var muteSeconds: Double { duration + PianoSound.tailSeconds + 0.1 }
}

/// Choose the display for each step type.
struct LessonStepView: View {
    var flow: LessonFlowModel
    var step: LessonStep
    var index: Int

    var body: some View {
        switch step {
        case .explain(let card): ExplainStepView(flow: flow, card: card, index: index)
        case .listen(let s): ListenStepView(flow: flow, step: s, index: index)
        case .play(let s): PlayStepView(flow: flow, step: s, index: index)
        case .findKeys(let s): LessonFindKeysView(flow: flow, step: s, index: index)
        case .quiz(let s): QuizStepView(flow: flow, step: s, index: index)
        case .setup(let s): SetupStepView(flow: flow, step: s, index: index)
        case .ear, .rhythm, .game, .improvise, .accompany: GameStepView(flow: flow, step: step, index: index)
        }
    }
}

// MARK: - Shared parts

extension WegStyle {
    static func name(_ type: StepType) -> String {
        switch type {
        case .explain: return "Explanation"
        case .listen: return "Listen"
        case .play: return "Play"
        case .findKeys: return "Find Keys"
        case .quiz: return "Question"
        case .ear: return "Ear Training"
        case .rhythm: return "Rhythm"
        case .game: return "Game"
        case .improvise: return "Improvisation"
        case .accompany: return "Accompaniment"
        case .setup: return "Set Up Keyboard"
        }
    }

    /// A color for all step types (Petrol); the type is shown as a word and symbol “wrong”.
    static func tint(_ type: StepType) -> Color { Theme.Palette.brand }
}

/// Head of a step: symbol, type, title.
struct StepHeader: View {
    var type: StepType
    var title: String
    var required = true
    var caption: String?
    var symbol: String?
    /// Explanation behind an ⓘ (instead of permanent gray text below the step).
    var info: String?

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            WegIconBadge(symbol: symbol ?? WegStyle.symbol(type), tint: WegStyle.tint(type), size: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Space.s) {
                    Text(caption ?? WegStyle.name(type)).font(Theme.Typo.meta.weight(.semibold)).foregroundStyle(WegStyle.tint(type))
                    if !required { WegChip(text: "optional") }
                    if let info { InfoTip(text: info) }
                }
                Text(title).font(Theme.Typo.display).foregroundStyle(Theme.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Continuous text in a comfortable reading size.
private struct Prose: View {
    var text: String
    var body: some View {
        Text(text).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }
}

/// Microphone state with a start button (for steps that listen).
struct ListeningStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        let audio = model.audio
        HStack(spacing: Theme.Space.s) {
            if audio.isListening || isSnapshot {
                Image(systemName: "ear.fill").foregroundStyle(Theme.Palette.correct)
                Text("I'm listening").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink)
                LevelMeter(level: audio.level).frame(width: 70)
            } else if audio.isPreparing {
                ProgressView().controlSize(.small)
                Text("Preparing recognition …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            } else {
                Image(systemName: "mic.slash").foregroundStyle(Theme.Palette.wrongInk)
                Text(audio.lastError ?? "The microphone is off.").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink)
                Button("Start Listening") { Task { await audio.startListening() } }.buttonStyle(.tw(.secondary, size: .small))
            }
        }
    }
}

/// Subscribe to live detection as long as the view is visible.
///
/// Why a self-sound lock? If you click a key on the screen, the app plays the note through the speakers –
/// otherwise the microphone would count it as played.
///
/// Why are only strikes counted from the moment the step appears? The recognition reports a strike only
/// 0.2–0.6 seconds later. A click on “Next” (trackpad) or a lag from the previous step otherwise arrived at
/// the new step and was counted there – Earlier versions, “Across the keyboard”: The first key was green before
/// any playing had even occurred (with “every octave counts,” five F♯s are expected, and expected keys
/// require only little evidence).
private struct NoteListener: ViewModifier {
    var flow: LessonFlowModel
    @Binding var muteUntil: Date
    /// Just expected keys: they need little evidence, all others a lot (`ExpectationFilter`).
    var expected: () -> Set<Int>
    /// Counted key and its strike time (host clock, like `HostClock.now()`).
    var onNote: (Int, Double) -> Void
    /// Keys that are considered to be sounding in addition to the hearing indicator (their partials are
    /// explained).
    var ringing: () -> Set<Int> = { [] }
    /// Strikes made before this host time are not counted (e.g., after “From the front”). Regardless, nothing
    /// made before the step appeared is counted.
    var countFrom: () -> Double = { -.infinity }
    /// Can a deep expected key count over one of its partials? Not with “every octave counts” (see
    /// `FindKeysProgress.allowsPartialMatches`).
    var partialMatches = true
    /// Deep layers of the target, whose partials are considered explained - only in blocks where their tone
    /// class is reported (`FindKeysProgress.partialSources`/`activeSources`).
    var partialSources: () -> Set<Int> = { [] }
    /// Is the step still waiting for a key press? Only then does the lesson ask after 10 seconds of silence,
    /// "Are you still there?" (`IdleWatch`) – not if the task has already been completed and only "Next" is
    /// missing.
    var awaitsKeys = true
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var listenerID = UUID()
    @State private var token: UUID?
    @State private var strikeToken: UUID?
    @State private var filter = FilterBox()

    /// State of the filter across event blocks (reference so subscription callbacks can change it) and the
    /// measure that decides to strike without judgment after their wait time.
    @MainActor final class FilterBox {
        var filter: VerifiedExpectationFilter?
        var flushTask: Task<Void, Never>?
    }

    /// For this long after a step appears (or “Start over”), no strike counts: the click that opened the step
    /// happened just before it, and its strike time can shift later by the unreported input latency
    /// (calibration: ≈ 50 ms). Nobody plays the first key within 0.25 s after it appears.
    static let startGrace = 0.25

    func body(content: Self.Content) -> some View {
        content
            .onAppear {
                guard !isSnapshot else { return }
                let audio = model.audio
                if !audio.isListening {
                    flow.startedListening = true
                    Task { await audio.startListening() }
                }
                flow.keyListener(listenerID, awaitsKeys: awaitsKeys)
                let box = filter
                let level = flow.level
                let partialMatches = partialMatches
                let appeared = HostClock.now() + Self.startGrace
                // Forward decisions. The time limit also applies to decisions that only become final with the
                // judgment of the sound templates or after the waiting period.
                let deliver: @MainActor ([ExpectationFilter.Decision]) -> Void = { decisions in
                    let from = max(appeared, countFrom())
                    for d in decisions where d.event.time >= from {
                        if let m = d.counted { onNote(m, d.event.time) }
                    }
                }
                token = audio.subscribe { events in
                    // Every strike shows that someone is there - even a false one or one that doesn't count.
                    if events.contains(where: { $0.kind == .on }) { flow.keyActivity() }
                    guard Date() >= muteUntil else { return }
                    // Strikes before the appearance (or before "From the front") are not part of this task.
                    let from = max(appeared, countFrom())
                    let events = events.filter { $0.kind != .on || $0.time >= from }
                    guard events.contains(where: { $0.kind == .on }) else { return }
                    // With sound templates (calibration, all 61 keys), the comparison confirms every strike:
                    // Uncertain messages wait ≈ 0.3 s for its verdict (`VerifiedExpectationFilter`). Sound
                    // templates now loaded or removed (start, sound calibration): Waiting strikes decide and
                    // the filter is reconfigured appropriately.
                    if var old = box.filter, old.usesVerdicts != audio.hasKeyTemplates {
                        deliver(old.flush(now: .infinity))
                        box.filter = nil
                    }
                    var f = box.filter
                        ?? VerifiedExpectationFilter(parameters: audio.judgeParameters(level: level).forFindKeys(partialMatches: partialMatches),
                                                     usesVerdicts: audio.hasKeyTemplates)
                    let sources = FindKeysProgress.activeSources(partialSources(),
                                                                 reported: events.filter { $0.kind == .on }.map(\.midi))
                    let decisions = f.ingest(events, expected: expected(),
                                             sounding: audio.heardKeys.union(ringing()).union(sources))
                    box.filter = f
                    deliver(decisions)
                    guard f.hasPending, box.flushTask == nil else { return }
                    // If no judgment is issued, the filter decides as before after its waiting time.
                    box.flushTask = Task { @MainActor in
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(60))
                            guard !Task.isCancelled, var f = box.filter else { break }
                            let late = f.flush(now: HostClock.now())
                            box.filter = f
                            deliver(late)
                            if !f.hasPending { break }
                        }
                        box.flushTask = nil
                    }
                }
                strikeToken = audio.subscribeStrikes { verdicts in
                    guard var f = box.filter else { return }
                    let decisions = f.resolve(verdicts)
                    box.filter = f
                    deliver(decisions)
                }
            }
            .onChange(of: awaitsKeys) { _, waits in
                if !isSnapshot { flow.keyListener(listenerID, awaitsKeys: waits) }
            }
            .onDisappear {
                flow.keyListenerGone(listenerID)
                if let token { model.audio.unsubscribe(token) }
                token = nil
                if let strikeToken { model.audio.unsubscribeStrikes(strikeToken) }
                strikeToken = nil
                filter.flushTask?.cancel()
                filter.flushTask = nil
            }
    }
}

// MARK: - Explanation card

private struct ExplainStepView: View {
    var flow: LessonFlowModel
    var card: ExplainCard
    var index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepHeader(type: .explain, title: card.title)
            HStack(alignment: .top, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    ForEach(Array(card.paragraphs.enumerated()), id: \.offset) { _, p in Prose(text: p) }
                    // Without a finished animation, only your mnemonic device remains - as normal text under
                    // the paragraphs.
                    if let animation = card.animation, !ExplainAnimationView.isAvailable(animation),
                       let summary = ContentCatalog.animations.first(where: { $0.id == animation })?.summary {
                        Text(summary).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let animation = card.animation, ExplainAnimationView.isAvailable(animation) {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        ExplainAnimationView(id: animation)
                            .frame(width: 340, height: 230)
                        if let summary = ContentCatalog.animations.first(where: { $0.id == animation })?.summary {
                            Text(summary).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                                .frame(width: 340, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let tnt = card.snippetTNT, let score = flow.snippet(tnt) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Label("In the notation", systemImage: "music.note.list").font(Theme.Typo.heading)
                        .foregroundStyle(Theme.Palette.ink)
                    NotationView(score: score, options: WegStyle.previewNotation(staffSpace: 11), scrolls: false)
                        .frame(height: flow.previewHeight(for: score, key: "snippet:" + tnt, staffSpace: 11))
                }
                .card()
            }
        }
        .onAppear {
            if flow.evaluation(at: index).attempts == 0 { flow.report(.viewed) }
        }
    }
}

// MARK: - Listen to

private struct ListenStepView: View {
    var flow: LessonFlowModel
    var step: ListenStep
    var index: Int
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var isPlaying = false
    @State private var position: Double?
    @State private var playTask: Task<Void, Never>?

    var body: some View {
        let score = flow.score(for: step.scoreRef)
        let timeline = score.map { Timeline(score: $0, hands: step.hands, measureRange: measureRange(in: $0)) }
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepHeader(type: .listen, title: step.title, required: step.required)
            Prose(text: "The app plays it for you. Watch which keys light up and where the notes are written – you don't have to play anything yet.")
            if let score, let timeline {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    NotationView(score: score, options: WegStyle.previewNotation(), cursor: cursor(timeline), scrolls: false)
                        .frame(height: flow.previewHeight(for: score, key: step.scoreRef.key))
                    PianoKeyboardView(marks: marks(timeline))
                        .frame(height: 120)
                    HStack(spacing: Theme.Space.m) {
                        Button { toggle(timeline) } label: {
                            Label(isPlaying ? "Stop" : "Listen", systemImage: isPlaying ? "stop.fill" : "play.fill")
                                .frame(minWidth: 90)
                        }
                        // A main button: here, until the step is completed; then "Next" at the bottom.
                        .buttonStyle(.tw(flow.evaluation(at: index).completed || !step.required ? .secondary : .primary))
                        .controlSize(.large)
                        .keyboardShortcut(.space, modifiers: [])
                        Text(detail(score)).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        Spacer()
                        if flow.evaluation(at: index).completed {
                            Label("Listened", systemImage: "checkmark").font(Theme.Typo.meta.weight(.semibold))
                                .foregroundStyle(Theme.Palette.correctInk)
                        }
                    }
                }
                .card()
            } else {
                InfoBanner(kind: .warning, text: "The notes for this step are missing. You can skip it.")
                    .onAppear { flow.report(.viewed) }
            }
        }
        .onDisappear { stop() }
    }

    private func measureRange(in score: Score) -> ClosedRange<Int>? {
        guard let m = step.measures else { return nil }
        let idx = score.measures.indices.filter { m.contains(score.measures[$0].number) }
        guard let a = idx.first, let b = idx.last else { return nil }
        return a...b
    }

    private func detail(_ score: Score) -> String {
        var parts = step.hands == .both ? [] : [step.hands.displayName]
        if step.tempoPercent != 100 { parts.append("Tempo \(Int(step.tempoPercent))%") }
        if let m = step.measures { parts.append("Measures \(m.lowerBound)–\(m.upperBound)") }
        return parts.joined(separator: " · ")
    }

    private func activeNotes(_ timeline: Timeline) -> [TimelineNote] {
        if isSnapshot, let first = timeline.steps.first { return first.notes }
        guard let pos = position else { return [] }
        return timeline.notes.filter { pos >= $0.onsetSeconds && pos < $0.onsetSeconds + $0.durationSeconds * 0.92 }
    }

    private func marks(_ timeline: Timeline) -> [Int: KeyMark] {
        Dictionary(activeNotes(timeline).map { ($0.midi, KeyMark.next($0.hand)) }, uniquingKeysWith: { a, _ in a })
    }

    private func cursor(_ timeline: Timeline) -> Double? {
        if isSnapshot { return timeline.steps.first?.onset.doubleValue }
        guard let pos = position else { return nil }
        return TempoMap(timeline.tempos).position(atSeconds: pos)
    }

    private func toggle(_ timeline: Timeline) {
        if isPlaying { stop(); return }
        let engine = model.audio.engine
        let factor = max(0.25, step.tempoPercent / 100)
        let start = timeline.notes.map(\.onsetSeconds).min() ?? 0
        engine.play(SequencedEvent.events(from: timeline), tempoFactor: factor, startDelay: 0.25, from: start)
        isPlaying = true
        if flow.evaluation(at: index).attempts == 0 { flow.report(.viewed) }
        let end = timeline.totalSeconds
        playTask = Task { @MainActor in
            let began = Date()
            while !Task.isCancelled {
                let p = engine.currentPosition
                position = p
                if (p == nil && Date().timeIntervalSince(began) > 0.8) || (p ?? 0) >= end + 0.2 { break }
                try? await Task.sleep(for: .milliseconds(33))
            }
            if !Task.isCancelled { isPlaying = false; position = nil }
        }
    }

    private func stop() {
        playTask?.cancel()
        playTask = nil
        if isPlaying { model.audio.engine.stopPlayback() }
        isPlaying = false
        position = nil
    }
}

// MARK: - Play (Player)

private struct PlayStepView: View {
    var flow: LessonFlowModel
    var step: PlayStep
    var index: Int

    var body: some View {
        let score = flow.score(for: step.scoreRef)
        let evaluation = flow.evaluation(at: index)
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepHeader(type: .play, title: step.title, required: step.required,
                       info: "Pitch and timing are scored. The app can't judge volume and expression (dynamics).")
            Prose(text: modeText)
            HStack(spacing: Theme.Space.s) {
                WegChip(text: step.mode.displayName, symbol: step.mode.isTimed ? "metronome" : "hourglass", tint: Theme.Palette.brand)
                WegChip(text: step.hands.displayName, symbol: "hand.raised")
                WegChip(text: tempoText, symbol: "gauge.with.dots.needle.33percent")
                if let m = step.measures { WegChip(text: "Measures \(m.lowerBound)–\(m.upperBound)", symbol: "number") }
                WegChip(text: "Help \(helpLevel.rawValue)", symbol: "lightbulb")
            }
            if let score {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    NotationView(score: score, options: WegStyle.previewNotation(), scrolls: false)
                        .frame(height: flow.previewHeight(for: score, key: step.scoreRef.key))
                    HStack(alignment: .center, spacing: Theme.Space.l) {
                        Button { start(score) } label: {
                            Label(evaluation.attempts > 0 ? "Practice Again" : "Start Practicing", systemImage: "play.fill")
                                .padding(.horizontal, Theme.Space.s)
                        }
                        .buttonStyle(.tw(evaluation.completed || !step.required ? .secondary : .primary))
                        .controlSize(.large)
                        .keyboardShortcut(.space, modifiers: [])
                        if evaluation.attempts > 0 {
                            HStack(spacing: Theme.Space.s) {
                                StarRow(stars: evaluation.stars ?? 0, size: 15)
                                if let best = evaluation.score {
                                    Text("Best result: \(Int((best * 100).rounded()))% of the notes")
                                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                                }
                            }
                        } else {
                            Text(score.title).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        }
                        Spacer()
                    }
                }
                .card()
            } else {
                InfoBanner(kind: .warning, text: "The notes for this step are missing.")
            }
            if let feedback = flow.feedback[index] {
                InfoBanner(kind: .tip, text: feedback)
            }
            if evaluation.attempts > 0 && !evaluation.completed {
                Text(step.mode.isTimed ? "For one star: hit at least 90% of the notes on time. Slower is allowed."
                                       : "For one star: 85% of the notes correct on the first try (★★ from 90%, ★★★ from 96%).")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
    }

    private var helpLevel: HelpLevel {
        let base = step.helpLevel ?? flow.stage?.helpLevel ?? .a
        return flow.isSkipTest ? base.stricter : base
    }

    private var tempoText: String {
        if step.tempoPercent == step.targetTempoPercent { return "Tempo \(Int(step.tempoPercent))%" }
        return "Tempo \(Int(step.tempoPercent)) → \(Int(step.targetTempoPercent))%"
    }

    private var modeText: String {
        switch step.mode {
        case .wait: return "The notes wait for you: take your time to play the right key, only then does it continue."
        case .tempo: return "The music runs in tempo, the metronome counts in and keeps counting. Keep playing even if you miss a note."
        case .guided: return "Guided practice: section by section, first slowly, then at the target tempo."
        case .runThrough: return "Run-through: once from start to finish without stopping."
        }
    }

    private func start(_ score: Score) {
        var request = PracticeRequest(title: step.title, subtitle: flow.lesson.title, score: score)
        request.mode = step.mode
        request.hands = step.hands
        request.tempoPercent = step.tempoPercent
        request.targetTempoPercent = step.targetTempoPercent
        request.measures = step.measureIndexRange(in: score)
        request.autoTempo = step.mode.isTimed && step.tempoPercent < step.targetTempoPercent
        request.metronome = step.metronome
        request.countInBars = step.effectiveCountInBars(stage: flow.level)
        request.helpLevel = helpLevel
        request.level = flow.level
        request.passRules = flow.lesson.effectivePassRules
        request.context = .lesson(lessonID: flow.lesson.id, stepIndex: index)
        request.allowsCustomization = false
        flow.openPlayer(request)
    }
}

// MARK: - Find keys

struct LessonFindKeysView: View {
    var flow: LessonFlowModel
    var step: FindKeysStep
    var index: Int
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion
    /// Count found/“wrong” - a strike results in at most one result (see `FindKeysProgress`).
    @State private var progress: FindKeysProgress
    @State private var wrongKey: Int?
    @State private var muteUntil = Date.distantPast
    @State private var reported = false
    /// After "From the front", only strikes are counted from this moment (host clock): The click on the
    /// button must not already find the first key.
    @State private var countFrom = -Double.infinity

    init(flow: LessonFlowModel, step: FindKeysStep, index: Int) {
        self.flow = flow
        self.step = step
        self.index = index
        _progress = State(initialValue: FindKeysProgress(step: step))
    }

    /// The recognition usually reports a strike ≈ 0.3 s after it happened, later under load; with sound
    /// templates, uncertain reports are only decided by the verdict of the matching or after its waiting time
    /// (up to ≈ 0.5 s after the strike). Until then the correct key of the same strike may still follow a
    /// possible mistake; if the player goes on, it is settled with the next report (`FindKeysProgress`).
    /// Without sound templates the filter decides at once; then 0.6 s are enough.
    private var recognitionDelay: Double { model.audio.hasKeyTemplates ? 0.8 : 0.6 }

    var body: some View {
        let state = progressState()
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepHeader(type: .findKeys, title: step.title, required: step.required,
                       info: "Gray shows what the app hears right now. Clicks on the on-screen keyboard only play the note – what counts is what the app hears from your keyboard.")
            Prose(text: step.instruction)
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(alignment: .center, spacing: Theme.Space.l) {
                    Text("\(state.found.count) of \(step.targets.count) found")
                        .font(Theme.Typo.heading).monospacedDigit().foregroundStyle(Theme.Palette.ink)
                    WegProgressBar(fraction: Double(state.found.count) / Double(max(1, step.targets.count)),
                                   tint: state.complete ? Theme.Palette.correct : Theme.Palette.brand)
                        .frame(maxWidth: 260)
                    if state.wrong > 0 {
                        Text("\(state.wrong) missed").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    }
                    Spacer()
                    ListeningStatus()
                }
                PianoKeyboardView(marks: marks(state), onPress: { midi in
                    muteUntil = Date().addingTimeInterval(ScreenKeyTone.muteSeconds)
                    flow.keyActivity()
                    model.audio.playNote(midi, duration: ScreenKeyTone.duration)
                })
                .frame(height: 130)
                HStack {
                    if state.complete {
                        Label("All found.", systemImage: "checkmark.circle.fill")
                            .font(Theme.Typo.heading).foregroundStyle(Theme.Palette.correctInk)
                    } else {
                        Text(hint(state)).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    }
                    Spacer()
                    if (progress.foundCount > 0 || progress.wrongCount > 0) && !state.complete {
                        Button("Start Over") {
                            progress.reset()
                            wrongKey = nil
                            countFrom = HostClock.now() + NoteListener.startGrace
                        }
                        .buttonStyle(.tw(.secondary, size: .small))
                    }
                }
            }
            .card()
        }
        .modifier(NoteListener(flow: flow, muteUntil: $muteUntil, expected: expectedKeys, onNote: handle,
                               ringing: { progress.ringingKeys }, countFrom: { countFrom },
                               partialMatches: progress.allowsPartialMatches, partialSources: { progress.partialSources },
                               awaitsKeys: !progress.isComplete))
    }

    private struct ProgressState {
        var found: Set<Int> = []
        var nextTarget: Int?
        var wrong = 0
        var complete = false
    }

    /// Which control keys have been found (order or arbitrary).
    private func progressState() -> ProgressState {
        var p = progress
        if isSnapshot {
            // Example image: the first half found.
            p = FindKeysProgress(step: step)
            for (i, t) in step.targets.prefix(step.targets.count / 2).enumerated() { _ = p.register(t, at: Double(i)) }
        }
        return ProgressState(found: p.found, nextTarget: p.nextTarget, wrong: p.wrongCount, complete: p.isComplete)
    }

    /// Keys that would count now (next goal or all open; for "every octave" all positions).
    private func expectedKeys() -> Set<Int> { progress.expectedKeys }

    private func marks(_ s: ProgressState) -> [Int: KeyMark] {
        var m: [Int: KeyMark] = [:]
        for (i, t) in step.targets.enumerated() {
            if s.found.contains(i) { m[t] = .correct }
            else if step.ordered { if s.nextTarget == i { m[t] = .next(nil) } }
            else { m[t] = .next(nil) }
        }
        if let w = wrongKey, m[w] == nil { m[w] = .wrong }
        return m
    }

    private func hint(_ s: ProgressState) -> String {
        if step.ordered, let n = s.nextTarget {
            let target = step.targets[n]
            return step.anyOctave ? "Next: a \(PitchLabel.name(target, withOctave: false)) – any octave counts."
                                  : "Next: \(PitchLabel.name(target)) (highlighted in color)."
        }
        return "The highlighted keys are the targets – in any order."
    }

    private func handle(_ midi: Int, _ time: Double) {
        guard !progress.isComplete else { return }
        let mistakesBefore = progress.wrongCount
        // First evaluate, then record: A correct key in the same (delayed) block also cancels a side note of
        // their strike.
        let outcome = progress.register(midi, at: time)
        progress.flush(now: HostClock.now() - recognitionDelay)
        switch outcome {
        case .found:
            wrongKey = nil
        case .held:
            // If nothing happens after that, the error will be confirmed no later than after this time.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(progress.strikeWindow + recognitionDelay + 0.05))
                commitDueMistakes()
            }
        case .ignored, .complete:
            break
        }
        showNewMistakes(since: mistakesBefore)
        if progress.isComplete && !reported {
            reported = true
            let total = Double(step.targets.count) + Double(progress.wrongCount) / 2
            flow.report(.tasks(correct: step.targets.count, total: Int(total.rounded(.up))))
        }
    }

    /// Withheld errors count those whose strike is safely over.
    private func commitDueMistakes() {
        guard !progress.isComplete else { return }
        let before = progress.wrongCount
        progress.flush(now: HostClock.now() - recognitionDelay)
        showNewMistakes(since: before)
    }

    /// Newly defined error: briefly show the last incorrect key in red.
    private func showNewMistakes(since before: Int) {
        guard progress.wrongCount > before, let last = progress.committedWrong.last else { return }
        wrongKey = last.midi
        let key = last.midi
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 900 : 600))
            if wrongKey == key { wrongKey = nil }
        }
    }
}

// MARK: - Quiz

private struct QuizStepView: View {
    var flow: LessonFlowModel
    var step: QuizStep
    var index: Int
    @Environment(AppModel.self) private var model
    @State private var wrongChoices: Set<Int> = []
    @State private var correctChoice: Int?
    @State private var playedKey: Int?
    @State private var keyCorrect = false
    @State private var tries = 0
    /// Rating the answer by pressing a key (one strike = one judgment).
    @State private var keyProgress: FindKeysProgress?
    /// Already reported incorrect answers (from `keyProgress.committedWrong`).
    @State private var reportedWrong = 0
    @State private var muteUntil = Date.distantPast

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepHeader(type: .quiz, title: step.question, required: step.required,
                       info: step.isKeyAnswer ? "Clicks on the on-screen keyboard only play the note – answer on your keyboard." : nil)
            if step.isKeyAnswer {
                keyAnswer
            } else {
                choices
            }
            if solved, let explanation = step.explanation {
                InfoBanner(kind: .info, text: explanation)
            }
        }
    }

    private var solved: Bool { correctChoice != nil || keyCorrect }

    private var choices: some View {
        let short = step.answers.allSatisfy { $0.count <= 24 }
        let columnCount = short ? min(max(step.answers.count, 1), 4) : 2
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.m), count: columnCount),
                         spacing: Theme.Space.m) {
            ForEach(Array(step.answers.enumerated()), id: \.offset) { i, answer in
                let isWrong = wrongChoices.contains(i)
                let isRight = correctChoice == i
                Button { choose(i) } label: {
                    HStack(spacing: Theme.Space.m) {
                        Text("\(i + 1)")
                            .font(Theme.Typo.number(size: 13))
                            .foregroundStyle(Theme.Palette.brand)
                            .frame(width: 26, height: 26)
                            .background(Theme.Palette.brandSoft, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                        Text(answer).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if isRight { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Palette.correct) }
                        if isWrong { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.Palette.wrong) }
                    }
                    .padding(Theme.Space.l)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .background(background(right: isRight, wrong: isWrong),
                                in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .strokeBorder(isRight ? Theme.Palette.correct : (isWrong ? Theme.Palette.wrong.opacity(0.6) : Theme.Palette.line),
                                      lineWidth: isRight || isWrong ? 1.5 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWrong || solved)
                .keyboardShortcut(KeyEquivalent(Character("\(min(i + 1, 9))")), modifiers: [])
                .accessibilityLabel("Answer \(i + 1): \(answer)")
                .accessibilityValue(isRight ? "correct" : (isWrong ? "wrong" : ""))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !wrongChoices.isEmpty && !solved {
                Text("Not quite – try again.").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    .offset(y: 28)
            }
        }
        .padding(.bottom, wrongChoices.isEmpty || solved ? 0 : 24)
    }

    private func background(right: Bool, wrong: Bool) -> Color {
        if right { return Theme.Palette.correctSoft }
        if wrong { return Theme.Palette.wrongSoft }
        return Theme.Palette.card
    }

    private var keyAnswer: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack {
                Text(keyCorrect ? "Correct!" : (playedKey.map { "That was \(PitchLabel.name($0)). Try again." }
                                                ?? "Play the key on your keyboard."))
                    .font(Theme.Typo.heading)
                    .foregroundStyle(keyCorrect ? Theme.Palette.correctInk : Theme.Palette.ink)
                Spacer()
                ListeningStatus()
            }
            PianoKeyboardView(marks: playedKey.map { [$0: keyCorrect ? .correct : .wrong] } ?? [:], onPress: { midi in
                muteUntil = Date().addingTimeInterval(ScreenKeyTone.muteSeconds)
                flow.keyActivity()
                model.audio.playNote(midi, duration: ScreenKeyTone.duration)
            })
            .frame(height: 130)
        }
        .card()
        .modifier(NoteListener(flow: flow, muteUntil: $muteUntil, expected: expectedKey, onNote: answerKey,
                               partialMatches: !step.anyOctave,
                               // How to "find the keys": the deep layers of the target explain its partials.
                               partialSources: { step.anyOctave ? expectedKey().filter { $0 < 60 } : [] },
                               awaitsKeys: !keyCorrect))
    }

    private func choose(_ i: Int) {
        guard !solved else { return }
        let correct = step.isCorrect(choice: i)
        flow.report(.answered(correct: correct, firstTry: tries == 0))
        tries += 1
        if correct { correctChoice = i } else { wrongChoices.insert(i) }
    }

    private func expectedKey() -> Set<Int> {
        Set((36...96).filter { step.isCorrect(midi: $0) })
    }

    /// How long after the strike a report can still arrive: with sound templates until the verdict of the
    /// matching (≈ 0.8 s), without them 0.6 s.
    private var answerDelay: Double { model.audio.hasKeyTemplates ? 0.8 : 0.6 }

    /// Answer by pressing a key such as "Find keys" with a goal: A side note of the same strike (octave,
    /// partial, adjacent key) never counts as an incorrect answer; an error is only considered correct if
    /// nothing correct follows in the same strike.
    private func answerKey(_ midi: Int, _ time: Double) {
        guard !keyCorrect, let target = step.answerMIDI else { return }
        if keyProgress == nil {
            keyProgress = FindKeysProgress(step: FindKeysStep(title: "", instruction: "", targets: [target], anyOctave: step.anyOctave))
        }
        let outcome = keyProgress?.register(midi, at: time)
        keyProgress?.flush(now: HostClock.now() - answerDelay)
        // Report incorrect answers from previous strikes first - even if the correct one comes now.
        reportNewWrongAnswers()
        switch outcome {
        case .found:
            playedKey = midi
            flow.report(.answered(correct: true, firstTry: tries == 0))
            tries += 1
            keyCorrect = true
        case .held:
            let stepIndex = index
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.12 + answerDelay + 0.05))
                // Page turned over: The result is no longer part of this step.
                guard flow.stepIndex == stepIndex, !keyCorrect else { return }
                keyProgress?.flush(now: HostClock.now() - answerDelay)
                reportNewWrongAnswers()
            }
        default:
            break
        }
    }

    private func reportNewWrongAnswers() {
        guard let p = keyProgress, p.wrongCount > reportedWrong else { return }
        for w in p.committedWrong.dropFirst(reportedWrong) {
            playedKey = w.midi
            flow.report(.answered(correct: false, firstTry: tries == 0))
            tries += 1
        }
        reportedWrong = p.wrongCount
    }
}

// MARK: - Games (hearing, rhythm, play, improvisation, accompaniment)

private struct GameStepView: View {
    var flow: LessonFlowModel
    var step: LessonStep
    var index: Int

    var body: some View {
        let evaluation = flow.evaluation(at: index)
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepHeader(type: step.type, title: step.title, required: step.isRequired, info: improviseInfo)
            Prose(text: description)
            HStack(alignment: .center, spacing: Theme.Space.l) {
                WegIconBadge(symbol: WegStyle.symbol(step.type), tint: WegStyle.tint(step.type), size: 56)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(detailTitle).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    if let feedback = flow.feedback[index] {
                        Label(feedback, systemImage: evaluation.completed ? "checkmark.circle.fill" : "info.circle")
                            .font(Theme.Typo.meta)
                            .foregroundStyle(evaluation.completed ? Theme.Palette.correctInk : Theme.Palette.inkSoft)
                    } else {
                        Text(detailLine).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
                Spacer()
                Button { flow.openGame(launch, stepIndex: index) } label: {
                    Label(evaluation.attempts > 0 ? "Again" : "Start", systemImage: "play.fill")
                        .padding(.horizontal, Theme.Space.s)
                }
                .buttonStyle(.tw(evaluation.completed || !step.isRequired ? .secondary : .primary))
                .controlSize(.large)
                .keyboardShortcut(.space, modifiers: [])
            }
            .card(padding: Theme.Space.xl)
        }
    }

    private var improviseInfo: String? {
        guard case .improvise = step else { return nil }
        return "There is no right or wrong in improvising. The app gives hints about the notes and the beat but doesn't judge whether it sounds beautiful."
    }

    private var launch: GameLaunch {
        switch step {
        case .ear(let s): return .ear(kind: s.kind, level: s.level, count: s.count)
        case .rhythm(let s):
            // During the practice, the notes remain hidden until after the attempt (lesson mode).
            return .rhythm(level: s.generatorLevel ?? max(1, flow.level), count: s.count, patternTNT: s.patternTNT, mode: s.mode)
        case .game(let s): return .lessonGame(s)
        case .improvise(let s): return .improvise(s)
        case .accompany(let s): return .accompany(s)
        default: return .noteFlash(NoteFlashConfig())
        }
    }

    private var description: String {
        switch step {
        case .ear: return "The app plays, you answer on your keyboard. Feel free to listen several times – tempo doesn't matter here."
        case .rhythm(let s):
            return s.mode == .read ? "Read the rhythm and play it on any key. The metronome counts in."
                                   : "Listen to the rhythm and play it back on any key. The metronome counts in."
        case .game(let s):
            switch s.game {
            case .noteFlash: return "A note appears – play the matching key. No time pressure, accuracy counts."
            case .chordFlash: return "A chord symbol appears – play the chord."
            case .sightReading, .readingCheck: return "Sight-reading: look at unfamiliar measures briefly, then play without stopping."
            case .scales: return "Play a scale or a position such as C position evenly."
            }
        case .improvise: return "The app accompanies you calmly. Play freely along with it – with the notes you already know."
        case .accompany: return "Accompany the app's melody with chords."
        default: return ""
        }
    }

    private var detailTitle: String {
        switch step {
        case .ear(let s): return s.kind.displayName
        case .rhythm(let s): return s.mode.displayName
        case .game(let s): return s.game.displayName
        case .improvise(let s): return s.displayTitle
        case .accompany(let s): return s.progression.joined(separator: " – ")
        default: return step.title
        }
    }

    private var detailLine: String {
        switch step {
        case .ear(let s): return "\(s.count) tasks"
        case .rhythm(let s): return "\(s.count) rhythms"
        case .game(let s): return s.targetScore.map { "Goal: \($0) points" } ?? "One round"
        case .improvise(let s): return "\(s.bars) measures · \(Int(s.tempo)) bpm" + (s.callAndResponse ? " · call and response" : "")
        case .accompany(let s): return "\(s.bars) measures · \(Int(s.tempo)) bpm · \(TheoryNames.keySignature(s.key)?.displayName ?? s.key)"
        default: return ""
        }
    }
}

// MARK: - Set up the keyboard

private struct SetupStepView: View {
    var flow: LessonFlowModel
    var step: SetupStep
    var index: Int
    @Environment(AppModel.self) private var model

    var body: some View {
        let card = ContentCatalog.setupCards.first { $0.id == step.cardID }
        let done = flow.evaluation(at: index).completed
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepHeader(type: .setup, title: step.title ?? card?.title ?? "Set Up Keyboard",
                       info: "Setup guides you step by step through the settings of your PSR-F52 and checks whether the app hears you well.")
            HStack(alignment: .top, spacing: Theme.Space.l) {
                WegIconBadge(symbol: "pianokeys", size: 56)
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    if let title = card?.title, title != (step.title ?? title) {
                        Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    }
                    Text(card?.summary ?? "Set up your keyboard for this lesson.")
                        .font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .card(padding: Theme.Space.xl)
            HStack(spacing: Theme.Space.m) {
                Button {
                    model.openSection(.setup)
                } label: { Label("Set Up Keyboard", systemImage: "slider.horizontal.3") }
                .buttonStyle(.twSecondary).controlSize(.large)
                .help("Closes the lesson and opens Setup")
                Button { if !done { flow.report(.viewed) } } label: {
                    Label(done ? "Done" : "All Set", systemImage: "checkmark")
                }
                .buttonStyle(.tw(done ? .secondary : .primary)).controlSize(.large)
                .disabled(done)
            }
        }
    }
}
