import Learning
import MusicCore
import Notation
import Observation
import Recognition
import SoundEngine
import SwiftUI

// MARK: - Building blocks: Chord Progressions, Keys, Patterns

/// A chord progression of the building block (FEATURE-SPEC §8.8).
struct AccompanyProgression: Identifiable, Hashable {
    var tokens: [String]
    var title: String
    var note: String
    var isMinor = false
    var id: String { tokens.joined(separator: " ") }
}

enum AccompanyPresets {
    static let progressions: [AccompanyProgression] = [
        AccompanyProgression(tokens: ["I", "V", "vi", "IV"], title: "I–V–vi–IV",
                             note: "The pop progression par excellence – it carries “Let It Be” and “Someone Like You”, for example."),
        AccompanyProgression(tokens: ["vi", "IV", "I", "V"], title: "vi–IV–I–V",
                             note: "The same chords, but starting with the minor chord – sounds more thoughtful."),
        AccompanyProgression(tokens: ["I", "vi", "IV", "V"], title: "I–vi–IV–V",
                             note: "The chord progression of the 1950s, e.g. “Stand By Me”."),
        AccompanyProgression(tokens: ["I", "IV", "V"], title: "I–IV–V",
                             note: "Tonic, subdominant, dominant – the foundation of many folk songs."),
        AccompanyProgression(tokens: ["ii", "V", "I"], title: "ii–V–I",
                             note: "The most important cadence in jazz."),
        AccompanyProgression(tokens: ["I", "I", "I", "I", "IV", "IV", "I", "I", "V", "IV", "I", "V"], title: "12-Bar Blues",
                             note: "Twelve measures of I, IV and V – the basis of blues and rock ’n’ roll."),
        AccompanyProgression(tokens: ["i", "VI", "III", "VII"], title: "i–VI–III–VII",
                             note: "A minor progression, typical of ballads and film music.", isMinor: true),
    ]

    static let majorKeys = ["C", "G", "F", "D", "Bb"]
    static let minorKeys = ["Am", "Em", "Dm"]
    static let tempos = [50, 60, 70, 80, 90, 100]
    static let lengths = [4, 8, 12, 16]

    static func progression(of step: AccompanyStep) -> AccompanyProgression? {
        progressions.first { $0.tokens == step.progression }
    }

    static func progressionTitle(_ step: AccompanyStep) -> String {
        progression(of: step)?.title ?? step.progression.joined(separator: "–")
    }

    /// Short version for the overview card.
    static func summary(_ s: AccompanyStep) -> String {
        "\(progressionTitle(s)) in \(TrainingTerms.key(named: s.key)) · \(s.pattern.termLabel) · \(Int(s.tempo)) bpm"
    }
}

/// Settings of the companion build box: Follow, key, pattern, tempo, length.
struct AccompanyBuilder: View {
    @Binding var step: AccompanyStep

    var body: some View {
        let current = AccompanyPresets.progression(of: step)
        SettingGroup(title: "Chord Progression", footnote: current?.note) {
            ChipChoice(selection: Binding(get: { current?.id ?? "" }, set: { select($0) }),
                       options: AccompanyPresets.progressions.map { ($0.id, $0.title) })
        }
        SettingGroup(title: "Key") {
            ChipChoice(selection: $step.key,
                       options: ((current?.isMinor ?? false) ? AccompanyPresets.minorKeys : AccompanyPresets.majorKeys)
                        .map { ($0, TrainingTerms.key(named: $0)) })
        }
        SettingGroup(title: "Left-hand pattern") {
            ChipChoice(selection: $step.pattern, options: AccompanimentPattern.allCases.map { ($0, $0.termLabel) })
        }
        HStack(alignment: .top, spacing: Theme.Space.xl) {
            SettingGroup(title: "Tempo") {
                ChipChoice(selection: Binding(get: { Int(step.tempo) }, set: { step.tempo = Double($0) }),
                           options: AccompanyPresets.tempos.map { ($0, "\($0)") })
            }
            SettingGroup(title: "Length (measures)") {
                ChipChoice(selection: $step.bars, options: AccompanyPresets.lengths.map { ($0, "\($0)") })
            }
        }
    }

