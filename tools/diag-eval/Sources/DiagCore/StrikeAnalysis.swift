import Foundation
import Learning
import Recognition

/// A real strike (key, time on the recording axis).
public struct Strike: Sendable, Hashable, Codable {
    public var midi: Int
    public var time: Double
    /// Step (1-based) of the recording or position in the test sequence.
    public var step: Int
    /// Level increase (dB) and peak level (dBFS) at the strike; 0 = not measured (test sequence).
    public var rise: Float = 0
    public var peak: Float = 0
    /// Maximum onset activation of the key or a related key (octave, partials) at the strike.
    public var modelOnset: Float = 0
    /// The app has logged this strike as “recognized” (`guidedSteps[].recognized`).
    public var recognized = false

    public init(midi: Int, time: Double, step: Int) {
        self.midi = midi
        self.time = time
        self.step = step
    }
}

/// Finds the real strikes of a single-tone recording at your own pace.
///
/// Why not just `reference.json`? There, each step only shows the *recognized* strike (`recognized`, the
/// attack time of the counted event); skipped steps have no time at all, and repetitions within a step
/// (repetitions: twice C4 in 0.4 s) are missing. Real strikes can be detected independently of the level
/// detection: a strike raises it by 10–30 dB in a few milliseconds (Round 8, `--redetections`), and releasing
/// it lowers it. For a click on “Next” not to be counted as a strike, the model must see a tone on the key or
/// a related key (Octave, partials) (onset activation).
public enum StrikeFinder {
    public struct Settings: Sendable {
        /// Minimum level increase (dB): Peak of the frames 0...+2 above the performance medium of the frames
        /// -7...-3.
        public var minRise: Float = 6
        /// Minimum distance of two strikes (frames).
        public var minGapFrames = 10
        /// Minimum onset and note activation of a related key (frames -3...+6 or 0...+10), level 150 ms later
        /// at most 20 dB below the peak, peak at least -55 dBFS.
        ///
        /// Based on the 172 strikes that the app itself detected (5% quantile: onset 0.73, note activation
        /// 0.54, decay after 150 ms −9.5 dB, peak −47 dBFS): All but one meet this criterion. Of the 194
        /// level increases without any tracker event, 5 remain – the others are clicks (level returns to the
        /// baseline after 100 ms, no sound in the model) or fluctuations in noise (peak below −60 dBFS).
        public var minModelOnset: Float = 0.3
        public var minModelNote: Float = 0.3
        public var maxDecay150: Float = -20
        public var minPeak: Float = -55
        public init() {}
    }

    /// Related keys: the same, octaves, partials 3–6 – this is how the model reports a strike.
    public static func related(_ midi: Int) -> [Int] {
        [0, 12, -12, 24, -24, 19, 28, 31].map { midi + $0 }.filter { $0 >= Posteriorgram.lowestMIDI && $0 < Posteriorgram.lowestMIDI + 88 }
    }

    /// Level increases: (Frame of the increase, increase dB, peak dBFS).
    public static func levelOnsets(_ pg: Posteriorgram, settings: Settings = .init()) -> [(frame: Int, rise: Float, peak: Float)] {
        let n = min(pg.levelDB.count, pg.frameCount)
        guard n > 12 else { return [] }
        let level = Array(pg.levelDB.prefix(n))
        var rise = [Float](repeating: 0, count: n)
        for f in 7..<(n - 2) {
            let before = level[(f - 7)...(f - 3)].map { pow(10, $0 / 10) }.reduce(0, +) / 5
            let after = level[f...(f + 2)].max() ?? -120
            rise[f] = after - 10 * log10(max(before, 1e-14))
        }
        var out: [(Int, Float, Float)] = []
        var f = 7
        while f < n - 2 {
            let r = rise[f]
            guard r >= settings.minRise else { f += 1; continue }
            let lo = max(7, f - 4), hi = min(n - 3, f + 4)
            // Local maximum (the first in case of a tie).
            if (lo...hi).contains(where: { rise[$0] > r || (rise[$0] == r && $0 < f) }) { f += 1; continue }
            // Ascent = first frame that reaches half of the ascent.
            let before = level[(f - 7)...(f - 3)].map { pow(10, $0 / 10) }.reduce(0, +) / 5
            let base = 10 * log10(max(before, 1e-14))
            let start = ((f - 2)...f).first { level[$0] - base >= 0.5 * r } ?? f
            let peak = level[f...min(n - 1, f + 4)].max() ?? level[f]
            if let last = out.last, start - last.0 < settings.minGapFrames {
                if r > last.1 { out[out.count - 1] = (start, r, peak) }
            } else {
                out.append((start, r, peak))
            }
            f += 1
        }
        return out
    }

