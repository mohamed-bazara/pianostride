import Learning
import MusicCore
import MusicIO
import Notation
import Observation
import Recognition
import SoundEngine
import SwiftUI

/// Rhythm training (FEATURE-SPECIFIC §8.3): Read patterns in the single-line system (mode "Read") or just
/// listen (mode "Play along", the notes appear only after the attempt), then play on any key after the
/// count-in – alternatively with the space bar. Every strike is scored.
///
/// Time reference: The playback reports when each click actually came from the speaker
/// (`PlayedEvent.hostTime`); the strikes are on the same host clock. This yields the deviation per strike
/// without any recognition or output latency.
@MainActor
@Observable
final class RhythmGame {
    enum Phase: Equatable { case intro, preview, countIn, playing, evaluated, finished }

    let level: Int
    let mode: RhythmExerciseMode
    private(set) var patterns: [RhythmPattern]
    let tempo: Tempo

    private(set) var phase: Phase = .intro
    private(set) var index = 0
    private(set) var evaluation: RhythmEvaluation?
    private(set) var taps: [Double] = []
    private(set) var scores: [Double] = []
    private(set) var isNewBest = false
    private(set) var listeningDemo = false
    /// Host time of position 0 of the pattern (after count-in).
    private(set) var zeroTime: Double?

    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var handle: PlaybackHandle?
    /// Playback of the demo (for position 0 from the log, as when playing).
    @ObservationIgnored private var demoHandle: PlaybackHandle?
    /// strikes (host time, latency subtracted) with strength; space bar = 1. From the keyboard, additionally
    /// the key and detection time (without latency compensation, same clock as `KeyLevelFrames`).
    @ObservationIgnored private var rawTaps: [(time: Double, strength: Float, midi: Int?, heard: Double?)] = []
    /// Partial energy per key while playing (for holding long notes).
    @ObservationIgnored private var keyFrames: [(time: Double, levels: [Float])] = []
    /// Highest key, whose holding is evaluated: Over it, the tones of the PSR-F52 also decay as quickly when
    /// held as when released (measurement B5 −17 dB after 0.3 s, F♯6/A6/C7 ≈ 25 dB in 0.3 s) – a
    /// release would not be distinguishable from the decay there.
    static let highestHoldKey = 83
    /// Playing time (s) before the required holding time: Only a release that comes at least that much
    /// earlier is considered "too early."
    static let holdTolerance = 0.08
    /// Minimum onset strength for a strike from the keyboard. Real strikes in rhythm are strong (measurement:
    /// usually 0.7–0.97); release tail and release messages for the same key were in the recordings of Test
    /// Version 4 at 0.31–0.51 and appeared as "additional strike."
    static let minimumTapStrength: Float = 0.55
    /// Keys that have been tapped so far (will remain as expected thereafter).
    @ObservationIgnored private var tapKeys: Set<Int> = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var startHost: Double = 0
    @ObservationIgnored private var hasStarted = false
    /// Fixed rhythm from the lesson - stays the same for "Again"; otherwise, a new one is generated.
    private let isFixed: Bool
    /// Key for the demo and the score: the first note of the lesson pattern (e.g. C4), otherwise C4, so that
    /// sound, lesson text and score agree.
    let demoPitch: SpelledPitch
    @ObservationIgnored private var seed: UInt64

    init(level: Int, count: Int, patternTNT: String?, mode: RhythmExerciseMode = .read,
         seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        let lvl = min(max(1, level), RhythmPatternGenerator.levels.upperBound)
        self.level = lvl
        self.mode = mode
        self.seed = seed
        if let tnt = patternTNT, let score = try? TNT.parse(tnt), let fixed = RhythmPattern(score: score, level: lvl) {
            isFixed = true
            demoPitch = RhythmDemo.pitch(of: score)
            patterns = Array(repeating: fixed, count: max(1, count))
            // The pace of the lesson applies (e.g., 60 for the first patterns), not the level pace.
            tempo = score.initialTempo
        } else {
            let generated = RhythmGame.generate(level: lvl, count: count, seed: seed)
            isFixed = false
            demoPitch = RhythmDemo.defaultPitch
            patterns = generated
            let time = generated.first?.time ?? .common
            // Stage 1–2 slower (60/66 instead of 72), so that long notes have time to hold.
            tempo = time.pulse == Fraction(3, 8) ? Tempo(bpm: 52, beatUnit: Fraction(3, 8))
                : Tempo(bpm: RhythmDemo.defaultBPM(level: lvl))
        }
    }

    private static func generate(level: Int, count: Int, seed: UInt64) -> [RhythmPattern] {
        var gen = RhythmPatternGenerator(level: level, seed: seed)
        return (0..<max(1, count)).map { _ in gen.pattern(bars: 2) }
    }

