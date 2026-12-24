import Learning
import MusicCore
import Notation
import Observation
import Recognition
import SoundEngine
import SwiftUI

/// Sight-reading or weekly check.
enum SightReadingMode {
    case exercise(SightReadingLevel)
    case weeklyCheck(startLevel: Int)
}

/// Sheet music playing coach (FUNCTIONAL SPECIFICATION §8.5): locally generated, unfamiliar exercise – short
/// preview, then once at full speed without stopping. The weekly check becomes progressively harder
/// (`SightReadingCheck`).
@MainActor
@Observable
final class SightReadingGame {
    enum Phase: Equatable { case intro, preview, countIn, playing, evaluated, finished }

    static let previewSeconds = 15.0
    static let exercisesPerSession = 3

    let mode: SightReadingMode
    let targetScore: Int?

    private(set) var phase: Phase = .intro
    private(set) var level: SightReadingLevel
    private(set) var score: Score?
    private(set) var previewLeft = SightReadingGame.previewSeconds
    private(set) var attempt: AttemptResult?
    private(set) var exerciseScore: Double?
    private(set) var results: [Double] = []
    private(set) var check: SightReadingCheck?
    private(set) var zeroTime: Double?
    private(set) var heardCount = 0
    private(set) var isNewBest = false
    private(set) var bestAttempt: AttemptResult?

    @ObservationIgnored private var timeline: Timeline?
    @ObservationIgnored private var played: [(midi: Int, time: Double)] = []
    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var handle: PlaybackHandle?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var startHost: Double = 0
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var exerciseStart = Date()
    @ObservationIgnored private var rng = SeededRandom(seed: UInt64.random(in: 1...UInt64.max))

    init(mode: SightReadingMode, targetScore: Int?) {
        self.mode = mode
        self.targetScore = targetScore
        switch mode {
        case .exercise(let l): level = l
        case .weeklyCheck(let start):
            let c = SightReadingCheck(startLevel: start)
            check = c
            level = .preset(c.currentLevel)
        }
    }

    var isCheck: Bool { check != nil }
    var exerciseNumber: Int { results.count + (phase == .evaluated ? 0 : 1) }
    var average: Double { results.isEmpty ? 0 : results.reduce(0, +) / Double(results.count) }
    var duration: Double { timeline?.totalSeconds ?? 0 }
    var windows: TimingWindows { .forLevel(level.level <= 3 ? 1 : level.level <= 7 ? 2 : 4) }

    // MARK: Flow

    func attach(_ app: AppModel) async {
        self.app = app
        let l = GameListener(audio: app.audio, level: level.level <= 3 ? 1 : 2)
        l.onEvents = { [weak self] events in self?.handle(events) }
        listener = l
        await l.start()
    }

    func begin() {
        results = []
        isNewBest = false
        bestAttempt = nil
        if case .weeklyCheck(let start) = mode {
            check = SightReadingCheck(startLevel: start)
        }
        // Practice time counts from the first round (all rounds belong to one session).
        if !hasStarted {
            hasStarted = true
            startedAt = Date()
            startHost = GameListener.now
        }
        newExercise()
    }

    private func newExercise() {
        if let check { level = .preset(check.currentLevel) }
        var gen = SightReadingGenerator(level: level, seed: rng.next())
        let s = gen.makeScore(title: "")
        score = s
        timeline = Timeline(score: s)
        attempt = nil
        exerciseScore = nil
        zeroTime = nil
        phase = .preview
        previewLeft = Self.previewSeconds
        pending?.cancel()
        pending = Task { [weak self] in
            while let self, !Task.isCancelled, self.phase == .preview {
                try? await Task.sleep(for: .milliseconds(100))
                self.previewLeft = max(0, self.previewLeft - 0.1)
                if self.previewLeft == 0 { self.play(); return }
            }
        }
    }

