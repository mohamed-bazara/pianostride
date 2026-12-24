import Foundation
import Learning
import Recognition

// Benchmark: condenses the analysis of wrong keys (`diag-mistakes`) into ONE number – the goal “99.9% key
// recognition” as a weighted average of five metrics.

/// Weights of the five key indicators (sum 1).
///
/// Reasoning: mistakes that mislead the learner weigh most – a wrong key counts as “found” (c), or correct
/// playing gets a “wrong” (b). Whoever plays correctly must also be able to move on (a), otherwise the lesson
/// is unusable; this is the most common case and therefore gets the largest weight. A missed wrong key (d) is
/// annoying but misleads less: the task simply keeps waiting for the correct key. Noises (e) are rarer in a
/// lesson than strikes, hence the smallest weight – a green target caused by typing on the Mac still counts
/// fully as an error of this metric.
public enum BenchmarkWeights {
    /// a) Played correctly → Target found.
    public static let correctFound = 0.30
    /// b) Played correctly → no wrong “wrong”.
    public static let correctNotWrong = 0.25
    /// c) wrong keys → not counted as "found".
    public static let mistakeNotFound = 0.20
    /// d) wrong keys → counted as “wrong”.
    public static let mistakeCounted = 0.15
    /// e) Sounds → neither "found" nor “wrong”.
    public static let noiseSilent = 0.10
    /// User's goal for the weighted average.
    public static let goal = 0.999
}

/// Beginner rating (for the first months of learning): the same five metrics, weighted according to
/// how important they are for someone with 0–12 months of piano experience, and only with cases that occur
/// during this period.
///
/// - Weights: correct playing must move on (a) and must not get a “wrong” (b) – both happen with every note
///   and are discouraging at once if they fail. A wrong key must never count as correct (c), otherwise it is
///   learned the wrong way. A missed wrong key (d) lets nothing through: the task keeps waiting for the
///   correct key, only the number of mistakes is off. Noises (e) count least: practicing happens in a quiet
///   room.
/// - d and c only at beginner tempo: “Every strike is wrong” and test sequences with at least `minimumGap`
///   between the wrong strikes (0.4 s ≈ an eighth note at 75 bpm). 0.15 and 0.25 s (a sixteenth note at
///   100–200 bpm) is played by no one in the first 12 months.
/// - e without recordings with speaking and coughing (`speechRecordings`): nobody talks while
///   practicing.
public enum BeginnerWeights {
    public static let weights = BenchmarkScore.Weights(a: 0.30, b: 0.30, c: 0.25, d: 0.10, e: 0.05)
    public static let minimumGap = 0.4
    /// Recordings that contain speech or coughing ("Export · Sequence").
    public static let speechRecordings: Set<String> = ["Test 7 · noises"]
}

/// A run through the strict sound test: a sound recording as a lesson on "finding keys" with exactly one
/// goal. No one played—neither "found" nor “wrong” may appear.
public struct NoiseRun: Sendable, Codable {
    /// Event that incorrectly marked the target as green.
    public struct Trigger: Sendable, Codable {
        public var time: Double
        public var midi: Int
        public var confidence: Float
        public var activation: Float
        public var sustain: Float
        /// "partial from ...", "uncertain" or "–".
        public var mark: String
        /// Reason for the filter (e.g., "counted as C3").
        public var reason: String
        /// Only with sound templates: Judgment of the comparison to this event.
        public var template: String?
    }

    public var recording: String
    public var target: Int
    public var anyOctave: Bool
    public var found: Trigger?
    public var wrong: [ProgressLab.WrongNote]
}

/// Strict noise test (license plate e).
///
/// Background (Test 6): Typing on the Mac keyboard made the expected C3 green. Expected keys require little
/// evidence in the filter (0.3); however, the previous test took a single target that does not match any
/// sound and therefore reported "0". Here, each of the 61 keys is used as a target once, along with each of
/// the 12 tone classes with "every octave counts" – this makes it clear which targets a sound can meet.
public enum NoiseCheck {
    /// Keys of the keyboard (PSR-F52).
    public static let keys = 36...96