    var pattern: RhythmPattern? { patterns.indices.contains(index) ? patterns[index] : nil }
    var expected: [Double] { pattern?.onsetTimes(tempo: tempo) ?? [] }
    var duration: Double { pattern.map { tempo.seconds($0.duration) } ?? 0 }

    /// Strikes closer together count as one: at most 0.15 s and less than half the shortest distance in the
    /// pattern (eighth notes stay separate), at least 0.06 s.
    private var mergeGap: Double {
        let iois = zip(expected.dropFirst(), expected).map { $0 - $1 }.filter { $0 > 0 }
        return max(0.06, min(0.15, 0.45 * (iois.min() ?? 1)))
    }
    var accuracy: Double { scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count) }
    var points: Int { Int((scores.reduce(0, +) * 100).rounded()) }

    /// Length of the count-in in whole notes (one or two measures): This is how long the position bar runs
    /// from the left edge to the first note.
    var leadIn: Double { tempo.secondsPerWhole > 0 ? countIn.duration / tempo.secondsPerWhole : 0 }

    /// Fixed time for snapshots (otherwise the host time).
    @ObservationIgnored private(set) var frozenNow: Double?

    /// Position of the bar in whole notes at host time `now`: negative during the count-in, then even in time
    /// (not from note to note). It stops at the end. Also runs while listening, so that one can read along.
    func cursorPosition(at now: Double) -> Double? {
        guard isTimed, let zero = zeroTime else { return nil }
        return RhythmDemo.cursorPosition(elapsed: now - zero, duration: duration, secondsPerWhole: tempo.secondsPerWhole)
    }

    /// Is a playback with a time reference running (listening, count-in or playing)?
    var isTimed: Bool { phase == .countIn || phase == .playing || listeningDemo }

    /// beat for counting (measure · beat) at host time `now`; nil without ongoing playback.
    func count(at now: Double) -> RhythmDemo.Count? {
        guard isTimed, let zero = zeroTime, let p = pattern else { return nil }
        return RhythmDemo.count(elapsed: now - zero, pulseSeconds: tempo.seconds(p.time.pulse),
                                pulsesPerMeasure: p.time.pulsesPerMeasure, bars: p.bars,
                                countInMeasures: countInMeasures)
    }

    /// Strikes per measure of the current pattern (for the counter display).
    var pulsesPerMeasure: Int { pattern?.time.pulsesPerMeasure ?? 4 }

    /// Name of the key used for playing along, for hints (“Play on C4 …”).
    var demoKeyName: String { PitchNaming.standard.name(demoPitch) }

    /// Score of the pattern on a one-line staff: the heads sit on the line but carry the pitch that sounds
    /// when listening (`demoPitch`).
    private(set) var layout: LayoutResult?

    /// When playing along, the notes remain hidden until after the attempt.
    var showsNotation: Bool { mode == .read || phase == .evaluated }

    private func makeLayout() {
        guard let p = pattern else { layout = nil; return }
        let score = p.score(pitch: demoPitch, tempo: tempo, title: "")
        var options = TrainingScores.options(staffSpace: 11, width: 760)
        options.singleLineStaff = true
        layout = NotationLayout.layoutSnippet(score: score, options: options)
    }

    // MARK: Flow

    func attach(_ app: AppModel) async {
        self.app = app
        let l = GameListener(audio: app.audio)
        l.onEvents = { [weak self] events in self?.handle(events) }
        l.onKeyLevels = { [weak self] frames in self?.collect(frames) }
        listener = l
        await l.start()
    }

    func begin() {
        // "Again": new patterns so that the second round does not slip out of memory.
        if hasStarted && !isFixed {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            patterns = RhythmGame.generate(level: level, count: patterns.count, seed: seed)
        }
        index = 0
        scores = []
        isNewBest = false
        // Practice time counts from the first round (all rounds belong to one session).
        if !hasStarted {
            hasStarted = true
            startedAt = Date()
            startHost = GameListener.now
        }
        present()
    }

    private func present() {
        // A still running preview is part of the previous sample.
        if listeningDemo {
            pending?.cancel()
            app?.audio.engine.stopPlayback()
            listeningDemo = false
        }
        makeLayout()
        evaluation = nil
        taps = []
        zeroTime = nil
        phase = pattern == nil ? .finished : .preview
        // Play along: The pattern plays automatically as soon as it's ready.
        if mode == .listenAndRepeat && phase == .preview { listen() }
    }

    /// Count-in measures: two in the first stages and when playing back, otherwise one.
    var countInMeasures: Int { RhythmDemo.countInMeasures(level: level, mode: mode) }

    private var countIn: CountIn {
        let time = pattern?.time ?? .common
        let pulse = tempo.seconds(time.pulse)
        return Metronome.countIn(beatsPerMeasure: time.pulsesPerMeasure, measures: countInMeasures, bpm: 60 / pulse)
    }

    private func clicks() -> [SequencedEvent] {
        guard let p = pattern else { return [] }
        let pulse = tempo.seconds(p.time.pulse)
        return Metronome.clicks(bpm: 60 / pulse, beatsPerMeasure: p.time.pulsesPerMeasure, measures: p.bars)
    }

    /// Pre-play: count-in, then the pattern on `demoPitch` (microphone mute).
    ///
    /// Each note sounds as long as its note value (including ties) – exactly the lengths for which
    /// holding is scored; before this, each note sounded for 0.18 seconds, and a held half note was never
    /// heard. The metronome only clicks during the count-in so that the notes can be heard as notes. Position
    /// bars and the count display run with (Position 0 from the playback protocol, as when playing).
    func listen() {
        guard let app, let p = pattern, phase == .preview || phase == .evaluated else { return }
        let midi = demoPitch.midi
        let notes = RhythmDemo.notes(for: p, tempo: tempo).map {
            SequencedEvent.note(midi, at: $0.time, duration: $0.duration, velocity: 85)
        }
        let ci = countIn
        let called = GameListener.now
        demoHandle = app.audio.engine.play(notes, countIn: ci)
        zeroTime = called + ci.duration + 0.03
        listener?.mute(for: ci.duration + duration + 0.3)
        listeningDemo = true
        pending?.cancel()
        pending = Task { [weak self] in
            let early = min(0.2, max(0, ci.duration - 0.25))
            try? await Task.sleep(for: .seconds(early))
            guard let self, !Task.isCancelled else { return }
            self.refineZero(from: self.demoHandle)
            try? await Task.sleep(for: .seconds(max(0, ci.duration - early)))
            guard !Task.isCancelled else { return }
            self.refineZero(from: self.demoHandle)
            try? await Task.sleep(for: .seconds(self.duration + 0.3))
            guard !Task.isCancelled else { return }
            self.listeningDemo = false
            self.zeroTime = nil
        }
    }

    /// Playing: count-in + metronome, collect strikes, then evaluate.
    func play() {
        guard let app, phase == .preview || phase == .evaluated, !listeningDemo else { return }
        let ci = countIn
        let called = GameListener.now
        handle = app.audio.engine.play(clicks(), countIn: ci)
        zeroTime = called + ci.duration + 0.03
        rawTaps = []
        keyFrames = []
        taps = []
        evaluation = nil
        listener?.ignoreUntil = 0
        phase = .countIn
        pending?.cancel()
        pending = Task { [weak self] in
            // As soon as the first count-in click is issued, position 0 is set according to the protocol -
            // this is how the position bar runs in the count-in without a later jerk.
            let early = min(0.2, max(0, ci.duration - 0.25))
            try? await Task.sleep(for: .seconds(early))
            guard let self, !Task.isCancelled else { return }
            self.refineZero()
            try? await Task.sleep(for: .seconds(max(0, ci.duration - 0.25 - early)))
            guard !Task.isCancelled else { return }
            self.refineZero()
            self.phase = .playing
            try? await Task.sleep(for: .seconds(self.duration + 0.85))
            guard !Task.isCancelled else { return }
            self.evaluate()
        }
    }

    /// Position 0 from the playback protocol (actual time of playback of clicks and tones) - playback
    /// `playback` (default: play; when previewing `demoHandle`).
    private func refineZero(from playback: PlaybackHandle? = nil) {
        guard let app, let id = (playback ?? handle)?.id else { return }
        let offsets = app.audio.engine.playedLog
            .filter { $0.playbackID == id && $0.hostTimeValid }
            .map { $0.hostTime - $0.event.time }
            .sorted()
        if !offsets.isEmpty { zeroTime = offsets[offsets.count / 2] }
    }

    /// Backspace key as an alternative to the key on the keyboard.
    func tap() {
        guard phase == .countIn || phase == .playing else { return }
        rawTaps.append((GameListener.now, 1, nil, nil))
        updateTaps()
    }

    /// Collect partial energy as long as you play (until just before the end for the final release).
    private func collect(_ frames: KeyLevelFrames) {
        guard phase == .countIn || phase == .playing, frames.times.count == frames.partialDB.count else { return }
        for (t, levels) in zip(frames.times, frames.partialDB) { keyFrames.append((t, levels)) }
        // At most ≈ 40 s (a pattern takes less than 15 s with a count-in).
        if keyFrames.count > 3_500 { keyFrames.removeFirst(keyFrames.count - 3_500) }
    }

    private func handle(_ events: [NoteEvent]) {
        guard phase == .countIn || phase == .playing else { return }
        // The pitch doesn't matter: as soon as a key is reliably recognized, it is considered as expected
        // (little evidence needed). Before that, only certain pitches count – sounds should not tap.
        let notes = listener?.accept(events.filter { !isClickEcho($0) }, expected: tapKeys,
                                     minimumConfidence: Self.minimumTapStrength,
                                     sameStrike: min(GameListener.sameStrike, mergeGap)) ?? []
        tapKeys.formUnion(notes.map(\.midi))
        // Recognized strikes arrive later than when played due to the measured latency.
        let latency = app?.latencyCompensation ?? 0
        rawTaps += notes.map { ($0.time - latency, $0.confidence, $0.midi, $0.time) }
        updateTaps()
    }

    /// Self-tone mask for Metronome clicks. They fall within the recognized key range at approximately 1.5
    /// and 2.1 kHz (MIDI 90 and 96). The partial check on the tracker usually already rejects the click
    /// (no harmonic partial, E26). If it slips through, its key is then considered "expected," and every
    /// subsequent click counts as a more precise strike. Therefore: A note on the click key (± 1 half step)
    /// within 80 ms of a click in this playback is the click itself. Real strikes on other keys at the same
    /// time remain unaffected.
    private func isClickEcho(_ e: NoteEvent) -> Bool {
        let near = { (accent: Bool) in abs(e.midi - Metronome.clickMIDI(accent: accent)) <= 1 }
        guard near(false) || near(true), let app, let id = handle?.id else { return false }
        // The echo reaches the microphone about the measured latency later than the reported output time.
        let latency = app.latencyCompensation
        return app.audio.engine.playedLog.contains { p in
            guard p.playbackID == id, p.hostTimeValid, case .click(let accent) = p.event.kind else { return false }
            return near(accent) && e.time > p.hostTime - 0.08 && e.time < p.hostTime + latency + 0.08
        }
    }

    private func updateTaps() {
        guard let zero = zeroTime else { return }
        taps = TapMerge.merged(rawTaps.map { ($0.time, $0.strength) }, gap: mergeGap)
            .map { $0 - zero }.filter { $0 > -0.4 && $0 < duration + 0.4 }
    }

    private func evaluate() {
        refineZero()
        updateTaps()
        let window = level <= 2 ? 0.18 : 0.15
        var e = RhythmEvaluator(window: window).evaluate(expected: expected, taps: taps)
        e = e.applyingHolds(holdResults(for: e))
        app?.audio.engine.stopPlayback()
        evaluation = e
        if scores.count > index { scores[index] = e.score } else { scores.append(e.score) }
        phase = .evaluated
    }

    /// Holding the long notes (from two beats, see `RhythmHoldRule`) at the partial energy of the struck
    /// key (`KeyReleaseDetector`). Earlier versions: A short tap on a Whole Note resulted in the full value.
    ///
    /// Not rated (null): Pressing the sustain pedal, pressing keys over `highestHoldKey`, strikes without
    /// appropriate measurement values. If the sound stops before a release could be measured, it is
    /// considered held – without a sustain pedal, a whole note at the end is barely audible, even though the
    /// key is down.
    private func holdResults(for e: RhythmEvaluation) -> [Int: (hold: RhythmHold, seconds: Double?)] {
        guard let p = pattern, let zero = zeroTime, let app, keyFrames.count > 10 else { return [:] }
        let durations = p.soundingDurations(tempo: tempo)
        let beat = tempo.seconds(p.time.pulse)
        let rule = RhythmHoldRule()
        let detector = KeyReleaseDetector()
        let latency = app.latencyCompensation
        // Metronome clicks reach the microphone with a delay later; their frames don't count.
        let clicks = app.audio.engine.playedLog.compactMap { p -> Double? in
            guard p.playbackID == handle?.id, p.hostTimeValid, case .click = p.event.kind else { return nil }
            return p.hostTime + latency
        }
        func isClick(_ t: Double) -> Bool { clicks.contains { abs($0 - t) <= 0.08 } }
        let keyboardTaps = rawTaps.compactMap { t in t.midi.flatMap { m in t.heard.map { (time: t.time, midi: m, heard: $0) } } }
        let firstTap = keyboardTaps.map(\.heard).min() ?? .infinity
        var out: [Int: (hold: RhythmHold, seconds: Double?)] = [:]
        for (i, b) in e.beats.enumerated() {
            guard i < durations.count, let played = b.played,
                  let required = rule.requiredHold(duration: durations[i], beat: beat) else { continue }
            // The keyboard strike associated with this hit (spacebar: no key, not scored).
            let tapTime = zero + played
            guard let tap = keyboardTaps.min(by: { abs($0.time - tapTime) < abs($1.time - tapTime) }),
                  abs(tap.time - tapTime) < 0.15, tap.midi <= Self.highestHoldKey else { continue }
            let k = tap.midi - Posteriorgram.lowestMIDI
            guard k >= 0 else { continue }
            let samples = keyFrames.compactMap { f -> KeyReleaseDetector.Sample? in
                guard k < f.levels.count else { return nil }
                return KeyReleaseDetector.Sample(time: f.time, db: isClick(f.time) ? nil : f.levels[k])
            }
            // Noise of this key: lowest values before the first strike (count-in), otherwise overall.
            let quiet = samples.filter { $0.time < firstTap - 0.05 }.compactMap(\.db).sorted()
            let all = samples.compactMap(\.db).sorted()
            let noise = quiet.count >= 20 ? quiet[quiet.count / 5] : (all.isEmpty ? -100 : all[all.count / 10])
            // "Too early" means clearly before the required time (playroom `holdTolerance`). The search ends
            // so early that releasing exactly at the boundary is not detected as "too early" by the
            // detector's fast window (0.1–0.2 seconds after the checked time). The check
            // ends at the latest just before the next strike anyway (anyone who plays too early loses that
            // timing already).
            let limit = tap.heard + required - Self.holdTolerance
            var end = limit - detector.parameters.fastWindow.lowerBound
            if let next = e.beats[(i + 1)...].compactMap(\.played).first { end = min(end, zero + next + latency - 0.15) }
            if case .released(let at, _) = detector.detect(samples: samples, onset: tap.heard, end: end, noiseFloorDB: noise),
               at < limit {
                out[i] = (.releasedEarly, max(0, at - tap.heard))
            } else {
                out[i] = (.held, required)
            }
        }
        return out
    }

    func next() {
        guard phase == .evaluated else { return }
        index += 1
        if index >= patterns.count { finish() } else { present() }
    }

    private func finish() {
        pending?.cancel()
        phase = .finished
        guard let app, !scores.isEmpty else { return }
        let training = app.training
        let p = points, acc = accuracy
        Task { [weak self] in
            let key = self?.mode == .listenAndRepeat ? "rhythm:echo:L\(self?.level ?? 1)" : "rhythm:L\(self?.level ?? 1)"
            let saved = await training.record(game: "rhythm", modeKey: key, score: p, accuracy: acc)
            if let saved, saved.isPersonalBest, p > 0 { self?.isNewBest = true }
        }
    }

    func stop() {
        pending?.cancel()
        if phase == .countIn || phase == .playing || listeningDemo { app?.audio.engine.stopPlayback() }
        listener?.stop()
    }

    func close() -> GameOutcome {
        stop()
        if hasStarted {
            app?.training.logSession(refID: "rhythm", startedAt: startedAt, activeSeconds: GameListener.now - startHost)
        }
        guard !scores.isEmpty, phase == .finished else { return .cancelled }
        return GameOutcome(score: points, accuracy: accuracy, passed: accuracy >= 0.8, cancelled: false)
    }

    // MARK: Example (Snapshots)

    /// Replay: Pattern not yet played, notes hidden.
    static func sampleEcho() -> RhythmGame {
        let g = RhythmGame(level: 1, count: 6, patternTNT: nil, mode: .listenAndRepeat, seed: 5)
        g.makeLayout()
        g.phase = .preview
        return g
    }

    /// Reading, pattern runs: `progress` < 0 = proportion of the count-in (−0.5 = middle of the count-in),
    /// otherwise proportion of the pattern (0.5 = middle; 0.45 = just before the second measure, the bar then
    /// stands between the last note and the bar line or slides over it).
    static func sampleRunning(progress: Double) -> RhythmGame {
        let g = RhythmGame(level: 2, count: 6, patternTNT: nil, seed: 11)
        g.index = 1
        g.makeLayout()
        g.scores = [0.86]
        let zero = 1_000.0
        g.zeroTime = zero
        let now = progress < 0 ? zero + progress * g.countIn.duration : zero + progress * g.duration
        g.frozenNow = now
        g.phase = progress < 0 ? .countIn : .playing
        g.taps = g.expected.filter { $0 <= now - zero }.enumerated().map { i, t in t + [0.02, -0.03, 0.04, 0][i % 4] }
        return g
    }

    static func sample() -> RhythmGame {
        let g = RhythmGame(level: 2, count: 6, patternTNT: nil, seed: 11)
        g.index = 1
        g.makeLayout()
        g.scores = [0.86]
        let exp = g.expected
        var taps: [Double] = []
        for (i, t) in exp.enumerated() where i != 3 {
            taps.append(t + [0.02, -0.03, 0.05, 0, 0.11, -0.01, 0.04, 0.02, -0.06, 0.03][i % 10])
        }
        g.taps = taps
        g.evaluation = RhythmEvaluator(window: 0.18).evaluate(expected: exp, taps: taps)
        g.phase = .evaluated
        return g
    }
}

