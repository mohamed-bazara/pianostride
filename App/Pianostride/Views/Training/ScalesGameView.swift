import Learning
import MusicCore
import Notation
import Observation
import Recognition
import SoundEngine
import SwiftUI

/// Type of attack depending on the tone of a technical exercise (FEATURE-SPEC §8.6: Legato/Staccato,
/// duration measurable).
enum ScaleArticulation: Hashable {
    /// Hold the tone until the next one sounds (connected).
    case legato
    /// Turn on the tone briefly and turn it off early (at most about half of the beat).
    case staccato
}

/// A scale/technique exercise: Tone sequence (up and down) with fingering.
struct ScaleExercise: Hashable {
    var title: String
    /// Steps in order; one note per step (or two with both hands).
    var steps: [[SpelledPitch]]
    /// Fingering of the leading hand per step (for thumb crossings).
    var fingering: [Int?]
    var hand: HandSelection
    var startTempo: Double
    /// Required articulation per step (nil = only evenness counts).
    var articulation: [ScaleArticulation]?

    static let levelCount = 13

    /// Exercises in learning order: five-note positions → scales → two octaves, triad, minor; then hands
    /// together and legato/staccato (added at the end so that saved levels stay valid).
    static func forLevel(_ level: Int) -> ScaleExercise {
        func penta(_ step: Step, _ octave: Int, _ hand: Hand) -> ScaleExercise {
            let p = Pentascale(tonic: SpelledPitch(step, octave: octave), mode: .major)
            let up = p.notes, f = p.fingering(hand: hand)
            let name = "\(p.displayName), \(TrainingTerms.hand(hand))"
            return ScaleExercise(title: name, steps: (up + up.dropLast().reversed()).map { [$0] },
                                 fingering: (f + f.dropLast().reversed()).map { $0 }, hand: hand == .right ? .right : .left,
                                 startTempo: 60)
        }
        func scale(_ step: Step, _ alter: Int, _ type: ScaleType, octave: Int, hand: Hand, octaves: Int = 1, tempo: Double = 60) -> ScaleExercise {
            let s = Scale(tonic: SpelledPitch(step, alter, octave: octave), type: type)
            let notes = s.notes(octaves: octaves, direction: .ascendingDescending)
            let f = s.standardFingering(hand: hand, octaves: octaves, direction: .ascendingDescending)?.map { Optional($0) }
                ?? Array(repeating: nil, count: notes.count)
            let extra = octaves > 1 ? ", \(octaves) octaves" : ""
            return ScaleExercise(title: "\(TrainingTerms.scale(tonic: s.tonic, type: type)), \(TrainingTerms.hand(hand))\(extra)",
                                 steps: notes.map { [$0] }, fingering: f, hand: hand == .right ? .right : .left, startTempo: tempo)
        }
        switch min(max(1, level), levelCount) {
        case 1: return penta(.c, 4, .right)
        case 2: return penta(.c, 3, .left)
        case 3: return penta(.g, 4, .right)
        case 4: return scale(.c, 0, .major, octave: 4, hand: .right)
        case 5: return scale(.c, 0, .major, octave: 3, hand: .left)
        case 6: return scale(.g, 0, .major, octave: 4, hand: .right)
        case 7: return scale(.f, 0, .major, octave: 4, hand: .right)
        case 8:
            let up = [SpelledPitch(.c, octave: 4), SpelledPitch(.e, octave: 4), SpelledPitch(.g, octave: 4), SpelledPitch(.c, octave: 5)]
            return ScaleExercise(title: "C major arpeggio (triad), right hand", steps: (up + up.dropLast().reversed()).map { [$0] },
                                 fingering: [1, 2, 3, 5, 3, 2, 1], hand: .right, startTempo: 60)
        case 9: return scale(.a, 0, .harmonicMinor, octave: 4, hand: .right)
        case 10: return scale(.c, 0, .major, octave: 4, hand: .right, octaves: 2, tempo: 66)
        case 11:
            // Hands together in C position: RH C4–G4, LH one octave lower (fingering of the RH).
            let rh = penta(.c, 4, .right)
            let steps = rh.steps.map { step in step + step.map { SpelledPitch($0.step, $0.alter, octave: $0.octave - 1) } }
            return ScaleExercise(title: "\(Pentascale(tonic: SpelledPitch(.c, octave: 4), mode: .major).displayName), both hands", steps: steps, fingering: rh.fingering,
                                 hand: .both, startTempo: 54)
        case 12:
            return ScaleExercise(parameters: ScaleExerciseParameters(scale: .major, tonic: "C", octaves: 1, hands: .both, tempo: 54))
        default:
            // Up legato (connected), down staccato (lift briefly).
            var e = penta(.c, 4, .right)
            e.title = "Legato up, staccato down (C position), right hand"
            let top = e.steps.count / 2
            e.articulation = e.steps.indices.map { $0 < top ? .legato : .staccato }
            return e
        }
    }