    public static func run(recording: String, deliveries: [Delivery], judge: JudgeParameters, variant: LessonVariant,
                           start: Double) -> (runs: [NoiseRun], filterMismatches: Int?, progressMismatches: Int) {
        var runs: [NoiseRun] = []
        var fm: Int? = variant.filterMatchesApp ? 0 : nil
        var pm = 0
        // Fixed notes: each key; "every octave counts": each pitch class once (key in the octave from C4).
        let cases = keys.map { ($0, false) } + (0..<12).map { (60 + $0, true) }
        for (target, anyOctave) in cases {
            let step = FindKeysStep(title: "", instruction: "", targets: [target], ordered: true, anyOctave: anyOctave)
            let r = FindKeysLab.simulate(step: step, deliveries: deliveries, judge: judge, variant: variant, start: start)
            if let f = r.filterMismatches { fm = (fm ?? 0) + f }
            pm += r.progressMismatches
            var trigger: NoiseRun.Trigger?
            if let entry = r.trace.first(where: { if case .found = $0.outcome { return true } else { return false } }) {
                let e = entry.event
                trigger = NoiseRun.Trigger(time: e.time, midi: e.midi, confidence: e.confidence, activation: e.activation,
                                           sustain: e.sustain,
                                           mark: e.ghostOf.map { "Partial of \(PitchLabel.name($0))" } ?? (e.uncertain ? "uncertain" : "–"),
                                           reason: (entry.fromVerdict ? "from the verdict: " : "") + entry.decision.reason.label,
                                           template: r.variant.usesVerdicts ? r.verdictText(near: e.time) ?? "no verdict" : nil)
            }
            runs.append(NoiseRun(recording: recording, target: target, anyOctave: anyOctave, found: trigger, wrong: r.committed))
        }
        return (runs, fm, pm)
    }
}

/// Overall evaluation of a variant: five indicators (proportion 0...1 with a counting basis) and their
/// weighted average.
public struct BenchmarkScore: Sendable, Codable {
    public struct Metric: Sendable, Codable {
        /// Letter a–e.
        public var id: String
        public var title: String
        public var weight: Double
        /// Counter and counting basis, as mentioned in the report (e.g., "2 incorrect '“wrong”' for 522
        /// targets").
        public var count: Int
        public var basis: Int
        /// What `count` counts.
        public var countLabel: String
        /// true: `count` are errors (value = 1 - count/base); false: `count` are hits.
        public var countsErrors: Bool

        /// Share 0…1; nil if there was nothing to count (metric not measurable).
        public var value: Double? {
            guard basis > 0 else { return nil }
            let share = Double(count) / Double(basis)
            return countsErrors ? max(0, 1 - share) : min(1, share)
        }
    }

    /// Identifier d) depending on the location of the wrong strike.
    public struct Register: Sendable, Codable {
        public var name: String
        public var counted: Int
        public var strikes: Int
    }

    public static let registers: [(String, ClosedRange<Int>)] = [("C2–B2", 36...47), ("C3–B3", 48...59), ("C4–B4", 60...71),
                                                                 ("C5–B5", 72...83), ("C6–C7", 84...96)]

    /// Weights of the five key indicators (sum 1).
    public struct Weights: Sendable, Codable, Hashable {
        public var a, b, c, d, e: Double
        public init(a: Double, b: Double, c: Double, d: Double, e: Double) {
            self.a = a; self.b = b; self.c = c; self.d = d; self.e = e
        }
        public static let standard = Weights(a: BenchmarkWeights.correctFound, b: BenchmarkWeights.correctNotWrong,
                                             c: BenchmarkWeights.mistakeNotFound, d: BenchmarkWeights.mistakeCounted,
                                             e: BenchmarkWeights.noiseSilent)
    }

    public var metrics: [Metric]
    public var registers: [Register]
    /// Runs of the noise test (recordings × 73 targets).
    public var noiseRuns: Int

    /// Weighted average. Non-measurable indicators (counting basis 0, e.g., no sound recording) are excluded;
    /// the remaining weights are normalized to 1.
    public var total: Double? {
        let measured = metrics.compactMap { m in m.value.map { ($0, m.weight) } }
        let weight = measured.reduce(0) { $0 + $1.1 }
        guard weight > 0 else { return nil }
        return measured.reduce(0) { $0 + $1.0 * $1.1 } / weight
    }

    public var unmeasured: [Metric] { metrics.filter { $0.value == nil } }