// MARK: - View

struct RhythmGameView: View {
    @State private var game: RhythmGame
    let finish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion

    init(level: Int, count: Int, patternTNT: String?, mode: RhythmExerciseMode = .read,
         finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: RhythmGame(level: level, count: count, patternTNT: patternTNT, mode: mode))
        self.finish = finish
    }

    init(sample: RhythmGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .rhythm, title: "Rhythm",
                  subtitle: "\(game.mode.termLabel) · Level \(game.level) · \(RhythmLevels.summary(game.level)) · \(Int(game.tempo.bpm)) bpm",
                  onClose: { finish(game.close()) }) {
            if game.phase != .intro && game.phase != .finished {
                HStack(spacing: Theme.Space.xl) {
                    HeaderStat(value: TrainingFormat.points(game.points), label: "Points")
                    HeaderStat(value: "\(min(game.index + 1, game.patterns.count))/\(game.patterns.count)", label: "Pattern")
                }
            }
        } content: {
            switch game.phase {
            case .intro:
                GameIntro(game: .rhythm, heading: game.mode == .read ? "Read and Play Rhythm" : "Hear and Play Back Rhythm",
                          lines: [game.mode == .read
                                  ? "Read the pattern on the single line. After the count-in you play it on \(game.demoKeyName) – or on any key, or with the space bar."
                                  : "The app plays a pattern for you on \(game.demoKeyName). After the count-in you play it back – on \(game.demoKeyName), any key or the space bar. You see the notes afterwards.",
                                  "The metronome keeps running. What counts is how precisely each note comes and whether you hold half and whole notes long enough – not which key."],
                          onStart: { game.begin() }) { EmptyView() }
            case .finished:
                GameResultView(title: "Rhythm Round Finished", message: resultMessage,
                               badge: game.isNewBest ? "New Personal Best" : nil,
                               tiles: [ResultTile(value: TrainingFormat.points(game.points), label: "Points", symbol: "star.fill", tint: Theme.warm),
                                       ResultTile(value: TrainingFormat.percent(game.accuracy), label: "Avg. score", symbol: "metronome", tint: Theme.Palette.brand),
                                       ResultTile(value: "\(game.scores.filter { $0 >= 0.8 }.count)/\(game.scores.count)", label: "Patterns secure", symbol: "checkmark.circle", tint: Theme.correct)],
                               onAgain: { game.begin() }, onDone: { finish(game.close()) }) { EmptyView() }
            default:
                playing
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    private var resultMessage: String {
        game.accuracy >= 0.85 ? "Secure beat. Try the next level." :
        game.accuracy >= 0.6 ? "Good! Count along quietly – “one and two and” – and the eighth notes will be even more secure." :
        "Clap the pattern first and count out loud. After that it is easier on the key."
    }

    private var playing: some View {
        VStack(spacing: Theme.Space.l) {
            RoundDots(total: game.patterns.count, current: game.index, results: game.scores.map { $0 >= 0.8 })
            notationCard
            if game.phase == .evaluated, let e = game.evaluation {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    TimingStrip(expected: game.expected, evaluation: e, taps: game.taps, duration: game.duration)
                        .frame(height: 60)
                    HStack(spacing: Theme.Space.l) {
                        legend(Theme.correct, "exact (±70 ms)")
                        legend(Theme.warm, "slightly off")
                        Label("missed", systemImage: "xmark").foregroundStyle(Theme.wrong)
                        legend(Theme.Palette.inkSoft.opacity(0.6), "extra note")
                        if e.holdsJudged > 0 {
                            holdLegend(Theme.correct.opacity(0.35), "held")
                            holdLegend(Theme.warm.opacity(0.75), "released too early")
                        }
                        Spacer()
                        InfoTip(text: "Lines = beats as written")
                    }
                    .font(Theme.Typo.meta)
                }
                .card(padding: Theme.Space.m)
                evaluationLine(e)
            } else {
                statusLine
            }
            controls
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            if game.phase == .countIn || game.phase == .playing {
                Button("Note played") { game.tap() }
                    .keyboardShortcut(.space, modifiers: [])
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var notationCard: some View {
        if !game.showsNotation {
            // Replay: Notes hidden. During practice and playing, a display with (“measure 1 · 1 2 3 4”,
            // current beat highlighted) counts – only an ear symbol was shown beforehand, so there
            // was no time reference.
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !game.isTimed || isSnapshot)) { _ in
                let count = game.count(at: game.frozenNow ?? GameListener.now)
                VStack(spacing: Theme.Space.m) {
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: game.listeningDemo ? "speaker.wave.2.fill" : "ear")
                            .foregroundStyle(Theme.Palette.brand)
                            .symbolEffect(.variableColor.iterative, isActive: game.listeningDemo && !reduceMotion)
                        Text(game.listeningDemo ? "Listen Carefully …" : game.isTimed ? "Now You" : "The notes appear after your attempt.")
                            .foregroundStyle(Theme.Palette.inkSoft)
                    }
                    .font(Theme.Typo.heading)
                    if game.isTimed {
                        BeatCounter(count: count, pulses: game.pulsesPerMeasure)
                    }
                }
                .frame(height: 190)
                .frame(maxWidth: .infinity)
            }
            .card(padding: Theme.Space.l)
            .accessibilityElement(children: .combine)
        } else if let layout = game.layout {
            // Animate during the count-in and while listening too: the bar comes in from the left edge and
            // reaches the first note exactly on “one”.
            let running = game.isTimed
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !running || isSnapshot)) { _ in
                LayoutCanvas(layout: layout, highlights: highlights, maxScale: 2.2, cursor: cursor,
                             cursorLeadIn: game.leadIn, label: "Rhythm pattern, \(game.pattern?.bars ?? 0) measures")
            }
            .frame(height: 190)
            .frame(maxWidth: .infinity)
            .card(padding: Theme.Space.l)
        }
    }

    private var cursor: Double? {
        game.cursorPosition(at: game.frozenNow ?? GameListener.now)
    }

    private var highlights: [Int: HighlightRole] {
        guard game.phase == .evaluated, let e = game.evaluation, let p = game.pattern else { return [:] }
        var out: [Int: HighlightRole] = [:]
        var k = 0
        var last: HighlightRole?
        for (i, ev) in p.events.enumerated() where !ev.isRest {
            // A tie continuation will not be drawn (no own beat in the scoring) - it takes on the color of
            // its strike.
            if ev.tied {
                if let last { out[i + 1] = last }
                continue
            }
            guard k < e.beats.count else { break }
            let role: HighlightRole
            // Released too early colors the note like “slightly off”, even if the strike was exact.
            if let d = e.beats[k].deviation {
                role = abs(d) <= 0.07 && e.beats[k].hold != .releasedEarly ? .correct : .next
            } else { role = .wrong }
            out[i + 1] = role
            last = role
            k += 1
        }
        return out
    }

    @ViewBuilder
    private var statusLine: some View {
        switch game.phase {
        case .countIn:
            FeedbackLine(tone: .info, text: "Count-in … here we go – play on \(game.demoKeyName) or any key")
        case .playing:
            FeedbackLine(tone: .neutral, text: "Play along – \(game.demoKeyName) (or any key) or space bar (\(game.taps.count) notes)")
        default:
            FeedbackLine(tone: .neutral, text: game.listeningDemo ? "Listen … then press Return – play on \(game.demoKeyName) or any key"
                         : game.mode == .read ? "Read the pattern and count along quietly. Play on \(game.demoKeyName) – or any key. Return starts the count-in."
                         : "Listen again with the H key. Play on \(game.demoKeyName) – or any key. Return starts the count-in.")
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).foregroundStyle(Theme.Palette.inkSoft)
        }
    }

    private func holdLegend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 16, height: 6)
            Text(text).foregroundStyle(Theme.Palette.inkSoft)
        }
    }

    private func evaluationLine(_ e: RhythmEvaluation) -> some View {
        let hits = e.beats.filter { $0.played != nil }.count
        var parts = ["\(hits) of \(e.beats.count) notes hit"]
        if let m = e.meanAbsoluteDeviation { parts.append("avg. \(Int((m * 1000).rounded())) ms off") }
        parts.append("Evenness \(TrainingFormat.percent(e.evenness))")
        var tendency: String?
        if let d = e.meanDeviation, abs(d) > 0.04 { tendency = d > 0 ? "On average you are a little late – listen for the click and play with it." : "On average you are a little early – take your time until the beat." }
        if e.extraTaps > 0 { tendency = (tendency.map { $0 + " " } ?? "") + "\(e.extraTaps) note\(e.extraTaps == 1 ? "" : "s") too many." }
        if e.earlyReleases > 0 {
            let n = e.earlyReleases
            tendency = (tendency.map { $0 + " " } ?? "")
                + "\(n) long note\(n == 1 ? "" : "s") released too early – hold half and whole notes until their last beat begins."
        }
        return VStack(spacing: 4) {
            FeedbackLine(tone: e.passed ? .correct : .info, text: parts.joined(separator: " · "))
            if let tendency { Text(tendency).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft) }
        }
    }

    private var controls: some View {
        HStack(spacing: Theme.Space.m) {
            Button { game.listen() } label: { Label("Listen", systemImage: "speaker.wave.2") }
                .keyboardShortcut("h", modifiers: [])
                .disabled(!(game.phase == .preview || game.phase == .evaluated) || game.listeningDemo)
            if game.phase == .evaluated {
                Button { game.play() } label: { Label("Play Again", systemImage: "arrow.counterclockwise") }
                    .keyboardShortcut("r", modifiers: [])
                Button { game.next() } label: {
                    Label(game.index + 1 >= game.patterns.count ? "Evaluation" : "Continue", systemImage: "arrow.right").frame(minWidth: 90)
                }
                .buttonStyle(.twPrimary)
                .keyboardShortcut(.defaultAction)
            } else {
                Button { game.play() } label: { Label("Play", systemImage: "play.fill").frame(minWidth: 90) }
                    .buttonStyle(.twPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(game.phase != .preview || game.listeningDemo)
            }
        }
        .buttonStyle(.twSecondary)
        .controlSize(.large)
    }
}