    /// From learning path parameters (`{"scale": "major", "tonic": "G", "octaves": 1, "hands": "right",
    /// "tempo": 60}`).
    init(parameters p: ScaleExerciseParameters) {
        let leftOnly = p.hands == .left
        let octave = leftOnly ? 3 : 4
        let tonic = TheoryNames.pitch(p.tonic, octave: octave) ?? SpelledPitch(.c, octave: octave)
        let s = Scale(tonic: tonic, type: p.scale)
        let notes = s.notes(octaves: p.octaves, direction: .ascendingDescending)
        let lead: Hand = leftOnly ? .left : .right
        let f = s.standardFingering(hand: lead, octaves: p.octaves, direction: .ascendingDescending)?.map { Optional($0) }
            ?? Array(repeating: nil, count: notes.count)
        let steps: [[SpelledPitch]] = p.hands == .both
            ? notes.map { [$0, SpelledPitch($0.step, $0.alter, octave: $0.octave - 1)] }
            : notes.map { [$0] }
        self.init(title: "\(TrainingTerms.scale(tonic: s.tonic, type: p.scale)), \(TrainingTerms.hands(p.hands))" + (p.octaves > 1 ? ", \(p.octaves) octaves" : ""),
                  steps: steps, fingering: f, hand: p.hands, startTempo: p.tempo)
    }

    init(title: String, steps: [[SpelledPitch]], fingering: [Int?], hand: HandSelection, startTempo: Double,
         articulation: [ScaleArticulation]? = nil) {
        self.title = title
        self.steps = steps
        self.fingering = fingering
        self.hand = hand
        self.startTempo = startTempo
        self.articulation = articulation
    }

    func articulation(at index: Int) -> ScaleArticulation? {
        articulation.flatMap { $0.indices.contains(index) ? $0[index] : nil }
    }

    /// Score in quarter notes (the last note extended until the bar line), with fingering. Staccato is
    /// written out as Eighth Note + Eighth Rest – this is how you see it “short” directly.
    var score: Score {
        var events: [VoiceEvent] = []
        var lower: [VoiceEvent] = []
        let n = steps.count
        let bars = max(1, Int((Double(n) / 4).rounded(.up)))
        func value(for length: Fraction) -> NoteValue {
            length == Fraction(1) ? .whole : length == Fraction(3, 4) ? NoteValue(.half, dots: 1)
                : length == Fraction(1, 2) ? .half : .quarter
        }
        for (i, step) in steps.enumerated() {
            let offset = Fraction(i, 4)
            let remaining = Fraction(bars * 4 - i, 4)
            let finger = fingering.indices.contains(i) ? fingering[i] : nil
            if articulation(at: i) == .staccato {
                events.append(VoiceEvent(id: i + 1, offset: offset, value: .eighth, notes: [NoteHead(step[0], finger: finger)]))
                events.append(VoiceEvent(id: 2000 + i, offset: offset + Fraction(1, 8), value: .eighth, notes: []))
                if i == n - 1 && remaining > Fraction(1, 4) {
                    events.append(VoiceEvent(id: 3000 + i, offset: offset + Fraction(1, 4), value: value(for: remaining - Fraction(1, 4)), notes: []))
                }
                continue
            }
            let v: NoteValue = i < n - 1 ? .quarter : value(for: remaining)
            events.append(VoiceEvent(id: i + 1, offset: offset, value: v, notes: [NoteHead(step[0], finger: finger)]))
            if step.count > 1 {
                lower.append(VoiceEvent(id: 1000 + i, offset: offset, value: v, notes: [NoteHead(step[1])]))
            }
        }
        let measures = (0..<bars).map { MeasureInfo(number: $0 + 1, offset: Fraction($0), time: .common, key: .cMajor,
                                                     barlineEnd: $0 == bars - 1 ? .final : .regular) }
        let topClef: Clef = hand == .left ? .bass : .treble
        var staves = [Staff(clef: topClef, hand: hand == .left ? .left : .right, voices: [Voice(events: events)])]
        if !lower.isEmpty { staves.append(Staff(clef: .bass, hand: .left, voices: [Voice(events: lower)])) }
        return Score(title: "", measures: measures, staves: staves, tempos: [TempoChange(offset: .zero, tempo: Tempo(bpm: startTempo))])
    }
}

