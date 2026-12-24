import Learning
import MusicCore
import Notation
import Observation
import Recognition
import SwiftUI

/// Chord Blitz (FEATURE-SPEC §8.4): The chord symbol (optional with notes) appears, and the chord is played.
/// The number of pitch classes within a chord window is checked – the octave does not matter; required
/// inversions only check the lowest note.
@MainActor
@Observable
final class ChordFlashGame {
    enum Phase { case intro, running, finished }

    struct Feedback: Equatable {
        var correct: Bool
        var points: Int
        var missing: Set<Int>
        var extra: Set<Int>
        var bassWrong: Bool
        var played: [Int]
    }

    /// How long after the first note additional chord tones may arrive (slightly arpeggiated).
    static let chordWindow = 0.8

    let config: ChordFlashConfig
    let targetScore: Int?
    var display: ChordFlashDisplay

    private(set) var phase: Phase = .intro
    private(set) var task: ChordFlashTask?
    private(set) var feedback: Feedback?
    private(set) var scoring: NoteFlashScoring
    private(set) var timeLeft: Double?
    private(set) var answers: [(correct: Bool, time: Double)] = []
    private(set) var isNewBest = false
    private(set) var collectedNow: [Int] = []

    @ObservationIgnored private var generator: ChordFlashGenerator
    @ObservationIgnored private var collected: [(midi: Int, time: Double, expected: Bool)] = []
    @ObservationIgnored private var shownAt: Double = 0
    @ObservationIgnored private var roundStart: Double = 0
    @ObservationIgnored private var roundDate = Date()
    @ObservationIgnored private var activeSeconds: Double = 0
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var ratings: [String: ReviewRating] = [:]

    init(config: ChordFlashConfig, targetScore: Int?, display: ChordFlashDisplay,
         seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        self.config = config
        self.targetScore = targetScore
        self.display = display
        scoring = NoteFlashScoring(mode: config.mode)
        generator = ChordFlashGenerator(config: config, seed: seed)
    }

    var correctCount: Int { answers.filter(\.correct).count }
    var accuracy: Double { answers.isEmpty ? 0 : Double(correctCount) / Double(answers.count) }
    var meanTime: Double? {
        let t = answers.filter(\.correct).map(\.time)
        return t.isEmpty ? nil : t.reduce(0, +) / Double(t.count)
    }

    /// Sound example/display: close location around C4 (with inversion, if required).
    var voicing: [SpelledPitch] {
        guard let task else { return [] }
        var c = task.chord
        if !task.requireInversion { c.inversion = 0 }
        return c.voicing(octave: 4)
    }

    // MARK: Flow

    func attach(_ app: AppModel) async {
        self.app = app
        let l = GameListener(audio: app.audio)
        l.onEvents = { [weak self] events in self?.handle(events) }
        listener = l
        await l.start()
    }

    func begin() {
        pending?.cancel()
        scoring = NoteFlashScoring(mode: config.mode)
        answers = []
        ratings = [:]
        isNewBest = false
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
        collected = []
        collectedNow = []
        guard let t = generator.next() else { finishRound(); return }
        task = t
        shownAt = GameListener.now
    }

    private func handle(_ events: [NoteEvent]) {
        guard phase == .running, feedback == nil, let task else { return }
        // Octave doesn't matter: Any key with a pitch class of the chord is expected (little evidence
        // needed), all others require a lot – the `ExpectationFilter` filters out overtones of played notes.
        let pcs = task.chord.pitchClasses
        for n in listener?.accept(events, expected: GameListener.keys(withPitchClasses: pcs)) ?? []
            where n.time >= shownAt - 0.03 && !collected.contains(where: { $0.midi == n.midi }) {
            collected.append((n.midi, n.time, pcs.contains(ChordFlashChecker.pitchClass(n.midi))))
        }
        collectedNow = collected.map(\.midi).sorted()
    }