    /// - Parameters:
    ///   - regression: correct playing of all exports as a lesson (fixed keys and "every octave counts").
    ///   - wrongStrikes: (1) "Every strike is wrong".
    ///   - scenarios: (2) mixed test sequences; only the wrong strikes of the sequences with wrong keys
    ///     count.
    ///   - noise: Runs of the strict noise test. Beginner rating (`BeginnerWeights`): Weights for 0–12
    ///     months, test sequences only from `minimumGap`, sounds without speaking.
    public static func computeBeginner(regression r: VariantReport.Regression, wrongStrikes: [WrongStrikeAnalysis.SequenceResult],
                                       scenarios: [ScenarioResult], noise: [NoiseRun]) -> BenchmarkScore {
        compute(regression: r, wrongStrikes: wrongStrikes,
                scenarios: scenarios.filter { $0.gap >= BeginnerWeights.minimumGap - 1e-9 },
                noise: noise.filter { !BeginnerWeights.speechRecordings.contains($0.recording) },
                weights: BeginnerWeights.weights)
    }

    public static func compute(regression r: VariantReport.Regression, wrongStrikes: [WrongStrikeAnalysis.SequenceResult],
                               scenarios: [ScenarioResult], noise: [NoiseRun], weights w: Weights = .standard) -> BenchmarkScore {
        // Incorrect strikes from (1) and (2).
        var wrong = wrongStrikes.flatMap(\.verdicts)
        for s in scenarios where s.kind != Scenario.Kind.control.rawValue {
            wrong += zip(s.verdicts, s.expectWrong).filter(\.1).map(\.0)
        }
        let counted = wrong.filter { $0.committed > 0 }.count
        let falseFound = wrong.filter { $0.stage == .falseFound }.count
        let noiseFound = noise.filter { $0.found != nil }.count
        let noiseWrong = noise.filter { !$0.wrong.isEmpty }.count
        let metrics = [
            Metric(id: "a", title: "Played correctly → found", weight: w.a,
                   count: r.fixedFound + r.anyOctaveFound, basis: 2 * r.targets, countLabel: "targets found", countsErrors: false),
            Metric(id: "b", title: "Played correctly → no false “missed”", weight: w.b,
                   count: r.fixedWrong + r.anyOctaveWrong, basis: 2 * r.targets, countLabel: "false “missed” per targets", countsErrors: true),
            Metric(id: "c", title: "Wrong key → not counted as “found”", weight: w.c,
                   count: falseFound, basis: wrong.count, countLabel: "falsely found per wrong strikes", countsErrors: true),
            Metric(id: "d", title: "Wrong key → counted as “missed”", weight: w.d,
                   count: counted, basis: wrong.count, countLabel: "wrong strikes counted", countsErrors: false),
            // Two checks per run: no false “found”, no “wrong”.
            Metric(id: "e", title: "Noises → nothing", weight: w.e,
                   count: noiseFound + noiseWrong, basis: 2 * noise.count,
                   countLabel: "runs with “found” (\(noiseFound)) + runs with “missed” (\(noiseWrong)) per 2 × \(noise.count) runs",
                   countsErrors: true),
        ]
        let registers = Self.registers.map { name, range in
            let x = wrong.filter { range.contains($0.strike.midi) }
            return Register(name: name, counted: x.filter { $0.committed > 0 }.count, strikes: x.count)
        }
        return BenchmarkScore(metrics: metrics, registers: registers, noiseRuns: noise.count)
    }
}

/// Display of the overall evaluation (Markdown report and summary for stderr).
public enum BenchmarkMarkdown {
    /// Percentage with four decimal places (0.9990 = target).
    static func share(_ x: Double?) -> String { x.map { Fmt.num($0, 4) } ?? "not measurable" }

    static func basis(_ m: BenchmarkScore.Metric) -> String {
        m.id == "e" ? "\(m.count)/\(m.basis) · \(m.countLabel)" : "\(m.count)/\(m.basis) \(m.countLabel)"
    }

    static func check(_ v: VariantReport) -> String {
        (v.filterMismatches.map { $0 == 0 ? "✓" : "Filter \($0)" } ?? "–") + (v.progressMismatches == 0 ? " ✓" : " counting \(v.progressMismatches)")
    }

