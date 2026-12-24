import Foundation
import Learning
import Recognition

/// A real strike cut out of a diagnostic recording.
public struct StrikeClip: Sendable {
    public var midi: Int
    /// Origin, for example, "Test 4 · deep-level · Step 3".
    public var source: String
    public var samples: [Float]
    public var sampleRate: Double
    /// Location of the strike in the clip (seconds from the start of the clip).
    public var onsetOffset: Double
    /// Level just before the strike minus peak (dB): How strong does the previous sound still sound?
    public var preMinusPeakDB: Float
}

/// Builds out real strike test sequences for "All Cs down/up" with quick wrong keys.
///
/// Why mixed artificially? There is no suitable recording of deliberate wrong keys in quick succession; the
/// diagnostic recordings, however, contain almost every key on its own, struck cleanly and with a known
/// strike time. Excerpts [strike − 0.05 s; strike + 1.2 s] (briefly faded in and out, never beyond the next
/// strike of the recording) are added with overlap – so the previous notes ring on as in fast playing. Below
/// them lies continuous room noise from a quiet part of the recordings, so that the level threshold of the
/// tracker works with the real noise floor as in the app.
public enum ScenarioBuilder {
    public static let pre = 0.05
    public static let length = 1.2
    public static let fadeIn = 0.01
    public static let fadeOut = 0.05

    /// Excerpts of all recognized single-note strikes of a recording.
    public static func clips(label: String, sequence: String, audio: MonoAudio, strikes: [Strike], allOnsets: [Double],
                             pg: Posteriorgram) -> [StrikeClip] {
        var out: [StrikeClip] = []
        let sr = audio.sampleRate
        for s in strikes where s.recognized {
            let start = s.time - pre
            let nextOnset = allOnsets.filter { $0 > s.time + 0.08 }.min() ?? .infinity
            let end = min(s.time + length, nextOnset - 0.03, audio.duration)
            guard start >= 0, end - s.time >= 0.5 else { continue }
            let i0 = Int(start * sr), i1 = min(audio.samples.count, Int(end * sr))
            var x = Array(audio.samples[i0..<i1])
            shape(&x, sampleRate: sr)
            // History: Level 20–80 ms before the strike against the tip and after.
            let f = Int(((s.time - pg.startTime) * Posteriorgram.framesPerSecond).rounded())
            let before = (max(0, f - 7)...max(0, f - 2)).compactMap { $0 < pg.levelDB.count ? pg.levelDB[$0] : nil }.max() ?? -120
            out.append(StrikeClip(midi: s.midi, source: "\(label) · \(sequence) · step \(s.step)", samples: x, sampleRate: sr,
                                  onsetOffset: pre, preMinusPeakDB: before - s.peak))
        }
        return out
    }

    /// Briefly slide in and out (Raised Cosine), so that the cuts themselves do not make any noise.
    static func shape(_ x: inout [Float], sampleRate: Double) {
        let nIn = min(x.count, Int(fadeIn * sampleRate)), nOut = min(x.count, Int(fadeOut * sampleRate))
        for i in 0..<nIn { x[i] *= Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(nIn))) }
        for i in 0..<nOut { x[x.count - 1 - i] *= Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(nOut))) }
    }

    /// The quietest part (`seconds` long) of a recording as background noise.
    public static func quietestSegment(_ audio: MonoAudio, seconds: Double = 1.5) -> [Float] {
        let sr = audio.sampleRate
        let win = Int(0.05 * sr)
        let n = audio.samples.count / win
        guard n > 0 else { return [] }
        var levels = [Double](repeating: 0, count: n)
        for k in 0..<n {
            var e = 0.0
            for i in (k * win)..<((k + 1) * win) { e += Double(audio.samples[i] * audio.samples[i]) }
            levels[k] = e / Double(win)
        }
        let span = max(1, Int(seconds / 0.05))
        guard n > span else { return audio.samples }
        var best = (0, Double.infinity)
        for k in 0...(n - span) {
            // The loudest section counts: a single sound renders the window unusable.
            let m = levels[k..<(k + span)].max() ?? .infinity
            if m < best.1 { best = (k, m) }
        }
        return Array(audio.samples[(best.0 * win)..<((best.0 + span) * win)])
    }

    /// Room noise of any length: segments repeated, transitions over 50 ms blurred.
    static func bed(_ segment: [Float], count: Int, sampleRate: Double) -> [Float] {
        guard !segment.isEmpty else { return [Float](repeating: 0, count: count) }
        let xf = min(segment.count / 4, Int(0.05 * sampleRate))
        let hop = segment.count - xf
        var out = [Float](repeating: 0, count: count)
        var pos = 0
        while pos < count {
            for i in 0..<segment.count where pos + i < count {
                var g: Float = 1
                if i < xf { g = Float(i) / Float(max(1, xf)) }
                if i >= segment.count - xf { g = Float(segment.count - i) / Float(max(1, xf)) }
                // Preserving performance by overlaying (uncorrelated noise).
                out[pos + i] += segment[i] * sqrt(g)
            }
            pos += hop
        }
        return out
    }

    /// Mix clips: strike at the specified time each time.
    public static func mix(_ placements: [(clip: StrikeClip, time: Double)], noise: [Float], sampleRate: Double, tail: Double = 2.0) -> MonoAudio {
        let end = (placements.map { $0.time - $0.clip.onsetOffset + Double($0.clip.samples.count) / sampleRate }.max() ?? 0) + tail
        let count = Int(end * sampleRate)
        var out = bed(noise, count: count, sampleRate: sampleRate)
        for (clip, time) in placements {
            let i0 = Int(((time - clip.onsetOffset) * sampleRate).rounded())
            for (i, v) in clip.samples.enumerated() where i0 + i >= 0 && i0 + i < count { out[i0 + i] += v }
        }
        return MonoAudio(samples: out, sampleRate: sampleRate)
    }
}