/// Analysis of Legato/Staccato from strike and decay times.
///
/// The strikes were already accepted by `StepJudge`; the end of a note comes from the matching `off` event of
/// the recognition. It arrives a little later than the release (the note rings on briefly) – so the limits
/// are generous: legato = still sounding (up to an 80 ms gap) when the next note comes; staccato = at most
/// 60% of the beat long.
struct ArticulationCheck: Equatable {
    var legatoOK = 0
    var legatoTotal = 0
    var staccatoOK = 0
    var staccatoTotal = 0
    /// Mean staccato duration as a share of the beat.
    var meanStaccatoFraction: Double?
    /// Steps whose method of attack did not suit.
    var problems: Set<Int> = []

    var total: Int { legatoTotal + staccatoTotal }
    var score: Double { total == 0 ? 1 : Double(legatoOK + staccatoOK) / Double(total) }

    static let legatoGap = 0.08
    static let staccatoMax = 0.6

    static func evaluate(onsets: [Double], steps: [Set<Int>], offs: [(midi: Int, time: Double)],
                         articulation: [ScaleArticulation], beat: Double, parameters: JudgeParameters) -> ArticulationCheck {
        var c = ArticulationCheck()
        var staccatoFractions: [Double] = []
        for (i, onset) in onsets.enumerated() where steps.indices.contains(i) && articulation.indices.contains(i) {
            let keys = steps[i]
            // The next strike of a key in this step limits the search for the fading out.
            let limit = onsets.indices.dropFirst(i + 1).first { !steps[$0].isDisjoint(with: keys) }.map { onsets[$0] } ?? .infinity
            let off = offs.first { o in
                o.time > onset + 0.02 && o.time < limit
                    && (keys.contains(o.midi) || parameters.mapToExpected(o.midi, expected: keys) != nil)
            }?.time
            switch articulation[i] {
            case .legato:
                guard i + 1 < onsets.count else { continue }
                c.legatoTotal += 1
                if off.map({ $0 >= onsets[i + 1] - legatoGap }) ?? true { c.legatoOK += 1 } else { c.problems.insert(i) }
            case .staccato:
                c.staccatoTotal += 1
                if let off {
                    let fraction = (off - onset) / max(0.1, beat)
                    staccatoFractions.append(fraction)
                    if fraction <= staccatoMax { c.staccatoOK += 1 } else { c.problems.insert(i) }
                } else {
                    c.problems.insert(i)
                }
            }
        }
        if !staccatoFractions.isEmpty { c.meanStaccatoFraction = staccatoFractions.reduce(0, +) / Double(staccatoFractions.count) }
        return c
    }
}

/// Scales & Technique (FEATURE-SPEC §8): play with the metronome, measure evenness (spread of the distances,
/// outliers at thumb crossings), tempo ladder upwards; for legato/staccato exercises also the note duration.
@MainActor
@Observable
final class ScalesGame {
    enum Phase: Equatable { case intro, ready, countIn, playing, evaluated, finished }

