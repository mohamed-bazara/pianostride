import Learning
import MusicCore
import Notation
import Observation
import Recognition
import SoundEngine
import SwiftUI

/// Listening training (FUNCTIONAL SPECIFICATION §8.2): The app simulates answering on the keyboard (or by
/// button for intervals and major/minor). Then the solution is displayed in the note system.
///
/// Phases and transitions come from `EarSessionFlow` (package, tested): after a mistake there is a hint and
/// the choice between “Listen Again”, “Try Again” and “Next”; before the answer, “Show Solution” always leads
/// on (in case the recognition does not hear a note).
///
/// While the app is playing itself, the microphone is “mute” (`GameListener.mute`) – otherwise it would treat
/// the speaker as a response. Additionally, `AudioService` blurs its own sounds from the Hearing Display
/// (own-sound mask).
@MainActor
@Observable
final class EarGame {
    typealias Phase = EarSessionFlow.Phase
    typealias Resolution = EarSessionFlow.Resolution

    let kind: EarTaskKind
    let level: Int
    private(set) var flow: EarSessionFlow
    /// Correctly played notes already in the current attempt (echo melody: progress).
    private(set) var played: [Int] = []
    private(set) var isNewBest = false

    @ObservationIgnored private let judge = StepJudge(parameters: .forLevel(1))
    @ObservationIgnored private var chordNotes: [Int] = []
    @ObservationIgnored private var chordStart: Double?
    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var startHost: Double = 0
    @ObservationIgnored private var intervalRatings: [String: ReviewRating] = [:]
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var saved = false
    @ObservationIgnored private var seed: UInt64
    /// Until this host time, the app plays the role.
    @ObservationIgnored private var playingUntil: Double = 0

    init(kind: EarTaskKind, level: Int, count: Int, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        self.kind = kind
        self.level = min(max(1, level), kind.maxLevel)
        self.seed = seed
        var gen = EarTrainingGenerator(kind: kind, level: level, seed: seed)
        flow = EarSessionFlow(tasks: gen.tasks(count: count))
    }

    var phase: Phase { flow.phase }
    var tasks: [EarTask] { flow.tasks }
    var index: Int { flow.index }
    var task: EarTask? { flow.task }
    var results: [Bool] { flow.results }
    var points: Int { flow.points }
    var resolution: Resolution? { flow.resolution }
    var accuracy: Double { flow.accuracy }
    var isRetry: Bool { flow.isRetry }
    var isLastTask: Bool { flow.isLastTask }
    var actions: Set<EarSessionFlow.Action> { flow.availableActions }

    /// Answer possible by button (interval, major/minor)?
    var hasChoices: Bool { flow.hasChoices }

    // MARK: Flow

    func attach(_ app: AppModel) async {
        self.app = app
        let l = GameListener(audio: app.audio)
        l.onEvents = { [weak self] events in self?.handle(events) }
        listener = l
        await l.start()
        judge.parameters = l.parameters
    }