    private func tick() {
        guard phase == .running else { return }
        if let limit = config.mode.timeLimit {
            timeLeft = max(0, limit - (GameListener.now - roundStart))
            if timeLeft == 0 { finishRound(); return }
        }
        guard feedback == nil, let task, let first = collected.map(\.time).min() else { return }
        let now = GameListener.now
        let played = collected.map(\.midi)
        let check = ChordFlashChecker.check(task.chord, played: played, requireInversion: task.requireInversion)
        // Fully and briefly engaged → immediately; otherwise after the chord window expires.
        let lastExpected = collected.filter(\.expected).map(\.time).max() ?? first
        if check.isCorrect && now - lastExpected > 0.25 {
            answer(check, played: played, time: lastExpected)
        } else if now - first > Self.chordWindow + 0.15 {
            answer(check, played: played, time: lastExpected)
        }
    }

    private func answer(_ check: ChordCheck, played: [Int], time: Double) {
        guard let task else { return }
        let reaction = max(0.05, time - shownAt)
        let delta = scoring.register(correct: check.isCorrect, reactionTime: reaction)
        answers.append((check.isCorrect, reaction))
        feedback = Feedback(correct: check.isCorrect, points: delta, missing: check.missing, extra: check.extra,
                            bassWrong: check.bassCorrect == false, played: played)
        let id = CardID.chord(task.chord).canonical
        ratings[id] = min(ratings[id] ?? .easy, ReviewRating.from(correct: check.isCorrect, reactionTime: reaction, fast: 2, slow: 5))
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: check.isCorrect ? .milliseconds(600) : .milliseconds(1800))
            guard let self, !Task.isCancelled, self.phase == .running else { return }
            if self.scoring.isGameOver { self.finishRound() } else { self.next() }
        }
    }

    func finishRound() {
        guard phase == .running else { return }
        clock?.cancel()
        pending?.cancel()
        activeSeconds += GameListener.now - roundStart
        phase = .finished
        guard let app, !answers.isEmpty else { return }
        let training = app.training
        training.review(ratings)
        guard config.mode.isScored else { return }
        let score = scoring.score, acc = accuracy, ms = (meanTime ?? 0) * 1000, key = config.bestScoreKey
        Task { [weak self] in
            let saved = await training.record(game: "chordFlash", modeKey: key, score: score, accuracy: acc, avgReactionMs: ms)
            if let saved, saved.isPersonalBest, score > 0 { self?.isNewBest = true }
        }
    }

    func stop() {
        clock?.cancel()
        pending?.cancel()
        listener?.stop()
    }

    func close() -> GameOutcome {
        if phase == .running { activeSeconds += GameListener.now - roundStart }
        stop()
        app?.training.logSession(refID: "chordFlash", startedAt: roundDate, activeSeconds: activeSeconds)
        guard phase == .finished, !answers.isEmpty else { return .cancelled }
        let passed = targetScore.map { scoring.score >= $0 } ?? (accuracy >= 0.8)
        return GameOutcome(score: config.mode.isScored ? scoring.score : nil, accuracy: accuracy, passed: passed, cancelled: false)
    }

    // MARK: Example (Snapshots)

    static func sample() -> ChordFlashGame {
        let g = ChordFlashGame(config: ChordFlashConfig(level: 2), targetScore: nil, display: .both, seed: 5)
        g.phase = .running
        g.task = g.generator.next()
        var s = NoteFlashScoring(mode: .seconds60)
        for t in [2.1, 1.6, 1.4] { s.register(correct: true, reactionTime: t) }
        g.scoring = s
        g.answers = [(true, 2.1), (true, 1.6), (true, 1.4)]
        g.timeLeft = 41
        return g
    }
}

// MARK: - View

struct ChordFlashGameView: View {
    @State private var game: ChordFlashGame
    let finish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion
    @AppStorage(ChordFlashDisplay.storageKey) private var display: ChordFlashDisplay = .both