    let exercise: ScaleExercise
    let targetScore: Int?
    let ladder: [Double]

    private(set) var phase: Phase = .intro
    private(set) var rung = 0
    private(set) var passedRungs: Set<Int> = []
    private(set) var progress = 0
    private(set) var wrongCount = 0
    private(set) var evaluation: ScaleEvaluation?
    private(set) var articulationCheck: ArticulationCheck?
    private(set) var bestArticulation: Double?
    private(set) var bestEvenness: Double?
    private(set) var isNewBest = false
    private(set) var attempts = 0

    @ObservationIgnored private let judge = StepJudge(parameters: .forLevel(1))
    @ObservationIgnored private var onsets: [Double] = []
    /// Recognition fade-out times (only for the duration of already accepted tones, never as "played").
    @ObservationIgnored private var offs: [(midi: Int, time: Double)] = []
    @ObservationIgnored private var firstOnset: Double?
    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var hasStarted = false
    /// A complete run has not yet been saved (otherwise `close()` does not save twice).
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var startHost: Double = 0

    init(exercise: ScaleExercise, targetScore: Int?) {
        self.exercise = exercise
        self.targetScore = targetScore
        ladder = (0..<6).map { exercise.startTempo + Double($0) * 8 }
    }

    var tempo: Double { ladder[min(rung, ladder.count - 1)] }
    var stepMIDIs: [Set<Int>] { exercise.steps.map { Set($0.map(\.midi)) } }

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
        // Practice time counts from the first round (all rounds belong to one session).
        if !hasStarted {
            hasStarted = true
            startedAt = Date()
            startHost = GameListener.now
        }
        phase = .ready
    }

    func play() {
        guard phase == .ready || phase == .evaluated, let app else { return }
        let beat = 60 / tempo
        let count = exercise.steps.count
        let countIn = Metronome.countIn(beats: 4, bpm: tempo)
        let clicks = Metronome.clicks(bpm: tempo, beatsPerMeasure: 4, measures: Int((Double(count) / 4).rounded(.up)) + 1)
        app.audio.engine.play(clicks, countIn: countIn)
        progress = 0
        wrongCount = 0
        onsets = []
        offs = []
        firstOnset = nil
        evaluation = nil
        articulationCheck = nil
        attempts += 1
        phase = .countIn
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, countIn.duration - 0.4)))
            guard let self, !Task.isCancelled else { return }
            self.phase = .playing
            self.setStep()
            self.clock = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                    self?.tick()
                }
            }
            // At most twice as long as planned, then evaluate.
            try? await Task.sleep(for: .seconds(Double(count) * beat * 2 + 3))
            guard !Task.isCancelled else { return }
            self.evaluate()
        }
    }

    private func setStep() {
        guard progress < stepMIDIs.count else { return }
        judge.setStep(ExpectedStep(id: progress, midis: stepMIDIs[progress]), at: GameListener.now, sounding: listener?.sounding ?? [])
        firstOnset = nil
    }

    private func tick() {
        guard phase == .playing else { return }
        apply(judge.tick(time: GameListener.now, sounding: listener?.sounding ?? []))
    }

    private func handle(_ events: [NoteEvent]) {
        if exercise.articulation != nil, phase == .playing {
            offs += events.filter { $0.kind == .off }.map { ($0.midi, $0.time) }
        }
        guard phase == .playing, progress < stepMIDIs.count else { return }
        let expected = stepMIDIs[progress]
        for e in events where e.kind == .on && firstOnset == nil && judge.parameters.mapToExpected(e.midi, expected: expected) != nil {
            firstOnset = e.time
        }
        apply(judge.handle(events, sounding: listener?.sounding ?? []))
    }

    private func apply(_ verdicts: [StepVerdict]) {
        for v in verdicts {
            switch v {
            case .correct(_, _, let time):
                onsets.append(firstOnset ?? time - 0.11)
                progress += 1
                if progress >= stepMIDIs.count { evaluate(); return }
                setStep()
            case .wrong:
                wrongCount += 1
                setStep()
            case .incomplete:
                setStep()
            }
        }
    }

    private func evaluate() {
        guard phase == .playing || phase == .countIn else { return }
        pending?.cancel()
        clock?.cancel()
        judge.setStep(nil, at: GameListener.now)
        app?.audio.engine.stopPlayback()
        let e = ScaleEvaluator.evaluate(onsets: onsets, fingering: exercise.fingering, notesPerBeat: 1)
        evaluation = e
        if let marks = exercise.articulation {
            articulationCheck = ArticulationCheck.evaluate(onsets: onsets, steps: stepMIDIs, offs: offs, articulation: marks,
                                                           beat: 60 / tempo, parameters: judge.parameters)
        }
        phase = .evaluated
        let complete = progress >= stepMIDIs.count
        if complete {
            unsaved = true
            bestEvenness = max(bestEvenness ?? 0, e.evenness)
            if let a = articulationCheck { bestArticulation = max(bestArticulation ?? 0, a.score) }
            let articulationOK = (articulationCheck?.score ?? 1) >= 0.75
            if let measured = e.tempoBPM, e.evenness >= 0.75, articulationOK, wrongCount <= 1, measured >= tempo * 0.85 {
                passedRungs.insert(rung)
            }
        }
    }

    var rungPassed: Bool { passedRungs.contains(rung) }
    var canClimb: Bool { rungPassed && rung + 1 < ladder.count }

    func climb() {
        guard canClimb else { return }
        rung += 1
        evaluation = nil
        phase = .ready
    }

    func finishSession() {
        pending?.cancel()
        clock?.cancel()
        phase = .finished
        // Only save new: "Again" and immediately "Done" does not create a second entry.
        guard let app, let best = bestEvenness, unsaved else { return }
        unsaved = false
        let training = app.training
        let score = Int((best * 100).rounded())
        let top = passedRungs.max().map { Int(ladder[$0]) } ?? 0
        let key = "scales:\(exercise.title)"
        var details = ["tempo": "\(top)"]
        if let a = bestArticulation { details["articulation"] = "\(Int((a * 100).rounded()))" }
        Task { [weak self] in
            let saved = await training.record(game: "scales", modeKey: key, score: score, accuracy: best,
                                              details: details)
            if let saved, saved.isPersonalBest, score > 0 { self?.isNewBest = true }
        }
    }

    func stop() {
        pending?.cancel()
        clock?.cancel()
        if phase == .countIn || phase == .playing { app?.audio.engine.stopPlayback() }
        listener?.stop()
    }

    func close() -> GameOutcome {
        stop()
        // Close without "Done": save the best result anyway (if you haven't already).
        if phase != .finished { finishSession() }
        if hasStarted {
            app?.training.logSession(refID: "scales", startedAt: startedAt, activeSeconds: GameListener.now - startHost)
        }
        guard let best = bestEvenness else { return .cancelled }
        let score = Int((best * 100).rounded())
        let passed = targetScore.map { score >= $0 } ?? (best >= 0.75)
        return GameOutcome(score: score, accuracy: best, passed: passed, cancelled: false)
    }

    // MARK: Example (Snapshots)

    /// Legato/staccato exercise after a run (one staccato note too long).
    static func sampleArticulation() -> ScalesGame {
        let g = ScalesGame(exercise: .forLevel(13), targetScore: nil)
        g.phase = .evaluated
        g.attempts = 1
        g.progress = g.stepMIDIs.count
        let onsets = [0.0, 1.02, 2.0, 3.01, 4.0, 4.98, 6.0, 7.02, 8.0]
        let offs: [(midi: Int, time: Double)] = [(60, 1.05), (62, 2.04), (64, 3.03), (65, 3.9), (67, 4.45),
                                                 (65, 5.42), (64, 6.8), (62, 7.4), (60, 8.38)]
        g.evaluation = ScaleEvaluator.evaluate(onsets: onsets, fingering: g.exercise.fingering, notesPerBeat: 1)
        g.articulationCheck = ArticulationCheck.evaluate(onsets: onsets, steps: g.stepMIDIs, offs: offs,
                                                         articulation: g.exercise.articulation ?? [], beat: 1,
                                                         parameters: JudgeParameters())
        g.bestEvenness = g.evaluation?.evenness
        g.bestArticulation = g.articulationCheck?.score
        return g
    }

    static func sample() -> ScalesGame {
        let g = ScalesGame(exercise: .forLevel(4), targetScore: nil)
        g.phase = .evaluated
        g.passedRungs = [0]
        g.attempts = 2
        g.progress = g.stepMIDIs.count
        let base = [0.0, 1.0, 2.02, 3.0, 4.38, 5.4, 6.38, 7.4, 8.38, 9.4, 10.36, 11.75, 12.78, 13.8, 14.78].map { $0 * 0.98 }
        g.evaluation = ScaleEvaluator.evaluate(onsets: base, fingering: g.exercise.fingering, notesPerBeat: 1)
        g.bestEvenness = g.evaluation?.evenness
        return g
    }
}