    func begin() {
        isNewBest = false
        intervalRatings = [:]
        saved = false
        var newTasks: [EarTask]?
        if hasStarted {
            // "Again": new tasks so that the second round does not slip out of memory.
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            var gen = EarTrainingGenerator(kind: kind, level: level, seed: seed)
            newTasks = gen.tasks(count: flow.tasks.count)
        } else {
            // Practice time counts from the first round (all rounds belong to one session).
            hasStarted = true
            startedAt = Date()
            startHost = GameListener.now
        }
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                self?.tick()
            }
        }
        perform(flow.start(tasks: newTasks))
    }

    /// Listen to the task again (before answering: answer again afterwards; after the breakdown: just
    /// listen).
    func playTask() { perform(flow.replay()) }

    /// After an error: play the same task again and answer again (counts as practice).
    func retry() { perform(flow.retry()) }

    /// Show the solution without a response.
    func reveal() {
        guard actions.contains(.reveal) else { return }
        judge.setStep(nil, at: GameListener.now)
        flow.reveal()
        if let task { rateInterval(task, correct: false) }
    }

    func next() {
        guard phase == .resolved else { return }
        perform(flow.next())
    }

    /// The playback identification `id` task is presented; no answer is counted during playback.
    private func perform(_ id: Int?) {
        played = []
        chordNotes = []
        chordStart = nil
        judge.setStep(nil, at: GameListener.now)
        guard let id else {
            if phase == .finished { finish() }
            return
        }
        guard let task, let app else {
            // Without audio (Snapshots, audio not yet connected): let them respond immediately – never leave
            // them hanging with "Listen..."
            flow.playbackFinished(id)
            if phase == .answering { setStep() }
            return
        }
        let gap = task.kind == .echoMelody ? 0.65 : 1.0
        // Melodies slightly tied (the note sounds for 0.1 s into the next one) like with a pianist; earlier
        // gap × 0.85 – sounded choppy. The chord (major/minor) stays for 1.6 s.
        let sustain = task.kind == .majorMinor ? 1.6 : gap * 1.0 + 0.1
        var events: [SequencedEvent] = []
        for (i, group) in task.playback.enumerated() {
            for midi in group {
                events.append(.note(midi, at: Double(i) * gap, duration: sustain, velocity: PianoVoicing.defaultVelocity))
            }
        }
        let duration = Double(max(0, task.playback.count - 1)) * gap + sustain
        app.audio.engine.play(events)
        playingUntil = GameListener.now + duration
        listener?.mute(for: duration)
        pending?.cancel()
        pending = Task { [weak self] in
            // Answer only when the release tail (release + ambient sound) has faded out - otherwise the
            // microphone would hold the fading out of the task for the answer (as long as `mute`).
            try? await Task.sleep(for: .seconds(duration + AudioEngine.pianoTailSeconds))
            guard let self, !Task.isCancelled else { return }
            self.flow.playbackFinished(id)
            if self.phase == .answering { self.setStep() }
        }
    }

    private func setStep() {
        guard let task, task.kind != .majorMinor, played.count < task.expected.count else { return }
        judge.setStep(ExpectedStep(id: played.count, midis: [task.expected[played.count]]), at: GameListener.now,
                      sounding: listener?.sounding ?? [])
    }

    private func tick() {
        guard phase == .answering, let task else { return }
        if task.kind == .majorMinor {
            if let s = chordStart, GameListener.now - s > 0.9 { resolve(played: chordNotes, choice: nil) }
            return
        }
        apply(judge.tick(time: GameListener.now, sounding: listener?.sounding ?? []))
    }

    private func handle(_ events: [NoteEvent]) {
        guard phase == .answering, let task else { return }
        if task.kind == .majorMinor {
            let expected = GameListener.keys(withPitchClasses: Set(task.expected.map { $0 % 12 }))
            for n in listener?.accept(events, expected: expected) ?? [] where !chordNotes.contains(n.midi) {
                chordNotes.append(n.midi)
                if chordStart == nil { chordStart = n.time }
            }
            return
        }
        apply(judge.handle(events, sounding: listener?.sounding ?? []))
    }

    private func apply(_ verdicts: [StepVerdict]) {
        guard let task else { return }
        for v in verdicts {
            guard phase == .answering, played.count < task.expected.count else { return }
            switch v {
            case .correct:
                played.append(task.expected[played.count])
                if played.count >= task.expected.count { resolve(played: played, choice: nil); return }
                setStep()
            case .wrong(_, let wrong, _, _, _):
                let target = task.expected[played.count]
                let w = wrong.min(by: { abs($0 - target) < abs($1 - target) }) ?? target
                resolve(played: played + [w], choice: nil)
                return
            case .incomplete:
                break
            }
        }
    }

    /// Answer by button (interval or major/minor).
    func choose(_ choice: Int) {
        guard actions.contains(.choose) else { return }
        resolve(played: [], choice: choice)
    }

    private func resolve(played: [Int], choice: Int?) {
        guard let task else { return }
        judge.setStep(nil, at: GameListener.now)
        guard let r = flow.answer(played: played, choice: choice) else { return }
        self.played = played
        if r.counted { rateInterval(task, correct: r.correct) }
    }

    /// Interval cards of repetition: Only the first attempt counts.
    private func rateInterval(_ task: EarTask, correct: Bool) {
        guard !isRetry, task.kind == .interval, let ref = task.reference, let target = task.expected.first,
              let interval = Interval(rawValue: abs(target - ref)) else { return }
        let id = CardID.interval(interval).canonical
        intervalRatings[id] = min(intervalRatings[id] ?? .easy, correct ? .good : .again)
    }

    private func finish() {
        clock?.cancel()
        pending?.cancel()
        guard let app, !results.isEmpty, !saved else { return }
        saved = true
        let training = app.training
        training.review(intervalRatings)
        let key = "ear:\(kind.rawValue):L\(level)"
        let score = points
        let acc = accuracy
        Task { [weak self] in
            let saved = await training.record(game: "ear", modeKey: key, score: score, accuracy: acc)
            if let saved, saved.isPersonalBest, score > 0 { self?.isNewBest = true }
        }
    }

    func stop() {
        clock?.cancel()
        pending?.cancel()
        // A running pre-play playback should not continue after closing.
        if GameListener.now < playingUntil { app?.audio.engine.stopPlayback() }
        playingUntil = 0
        listener?.stop()
    }

    func close() -> GameOutcome {
        stop()
        // Close directly after the last task (without "evaluation"): still save.
        if !results.isEmpty, results.count >= tasks.count { finish() }
        if hasStarted {
            app?.training.logSession(refID: "ear", startedAt: startedAt, activeSeconds: GameListener.now - startHost)
        }
        guard !results.isEmpty, phase == .finished || results.count >= tasks.count else { return .cancelled }
        return GameOutcome(score: points, accuracy: accuracy, passed: accuracy >= 0.8, cancelled: false)
    }

    // MARK: Example (Snapshots)

    private static func preview(kind: EarTaskKind, seed: UInt64, index: Int, results: [Bool]) -> EarGame {
        let g = EarGame(kind: kind, level: 1, count: 8, seed: seed)
        g.flow = .preview(tasks: g.flow.tasks, index: index, results: results, points: 100 * results.filter { $0 }.count)
        return g
    }

    static func sample() -> EarGame {
        preview(kind: .interval, seed: 7, index: 3, results: [true, true, false])
    }

    static func sampleResolved() -> EarGame {
        let g = preview(kind: .echoNoteWithReference, seed: 3, index: 2, results: [true, true])
        if let t = g.task { g.resolve(played: [t.expected[0]], choice: nil) }
        return g
    }

    /// Incorrect answer: Played middle C (the tonic) – note and solutions visible.
    static func sampleWrong() -> EarGame {
        let g = preview(kind: .echoNoteWithReference, seed: 3, index: 2, results: [true, true])
        g.resolve(played: [60], choice: nil)
        return g
    }
}