    /// Characteristics of a level rise in a single-tone step.
    public struct Candidate: Sendable {
        public var strike: Strike
        /// Activate the highest note of a related key in frames 0…+10.
        public var modelNote: Float
        /// Level 150 ms or 300 ms after the strike minus peak (dB): A tone sounds, a click does not.
        public var decay150: Float
        public var decay300: Float
        /// Any note-an of the tracker within ±80 ms.
        public var trackerEvent: Bool
    }

    /// All level rises in single-note steps with features (for checking the strike search).
    public static func candidates(steps: [ReferenceFile.GuidedStep], run: ChainRun, settings: Settings = .init()) -> [Candidate] {
        let pg = run.posteriorgram
        let n = min(pg.levelDB.count, pg.frameCount)
        let ons = run.onEvents.map(\.event)
        var out: [Candidate] = []
        for (f, r, peak) in levelOnsets(pg, settings: settings) {
            let t = pg.time(ofFrame: f)
            guard let i = steps.lastIndex(where: { $0.shown - 0.05 <= t }), t < steps[i].left, steps[i].notes.count == 1 else { continue }
            let midi = steps[i].notes[0]
            let f0 = max(0, f - 3), f1 = min(pg.frameCount - 1, f + 6), f2 = min(pg.frameCount - 1, f + 10)
            var onset: Float = 0, note: Float = 0
            for k in related(midi) {
                let b = k - Posteriorgram.lowestMIDI
                for g in f0...f1 { onset = max(onset, pg.onset[g][b]) }
                for g in f...max(f, f2) { note = max(note, pg.note[g][b]) }
            }
            func after(_ seconds: Double) -> Float {
                let g = min(n - 1, f + Int(seconds * Posteriorgram.framesPerSecond))
                return pg.levelDB[g] - peak
            }
            var s = Strike(midi: midi, time: t, step: i + 1)
            s.rise = r
            s.peak = peak
            s.modelOnset = onset
            if let rec = steps[i].recognized, abs(rec - t) <= 0.08 { s.recognized = true }
            out.append(Candidate(strike: s, modelNote: note, decay150: after(0.15), decay300: after(0.3),
                                 trackerEvent: ons.contains { abs($0.time - t) <= 0.08 }))
        }
        return out
    }

    /// Is the level increase a strike (sound in the model, sounds like)?
    public static func isStrike(_ c: Candidate, settings: Settings = .init()) -> Bool {
        c.strike.modelOnset >= settings.minModelOnset && c.modelNote >= settings.minModelNote && c.decay150 >= settings.maxDecay150
            && c.strike.peak >= settings.minPeak
    }

    /// Strikes in the single-tone steps (each step the displayed key).
    public static func strikes(steps: [ReferenceFile.GuidedStep], run: ChainRun, settings: Settings = .init()) -> (strikes: [Strike], noise: Int) {
        let all = candidates(steps: steps, run: run, settings: settings)
        let good = all.filter { isStrike($0, settings: settings) }
        return (good.map(\.strike), all.count - good.count)
    }
}

/// Where was a strike lost? stages as in the task statement.
public enum LossStage: String, Sendable, Hashable, Codable, CaseIterable {
    /// Exactly one error identified (or in the test sequence: target found).
    case counted = "counted"
    /// (a) No note-in from the tracker within ±80 ms.
    case noEvent = "a: no tracker event"
    /// (b) Only partials/uncertain events.
    case tentativeOnly = "b: only partial/uncertain"
    /// (c) Filter: Confidence below the threshold.
    case lowConfidence = "c: confidence too low"
    /// (d) Filter: explained through other tones.
    case explained = "d: explained"
    /// (e) Counting (`FindKeysProgress`) has discarded the message.
    case progress = "e: counting rejected"
    /// (f) Counted as a found target key - a false "correct".
    case falseFound = "f: counted as found"
    /// (g) Only with sound templates: the simple filter would have counted; after the verdict of the
    /// matching, the report was dropped.
    case verdict = "g: not counted after the verdict"

    public var short: String { String(rawValue.prefix(1)) }
}

/// Result of a strike in the lesson simulation.
public struct StrikeVerdict: Sendable, Codable {
    public var strike: Strike
    public var name: String
    /// Fixed errors associated with this strike.
    public var committed: Int
    public var stage: LossStage
    /// Explanation of the stages (rule, confidence ...).
    public var detail: String
    /// Strongest non-provisional event (key, confidence, sustain), if there is one.
    public var bestMidi: Int?
    public var bestConfidence: Float?
    public var bestSustain: Float?
    /// Rule at stage d.
    public var rule: ExplainRule?
    /// Justification of the counting at stage e.
    public var progressReason: String?
    /// Only with sound templates: verdict of the matching for this strike (key, similarity/distance,
    /// classification).
    public var template: String?
    /// Only with sound templates: what the simple filter wanted to count for this strike.
    public var plain: String?