    private func select(_ id: String) {
        guard let p = AccompanyPresets.progressions.first(where: { $0.id == id }) else { return }
        step.progression = p.tokens
        let keyIsMinor = step.key.hasSuffix("m")
        if p.isMinor && !keyIsMinor { step.key = "Am" }
        if !p.isMinor && keyIsMinor { step.key = "C" }
        if p.tokens.count == 12 { step.bars = 12 } else if step.bars == 12 { step.bars = 8 }
    }
}

// MARK: - Match

/// Accompanying building block (FEATURE-SPEC §8.8): The app generates the accompaniment for the left hand
/// (`AccompanimentGenerator`), you listen to it and then play it once to the metronome.
///
/// What the spec requires is evaluated – chord changes on time and the correct number of notes: The notes are
/// assigned based on the pitch class (octave doesn't matter, `TempoMatcher`), and each measure counts whether
/// the first chord arrived on time and in full. The result is sent to lessons (stars) as `AttemptResult`.
@MainActor
@Observable
final class AccompanyGame {
    enum Phase: Equatable { case intro, demo, countIn, playing, evaluated }

    enum Change: Hashable { case onTime, offBeat, partial, missed }

    struct BarResult: Hashable, Identifiable {
        var bar: Int
        var chord: Chord
        var change: Change
        var wrongNotes: Int
        var id: Int { bar }
    }

    let step: AccompanyStep
    let score: Score?
    let errorText: String?
    let timeline: Timeline?
    /// Chord je Measure.
    let barChords: [Chord]

    private(set) var phase: Phase = .intro
    private(set) var position: Double?
    private(set) var attempt: AttemptResult?
    private(set) var barResults: [BarResult] = []
    private(set) var points: Int?
    private(set) var bestPoints: Int?
    private(set) var bestAttempt: AttemptResult?
    private(set) var isNewBest = false
    private(set) var heardCount = 0
    private(set) var rounds = 0

    @ObservationIgnored private var played: [(midi: Int, time: Double)] = []
    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var handle: PlaybackHandle?
    @ObservationIgnored private var zeroTime: Double?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var startHost: Double = 0
    @ObservationIgnored private var attemptStart = Date()
    @ObservationIgnored private var layouts: [Int: LayoutResult] = [:]

    static let barsPerLine = 4