    init(config: ChordFlashConfig, targetScore: Int?, finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: ChordFlashGame(config: config, targetScore: targetScore, display: .stored))
        self.finish = finish
    }

    init(sample: ChordFlashGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .chordFlash, title: "Chord Flash",
                  subtitle: "Level \(game.config.level) · \(ChordLevels.summary(game.config.level)) · \(game.config.mode.termLabel)",
                  onClose: { finish(game.close()) }) {
            if game.phase == .running {
                HStack(spacing: Theme.Space.xl) {
                    if game.config.mode.isScored {
                        HeaderStat(value: TrainingFormat.points(game.scoring.score), label: "Points")
                        HeaderStat(value: "×" + decimalText(game.scoring.multiplier, digits: 1), label: "Combo \(game.scoring.streak)",
                                   tint: game.scoring.multiplier > 1 ? Theme.warm : Theme.Palette.ink)
                    }
                    HeaderStat(value: "\(game.correctCount)/\(game.answers.count)", label: "Accuracy")
                }
            }
        } content: {
            switch game.phase {
            case .intro:
                GameIntro(game: .chordFlash, heading: "Playing Chords",
                          lines: [game.display == .notes
                                  ? "A chord appears in notation – recognize it and play it in any position. Any octave counts."
                                  : "A chord symbol appears – play the chord in any position. Any octave counts.",
                                  game.config.inversionRequired ? "The inversion counts: the lowest note must be right (e.g. C/E = E at the bottom)."
                                                                : "Striking the notes slightly one after another is fine – the app waits briefly for all of them."],
                          onStart: { game.begin() }) {
                    SegmentedChoice(selection: Binding(get: { display }, set: { display = $0; game.display = $0 }),
                                    options: ChordFlashDisplay.allCases.map { ($0, $0.termLabel, $0.symbol) })
                        .frame(width: 440)
                        .accessibilityLabel("Display")
                }
            case .running:
                running
            case .finished:
                GameResultView(title: "Round Finished", message: resultMessage, badge: game.isNewBest ? "New Personal Best" : nil,
                               tiles: resultTiles, onAgain: { game.begin() }, onDone: { finish(game.close()) }) { EmptyView() }
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    private var resultMessage: String {
        if game.answers.isEmpty { return "No chord arrived this time. Check at the top right whether the app is listening." }
        return game.accuracy >= 0.85 ? "Played confidently." : "Play more slowly and look at the keyboard – first secure, then fast."
    }

    private var resultTiles: [ResultTile] {
        var t: [ResultTile] = []
        if game.config.mode.isScored {
            t.append(ResultTile(value: TrainingFormat.points(game.scoring.score), label: "Points", symbol: "star.fill", tint: Theme.warm))
        }
        t.append(ResultTile(value: TrainingFormat.percent(game.accuracy), label: "Accuracy · \(game.correctCount)/\(game.answers.count)",
                            symbol: "checkmark.circle", tint: Theme.correct))
        t.append(ResultTile(value: TrainingFormat.seconds(game.meanTime), label: "avg. per chord", symbol: "stopwatch", tint: Theme.upcoming))
        return t
    }

    private var running: some View {
        VStack(spacing: Theme.Space.l) {
            if let limit = game.config.mode.timeLimit, let left = game.timeLeft {
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: "timer").foregroundStyle(Theme.Palette.inkSoft)
                    SoftProgressBar(value: left / limit, tint: left <= 5 ? Theme.warm : Theme.Palette.brand)
                    Text("\(Int(left.rounded(.up))) s").font(Theme.Typo.meta.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                        .frame(width: 48, alignment: .trailing)
                }
            } else {
                HStack {
                    Spacer()
                    Button("End Round") { game.finishRound() }.buttonStyle(.twQuiet).keyboardShortcut(.return, modifiers: .command)
                }
            }
            chordCard
            feedbackLine.frame(height: 30)
            keyboard
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var chordCard: some View {
        HStack(spacing: Theme.Space.xxl) {
            if let task = game.task {
                // "Only notes": The chord symbol only appears with the feedback (for review).
                if game.display != .notes || game.feedback != nil {
                VStack(spacing: Theme.Space.xs) {
                    Text(TrainingTerms.chordSymbol(task.chord, showInversion: task.requireInversion))
                        .font(.system(size: 96, weight: .semibold, design: .rounded))
                        .foregroundStyle(feedbackColor ?? Theme.Palette.ink)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    Text(TrainingTerms.chordName(task.chord)).font(.title3).foregroundStyle(Theme.Palette.inkSoft)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Chord \(TrainingTerms.chordName(task.chord))")
                }
                if game.display != .symbol {
                    LayoutCanvas(layout: TrainingScores.chordLayout(game.voicing, clef: .treble),
                                 highlights: game.feedback.map { [1: $0.correct ? .correct : .normal] } ?? [:],
                                 maxScale: game.display == .notes ? 2.4 : 1.9,
                                 label: game.display == .notes && game.feedback == nil ? "Chord in notation – which one is it?" : "Chord in Notation")
                        .frame(width: game.display == .notes ? 330 : 260, height: game.display == .notes ? 280 : 230)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .card()
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder((feedbackColor ?? .clear).opacity(0.8), lineWidth: 2))
        .feedbackAnimation(game.feedback, reduceMotion: reduceMotion)
    }

    private var feedbackColor: Color? {
        game.feedback.map { $0.correct ? Theme.correct : Theme.wrong }
    }

    /// Name the tone class - in the spelling of the chord, if it belongs to it (B♭ instead of A♯).
    private func pcName(_ pc: Int) -> String {
        let p = game.voicing.first { ChordFlashChecker.pitchClass($0.midi) == pc } ?? SpelledPitch.spelling(forMIDI: 60 + pc)
        return TrainingTerms.note(p, octave: false)
    }

    @ViewBuilder
    private var feedbackLine: some View {
        if let f = game.feedback, let task = game.task {
            if f.correct {
                FeedbackLine(tone: .correct, text: game.config.mode.isScored ? "Correct  +\(f.points)" : "Correct")
            } else {
                FeedbackLine(tone: .wrong, text: wrongText(task, f))
            }
        } else if !game.collectedNow.isEmpty {
            FeedbackLine(tone: .info, text: "Heard: " + game.collectedNow.map { PitchLabel.name($0) }.joined(separator: " "))
        } else {
            FeedbackLine(tone: .neutral, text: "Play the Chord")
        }
    }

    private func wrongText(_ task: ChordFlashTask, _ f: ChordFlashGame.Feedback) -> String {
        let tones = game.voicing.map { TrainingTerms.note($0, octave: false) }.joined(separator: " – ")
        var parts = ["\(TrainingTerms.chordSymbol(task.chord, showInversion: task.requireInversion)) = \(tones)"]
        if !f.missing.isEmpty { parts.append("missing: " + f.missing.sorted().map(pcName).joined(separator: ", ")) }
        if !f.extra.isEmpty { parts.append("extra: " + f.extra.sorted().map(pcName).joined(separator: ", ")) }
        if f.bassWrong { parts.append("lowest note is wrong") }
        return parts.joined(separator: " · ")
    }

    private var keyboard: some View {
        var marks: [Int: KeyMark] = [:]
        if !isSnapshot { for k in app.audio.heardKeys { marks[k] = .heard } }
        if let f = game.feedback {
            for p in game.voicing { marks[p.midi] = f.correct ? .correct : .next(nil) }
            for m in f.played where f.extra.contains(ChordFlashChecker.pitchClass(m)) { marks[m] = .wrong }
            if f.correct { for m in f.played { marks[m] = .correct } }
        }
        return PianoKeyboardView(marks: marks, labels: .cOnly).frame(height: 100)
    }
}