    /// Details with judgment and simple filter (for the lists of error cases).
    public var fullDetail: String {
        ([detail] + [template, plain.map { "plain: " + $0 }].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Assigns events and errors to the actual strikes and determines the stage for each strike.
public enum StrikeClassifier {
    /// Next strike within `window` (seconds).
    static func nearest(_ t: Double, in strikes: [Strike], window: Double) -> Int? {
        var best: (Int, Double)?
        for (i, s) in strikes.enumerated() {
            let d = abs(s.time - t)
            if d <= window, best == nil || d < best!.1 { best = (i, d) }
        }
        return best?.0
    }

    /// `expectWrong[i]`: Should strike i count as an error (wrong key) or as found (target)?
    public static func classify(strikes: [Strike], expectWrong: [Bool], result: FindKeysLab.Result,
                                eventWindow: Double = 0.08, wrongWindow: Double = 0.1) -> (verdicts: [StrikeVerdict], unassigned: [ProgressLab.WrongNote]) {
        var committedBy = [Int](repeating: 0, count: strikes.count)
        var unassigned: [ProgressLab.WrongNote] = []
        for w in result.committed {
            if let i = nearest(w.time, in: strikes, window: wrongWindow) { committedBy[i] += 1 } else { unassigned.append(w) }
        }
        var entries = [[FindKeysLab.TraceEntry]](repeating: [], count: strikes.count)
        for e in result.trace {
            if let i = nearest(e.event.time, in: strikes, window: eventWindow) { entries[i].append(e) }
        }
        var foundBy = [Int](repeating: 0, count: strikes.count)
        for f in result.found {
            if let i = nearest(f.time, in: strikes, window: wrongWindow) { foundBy[i] += 1 }
        }
        var verdicts: [StrikeVerdict] = []
        for (i, s) in strikes.enumerated() {
            let evs = entries[i]
            let solid = evs.filter { !$0.event.isTentative }
            let best = solid.max { $0.event.confidence < $1.event.confidence }
            var v = StrikeVerdict(strike: s, name: PitchLabel.name(s.midi), committed: committedBy[i], stage: .counted, detail: "",
                                  bestMidi: best?.event.midi, bestConfidence: best?.event.confidence, bestSustain: best?.event.sustain)
            if result.variant.usesVerdicts {
                v.template = result.verdictText(near: s.time, window: eventWindow) ?? "no verdict"
                let wanted = evs.compactMap(\.plain)
                v.plain = wanted.isEmpty ? "nothing" : wanted.joined(separator: "; ")
            }
            if !expectWrong[i] {
                // Target attack: found? Otherwise the same step-by-step logic (why not found).
                if foundBy[i] > 0 { v.stage = .counted; v.detail = "found"; verdicts.append(v); continue }
            } else if committedBy[i] > 0 {
                v.stage = .counted
                v.detail = committedBy[i] > 1 ? "\(committedBy[i]) mistakes" : ""
                verdicts.append(v)
                continue
            } else if foundBy[i] > 0 {
                let f = evs.first { if case .found = $0.outcome { return true } else { return false } }
                v.stage = .falseFound
                v.detail = f.map { "\(PitchLabel.name($0.event.midi)) \(Fmt.num($0.event.confidence, 2)) → \($0.decision.reason.label)" } ?? "found"
                verdicts.append(v)
                continue
            }
            // Not counted: lowest stage reached.
            if let e = evs.first(where: { $0.outcome != nil && $0.outcome != .held }) , let o = e.outcome {
                v.stage = .progress
                switch o {
                case .ignored(let r): v.progressReason = r.rawValue
                case .complete: v.progressReason = "Task already complete"
                case .found(let idx):
                    v.progressReason = "found (target \(idx + 1))"
                    if expectWrong[i] { v.stage = .falseFound }
                case .held: break
                }
                v.detail = "\(PitchLabel.name(e.event.midi)) \(Fmt.num(e.event.confidence, 2)): \(v.progressReason ?? "")"
            } else if let e = evs.first(where: { $0.outcome == .held }) {
                v.stage = .progress
                let cancelled = result.cancelled.contains { $0.midi == e.decision.counted && $0.time == e.event.time }
                v.progressReason = cancelled ? "cancelled (target in the same strike)" : "held back, not committed"
                v.detail = "\(PitchLabel.name(e.event.midi)): \(v.progressReason!)"
            } else if let e = evs.first(where: { if case .withheld = $0.decision.reason { return true } else { return false } }) {
                v.stage = .verdict
                v.detail = "\(PitchLabel.name(e.event.midi)) \(Fmt.num(e.event.confidence, 2)): \(e.decision.reason.label)"
            } else if let e = evs.filter({ if case .explained = $0.decision.reason { return true } else { return false } })
                        .max(by: { $0.event.confidence < $1.event.confidence }), case .explained(let rule, let by) = e.decision.reason {
                v.stage = .explained
                v.rule = rule
                v.detail = "\(PitchLabel.name(e.event.midi)) \(Fmt.num(e.event.confidence, 2)): \(rule.label) \(PitchLabel.name(by))"
            } else if let e = evs.first(where: { if case .expected = $0.decision.reason { return true } else { return false } }) {
                // Counted by the filter as expected, but the counting did not consider it found.
                v.stage = expectWrong[i] ? .falseFound : .progress
                v.detail = "\(PitchLabel.name(e.event.midi)) \(e.decision.reason.label)"
            } else if let b = best {
                v.stage = .lowConfidence
                v.detail = "best \(PitchLabel.name(b.event.midi)) conf. \(Fmt.num(b.event.confidence, 2)), sustain \(Fmt.num(b.event.sustain, 2))"
            } else if !evs.isEmpty {
                v.stage = .tentativeOnly
                let top = evs.max { $0.event.confidence < $1.event.confidence }!
                v.detail = "\(evs.count) events, strongest \(PitchLabel.name(top.event.midi)) \(Fmt.num(top.event.confidence, 2)) (\(top.decision.reason.label), sustain \(Fmt.num(top.event.sustain, 2)))"
            } else {
                v.stage = .noEvent
                v.detail = "level +\(Fmt.num(s.rise, 0)) dB, model onset \(Fmt.num(s.modelOnset, 2))"
            }
            verdicts.append(v)
        }
        return (verdicts, unassigned)
    }
}

/// "Every strike is wrong": A single-tone recording is used as a lesson with a target that is never hit. Then
/// every real strike should result in exactly one error.
public enum WrongStrikeAnalysis {
    public struct SequenceResult: Sendable, Codable {
        public var export: String
        public var sequence: String
        public var target: Int
        public var verdicts: [StrikeVerdict]
        /// Errors without a real strike nearby (doubles, release, noise).
        public var unassigned: Int
        /// Level increases without sound in the model (clicks, sounds) - not included.
        public var noiseOnsets: Int
        public var filterMismatches: Int?
        public var progressMismatches: Int
    }

    /// Target that is never played in this recording and that cannot be represented by any played sound: ≥ C4
    /// (including octaves and partials formed by `mapToExpected`), no partial and no octave of a played
    /// sound, preferably not directly “wrong”.
    public static func neverPlayedTarget(played: Set<Int>, judge: JudgeParameters) -> Int {
        let intervals: Set<Int> = [0, 12, -12, 24, -24, 19, -19, 28, 31, 34, 36]
        for distance in [3, 2, 1] {
            for t in stride(from: 96, through: 60, by: -1) {
                let clash = played.contains { p in intervals.contains(t - p) || abs(t - p) < distance }
                let mapped = (36...96).contains { m in played.contains(m) && judge.mapToExpected(m, expected: [t]) != nil }
                if !clash && !mapped { return t }
            }
        }
        return 95
    }

    public static func analyze(export: String, sequence: String, steps: [ReferenceFile.GuidedStep], run: ChainRun,
                               judge: JudgeParameters, variant: LessonVariant, strikes: [Strike], noiseOnsets: Int) -> SequenceResult {
        let played = Set(steps.flatMap(\.notes))
        let target = neverPlayedTarget(played: played, judge: variant.judge(from: judge))
        // The same goal many times: If a strike is counted as found incorrectly (stage f), the task continues
        // instead of being completed – otherwise all subsequent strikes would be lost.
        let step = FindKeysStep(title: "", instruction: "", targets: Array(repeating: target, count: strikes.count + 20),
                                ordered: true, anyOctave: false)
        let start = steps.first { !$0.notes.isEmpty }?.shown ?? 0
        let result = FindKeysLab.simulate(step: step, deliveries: run.deliveries, judge: judge, variant: variant, start: start)
        let (verdicts, unassigned) = StrikeClassifier.classify(strikes: strikes, expectWrong: strikes.map { _ in true }, result: result)
        return SequenceResult(export: export, sequence: sequence, target: target, verdicts: verdicts, unassigned: unassigned.count,
                              noiseOnsets: noiseOnsets, filterMismatches: result.filterMismatches,
                              progressMismatches: result.progressMismatches)
    }
}