    init(step: AccompanyStep) {
        self.step = step
        let key = TheoryNames.keySignature(step.key) ?? .cMajor
        let chords = step.progression.flatMap { TheoryNames.progressionTokens($0) }
            .compactMap { TheoryNames.progressionChord($0, in: key) }
        do {
            let s = try AccompanimentGenerator.score(progression: step.progression, key: step.key, pattern: step.pattern,
                                                     bars: step.bars, tempo: step.tempo)
            score = s
            timeline = Timeline(score: s)
            errorText = nil
        } catch {
            score = nil
            timeline = nil
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        barChords = chords.isEmpty ? [] : (0..<max(1, step.bars)).map { chords[$0 % chords.count] }
    }

    var duration: Double { timeline?.totalSeconds ?? 0 }
    var barCount: Int { score?.measures.count ?? 0 }
    var isRunning: Bool { phase == .demo || phase == .countIn || phase == .playing }

    func barStart(_ bar: Int) -> Double {
        guard let timeline, timeline.measures.indices.contains(bar) else { return 0 }
        return timeline.seconds(at: timeline.measures[bar].offset)
    }

    var currentBar: Int? {
        guard let p = position, barCount > 0 else { return nil }
        return (0..<barCount).last { barStart($0) <= p + 1e-6 } ?? 0
    }

    /// Beat view (4 measures) with the cursor positioned in the middle.
    var window: Int { (currentBar ?? 0) / Self.barsPerLine }

    func layout(window w: Int) -> LayoutResult? {
        if let l = layouts[w] { return l }
        guard let score else { return nil }
        let start = w * Self.barsPerLine
        let l = NotationLayout.layoutSnippet(score: score, measures: start..<min(barCount, start + Self.barsPerLine),
                                             options: TrainingScores.options(staffSpace: 10, width: 880))
        layouts[w] = l
        return l
    }

    /// Cursor in whole notes (musical position).
    var cursor: Double? {
        guard isRunning, let p = position, let score, p >= 0, p <= duration else { return nil }
        return p / score.initialTempo.secondsPerWhole
    }

    /// Keys of the chord in the current measure (as in the score).
    var currentKeys: Set<Int> {
        guard let timeline, let bar = currentBar ?? (phase == .intro ? 0 : nil) else { return [] }
        return Set(timeline.notes.filter { $0.measureIndex == bar }.map(\.midi))
    }

    // MARK: Flow

    func attach(_ app: AppModel) async {
        self.app = app
        let l = GameListener(audio: app.audio)
        l.onEvents = { [weak self] events in self?.handle(events) }
        listener = l
        await l.start()
    }

    /// Listening: accompaniment + metronome, microphone mute.
    func demo() {
        guard let app, let timeline, !isRunning else { return }
        let countIn = countIn(timeline)
        let events = SequencedEvent.events(from: timeline, notes: true, metronome: true)
        start(app.audio.engine.play(events, countIn: countIn), countIn: countIn, phase: .demo)
        listener?.mute(for: countIn.duration + duration)
    }

    /// Playing: count-in + metronome, collect notes, then evaluate them.
    func play() {
        guard let app, let timeline, !isRunning else { return }
        if rounds == 0 && attempt == nil { startedAt = Date(); startHost = GameListener.now }
        let countIn = countIn(timeline)
        let clicks = SequencedEvent.events(from: timeline, notes: false, metronome: true)
        played = []
        heardCount = 0
        attempt = nil
        barResults = []
        points = nil
        isNewBest = false
        attemptStart = Date()
        listener?.ignoreUntil = 0
        start(app.audio.engine.play(clicks, countIn: countIn), countIn: countIn, phase: .countIn)
    }

    private func countIn(_ timeline: Timeline) -> CountIn {
        let pulse = Sequencer.pulseSeconds(in: timeline, atSeconds: 0)
        let beats = timeline.measures.first?.time.pulsesPerMeasure ?? 4
        return Metronome.countIn(beats: beats, bpm: 60 / pulse)
    }

    private func start(_ h: PlaybackHandle, countIn: CountIn, phase newPhase: Phase) {
        handle = h
        zeroTime = GameListener.now + countIn.duration + 0.03
        position = nil
        phase = newPhase
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard isRunning, let zero = zeroTime else { return }
        if let z = app?.audio.engine.zeroHostTime(of: handle) { zeroTime = z }
        let t = GameListener.now - (zeroTime ?? zero)
        if t >= 0 {
            position = t
            if phase == .countIn { phase = .playing }
        }
        if t >= duration + 0.8 {
            if phase == .demo { stopRun(); phase = attempt == nil ? .intro : .evaluated } else { evaluate() }
        }
    }

    private func stopRun() {
        clock?.cancel()
        app?.audio.engine.stopPlayback()
        position = nil
    }

    private func handle(_ events: [NoteEvent]) {
        guard phase == .countIn || phase == .playing, let zero = zeroTime, let listener else { return }
        // Expected: Chord tones of the measure (and the next one, if you switch something early), octave
        // doesn't matter.
        let t0 = (events.map(\.time).min() ?? zero) - zero
        let bar = (0..<max(1, barCount)).last { barStart($0) <= t0 + 0.2 } ?? 0
        var pcs = Set<Int>()
        for b in [bar, bar + 1] where barChords.indices.contains(b) { pcs.formUnion(barChords[b].pitchClasses) }
        let expected = GameListener.keys(withPitchClasses: pcs).filter { $0 <= 76 }
        for n in listener.accept(events, expected: expected) { played.append((n.midi, n.time)) }
        heardCount = played.count
    }

    func evaluate() {
        guard let timeline else { return }
        stopRun()
        let zero = zeroTime ?? 0
        let relative = played.map { (midi: $0.midi, time: $0.time - zero) }.filter { $0.time > -0.5 && $0.time < duration + 0.6 }
        apply(relative: relative, timeline: timeline)
        phase = .evaluated
        rounds += 1
        guard let app, let a = attempt, let p = points else { return }
        let key = "accompany:\(step.progression.joined(separator: " "))|\(step.key)|\(step.pattern.rawValue)"
        let training = app.training
        Task { [weak self] in
            let saved = await training.record(game: "accompany", modeKey: key, score: p, accuracy: a.accuracy)
            if let saved, saved.isPersonalBest, p > 0 { self?.isNewBest = true }
        }
    }

    private func apply(relative: [(midi: Int, time: Double)], timeline: Timeline) {
        let expected = timeline.notes.map {
            TempoMatcher.Expected(midi: $0.midi, time: $0.onsetSeconds, eventID: $0.eventID, measureIndex: $0.measureIndex, hand: $0.hand)
        }
        let outcomes = TempoMatcher.match(expected: expected, played: relative, windows: .forLevel(1), pitchClassOnly: true,
                                          parameters: listener?.parameters ?? JudgeParameters())
        let a = AttemptResult(mode: .tempo, hands: .left, outcomes: outcomes,
                              scoreKey: "accompany:\(step.progression.joined(separator: " "))", startedAt: attemptStart, duration: duration)
        attempt = a
        let p = Int((a.accuracy * (0.7 + 0.3 * a.timing) * 100).rounded())
        points = p
        if bestPoints.map({ p > $0 }) ?? true { bestPoints = p; bestAttempt = a }
        barResults = (0..<barCount).map { bar in
            let start = barStart(bar)
            let first = outcomes.filter { $0.isExpected && $0.measureIndex == bar && abs(($0.time ?? -1) - start) < 0.02 }
            let change: Change
            if first.isEmpty || first.allSatisfy({ $0.result == .missed }) {
                change = .missed
            } else if first.contains(where: { $0.result == .missed }) {
                change = .partial
            } else if first.allSatisfy({ $0.result == .hit }) {
                change = .onTime
            } else {
                change = .offBeat
            }
            let wrong = outcomes.filter { $0.result == .wrong && $0.measureIndex == bar }.count
            return BarResult(bar: bar, chord: barChords.indices.contains(bar) ? barChords[bar] : Chord(root: .c, alter: 0, quality: .major),
                             change: change, wrongNotes: wrong)
        }
    }

    var onTimeChanges: Int { barResults.filter { $0.change == .onTime }.count }

    func stop() {
        if isRunning { stopRun() }
        listener?.stop()
    }

    func close() -> GameOutcome {
        stop()
        if rounds > 0 {
            app?.training.logSession(refID: "accompany", startedAt: startedAt, activeSeconds: GameListener.now - startHost)
        }
        guard let best = bestAttempt, let p = bestPoints else { return .cancelled }
        return GameOutcome(score: p, accuracy: best.accuracy, passed: p >= 70, cancelled: false, attempt: best)
    }

    // MARK: Example (Snapshots)

    static func sample() -> AccompanyGame {
        let g = AccompanyGame(step: AccompanyStep(progression: ["I", "V", "vi", "IV"], key: "C", pattern: .rootPlusChord, tempo: 70, bars: 8))
        guard let timeline = g.timeline else { return g }
        // Played like a beginner: usually punctual, a late change, a missing note.
        var played: [(midi: Int, time: Double)] = []
        for (i, n) in timeline.notes.enumerated() {
            if n.measureIndex == 5 && i % 2 == 0 { continue }
            let late = n.measureIndex == 3 ? 0.21 : [0.02, -0.03, 0.04, 0.0, -0.05, 0.03][i % 6]
            played.append((n.midi, n.onsetSeconds + late))
        }
        g.apply(relative: played, timeline: timeline)
        g.rounds = 1
        g.phase = .evaluated
        return g
    }
}

// MARK: - View

struct AccompanyGameView: View {
    @State private var game: AccompanyGame
    let finish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot

    init(step: AccompanyStep, finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: AccompanyGame(step: step))
        self.finish = finish
    }

    init(sample: AccompanyGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .accompany, title: "Accompaniment Builder", subtitle: AccompanyPresets.summary(game.step),
                  onClose: { finish(game.close()) }) {
            HStack(spacing: Theme.Space.xl) {
                if let p = game.points { HeaderStat(value: "\(p)", label: "Points") }
                if game.isRunning, let bar = game.currentBar {
                    HeaderStat(value: "\(bar + 1)/\(game.barCount)", label: "Measure")
                }
            }
        } content: {
            if let error = game.errorText {
                VStack(spacing: Theme.Space.l) {
                    InfoBanner(kind: .warning, text: "The accompaniment track can't be created: \(error)")
                    Button("Close") { finish(game.close()) }
                        .buttonStyle(.twSecondary)
                }
                .padding(Theme.Space.xxl)
                .frame(maxWidth: 640)
            } else {
                main
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    private var main: some View {
        VStack(spacing: Theme.Space.l) {
            chordStrip
            notationCard
            statusArea
            controls
            PianoKeyboardView(marks: keyMarks, labels: .cOnly).frame(height: 92)
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: Chord bar

    private var chordStrip: some View {
        HStack(spacing: 4) {
            ForEach(0..<game.barCount, id: \.self) { bar in
                let chord = game.barChords.indices.contains(bar) ? game.barChords[bar] : nil
                let current = game.isRunning && bar == game.currentBar
                let result = game.barResults.first { $0.bar == bar }
                VStack(spacing: 1) {
                    Text(chord.map { TrainingTerms.chordSymbol($0, showInversion: false) } ?? "–")
                        .font(Theme.Typo.meta.weight(current ? .bold : .semibold))
                    if let token = romanToken(bar) {
                        Text(token).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(fill(result: result, current: current), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(current ? Theme.Palette.brand : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if let result { resultIcon(result.change).padding(3) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibility(bar: bar, chord: chord, result: result))
            }
        }
    }

    private func romanToken(_ bar: Int) -> String? {
        let tokens = game.step.progression.flatMap { TheoryNames.progressionTokens($0) }
        guard !tokens.isEmpty, tokens.allSatisfy({ $0.allSatisfy { "IViv".contains($0) } }) else { return nil }
        return tokens[bar % tokens.count]
    }

    private func fill(result: AccompanyGame.BarResult?, current: Bool) -> Color {
        if let result { return color(result.change).opacity(0.14) }
        return current ? Theme.Palette.brand.opacity(0.16) : Theme.Palette.fill
    }

    private func color(_ c: AccompanyGame.Change) -> Color {
        switch c {
        case .onTime: return Theme.correct
        case .offBeat, .partial: return Theme.warm
        case .missed: return Theme.wrong
        }
    }

    private func resultIcon(_ c: AccompanyGame.Change) -> some View {
        let symbol: String
        switch c {
        case .onTime: symbol = "checkmark.circle.fill"
        case .offBeat: symbol = "clock.fill"
        case .partial: symbol = "circle.lefthalf.filled"
        case .missed: symbol = "xmark.circle.fill"
        }
        return Image(systemName: symbol).font(Theme.Typo.small).foregroundStyle(color(c))
    }

    private func accessibility(bar: Int, chord: Chord?, result: AccompanyGame.BarResult?) -> String {
        var s = "Measure \(bar + 1): \(chord.map(TrainingTerms.chordName) ?? "")"
        if let result {
            switch result.change {
            case .onTime: s += ", changed on time"
            case .offBeat: s += ", change a little early or late"
            case .partial: s += ", chord incomplete"
            case .missed: s += ", chord not heard"
            }
        }
        return s
    }

    // MARK: Notes

    private var notationCard: some View {
        let w = game.isRunning ? game.window : 0
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if let layout = game.layout(window: w) {
                LayoutCanvas(layout: layout, highlights: highlights, maxScale: 1.6, cursor: game.cursor,
                             label: "Accompaniment in notation, measures \(w * AccompanyGame.barsPerLine + 1) to \(min(game.barCount, (w + 1) * AccompanyGame.barsPerLine))")
            }
            if game.barCount > AccompanyGame.barsPerLine {
                Text(game.isRunning ? "Measures \(w * AccompanyGame.barsPerLine + 1)–\(min(game.barCount, (w + 1) * AccompanyGame.barsPerLine)) of \(game.barCount)"
                                    : "The first \(AccompanyGame.barsPerLine) measures – the chord progression repeats.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 170, maxHeight: 230)
        .card(padding: Theme.Space.m)
    }

    private var highlights: [Int: HighlightRole] {
        guard game.phase == .evaluated, let a = game.attempt else { return [:] }
        return TempoMatcher.eventRoles(a.outcomes).mapValues { $0.missed ? .wrong : ($0.offBeat ? .next : .correct) }
    }

    // MARK: Status and evaluation

    @ViewBuilder
    private var statusArea: some View {
        switch game.phase {
        case .intro:
            VStack(spacing: Theme.Space.s) {
                FeedbackLine(tone: .neutral, text: "Listen first (H key), then play to the metronome (Return).")
                Text("What counts are the chord changes (on time?) and the notes (the right set of notes, any octave). The app can't judge how loud you play.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).multilineTextAlignment(.center)
                    .frame(maxWidth: 640)
            }
        case .demo:
            FeedbackLine(tone: .info, text: "Listen – this is what the accompaniment track sounds like. The microphone is paused.")
        case .countIn:
            FeedbackLine(tone: .info, text: "Count-in … then play through without stopping")
        case .playing:
            FeedbackLine(tone: .neutral, text: "Play with the left hand – keep going even after a mistake (\(game.heardCount) notes heard)")
        case .evaluated:
            if let a = game.attempt { evaluation(a) }
        }
    }

    private func evaluation(_ a: AttemptResult) -> some View {
        let good = (game.points ?? 0) >= 80
        return VStack(spacing: 4) {
            FeedbackLine(tone: good ? .correct : .info,
                         text: "Chord changes on time: \(game.onTimeChanges) of \(game.barCount) · Notes \(TrainingFormat.percent(a.accuracy)) · Timing \(TrainingFormat.percent(a.timing))")
            Text(hint(a)).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.l) {
                legend(Theme.correct, "on time")
                legend(Theme.warm, "slightly off or incomplete")
                legend(Theme.wrong, "not heard")
            }
            .font(Theme.Typo.meta)
            .padding(.top, 2)
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).foregroundStyle(Theme.Palette.inkSoft)
        }
    }

    private func hint(_ a: AttemptResult) -> String {
        let missed = game.barResults.filter { $0.change == .missed || $0.change == .partial }
        let late = game.barResults.filter { $0.change == .offBeat }
        if let first = missed.first, missed.count >= late.count, !missed.isEmpty {
            return "Some notes were missing in \(TrainingTerms.chordSymbol(first.chord, showInversion: false)) (measure \(first.bar + 1)). Reach for the next chord in your mind while the old one is still sounding."
        }
        if let first = late.first {
            return "The change to \(TrainingTerms.chordSymbol(first.chord, showInversion: false)) (measure \(first.bar + 1)) wasn't quite on the beat. Try a slower tempo – secure before fast."
        }
        if (game.points ?? 0) >= 90 { return "Very confidently accompanied. Try another pattern or a higher tempo." }
        return "You kept going well. One more round – the changes get easier with every repetition."
    }

    private var controls: some View {
        HStack(spacing: Theme.Space.m) {
            Button { game.demo() } label: { Label("Listen", systemImage: "speaker.wave.2") }
                .keyboardShortcut("h", modifiers: [])
                .disabled(game.isRunning)
                .help("Play the accompaniment (H key)")
            if game.isRunning && game.phase != .demo {
                Button { game.evaluate() } label: { Label("Evaluate", systemImage: "stop.fill") }
                    .keyboardShortcut(.return, modifiers: .command)
            } else {
                Button { game.play() } label: {
                    Label(game.rounds > 0 ? "Play Again" : "Play", systemImage: "play.fill").frame(minWidth: 120)
                }
                .buttonStyle(.twPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(game.isRunning)
            }
            if game.isNewBest {
                Label("New Personal Best", systemImage: "trophy.fill")
                    .font(Theme.Typo.meta.weight(.semibold)).foregroundStyle(Theme.gold)
            }
        }
        .buttonStyle(.twSecondary)
        .controlSize(.large)
    }

    private var keyMarks: [Int: KeyMark] {
        var marks: [Int: KeyMark] = [:]
        for k in game.currentKeys { marks[k] = .next(.left) }
        if !isSnapshot { for k in app.audio.heardKeys { marks[k] = .heard } }
        return marks
    }
}