/// A test sequence: audio, real strikes, task objectives.
public struct Scenario: Sendable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// Before each target C five wrong keys of the same octave (earlier versions, "All Cs downwards").
        case fiveWrong = "5 wrong per octave"
        /// Before every C, the white neighbor key above (D instead of C).
        case neighborD = "D instead of C"
        /// Before every C, press the white neighbor key below (B instead of C).
        case neighborB = "B instead of C"
        /// Control: only the Cs, played correctly.
        case control = "only the Cs (control)"
    }

    public enum Direction: String, Sendable, Codable, CaseIterable {
        case down = "downward"
        case up = "upward"
        public var targets: [Int] { self == .down ? [96, 84, 72, 60, 48, 36] : [36, 48, 60, 72, 84, 96] }
    }

    public var kind: Kind
    public var direction: Direction
    /// Distance of the strikes (five wrong) or wrong key → C (neighbor).
    public var gap: Double
    public var instance: Int
    public var audio: MonoAudio
    public var strikes: [Strike]
    public var expectWrong: [Bool]
    /// Octave (2...6) per strike: Group of incorrect keys in front of the target C of this octave.
    public var octave: [Int]
    public var sources: [String]
    public var targets: [Int] { direction.targets }

    public var name: String {
        "\(kind.rawValue), \(direction.rawValue), \(Fmt.num(gap, 2)) s, set \(instance + 1)"
    }
}

extension ScenarioBuilder {
    /// Incorrect octave keys, whose C is `c`: first the white keys (D E F G A B), then the black ones.
    /// `available` = keys for which there are excerpts.
    public static func wrongKeys(octaveOf c: Int, available: Set<Int>, count: Int = 5) -> [Int] {
        let order = [2, 4, 5, 7, 9, 11, 6, 3, 8, 10, 1]
        return Array(order.map { c + $0 }.filter { available.contains($0) }.prefix(count))
    }