/// Count without notes (play along with the rhythm): "measure 1 · 1 2 3 4" with the highlighted current beat;
/// in the count-in, use "count-in" instead of "measure."
struct BeatCounter: View {
    var count: RhythmDemo.Count?
    var pulses: Int

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            Text(count.map { $0.inCountIn ? "Count-In" : "Measure \($0.measure)" } ?? " ")
                .font(Theme.Typo.meta)
                .foregroundStyle(Theme.Palette.inkSoft)
            HStack(spacing: Theme.Space.m) {
                ForEach(1...max(1, pulses), id: \.self) { beat in
                    let current = count?.beat == beat
                    Text("\(beat)")
                        .font(Theme.Typo.heading)
                        .monospacedDigit()
                        .frame(width: 36, height: 36)
                        .foregroundStyle(current ? Theme.Palette.onBrand : Theme.Palette.inkSoft)
                        .background(Circle().fill(current ? Theme.Palette.brand : Theme.Palette.line.opacity(0.5)))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\($0.inCountIn ? "Count-in" : "Measure \($0.measure)"), beat \($0.beat)" } ?? "")
    }
}

/// Timing per strike: Strokes = expected hits, points = your strikes (green exactly, orange slightly off, red
/// missed/too far), gray points = additional strikes. Bars behind long notes: held (green, until the required
/// time) or released too early (orange, until released).
struct TimingStrip: View {
    var expected: [Double]
    var evaluation: RhythmEvaluation
    var taps: [Double]
    var duration: Double

