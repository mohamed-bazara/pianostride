import Learning
import MusicCore
import Notation
import Observation
import Recognition
import SwiftUI

/// Procedure for a note flash round (FEATURE-SPEC §8.1).
///
/// The test is conducted via `StepJudge` (listening with prior knowledge): The expected tone requires little
/// evidence, while a wrong one requires a lot—otherwise, overtones would count as errors. For intervals and
/// patterns, each note is a separate step.
@MainActor
@Observable
final class NoteFlashGame {
    enum Phase { case intro, running, finished }

    struct Feedback: Equatable {
        var correct: Bool
        var points: Int
        /// Played wrong tone (only in case of error).
        var wrongMIDI: Int?
        /// Index of the note at which it was wrong.
        var index: Int
    }

    let config: NoteFlashConfig
    let targetScore: Int?

    private(set) var phase: Phase = .intro
    private(set) var task: NoteFlashTask?
    private(set) var layout: LayoutResult?
    /// Notes already played correctly of the current task.
    private(set) var progress = 0
    private(set) var feedback: Feedback?
    private(set) var scoring: NoteFlashScoring
    private(set) var timeLeft: Double?
    private(set) var summary: NoteFlashSummary?
    private(set) var isNewBest = false
    private(set) var previousBest: Int?
    private(set) var answeredCount = 0

    @ObservationIgnored private var generator: NoteFlashGenerator
    @ObservationIgnored private var answers: [NoteFlashAnswer] = []
    @ObservationIgnored private var answeredTasks: [NoteFlashTask] = []
    @ObservationIgnored private var judge = StepJudge(parameters: .forLevel(1))
    @ObservationIgnored private var shownAt: Double = 0
    @ObservationIgnored private var firstOnset: Double?
    @ObservationIgnored private var lastOnset: Double?
    @ObservationIgnored private var roundStart: Double = 0
    @ObservationIgnored private var roundDate = Date()
    @ObservationIgnored private var activeSeconds: Double = 0
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?

    init(config: NoteFlashConfig, targetScore: Int?) {
        self.config = config
        self.targetScore = targetScore
        scoring = NoteFlashScoring(mode: config.mode)
        generator = NoteFlashGenerator(config: config, seed: UInt64.random(in: 1...UInt64.max))
    }

    var hasCandidates: Bool { !generator.candidates.isEmpty }

    // MARK: Flow

    func attach(_ app: AppModel) async {
        self.app = app
        let l = GameListener(audio: app.audio)
        l.onEvents = { [weak self] events in self?.handle(events) }
        listener = l
        await l.start()
        judge.parameters = l.parameters
        let weights = await app.training.noteWeights()
        if !weights.isEmpty { generator.weights = weights }
    }