    public static func section(_ r: MistakesReport) -> [String] {
        var out = ["## Overall Score", ""]
        out.append("One number for the goal “\(Fmt.num(BenchmarkWeights.goal * 100, 1))% key recognition”: weighted average of five metrics "
            + "(share 0…1). a/b: correct playing of all single-note recordings as the lesson “Find Keys”, fixed keys and "
            + "“every octave counts” together · c/d: wrong strikes from (1) “Every strike is wrong” and (2) the mixed "
            + "test sequences · e: every noise recording as a lesson with one target each – all 61 keys fixed and all 12 pitch classes "
            + "with “every octave counts” (\(r.noiseRecordings.isEmpty ? "no noise recording" : r.noiseRecordings.joined(separator: "; "))).")
        out.append("")
        out += comparison(r)
        out += beginner(r)
        for v in r.variants {
            out.append("**\(v.variant.name): \(share(v.score.total))** (goal \(Fmt.num(BenchmarkWeights.goal, 4))) · check of the replicas: \(check(v))")
            out.append("")
            out.append(Fmt.header(["Metric", "Weight", "Share", "Counted from"]))
            for m in v.score.metrics {
                out.append(Fmt.row(["\(m.id)) \(m.title)", Fmt.num(m.weight, 2), share(m.value), basis(m)]))
            }
            out.append(Fmt.row(["**Weighted average**", Fmt.num(v.score.metrics.filter { $0.value != nil }.reduce(0) { $0 + $1.weight }, 2),
                                "**\(share(v.score.total))**", ""]))
            out.append("")
            if !v.score.unmeasured.isEmpty {
                out.append("> Not measurable (counted from 0, weight spread over the others): "
                    + v.score.unmeasured.map { "\($0.id)) \($0.title)" }.joined(separator: ", "))
                out.append("")
            }
            out.append("d) by range of the wrong strike: " + registers(v.score))
            out.append("")
        }
        return out
    }

    /// Overall rating of the main variants side by side: the app and each variant with sound templates.
    public static func comparison(_ r: MistakesReport) -> [String] {
        let vs = r.variants.enumerated().filter { $0.offset == 0 || $0.element.variant.usesVerdicts }.map(\.element)
        guard vs.count > 1, let first = vs.first else { return [] }
        var out = [Fmt.header(["Metric", "Weight"] + vs.map(\.variant.name))]
        for (i, m) in first.score.metrics.enumerated() {
            out.append(Fmt.row(["\(m.id)) \(m.title)", Fmt.num(m.weight, 2)]
                + vs.map { v in "\(share(v.score.metrics[i].value)) (\(v.score.metrics[i].count)/\(v.score.metrics[i].basis))" }))
        }
        for (i, reg) in first.score.registers.enumerated() {
            out.append(Fmt.row(["d) \(reg.name)", ""] + vs.map { v in
                let x = v.score.registers[i]
                return x.strikes > 0 ? "\(Fmt.num(Double(x.counted) / Double(x.strikes), 4)) (\(x.counted)/\(x.strikes))" : "–"
            }))
        }
        out.append(Fmt.row(["**Weighted average**", ""] + vs.map { "**\(share($0.score.total))**" }))
        out.append("")
        return out
    }

    /// Beginner rating of the main variants side by side (`BeginnerWeights`).
    public static func beginner(_ r: MistakesReport) -> [String] {
        let vs = r.variants.enumerated().filter { $0.offset == 0 || $0.element.variant.usesVerdicts }.map(\.element)
        guard let first = vs.first else { return [] }
        var out = ["### Beginner Score (0–12 months of experience)", ""]
        out.append("Weights a \(Fmt.num(BeginnerWeights.weights.a, 2)) · b \(Fmt.num(BeginnerWeights.weights.b, 2)) · c "
            + "\(Fmt.num(BeginnerWeights.weights.c, 2)) · d \(Fmt.num(BeginnerWeights.weights.d, 2)) · e \(Fmt.num(BeginnerWeights.weights.e, 2)); "
            + "c/d only “Every strike is wrong” and test sequences with a gap of at least \(Fmt.num(BeginnerWeights.minimumGap, 2)) s; e without recordings of "
            + "speech (\(BeginnerWeights.speechRecordings.sorted().joined(separator: ", "))). Reasoning: `BeginnerWeights` in Benchmark.swift.")
        out.append("")
        out.append(Fmt.header(["Metric", "Weight"] + vs.map(\.variant.name)))
        for (i, m) in first.beginnerScore.metrics.enumerated() {
            out.append(Fmt.row(["\(m.id)) \(m.title)", Fmt.num(m.weight, 2)]
                + vs.map { v in "\(share(v.beginnerScore.metrics[i].value)) (\(v.beginnerScore.metrics[i].count)/\(v.beginnerScore.metrics[i].basis))" }))
        }
        out.append(Fmt.row(["**Beginner score**", ""] + vs.map { "**\(share($0.beginnerScore.total))**" }))
        out.append("")
        return out
    }