// MARK: - View

struct ScalesGameView: View {
    @State private var game: ScalesGame
    let finish: (GameOutcome) -> Void

    /// Feedback after glossary (from the same metrics as `ScaleEvaluation.message`).
    static func message(_ e: ScaleEvaluation, articulation a: ArticulationCheck? = nil) -> String {
        if e.medianInterval == nil || e.noteCount < 3 { return "Too few notes for an evaluation – play the whole scale." }
        if let a, a.score < 0.75 {
            if a.legatoOK < a.legatoTotal && a.staccatoOK >= a.staccatoTotal {
                return "There are small gaps in the legato. Hold each note until the next one is sounding."
            }
            if a.staccatoOK < a.staccatoTotal && a.legatoOK >= a.legatoTotal {
                return "The staccato notes still ring too long. Lift your finger right after striking."
            }
            return "Legato and staccato still sound similar. Connect going up, lift briefly going down – feel free to go slower."
        }
        if e.thumbTransitionProblem {
            return "The thumb under still hesitates. Practice the crossing slowly on its own: the hand glides, the thumb leads."
        }
        if e.evenness >= 0.85 { return "Very even! You can raise the tempo by 5%." }
        if e.evenness >= 0.6 { return "Fairly even already. Count along quietly or add the metronome." }
        return "The distances still vary a lot. Better slower but completely even."
    }

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot

    init(exercise: ScaleExercise, targetScore: Int?, finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: ScalesGame(exercise: exercise, targetScore: targetScore))
        self.finish = finish
    }

    init(sample: ScalesGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .scales, title: "Scales & Technique", subtitle: game.exercise.title,
                  onClose: { finish(game.close()) }) {
            if game.phase != .intro && game.phase != .finished {
                HStack(spacing: Theme.Space.xl) {
                    HeaderStat(value: "\(Int(game.tempo))", label: "bpm")
                    HeaderStat(value: game.bestEvenness.map { TrainingFormat.percent($0) } ?? "–", label: "best evenness")
                }
            }
        } content: {
            switch game.phase {
            case .intro:
                GameIntro(game: .scales, heading: game.exercise.title,
                          lines: game.exercise.articulation == nil
                          ? ["Play the notes with the metronome – one note per beat, up and back down.",
                             "What is measured is how even the distances are. If the thumb under hesitates, the app shows you where."]
                          : ["Up legato: hold each note until the next one sounds. Down staccato: strike briefly and lift right away.",
                             "The app measures how long each note sounds – most accurately with headphones or a cable."],
                          onStart: { game.begin() }) { EmptyView() }
            case .finished:
                GameResultView(title: "Technique Round Finished",
                               message: game.evaluation.map { ScalesGameView.message($0, articulation: game.articulationCheck) },
                               badge: game.isNewBest ? "New Personal Best" : nil,
                               tiles: [ResultTile(value: game.bestEvenness.map { TrainingFormat.percent($0) } ?? "–", label: "Best Evenness", symbol: "waveform.path", tint: Theme.Palette.brand),
                                       ResultTile(value: game.passedRungs.max().map { "\(Int(game.ladder[$0])) bpm" } ?? "–", label: "Highest Secure Level", symbol: "stairs", tint: Theme.correct),
                                       game.bestArticulation.map { ResultTile(value: TrainingFormat.percent($0), label: "Legato/staccato hit", symbol: "hand.raised.fingers.spread", tint: Theme.Palette.brand) }
                                        ?? ResultTile(value: "\(game.attempts)", label: "Passes", symbol: "repeat", tint: Theme.upcoming)],
                               onAgain: { game.begin() }, onDone: { finish(game.close()) }) { EmptyView() }
            default:
                playing
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    private var playing: some View {
        VStack(spacing: Theme.Space.l) {
            HStack(alignment: .top, spacing: Theme.Space.l) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    NotationView(score: game.exercise.score, options: TrainingScores.gameOptions, highlights: highlights, scrolls: false)
                        .frame(maxWidth: .infinity)
                        .frame(height: game.exercise.steps.first?.count ?? 1 > 1 ? 230 : 150)
                    if game.exercise.articulation != nil {
                        HStack(spacing: Theme.Space.l) {
                            Label("up legato – connect the notes", systemImage: "arrow.up.right")
                            Label("down staccato – lift briefly", systemImage: "arrow.down.right")
                        }
                        .font(Theme.Typo.meta)
                        .foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
                .card(padding: Theme.Space.l)
                ladder.frame(width: 190)
            }
            statusView
            controls
            PianoKeyboardView(marks: keyMarks, fingerings: fingerings, labels: .cOnly).frame(height: 110)
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var highlights: [Int: HighlightRole] {
        var out: [Int: HighlightRole] = [:]
        if game.phase == .playing {
            for i in 0..<game.progress { out[i + 1] = .correct }
            if game.progress < game.exercise.steps.count { out[game.progress + 1] = .current }
        } else if game.phase == .evaluated, let e = game.evaluation {
            for o in e.outliers { out[o.index + 2] = o.atThumbTransition ? .wrong : .next }
            for i in game.articulationCheck?.problems ?? [] { out[i + 1] = .next }
        }
        return out
    }

    private var keyMarks: [Int: KeyMark] {
        var marks: [Int: KeyMark] = [:]
        let lead: Hand = game.exercise.hand == .left ? .left : .right
        for step in game.exercise.steps { for p in step { marks[p.midi] = .next(lead) } }
        if !isSnapshot { for k in app.audio.heardKeys { marks[k] = .heard } }
        return marks
    }

    private var fingerings: [Int: Int] {
        var out: [Int: Int] = [:]
        for (i, step) in game.exercise.steps.enumerated() where i < game.exercise.steps.count / 2 + 1 {
            if let f = game.exercise.fingering.indices.contains(i) ? game.exercise.fingering[i] : nil, let p = step.first {
                out[p.midi] = f
            }
        }
        return out
    }

    private var ladder: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Space.s) {
                Text("Tempo Ladder").font(Theme.Typo.heading)
                InfoTip(text: game.exercise.articulation == nil
                        ? "You move up one level when you play securely: evenly (from 75%) and with at most one wrong note."
                        : "You move up one level when you play securely: evenly, 75% of legato/staccato hit and at most one wrong note.")
            }
            ForEach(Array(game.ladder.enumerated().reversed()), id: \.offset) { i, bpm in
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: game.passedRungs.contains(i) ? "checkmark.circle.fill" : i == game.rung ? "arrow.right.circle.fill" : "circle")
                        .foregroundStyle(game.passedRungs.contains(i) ? Theme.correct : i == game.rung ? Theme.Palette.brand : Theme.Palette.inkSoft.opacity(0.5))
                    Text("\(Int(bpm)) bpm").font(Theme.Typo.meta.monospacedDigit().weight(i == game.rung ? .semibold : .regular))
                    Spacer()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .card(padding: Theme.Space.m)
    }

    @ViewBuilder
    private var statusView: some View {
        switch game.phase {
        case .ready:
            FeedbackLine(tone: .neutral, text: "One note per click. Return starts the count-in.")
        case .countIn:
            FeedbackLine(tone: .info, text: "Count-in … four clicks, then it starts")
        case .playing:
            FeedbackLine(tone: .neutral, text: "Note \(min(game.progress + 1, game.exercise.steps.count)) of \(game.exercise.steps.count)"
                         + (game.wrongCount > 0 ? " · \(game.wrongCount) missed" : ""))
        case .evaluated:
            if let e = game.evaluation { evaluationView(e) }
        default:
            EmptyView()
        }
    }

    private func evaluationView(_ e: ScaleEvaluation) -> some View {
        let complete = game.progress >= game.exercise.steps.count
        return HStack(alignment: .center, spacing: Theme.Space.xl) {
            EvennessGauge(value: e.evenness).frame(width: 74, height: 74)
            VStack(alignment: .leading, spacing: 4) {
                Text(complete ? ScalesGameView.message(e, articulation: game.articulationCheck)
                     : "Not quite to the end – \(game.progress) of \(game.exercise.steps.count) notes.")
                    .font(Theme.Typo.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Text(details(e)).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                if game.rungPassed {
                    Label("\(Int(game.tempo)) bpm completed securely", systemImage: "checkmark.seal.fill").font(Theme.Typo.meta).foregroundStyle(Theme.correct)
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: Theme.Space.m)
    }

    private func details(_ e: ScaleEvaluation) -> String {
        var parts: [String] = []
        if let t = e.tempoBPM { parts.append("played at \(Int(t.rounded())) bpm") }
        let thumb = e.outliers.filter(\.atThumbTransition).count
        if !e.outliers.isEmpty { parts.append("\(e.outliers.count) uneven spot\(e.outliers.count == 1 ? "" : "s")" + (thumb > 0 ? ", \(thumb) of them at the thumb (red)" : " (orange)")) }
        if game.wrongCount > 0 { parts.append("\(game.wrongCount) wrong\(game.wrongCount == 1 ? " note" : " notes")") }
        if let a = game.articulationCheck {
            if a.legatoTotal > 0 { parts.append("Legato \(a.legatoOK)/\(a.legatoTotal) connected") }
            if a.staccatoTotal > 0 {
                var text = "Staccato \(a.staccatoOK)/\(a.staccatoTotal) short"
                if let f = a.meanStaccatoFraction { text += " (avg. \(TrainingFormat.percent(f)) of the beat)" }
                parts.append(text)
            }
        }
        return parts.joined(separator: " · ")
    }

    private var controls: some View {
        HStack(spacing: Theme.Space.m) {
            switch game.phase {
            case .ready:
                Button { game.play() } label: { Label("Start at \(Int(game.tempo)) bpm", systemImage: "metronome").frame(minWidth: 150) }
                    .buttonStyle(.twPrimary).keyboardShortcut(.defaultAction)
            case .evaluated:
                Button { game.play() } label: { Label("Again", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.twSecondary)
                    .keyboardShortcut("r", modifiers: [])
                if game.canClimb {
                    Button { game.climb() } label: { Label("Faster: \(Int(game.ladder[game.rung + 1])) bpm", systemImage: "arrow.up") }
                        .buttonStyle(.twPrimary).keyboardShortcut(.defaultAction)
                    Button("Done") { game.finishSession() }
                        .buttonStyle(.twSecondary)
                } else {
                    Button("Done") { game.finishSession() }
                        .buttonStyle(.twPrimary).keyboardShortcut(.defaultAction)
                }
            default:
                EmptyView()
            }
        }
        .buttonStyle(.twSecondary)
        .controlSize(.large)
    }
}

/// Ring display of uniformity (0–100%).
struct EvennessGauge: View {
    var value: Double

    var body: some View {
        let v = min(1, max(0, value))
        let tint = v >= 0.85 ? Theme.correct : v >= 0.6 ? Theme.warm : Theme.wrong
        ZStack {
            Circle().stroke(Theme.Palette.fill, lineWidth: 8)
            Circle().trim(from: 0, to: v).stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(Int((v * 100).rounded()))").font(Theme.Typo.number(size: 22))
                Text("%").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Evenness \(Int((v * 100).rounded())) percent")
    }
}