    /// count-in (a measure) + metronome, then play once at the tempo.
    func play() {
        guard phase == .preview || phase == .evaluated, let timeline, let app else { return }
        pending?.cancel()
        let pulse = Sequencer.pulseSeconds(in: timeline, atSeconds: 0)
        let beats = level.time.pulsesPerMeasure
        let countIn = Metronome.countIn(beats: beats, bpm: 60 / pulse)
        let clicks = SequencedEvent.events(from: timeline, notes: false, metronome: true)
        played = []
        heardCount = 0
        attempt = nil
        exerciseStart = Date()
        let called = GameListener.now
        handle = app.audio.engine.play(clicks, countIn: countIn)
        zeroTime = called + countIn.duration + 0.03
        phase = .countIn
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, countIn.duration - 0.2)))
            guard let self, !Task.isCancelled else { return }
            if let z = app.audio.engine.zeroHostTime(of: self.handle) { self.zeroTime = z }
            self.phase = .playing
            try? await Task.sleep(for: .seconds(self.duration + 1.0))
            guard !Task.isCancelled else { return }
            self.evaluate()
        }
    }

    private func handle(_ events: [NoteEvent]) {
        guard phase == .countIn || phase == .playing, let timeline else { return }
        for n in listener?.accept(events, expected: Set(timeline.notes.map(\.midi))) ?? [] {
            played.append((n.midi, n.time))
        }
        heardCount = played.count
    }

    private func evaluate() {
        guard let timeline, let app else { return }
        app.audio.engine.stopPlayback()
        if let z = app.audio.engine.zeroHostTime(of: handle) { zeroTime = z }
        let zero = zeroTime ?? 0
        let relative = played.map { (midi: $0.midi, time: $0.time - zero) }.filter { $0.time > -0.5 && $0.time < duration + 0.6 }
        let expected = timeline.notes.map {
            TempoMatcher.Expected(midi: $0.midi, time: $0.onsetSeconds, eventID: $0.eventID, measureIndex: $0.measureIndex, hand: $0.hand)
        }
        let outcomes = TempoMatcher.match(expected: expected, played: relative, windows: windows,
                                          parameters: listener?.parameters ?? JudgeParameters())
        let a = AttemptResult(mode: .tempo, hands: level.hands, outcomes: outcomes, scoreKey: "sightReading:L\(level.level)",
                              startedAt: exerciseStart, duration: duration)
        attempt = a
        let value = a.accuracy * (0.7 + 0.3 * a.timing)
        exerciseScore = value
        results.append(value)
        if bestAttempt.map({ $0.accuracy < a.accuracy }) ?? true { bestAttempt = a }
        check?.record(score: value)
        phase = .evaluated
    }

    var canContinue: Bool {
        if let check { return !check.isFinished }
        return results.count < Self.exercisesPerSession
    }

    func next() {
        guard phase == .evaluated else { return }
        if canContinue { newExercise() } else { finish() }
    }

    private func finish() {
        pending?.cancel()
        phase = .finished
        guard let app, !results.isEmpty else { return }
        let training = app.training
        if let check {
            training.readingLevel = check.readingLevel
            training.readingCheckDate = Date()
            let lvl = check.readingLevel
            Task { _ = await training.record(game: "readingCheck", modeKey: "readingCheck", score: lvl, accuracy: average) }
        } else {
            let points = Int((average * 100).rounded()), acc = average, key = "sightReading:L\(level.level)"
            Task { [weak self] in
                let saved = await training.record(game: "sightReading", modeKey: key, score: points, accuracy: acc)
                if let saved, saved.isPersonalBest, points > 0 { self?.isNewBest = true }
            }
        }
    }

    func stop() {
        pending?.cancel()
        if phase == .countIn || phase == .playing { app?.audio.engine.stopPlayback() }
        listener?.stop()
    }

    func close() -> GameOutcome {
        stop()
        if phase == .evaluated, !results.isEmpty {
            // Close directly after the last exercise (without "evaluation"): still save.
            if !canContinue { finish() } else if check != nil { return closeCancelled() }
        }
        if hasStarted {
            app?.training.logSession(refID: isCheck ? "readingCheck" : "sightReading", startedAt: startedAt,
                                     activeSeconds: GameListener.now - startHost)
        }
        guard !results.isEmpty, phase == .finished || phase == .evaluated else { return .cancelled }
        if let check {
            // A broken weekly check does not count (see above); here it is completed.
            return GameOutcome(score: check.readingLevel, accuracy: average, passed: check.readingLevel > 0, cancelled: false)
        }
        let points = Int((average * 100).rounded())
        let passed = targetScore.map { points >= $0 } ?? (average >= 0.8)
        return GameOutcome(score: points, accuracy: average, passed: passed, cancelled: false, attempt: bestAttempt)
    }

    /// Cancelled weekly check: Book practice time, but no result – a partial result may neither be considered
    /// passed nor change the reading level.
    private func closeCancelled() -> GameOutcome {
        app?.training.logSession(refID: "readingCheck", startedAt: startedAt, activeSeconds: GameListener.now - startHost)
        return .cancelled
    }

    // MARK: Example (Snapshots)

    static func sample() -> SightReadingGame {
        let g = SightReadingGame(mode: .exercise(.preset(2)), targetScore: nil)
        g.rng = SeededRandom(seed: 21)
        g.newExercise()
        g.pending?.cancel()
        g.previewLeft = 9
        return g
    }
}