    var body: some View {
        Canvas { ctx, size in
            let pad: CGFloat = 14
            let w = size.width - 2 * pad
            // Time axis over patterns *and* strikes: A strike before beat 1 was otherwise half outside (Test
            // version 5, cut-off point on the left edge).
            let played = evaluation.beats.compactMap(\.played)
            let first = min(0, (taps + played).min() ?? 0) - 0.08
            let last = max(duration, (taps + played).max() ?? 0) + 0.08
            let span = max(0.5, last - first)
            func x(_ t: Double) -> CGFloat { pad + CGFloat((t - first) / span) * w }
            let mid = size.height / 2
            ctx.fill(Path(roundedRect: CGRect(x: pad, y: mid - 1, width: w, height: 2), cornerRadius: 1), with: .color(Theme.Palette.line))
            for b in evaluation.beats {
                guard let p = b.played, let hold = b.hold, let seconds = b.holdSeconds else { continue }
                let color = hold == .held ? Theme.correct.opacity(0.35) : Theme.warm.opacity(0.75)
                let x0 = x(p), x1 = max(x0 + 4, x(min(last, p + seconds)))
                ctx.fill(Path(roundedRect: CGRect(x: x0, y: mid - 3, width: x1 - x0, height: 6), cornerRadius: 3), with: .color(color))
            }
            for b in evaluation.beats {
                let bx = x(b.expected)
                ctx.fill(Path(roundedRect: CGRect(x: bx - 1, y: mid - 16, width: 2, height: 32), cornerRadius: 1),
                         with: .color(Theme.Palette.inkSoft.opacity(0.5)))
                if let p = b.played, let d = b.deviation {
                    let color: Color = abs(d) <= 0.07 ? Theme.correct : Theme.warm
                    let px = x(p)
                    ctx.fill(Path(ellipseIn: CGRect(x: px - 6, y: mid - 6, width: 12, height: 12)), with: .color(color))
                } else {
                    var cross = Path()
                    cross.move(to: CGPoint(x: bx - 5, y: mid - 5)); cross.addLine(to: CGPoint(x: bx + 5, y: mid + 5))
                    cross.move(to: CGPoint(x: bx + 5, y: mid - 5)); cross.addLine(to: CGPoint(x: bx - 5, y: mid + 5))
                    ctx.stroke(cross, with: .color(Theme.wrong), lineWidth: 2.5)
                }
            }
            let matched = Set(evaluation.beats.compactMap(\.played).map { Int(($0 * 1000).rounded()) })
            for t in taps where !matched.contains(Int((t * 1000).rounded())) {
                ctx.fill(Path(ellipseIn: CGRect(x: x(t) - 4, y: mid + 10, width: 8, height: 8)), with: .color(Theme.Palette.inkSoft.opacity(0.6)))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Timing per Note")
        .accessibilityValue("\(evaluation.beats.filter { $0.played != nil }.count) of \(evaluation.beats.count) hit")
    }
}