    static func registers(_ s: BenchmarkScore) -> String {
        s.registers.map { "\($0.name) \($0.strikes > 0 ? Fmt.num(Double($0.counted) / Double($0.strikes), 4) : "–") (\($0.counted)/\($0.strikes))" }
            .joined(separator: " · ")
    }

    /// Summary for stderr (last lines of the run).
    public static func summary(_ r: MistakesReport) -> [String] {
        var out: [String] = []
        for v in r.variants {
            out.append("Overall score \(v.variant.name): \(share(v.score.total)) (goal \(Fmt.num(BenchmarkWeights.goal, 4))) · check \(check(v))")
            for m in v.score.metrics {
                out.append("  \(m.id)) \(m.title) [weight \(Fmt.num(m.weight, 2))]: \(share(m.value)) (\(basis(m)))")
            }
            out.append("  d) by range: " + registers(v.score))
        }
        let table = comparison(r)
        if !table.isEmpty { out += ["", "Overall scores side by side:"] + table.dropLast() }
        out += [""] + beginner(r).dropFirst(2).dropLast()
        return out
    }

    /// Section "Sounds as a Lesson" (details on identifier e) for a variant.
    public static func noise(_ v: VariantReport) -> [String] {
        guard !v.noiseRuns.isEmpty else { return [] }
        var out = ["## Noises as a Lesson (\(v.variant.name))", ""]
        out.append("Nobody is playing. Every recording runs \(NoiseCheck.keys.count) times with a fixed target (every key) and 12 times with "
            + "“every octave counts” (every pitch class). A run ends as soon as the target counts as found.")
        out.append("")
        out.append(Fmt.header(["Recording", "Targets", "Runs", "falsely found", "Runs with “missed”", "“missed” in total"]))
        var recordings: [String] = []
        for r in v.noiseRuns where !recordings.contains(r.recording) { recordings.append(r.recording) }
        for rec in recordings {
            for anyOctave in [false, true] {
                let runs = v.noiseRuns.filter { $0.recording == rec && $0.anyOctave == anyOctave }
                out.append(Fmt.row([rec, anyOctave ? "every octave counts" : "fixed key", "\(runs.count)", "\(runs.filter { $0.found != nil }.count)",
                                    "\(runs.filter { !$0.wrong.isEmpty }.count)", "\(runs.reduce(0) { $0 + $1.wrong.count })"]))
            }
        }
        out.append("")
        let found = v.noiseRuns.filter { $0.found != nil }
        if found.isEmpty {
            out.append("No target was falsely found.")
        } else {
            out.append("**Falsely found targets:**")
            out.append("")
            out.append(Fmt.header(["Recording", "Target", "Time", "Event", "Conf.", "Activation", "sustain", "Marking", "Filter"]))
            for r in found {
                guard let t = r.found else { continue }
                out.append(Fmt.row([r.recording, PitchLabel.name(r.target, withOctave: !r.anyOctave) + (r.anyOctave ? " (every octave)" : ""),
                                    Fmt.num(t.time, 2), PitchLabel.name(t.midi), Fmt.num(t.confidence, 2), Fmt.num(t.activation, 2),
                                    Fmt.num(t.sustain, 2), t.mark, t.reason + (t.template.map { " · " + $0 } ?? "")]))
            }
        }
        out.append("")
        // “wrong”: the same key appears at the same time in almost every run - summarize.
        for rec in recordings {
            var byKey: [String: (time: Double, midi: Int, runs: Int)] = [:]
            for r in v.noiseRuns where r.recording == rec {
                for w in r.wrong {
                    let key = "\(w.midi)@\(w.time)"
                    byKey[key] = (w.time, w.midi, (byKey[key]?.runs ?? 0) + 1)
                }
            }
            guard !byKey.isEmpty else { continue }
            let list = byKey.values.sorted { ($0.time, $0.midi) < ($1.time, $1.midi) }
            out.append("“missed” in \(rec): " + list.map { "\(PitchLabel.name($0.midi)) at \(Fmt.num($0.time, 2)) s (\($0.runs) runs)" }
                .joined(separator: " · "))
            out.append("")
        }
        return out
    }
}