// MARK: - View

struct SightReadingGameView: View {
    @State private var game: SightReadingGame
    let finish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot

    init(mode: SightReadingMode, targetScore: Int?, finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: SightReadingGame(mode: mode, targetScore: targetScore))
        self.finish = finish
    }

    init(sample: SightReadingGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .sightReading, title: game.isCheck ? "Weekly Check" : "Sight-Reading", subtitle: subtitle,
                  onClose: { finish(game.close()) }) {
            if game.phase != .intro && game.phase != .finished {
                HStack(spacing: Theme.Space.xl) {
                    HeaderStat(value: "\(game.level.level)", label: "Reading Level")
                    if let c = game.check {
                        HeaderStat(value: "\(c.failures)/\(SightReadingCheck.maxFailures)", label: "Failed attempts",
                                   tint: c.failures > 0 ? Theme.warm : Theme.Palette.ink)
                    } else {
                        HeaderStat(value: "\(min(game.exerciseNumber, SightReadingGame.exercisesPerSession))/\(SightReadingGame.exercisesPerSession)", label: "Exercise")
                    }
                }
            }
        } content: {
            switch game.phase {
            case .intro: intro
            case .finished: result
            default: playing
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    private var subtitle: String {
        "Level \(game.level.level) · \(SightReadingLevels.summary(game.level.level))"
    }

    private var intro: some View {
        GameIntro(game: .sightReading, heading: game.isCheck ? "Weekly Check: How Well Do You Read Right Now?" : "Sight-Reading: Unfamiliar Notes in Tempo",
                  lines: game.isCheck
                    ? ["You get short, unfamiliar exercises. From 80% on it gets one level harder; after three failed attempts it ends.",
                       "The result is your reading level – it determines the sight-reading exercises of the week."]
                    : ["Look for \(Int(SightReadingGame.previewSeconds)) seconds: time signature, key, position of the hand, recurring patterns.",
                       "Then play through once in tempo – don't stop, just play on after mistakes."],
                  onStart: { game.begin() }) { EmptyView() }
    }

    private var playing: some View {
        VStack(spacing: Theme.Space.l) {
            statusRow
            if let score = game.score {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: game.phase != .playing)) { _ in
                    NotationView(score: score, options: TrainingScores.gameOptions, highlights: highlights,
                                 cursor: cursor, scrolls: false)
                }
                .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
                .card(padding: Theme.Space.l)
            }
            if game.phase == .evaluated, let a = game.attempt { evaluation(a) }
            controls
            PianoKeyboardView(marks: isSnapshot ? [:] : Dictionary(uniqueKeysWithValues: app.audio.heardKeys.map { ($0, KeyMark.heard) }),
                              labels: .cOnly)
                .frame(height: 84)
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var statusRow: some View {
        switch game.phase {
        case .preview:
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "eye").foregroundStyle(Theme.Palette.brand)
                Text("Preview – look at the time signature, key and patterns").font(Theme.Typo.meta)
                SoftProgressBar(value: game.previewLeft / SightReadingGame.previewSeconds, tint: Theme.Palette.brand)
                Text("\(Int(game.previewLeft.rounded(.up))) s").font(Theme.Typo.meta.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                    .frame(width: 40, alignment: .trailing)
            }
        case .countIn:
            FeedbackLine(tone: .info, text: "Count-in … then play through without stopping")
        case .playing:
            FeedbackLine(tone: .neutral, text: "Keep playing in tempo – even after a mistake (\(game.heardCount) notes heard)")
        default:
            EmptyView()
        }
    }

    private var cursor: Double? {
        guard game.phase == .playing, let zero = game.zeroTime, let score = game.score else { return nil }
        let t = GameListener.now - zero
        guard t >= 0, t <= game.duration else { return nil }
        return t / score.initialTempo.secondsPerWhole
    }

    private var highlights: [Int: HighlightRole] {
        guard game.phase == .evaluated, let a = game.attempt else { return [:] }
        return TempoMatcher.eventRoles(a.outcomes).mapValues { $0.missed ? .wrong : ($0.offBeat ? .next : .correct) }
    }

    private func evaluation(_ a: AttemptResult) -> some View {
        let score = game.exerciseScore ?? 0
        let passed = score >= SightReadingCheck.passThreshold
        return VStack(spacing: 4) {
            FeedbackLine(tone: passed ? .correct : .info,
                         text: "\(TrainingFormat.percent(score)) · Notes \(TrainingFormat.percent(a.accuracy)) · Timing \(TrainingFormat.percent(a.timing))")
            Text(evaluationHint(a, passed: passed)).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).multilineTextAlignment(.center)
        }
    }

    private func evaluationHint(_ a: AttemptResult, passed: Bool) -> String {
        if let c = game.check {
            if c.isFinished { return "The check is complete – your reading level: \(c.readingLevel)." }
            return passed ? "Passed – continue with level \(c.currentLevel)." : "Not quite yet – new exercise at the same level (\(c.failures) of \(SightReadingCheck.maxFailures) failed attempts)."
        }
        if a.missedCount > a.expectedCount / 3 { return "Many notes were missing. Next time, read the position of the hand first during the preview." }
        if a.earlyCount + a.lateCount > a.hitCount / 2 { return "The notes are right, the timing still varies – count along quietly while playing." }
        return passed ? "Confident sight-reading – well read." : "You kept playing well – that is exactly what sight-reading is."
    }

    private var controls: some View {
        HStack(spacing: Theme.Space.m) {
            switch game.phase {
            case .preview:
                Button { game.play() } label: { Label("Play Now", systemImage: "play.fill").frame(minWidth: 120) }
                    .buttonStyle(.twPrimary)
                    .keyboardShortcut(.defaultAction)
            case .evaluated:
                Button { game.next() } label: {
                    Label(game.canContinue ? "Next Exercise" : "Evaluation", systemImage: "arrow.right").frame(minWidth: 120)
                }
                .buttonStyle(.twPrimary)
                .keyboardShortcut(.defaultAction)
            default:
                EmptyView()
            }
        }
        .buttonStyle(.twSecondary)
        .controlSize(.large)
    }

    private var result: some View {
        let tiles: [ResultTile]
        let message: String
        if let c = game.check {
            tiles = [ResultTile(value: "\(c.readingLevel)", label: "Reading Level", symbol: "eye", tint: Theme.Palette.brand),
                     ResultTile(value: "\(c.history.count)", label: "Exercises", symbol: "music.note.list", tint: Theme.upcoming),
                     ResultTile(value: TrainingFormat.percent(game.average), label: "Avg. result", symbol: "checkmark.circle", tint: Theme.correct)]
            message = c.readingLevel == 0
                ? "No level passed yet – no problem. The sight-reading exercises start at level 1."
                : "Your reading level is \(c.readingLevel). This week's sight-reading exercises are based on it."
        } else {
            tiles = [ResultTile(value: TrainingFormat.percent(game.average), label: "Avg. result", symbol: "checkmark.circle", tint: Theme.correct),
                     ResultTile(value: "\(game.results.count)", label: "Exercises", symbol: "music.note.list", tint: Theme.upcoming),
                     ResultTile(value: "\(game.level.level)", label: "Reading Level", symbol: "eye", tint: Theme.Palette.brand)]
            message = game.average >= 0.8 ? "Read confidently. If it feels easy, take the weekly check."
                : "Two or three minutes a day are enough – sight-reading grows with habit."
        }
        return GameResultView(title: game.isCheck ? "Weekly Check Completed" : "Sight-Reading Finished", message: message,
                              badge: game.isNewBest ? "New Personal Best" : nil, tiles: tiles,
                              onAgain: { game.begin() }, onDone: { finish(game.close()) }) {
            Text("The pitch and timing of every note are scored. The app can't judge volume and touch.")
                .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkFaint)
        }
    }
}