    func begin() {
        guard hasCandidates else { return }
        pending?.cancel()
        scoring = NoteFlashScoring(mode: config.mode)
        answers = []
        answeredTasks = []
        answeredCount = 0
        summary = nil
        isNewBest = false
        feedback = nil
        timeLeft = config.mode.timeLimit
        roundStart = GameListener.now
        // The session starts with the first round; `activeSeconds` sums up all rounds.
        if activeSeconds == 0 { roundDate = Date() }
        phase = .running
        next()
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                self?.tick()
            }
        }
    }

    private func next() {
        feedback = nil
        progress = 0
        firstOnset = nil
        lastOnset = nil
        guard let t = generator.next() else { finishRound(); return }
        task = t
        layout = TrainingScores.flashLayout(t)
        shownAt = GameListener.now
        setStep()
    }

    private func setStep() {
        guard let task, progress < task.midis.count else { return }
        judge.setStep(ExpectedStep(id: progress, midis: [task.midis[progress]]), at: GameListener.now,
                      sounding: listener?.sounding ?? [])
    }

    private func tick() {
        guard phase == .running else { return }
        if let limit = config.mode.timeLimit {
            timeLeft = max(0, limit - (GameListener.now - roundStart))
            if timeLeft == 0 { finishRound(); return }
        }
        guard feedback == nil else { return }
        apply(judge.tick(time: GameListener.now, sounding: listener?.sounding ?? []))
    }

    private func handle(_ events: [NoteEvent]) {
        guard phase == .running, feedback == nil, let task else { return }
        let expected = task.midis[progress]
        for e in events where e.kind == .on && e.time >= shownAt - 0.03 {
            lastOnset = e.time
            if firstOnset == nil, judge.parameters.mapToExpected(e.midi, expected: [expected]) != nil { firstOnset = e.time }
        }
        apply(judge.handle(events, sounding: listener?.sounding ?? []))
    }

    private func apply(_ verdicts: [StepVerdict]) {
        guard let task else { return }
        for v in verdicts {
            switch v {
            case .correct(_, _, let time):
                progress += 1
                if progress >= task.midis.count {
                    answer(correct: true, played: task.midis, time: firstOnset ?? time - 0.11)
                    return
                }
                firstOnset = nil
                setStep()
            case .wrong(_, let wrong, _, _, let time):
                let w = wrong.min(by: { abs($0 - task.midis[progress]) < abs($1 - task.midis[progress]) }) ?? wrong.first
                answer(correct: false, played: Array(task.midis.prefix(progress)) + [w ?? -1], time: lastOnset ?? time - 0.11,
                       wrongMIDI: w)
                return
            case .incomplete:
                break
            }
        }
    }

    private func answer(correct: Bool, played: [Int], time: Double, wrongMIDI: Int? = nil) {
        guard let task else { return }
        let reaction = max(0.05, time - shownAt)
        answers.append(NoteFlashAnswer(targets: task.midis, played: played, reactionTime: reaction))
        answeredTasks.append(task)
        answeredCount = answers.count
        let delta = scoring.register(correct: correct, reactionTime: reaction)
        feedback = Feedback(correct: correct, points: delta, wrongMIDI: wrongMIDI, index: progress)
        judge.setStep(nil, at: GameListener.now)
        let pause: Duration = correct ? .milliseconds(450) : .milliseconds(1400)
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard let self, !Task.isCancelled, self.phase == .running else { return }
            if self.scoring.isGameOver { self.finishRound() } else { self.next() }
        }
    }

    /// End round (time has elapsed, no more lives or "End round" in Zen mode).
    func finishRound() {
        guard phase == .running else { return }
        clock?.cancel()
        pending?.cancel()
        judge.setStep(nil, at: GameListener.now)
        activeSeconds += GameListener.now - roundStart
        phase = .finished
        let s = NoteFlashRound.summarize(answers, mode: config.mode)
        summary = s
        guard let app, !answers.isEmpty else { return }
        let training = app.training
        previousBest = training.best(game: "noteFlash", modeKey: config.bestScoreKey)?.best.score
        training.review(cardRatings())
        if config.mode.isScored {
            let details = ["hardest": s.hardestNotes.map(String.init).joined(separator: ","),
                           "answered": "\(s.answered)", "longestStreak": "\(s.longestStreak)"]
            Task { [weak self] in
                let saved = await training.record(game: "noteFlash", modeKey: self?.config.bestScoreKey ?? "",
                                                  score: s.score, accuracy: s.accuracy,
                                                  avgReactionMs: (s.meanReactionTime ?? 0) * 1000, details: details)
                if let saved, saved.isPersonalBest, s.score > 0 { self?.isNewBest = true }
            }
        }
    }

    /// Each note card receives the worst rating of this round.
    private func cardRatings() -> [String: ReviewRating] {
        var out: [String: ReviewRating] = [:]
        for (answer, task) in zip(answers, answeredTasks) {
            let perNote = answer.reactionTime / Double(max(1, task.notes.count))
            // After a wrong key, the task ends: subsequent notes were not attempted and receive no
            // evaluation. Without any sound (time has elapsed), the first note counts.
            let attempted = max(1, answer.played.count)
            for (i, note) in task.notes.enumerated() where i < attempted {
                let ok = i < answer.played.count && answer.played[i] == note.midi
                let rating = ReviewRating.from(correct: ok, reactionTime: perNote)
                let id = CardID.note(clef: note.clef, pitch: note.pitch).canonical
                out[id] = min(out[id] ?? .easy, rating)
            }
        }
        return out
    }

    func stop() {
        clock?.cancel()
        pending?.cancel()
        listener?.stop()
    }

    /// Close: Result for the caller, save practice time.
    func close() -> GameOutcome {
        if phase == .running { activeSeconds += GameListener.now - roundStart }
        stop()
        app?.training.logSession(refID: "noteFlash", startedAt: roundDate, activeSeconds: activeSeconds)
        guard phase == .finished, let s = summary, s.answered > 0 else { return .cancelled }
        let passed = targetScore.map { s.score >= $0 } ?? (s.accuracy >= 0.8)
        return GameOutcome(score: config.mode.isScored ? s.score : nil, accuracy: s.accuracy, passed: passed, cancelled: false)
    }

    // MARK: Example states (snapshots)

    static func sample(running: Bool) -> NoteFlashGame {
        let g = NoteFlashGame(config: NoteFlashConfig(clef: .treble, preset: .trebleStaff, mode: .seconds60), targetScore: nil)
        var gen = NoteFlashGenerator(config: NoteFlashConfig(clef: .treble, customRange: 67...67), seed: 1)
        if let task = gen.next() {
            g.task = task
            g.layout = TrainingScores.flashLayout(task)
        }
        var s = NoteFlashScoring(mode: .seconds60)
        for t in [1.1, 0.9, 0.7, 1.4, 0.8, 0.6, 1.0] { s.register(correct: true, reactionTime: t) }
        g.scoring = s
        g.answeredCount = 7
        g.timeLeft = 34
        g.phase = running ? .running : .finished
        g.feedback = Feedback(correct: true, points: 196, wrongMIDI: nil, index: 0)
        if !running {
            let notes = [64, 65, 67, 69, 71, 72, 74, 76, 77]
            var answers: [NoteFlashAnswer] = []
            for i in 0..<31 {
                let target = notes[(i * 5) % notes.count]
                let wrong = [7, 15, 22].contains(i)
                let rt = [77, 65, 76].contains(target) ? 1.7 : 0.75 + Double(i % 4) * 0.12
                answers.append(NoteFlashAnswer(targets: [target], played: [wrong ? target + 1 : target], reactionTime: rt))
            }
            g.summary = NoteFlashRound.summarize(answers, mode: .seconds60)
            g.isNewBest = true
            g.previousBest = 4_310
        }
        return g
    }
}