    /// Build a test suite. `library`: excerpts per key (preferably first).
    public static func build(kind: Scenario.Kind, direction: Scenario.Direction, gap: Double, instance: Int,
                             library: [Int: [StrikeClip]], noise: [Float], sampleRate: Double,
                             afterFound: Double = 0.8, leadIn: Double = 2.0) -> Scenario? {
        let available = Set(library.keys)
        var placements: [(StrikeClip, Double)] = []
        var strikes: [Strike] = []
        var expectWrong: [Bool] = []
        var octave: [Int] = []
        var sources: [String] = []
        var t = leadIn
        func clip(_ midi: Int) -> StrikeClip? {
            guard let list = library[midi], !list.isEmpty else { return nil }
            return list[instance % list.count]
        }
        func place(_ midi: Int, wrong: Bool, oct: Int) -> Bool {
            guard let c = clip(midi) else { return false }
            placements.append((c, t))
            var s = Strike(midi: midi, time: t, step: strikes.count + 1)
            s.recognized = true
            strikes.append(s)
            expectWrong.append(wrong)
            octave.append(oct)
            sources.append(c.source)
            return true
        }
        for (i, c) in direction.targets.enumerated() {
            let oct = c / 12 - 1
            var wrong: [Int] = []
            switch kind {
            case .fiveWrong:
                // Downwards: before C6 … C2 the octave of the target (C7 comes first); upwards: before C2 …
                // C6.
                if c != 96 {
                    wrong = wrongKeys(octaveOf: c, available: available)
                    wrong = direction == .down ? wrong.sorted(by: >) : wrong.sorted()
                }
            case .neighborD: if available.contains(c + 2) { wrong = [c + 2] }
            case .neighborB: if available.contains(c - 1) { wrong = [c - 1] }
            case .control: break
            }
            if i > 0 { t += afterFound }
            for w in wrong {
                guard place(w, wrong: true, oct: oct) else { return nil }
                t += gap
            }
            guard place(c, wrong: false, oct: oct) else { return nil }
        }
        let audio = mix(placements.map { (clip: $0.0, time: $0.1) }, noise: noise, sampleRate: sampleRate)
        return Scenario(kind: kind, direction: direction, gap: gap, instance: instance, audio: audio, strikes: strikes,
                        expectWrong: expectWrong, octave: octave, sources: sources)
    }
}

/// Evaluating a test sequence as a lesson “Finding keys”.
public struct ScenarioResult: Sendable, Codable {
    public struct Group: Sendable, Codable {
        public var octave: Int
        /// Incorrect strikes in this group and including (≥ 1 error).
        public var wrongStrikes: Int
        public var counted: Int
        /// More than one error per incorrect strike (sum of the additional ones).
        public var extra: Int
        /// Incorrect strikes that counted as found target keys.
        public var falseFound: Int
        /// Target C of this group found.
        public var targetFound: Bool
        /// Stages of the uncounted false strikes.
        public var lost: [String]
    }

    public var name: String
    public var kind: String
    public var direction: String
    public var gap: Double
    public var instance: Int
    public var groups: [Group]
    /// Error without strike nearby.
    public var unassigned: Int
    public var found: Int
    public var targets: Int
    public var verdicts: [StrikeVerdict]
    /// Per strike (like `verdicts`): wrong key (true) or target (false). For the overall score.
    public var expectWrong: [Bool]
    public var filterMismatches: Int?
    public var progressMismatches: Int

    public static func evaluate(_ s: Scenario, run: ChainRun, judge: JudgeParameters, variant: LessonVariant) -> ScenarioResult {
        let step = FindKeysStep(title: "", instruction: "", targets: s.targets, ordered: true, anyOctave: false)
        let result = FindKeysLab.simulate(step: step, deliveries: run.deliveries, judge: judge, variant: variant, start: 0)
        // Strikes are spaced up to 0.15 s apart: events to the next strike (±75 ms).
        let (verdicts, unassigned) = StrikeClassifier.classify(strikes: s.strikes, expectWrong: s.expectWrong, result: result,
                                                               eventWindow: 0.075, wrongWindow: 0.075)
        var groups: [Group] = []
        for oct in Array(Set(s.octave)).sorted() {
            let idx = s.octave.indices.filter { s.octave[$0] == oct }
            let wrong = idx.filter { s.expectWrong[$0] }
            let target = idx.first { !s.expectWrong[$0] }
            groups.append(Group(octave: oct, wrongStrikes: wrong.count,
                                counted: wrong.filter { verdicts[$0].committed > 0 }.count,
                                extra: wrong.reduce(0) { $0 + max(0, verdicts[$1].committed - 1) }
                                    + (target.map { verdicts[$0].committed } ?? 0),
                                falseFound: wrong.filter { verdicts[$0].stage == .falseFound }.count,
                                targetFound: target.map { verdicts[$0].stage == .counted } ?? false,
                                lost: wrong.filter { verdicts[$0].committed == 0 }.map { "\(verdicts[$0].name) \(verdicts[$0].stage.short)" }))
        }
        return ScenarioResult(name: s.name, kind: s.kind.rawValue, direction: s.direction.rawValue, gap: s.gap, instance: s.instance,
                              groups: groups, unassigned: unassigned.count, found: result.found.count, targets: s.targets.count,
                              verdicts: verdicts, expectWrong: s.expectWrong, filterMismatches: result.filterMismatches, progressMismatches: result.progressMismatches)
    }
}