// MARK: - View

struct EarGameView: View {
    @State private var game: EarGame
    let finish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion

    init(kind: EarTaskKind, level: Int, count: Int, finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: EarGame(kind: kind, level: level, count: count))
        self.finish = finish
    }

    init(sample: EarGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .ear, title: "Ear Training", subtitle: "\(game.kind.termLabel) · Level \(game.level)",
                  onClose: { finish(game.close()) }) {
            if game.phase != .intro && game.phase != .finished {
                HStack(spacing: Theme.Space.xl) {
                    HeaderStat(value: TrainingFormat.points(game.points), label: "Points")
                    HeaderStat(value: "\(min(game.index + 1, game.tasks.count))/\(game.tasks.count)", label: "Task")
                }
            }
        } content: {
            switch game.phase {
            case .intro:
                GameIntro(game: .ear, heading: game.kind.termLabel,
                          lines: [EarLevels.summary(kind: game.kind, level: game.level),
                                  game.kind.instruction,
                                  "Answer on your keyboard, tempo doesn't matter. While the app is playing it doesn't listen. Press H to hear the task again."],
                          onStart: { game.begin() }) { EmptyView() }
            case .finished:
                GameResultView(title: "Completed", message: resultMessage,
                               badge: game.isNewBest ? "New Personal Best" : nil,
                               tiles: [ResultTile(value: TrainingFormat.points(game.points), label: "Points", symbol: "star.fill", tint: Theme.warm),
                                       ResultTile(value: TrainingFormat.percent(game.accuracy), label: "Correct", symbol: "checkmark.circle", tint: Theme.correct),
                                       ResultTile(value: "\(game.results.filter { $0 }.count)/\(game.results.count)", label: "Tasks", symbol: "ear", tint: Theme.Palette.brand)],
                               onAgain: { game.begin() }, onDone: { finish(game.close()) }) { EmptyView() }
            default:
                playing
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    private var resultMessage: String {
        let a = game.accuracy
        if a >= 0.9 { return game.level < game.kind.maxLevel ? "Very secure. Try level \(game.level + 1) next." : "Very secure – even at the highest level." }
        if a >= 0.6 { return "Well heard. Repeat the level a few more times until it feels easy." }
        return "The ear needs time. Feel free to listen several times and sing the note quietly before you play."
    }

    private var playing: some View {
        VStack(spacing: Theme.Space.l) {
            RoundDots(total: game.tasks.count, current: game.index, results: game.results)
            Spacer(minLength: 0)
            taskCard
            Spacer(minLength: 0)
            keyboard
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var taskCard: some View {
        VStack(spacing: Theme.Space.l) {
            if let task = game.task {
                statusIcon
                // After the solution, only one explanation below counts (instead of task, explanation and
                // tip).
                if game.phase != .resolved {
                    Text(task.termPrompt).font(.title3.weight(.medium)).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 640)
                }
                if game.phase == .resolved, let res = game.resolution {
                    resolutionView(task, res)
                } else if game.hasChoices {
                    choiceButtons(task)
                }
                controls
            }
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, minHeight: 380)
        .card()
    }

    /// Buttons for each phase - there is always a way forward (`EarSessionFlow.availableActions`).
    private var controls: some View {
        let actions = game.actions
        let resolved = game.phase == .resolved
        return HStack(spacing: Theme.Space.m) {
            Button { game.playTask() } label: { Label("Listen Again", systemImage: "speaker.wave.2") }
                .keyboardShortcut("h", modifiers: [])
                .disabled(!actions.contains(.replay))
            if actions.contains(.retry) {
                Button { game.retry() } label: { Label("Try Again", systemImage: "arrow.counterclockwise") }
                    .keyboardShortcut("r", modifiers: [])
                    .help("Hear and play the same task again (R key). The first try is still the one that counts.")
            }
            if !resolved {
                Button { game.reveal() } label: { Label("Show Solution", systemImage: "lightbulb") }
                    .disabled(!actions.contains(.reveal))
                    .help("If you get stuck or the note isn't recognized: view the solution and move on.")
            }
            if actions.contains(.next) {
                Button { game.next() } label: {
                    Label(game.isLastTask ? "Evaluation" : "Continue", systemImage: "arrow.right")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.twPrimary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .buttonStyle(.twSecondary)
    }

    @ViewBuilder
    private var statusIcon: some View {
        let listening = game.phase == .listening
        let (symbol, text, color): (String, String, Color) = {
            switch game.phase {
            case .listening: return ("speaker.wave.3.fill", "Listen …", Theme.Palette.inkSoft)
            case .resolved:
                if game.resolution?.revealed == true { return ("lightbulb.fill", "Solution", Theme.warm) }
                let ok = game.resolution?.correct ?? false
                return (ok ? "checkmark.circle.fill" : "xmark.circle.fill", ok ? "Correct" : "Not Quite", ok ? Theme.correct : Theme.wrong)
            default: return ("pianokeys", "Your Turn", Theme.upcoming)
            }
        }()
        VStack(spacing: Theme.Space.s) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(color)
                .symbolEffect(.variableColor.iterative, isActive: listening && !reduceMotion && !isSnapshot)
                .frame(width: 72, height: 72)
                .background(color.opacity(0.12), in: Circle())
            Text(text).font(Theme.Typo.heading).foregroundStyle(color)
            if let cue = statusCue {
                Text(cue).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).multilineTextAlignment(.center)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// What to do now (under the status).
    private var statusCue: String? {
        switch game.phase {
        case .listening:
            return game.isRetry ? "Second try – listen first, then play." : "Don't play yet – listen first."
        case .answering:
            if game.kind == .echoMelody, let total = game.task?.expected.count, !game.played.isEmpty {
                return "\(game.played.count) of \(total) notes correct – keep going."
            }
            // What to do is already stated in the task below – no second gray sentence.
            return nil
        default:
            return nil
        }
    }

    private func choiceButtons(_ task: EarTask) -> some View {
        FlowRow(spacing: Theme.Space.s, lineSpacing: Theme.Space.s) {
            ForEach(Array(task.termChoices.enumerated()), id: \.offset) { i, title in
                Button { game.choose(i) } label: {
                    HStack(spacing: 6) {
                        Text("\(i + 1)").font(Theme.Typo.small.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                        Text(title)
                    }
                    .frame(minWidth: 90)
                }
                    .buttonStyle(.twSecondary)
                    .controlSize(.large)
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
                    .help("Key \(i + 1)")
            }
        }
        .frame(maxWidth: 640)
    }

    private func resolutionView(_ task: EarTask, _ res: EarGame.Resolution) -> some View {
        let pitches = task.expected.map(TrainingScores.pitch)
        let clef = TrainingScores.clef(for: task.expected.min() ?? 60)
        let layout = task.kind == .majorMinor ? TrainingScores.chordLayout(pitches, clef: clef)
            : TrainingScores.sequenceLayout(pitches, clef: clef)
        var highlights: [Int: HighlightRole] = [:]
        if task.kind == .echoMelody && res.choice == nil {
            // Melody: green until the first error, red at the missed spot, the rest neutral.
            for i in task.expected.indices {
                let ok = i < res.played.count && res.played[i] == task.expected[i]
                highlights[i + 1] = ok ? .correct : (i < res.played.count ? .wrong : .normal)
            }
        } else {
            // A desired note (or chord): The musical notation shows the solution – green as on the keyboard.
            // Red would be misleading here (“this note is wrong”).
            for i in task.expected.indices where task.kind != .majorMinor || i == 0 { highlights[i + 1] = .correct }
        }
        return VStack(spacing: Theme.Space.s) {
            LayoutCanvas(layout: layout, highlights: highlights, maxScale: 1.3, label: "Solution: \(solutionText(task))")
                .frame(height: 130)
                .frame(maxWidth: 520)
            Text(EarHints.resolution(task, res, solution: solutionText(task)))
                .font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 600)
        }
    }

    private func solutionText(_ task: EarTask) -> String {
        var s = task.expected.map { PitchLabel.name($0) }.joined(separator: " – ")
        if let c = task.correctChoice, task.termChoices.indices.contains(c) { s = task.termChoices[c] + ": " + s }
        return s
    }

    private var keyboard: some View {
        var marks: [Int: KeyMark] = [:]
        if !isSnapshot { for k in app.audio.heardKeys { marks[k] = .heard } }
        if game.phase == .resolved, let task = game.task, let res = game.resolution {
            for m in task.expected { marks[m] = .correct }
            for m in res.played where !task.expected.contains(m) { marks[m] = .wrong }
        }
        return PianoKeyboardView(marks: marks, labels: .cOnly).frame(height: 100)
    }
}

/// Notes after a response (German, tone names via `PitchLabel`).
enum EarHints {
    static func resolution(_ task: EarTask, _ res: EarGame.Resolution, solution: String) -> String {
        if res.correct {
            return res.counted ? "We were looking for \(solution)." : "Correct – it worked this time. The first try is the one that counts."
        }
        guard let mistake = res.mistake else { return "We were looking for \(solution)." }
        switch mistake {
        case .noAnswer:
            return "We were looking for \(solution)."
        case .choice(let c):
            let chosen = task.termChoices.indices.contains(c) ? task.termChoices[c] : "\(c + 1)"
            return "You chose “\(chosen)” – it was \(solution)."
        case .playedReference(let ref):
            if task.kind == .echoNoteWithReference {
                return "You played \(PitchLabel.name(ref)) – that is only the reference note (middle C). We were looking for the second note: \(solution)."
            }
            return "You played the first note (\(PitchLabel.name(ref))). We were only looking for the second: \(solution)."
        case .playedLowerTone(let low):
            return "\(PitchLabel.name(low)) was the lower of the two notes. The higher one was \(solution)."
        case .wrongOctave(let played, let octaves):
            let n = abs(octaves)
            let amount = n == 1 ? "one octave" : "\(n) octaves"
            return "Heard: \(PitchLabel.name(played)) – the right key, but \(amount) too \(octaves > 0 ? "high" : "low"). We were looking for \(solution)."
        case .missed(let played, let halfSteps):
            let direction = halfSteps > 0 ? "higher" : "lower"
            let n = abs(halfSteps)
            let distance = n <= 4 ? "\(n) half step\(n == 1 ? "" : "s") \(direction)" : "clearly \(direction)"
            return "Heard: \(PitchLabel.name(played)). We were looking for \(solution) – \(distance)."
        case .melodyNote(let position, let played, let expected):
            let start = position == 0 ? "Even the 1st note was different"
                : "The first \(position) notes are right, note \(position + 1) isn't"
            return "\(start): heard \(PitchLabel.name(played)), expected \(PitchLabel.name(expected)). The whole melody: \(solution)."
        case .melodyLength(let count):
            return "Heard: \(count) notes. Expected \(task.expected.count): \(solution)."
        case .chord(let played):
            let heard = played.sorted().map { PitchLabel.name($0) }.joined(separator: ", ")
            return "Heard: \(heard). We were looking for \(solution)."
        }
    }
}