// MARK: - View

struct NoteFlashGameView: View {
    @State private var game: NoteFlashGame
    let finish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion

    init(config: NoteFlashConfig, targetScore: Int?, finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: NoteFlashGame(config: config, targetScore: targetScore))
        self.finish = finish
    }

    init(sample: NoteFlashGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .noteFlash, title: "Note Flash", subtitle: subtitle, onClose: { finish(game.close()) }) {
            if game.phase == .running { stats }
        } content: {
            switch game.phase {
            case .intro: intro
            case .running: running
            case .finished: NoteFlashResult(game: game, onAgain: { game.begin() }, onDone: { finish(game.close()) })
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    private var subtitle: String {
        let c = game.config
        return [c.mode.termLabel, c.submode.termLabel, c.clef.termLabel].joined(separator: " · ")
    }

    // MARK: Start

    private var intro: some View {
        let c = game.config
        let range = c.rangeTermLabel
        return GameIntro(game: .noteFlash, heading: "Ready for Note Flash?",
                         lines: [introLine, "The octave counts: play exactly the key that is written on the staff."],
                         onStart: { game.begin() }) {
            VStack(spacing: Theme.Space.m) {
                HStack(spacing: Theme.Space.s) {
                    SettingChip(symbol: "music.note", text: c.clef.termLabel)
                    SettingChip(symbol: "number", text: c.accidentals.termLabel)
                    SettingChip(symbol: "arrow.up.and.down", text: range)
                    SettingChip(symbol: "timer", text: c.mode.termLabel)
                    if c.weakSpots { SettingChip(symbol: "scope", text: "Weak Spots Mode") }
                }
                if !game.hasCandidates {
                    InfoBanner(kind: .warning, text: "There are no notes with this setting. Choose another range or allow accidentals.")
                        .frame(maxWidth: 520)
                }
            }
        }
    }

    private var introLine: String {
        switch game.config.mode {
        case .zen: return "No clock and no points – read at your own pace. End the round whenever you like."
        case .endless: return "Play until you have made three mistakes. Fast answers earn bonus points."
        default: return "A note appears – play it as fast as you can. Combos of 5 hits or more earn extra points."
        }
    }

    // MARK: Running round

    @ViewBuilder
    private var stats: some View {
        let s = game.scoring
        HStack(spacing: Theme.Space.xl) {
            if game.config.mode.isScored {
                HeaderStat(value: TrainingFormat.points(s.score), label: "Points")
                HeaderStat(value: "×" + decimalText(s.multiplier, digits: 1), label: "Combo \(s.streak)",
                           tint: s.multiplier > 1 ? Theme.warm : Theme.Palette.ink)
            }
            if let lives = s.livesLeft {
                VStack(alignment: .trailing, spacing: 0) {
                    HStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { i in
                            Image(systemName: i < lives ? "heart.fill" : "heart")
                                .foregroundStyle(i < lives ? Theme.wrong : Theme.Palette.inkSoft.opacity(0.4))
                        }
                    }
                    .font(.title3)
                    Text("Lives").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
                .accessibilityElement().accessibilityLabel("\(lives) of 3 lives")
            } else {
                HeaderStat(value: "\(s.hits)/\(game.answeredCount)", label: "Accuracy")
            }
        }
    }

    private var running: some View {
        VStack(spacing: Theme.Space.l) {
            timeRow
            noteCard
            feedbackLine.frame(height: 30)
            keyboard
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var timeRow: some View {
        if let limit = game.config.mode.timeLimit, let left = game.timeLeft {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "timer").foregroundStyle(Theme.Palette.inkSoft)
                SoftProgressBar(value: left / limit, tint: left <= 5 ? Theme.warm : Theme.Palette.brand)
                Text("\(Int(left.rounded(.up))) s").font(Theme.Typo.meta.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                    .frame(width: 48, alignment: .trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(Int(left.rounded(.up))) seconds left")
        } else {
            HStack {
                Label(game.config.mode == .zen ? "Zen – no clock, no points" : "Endless – until three mistakes",
                      systemImage: game.config.mode == .zen ? "leaf" : "infinity")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                Spacer()
                Button("End Round") { game.finishRound() }
                    .buttonStyle(.twQuiet)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private var noteCard: some View {
        ZStack {
            if let layout = game.layout {
                LayoutCanvas(layout: layout, highlights: highlights, maxScale: 1.5,
                             label: "Note in the \(game.task?.clef == .bass ? "bass clef" : "treble clef")")
                    .padding(Theme.Space.l)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .card(padding: Theme.Space.s)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .strokeBorder(feedbackColor.opacity(game.feedback == nil ? 0 : 0.8), lineWidth: 2)
        )
        .feedbackAnimation(game.feedback, reduceMotion: reduceMotion)
    }

    private var feedbackColor: Color {
        guard let f = game.feedback else { return .clear }
        return f.correct ? Theme.correct : Theme.wrong
    }

    private var highlights: [Int: HighlightRole] {
        guard let f = game.feedback, let task = game.task else { return [:] }
        if task.notes.count == 1 { return [NotationLayout.singleNoteEventID: f.correct ? .correct : .wrong] }
        var out: [Int: HighlightRole] = [:]
        for i in task.notes.indices {
            if f.correct || i < f.index { out[i + 1] = .correct } else if i == f.index { out[i + 1] = .wrong }
        }
        return out
    }

    @ViewBuilder
    private var feedbackLine: some View {
        if let f = game.feedback, let task = game.task {
            let names = task.notes.map { TrainingTerms.note($0.pitch) }.joined(separator: " – ")
            if f.correct {
                FeedbackLine(tone: .correct, text: game.config.mode.isScored ? "Correct: \(names)  +\(f.points)" : "Correct: \(names)")
            } else {
                let heard = f.wrongMIDI.map { " – heard: \(PitchLabel.name($0))" } ?? ""
                FeedbackLine(tone: .wrong, text: "That was \(names)\(heard)")
            }
        } else {
            FeedbackLine(tone: .neutral, text: game.task.map { $0.notes.count > 1 ? "Play the \($0.notes.count) notes one after another" : "Play this note" } ?? "")
        }
    }

    private var keyboard: some View {
        var marks: [Int: KeyMark] = [:]
        if !isSnapshot { for k in app.audio.heardKeys { marks[k] = .heard } }
        if let f = game.feedback, let task = game.task {
            for m in task.midis { marks[m] = .correct }
            if let w = f.wrongMIDI { marks[w] = .wrong }
        }
        return PianoKeyboardView(marks: marks, labels: .cOnly)
            .frame(height: 104)
    }
}

/// Evaluation of a note blitz round.
struct NoteFlashResult: View {
    let game: NoteFlashGame
    var onAgain: () -> Void
    var onDone: () -> Void

    var body: some View {
        let s = game.summary
        GameResultView(title: "Round Finished", message: message, badge: game.isNewBest ? "New Personal Best" : nil,
                       tiles: tiles(s), onAgain: onAgain, onDone: onDone) {
            if let s, !s.hardestNotes.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("These Notes Took the Longest").font(Theme.Typo.heading)
                    HStack(spacing: Theme.Space.s) {
                        ForEach(s.hardestNotes, id: \.self) { midi in
                            Text(PitchLabel.name(midi))
                                .font(Theme.Typo.body.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Theme.Palette.brand.opacity(0.12), in: Capsule())
                        }
                    }
                    Text("They come up a little more often in the next rounds (review cards).")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            HStack(spacing: Theme.Space.xs) {
                Text("Reaction time from the key press").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                InfoTip(text: "Measured from the key press – the app's recognition time (≈ 0.1 s) is subtracted.")
            }
        }
    }

    private var message: String? {
        guard let s = game.summary else { return nil }
        if s.answered == 0 { return "No answer arrived this time. Check at the top right whether the app is listening." }
        if game.isNewBest, let p = game.previousBest { return "Last time it was \(TrainingFormat.points(p)) points – nice improvement." }
        if s.accuracy >= 0.9 { return "Read very confidently." }
        if s.accuracy >= 0.7 { return "Good! The difficult notes below are worth repeating." }
        return "Better a little slower but secure – accuracy counts more than speed."
    }

    private func tiles(_ s: NoteFlashSummary?) -> [ResultTile] {
        guard let s else { return [] }
        var t: [ResultTile] = []
        if game.config.mode.isScored {
            t.append(ResultTile(value: TrainingFormat.points(s.score), label: "Points", symbol: "star.fill", tint: Theme.warm))
        }
        t.append(ResultTile(value: TrainingFormat.percent(s.accuracy), label: "Accuracy · \(s.correct)/\(s.answered)",
                            symbol: "checkmark.circle", tint: Theme.correct))
        t.append(ResultTile(value: TrainingFormat.seconds(s.meanReactionTime), label: "Avg. reaction time",
                            symbol: "stopwatch", tint: Theme.upcoming))
        t.append(ResultTile(value: "\(s.longestStreak)", label: "Longest combo", symbol: "flame", tint: Theme.Palette.brand))
        return t
    }
}

/// Small label for a setting.
struct SettingChip: View {
    var symbol: String
    var text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(Theme.Typo.meta)
            .foregroundStyle(Theme.Palette.inkSoft)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Theme.Palette.fill, in: Capsule())
    }
}
