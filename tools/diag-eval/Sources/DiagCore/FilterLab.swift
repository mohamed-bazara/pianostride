import Foundation
import Recognition

/// One variant of the lesson scoring “Find the keys” (filter + counting), for the analysis of wrong keys.
///
/// The standard values are those of the app (version 5, stage 0). Everything else are suggestions that are
/// measured here before anyone takes them into the app.
public struct LessonVariant: Sendable, Hashable, Codable {
    public var name: String
    /// Minimum confidence in unexpected tones (app, stage 0: 0.7).
    public var unexpectedThreshold: Float = 0.7
    /// Second way for unexpected tones: Confidence ≥ `sustainedConfidence` *and* activation (`sustain`) ≥
    /// `sustainedMinimum`. nil = out (App).
    public var sustainedConfidence: Float?
    public var sustainedMinimum: Float = 0.5
    /// Allow uncertain events (sustain under `minSustain` of the tracker) as errors, from this confidence and
    /// at least `uncertainMinSustain`. nil = never (App).
    public var uncertainFrom: Float?
    public var uncertainMinSustain: Float = 0
    /// Tuning-sounding keys of the hearing display only explain overtones if they were heard reliably
    /// (note-on with confidence ≥ `unexpectedThreshold` in the last 1.5 s), as in `StepJudge`.
    public var credibleHeardOnly = false
    /// Low keys: unexpected notes below this key from `lowThreshold` on (nil = off).
    public var lowBelow: Int?
    public var lowThreshold: Float = 0.5
    /// Turn off partial display of lower notes (`bassHarmonicToleranceBelow`) in Find Keys.
    public var noPartialMapping = false
    /// Expected tones that are only overlapping of a much stronger wrong neighbor key
    /// (`JudgeParameters.isNeighborGhost`, as in `StepJudge`/`TempoJudge`) do not count.
    public var neighborGhost = false
    /// For "every octave counts" like version 6: no partial representation, deep target layers are
    /// considered sounding (`FindKeysProgress.partialSources`).
    public var anyOctaveSources = false
    /// Counting (`FindKeysProgress`).
    public var strikeWindow: Double = 0.12
    public var repeatWindow: Double = 1.0
    /// Evaluation with the real `VerifiedExpectationFilter` and the verdicts of the sound template comparison
    /// (`Delivery.verdicts`) instead of with the reconstruction `FilterLab`.
    public var usesVerdicts = false
    /// Differences from `VerifiedExpectationFilter.Verification` (nil = value of the filter).
    public var verdictSimilarity: Float?
    public var verdictMargin: Float?
    public var verdictTone: Float?
    public var weakExpectedEvidence: Float?
    public var strongExpectedEvidence: Float?
    public var verdictTimeout: Double?
    public var confidentTone: Float?
    public var relaxedSimilarity: Float?
    public var relaxedMargin: Float?
    public var relaxedTone: Float?
    public var immediateHitConfidence: Float?
    public var noiseUnexpectedConfidence: Float?
    public var verdictCluster: Double?
    /// 0 = Rule "compatibility" off.
    public var agreeingConfidence: Float?
    public var agreeingSimilarity: Float?
    /// 0 = Turn off the "clear tone of a foreign key" setting.
    public var foreignToneSimilarity: Float?
    public var foreignTone: Float?
    public var overlapWindow: Double?
    public var upgradesVerdict: Bool?
    public var keepsPlainMistake: Bool?
    /// Uncertain judgment under this similarity: no wrong keys, no weak hit (0 = out).
    public var lowSimilarityNoise: Float?
    /// wait for the second verdict (`secondVerdictGap`, 0 = off) and precursor (`precursorWindow`,
    /// 0 = off).
    public var secondVerdictGap: Double?
    public var precursorWindow: Double?
    /// Precursor only if the later strike is reported as stronger (`precursorNeedsStrongerFollower`).
    public var precursorNeedsStrongerFollower: Bool?
    /// Assign second verdict according to note-On (`secondVerdictByNoteOn`).
    public var secondVerdictByNoteOn: Bool?

    public init(name: String) { self.name = name }

    /// Version 6 with sound templates: the same thresholds and windows, evaluated by the
    /// `VerifiedExpectationFilter`.
    public static let appTemplates: LessonVariant = {
        var v = LessonVariant.app
        v.name = "App + sound templates"
        v.usesVerdicts = true
        return v
    }()

    /// Settings of the `VerifiedExpectationFilter` for this variant.
    public var verification: VerifiedExpectationFilter.Verification {
        var v = VerifiedExpectationFilter.Verification()
        if let x = verdictSimilarity { v.thresholds.similarity = x }
        if let x = verdictMargin { v.thresholds.margin = x }
        if let x = verdictTone { v.thresholds.tone = x }
        if let x = weakExpectedEvidence { v.weakExpectedEvidence = x }
        if let x = strongExpectedEvidence { v.strongExpectedEvidence = x }
        if let x = verdictTimeout { v.timeout = x }
        if let x = confidentTone { v.thresholds.confidentTone = x }
        if let x = relaxedSimilarity { v.thresholds.relaxedSimilarity = x >= 1 ? nil : x }
        if let x = relaxedMargin { v.thresholds.relaxedMargin = x }
        if let x = relaxedTone { v.thresholds.relaxedTone = x }
        if let x = immediateHitConfidence { v.immediateHitConfidence = x }
        if let x = noiseUnexpectedConfidence { v.noiseUnexpectedConfidence = x }
        if let x = verdictCluster { v.clusterWindow = x }
        if let x = agreeingConfidence { v.agreeingEventConfidence = x > 0 ? x : nil }
        if let x = agreeingSimilarity { v.agreeingSimilarity = x }
        if let x = foreignToneSimilarity { v.foreignToneSimilarity = x > 0 ? x : nil }
        if let x = foreignTone { v.foreignTone = x }
        if let x = overlapWindow { v.overlapWindow = x }
        if let x = upgradesVerdict { v.upgradesVerdict = x }
        if let x = keepsPlainMistake { v.keepsPlainMistake = x }
        if let x = lowSimilarityNoise { v.lowSimilarityNoise = x > 0 ? x : nil }
        if let x = secondVerdictGap { v.secondVerdictGap = x > 0 ? x : nil }
        if let x = precursorWindow { v.precursorWindow = x > 0 ? x : nil }
        if let x = precursorNeedsStrongerFollower { v.precursorNeedsStrongerFollower = x }
        if let x = secondVerdictByNoteOn { v.secondVerdictByNoteOn = x }
        return v
    }

    /// Version 6 of the app: second way for wrong keys, neighbor overlay, shorter windows.
    public static let app: LessonVariant = {
        var v = LessonVariant(name: "App (Version 6)")
        v.sustainedConfidence = 0.4
        v.sustainedMinimum = 0.6
        v.neighborGhost = true
        v.anyOctaveSources = true
        v.strikeWindow = 0.08
        v.repeatWindow = 0.5
        return v
    }()
    /// Version 5 of the app (for comparison).
    public static let version5 = LessonVariant(name: "App (Version 5)")

    /// Only values that the real `ExpectationFilter` also knows (`JudgeParameters`)? Then the emulation must
    /// provide the same thing for each event – `FindKeysLab` checks this on every run.
    public var filterMatchesApp: Bool {
        // The real filter always checks neighbor overlap (since version 6); the second way is known to it
        // through `JudgeParameters.sustainedUnexpectedConfidence`.
        neighborGhost && uncertainFrom == nil && !credibleHeardOnly && lowBelow == nil && !usesVerdicts
    }

    /// Short description of deviations from the app.
    public var changes: String {
        var parts: [String] = []
        let a = LessonVariant.version5
        if unexpectedThreshold != a.unexpectedThreshold { parts.append("unexpected from \(Fmt.num(unexpectedThreshold, 2))") }
        if let c = sustainedConfidence { parts.append("or conf. ≥ \(Fmt.num(c, 2)) and sustain ≥ \(Fmt.num(sustainedMinimum, 2))") }
        if let u = uncertainFrom {
            parts.append("uncertain as mistake from conf. \(Fmt.num(u, 2))" + (uncertainMinSustain > 0 ? ", sustain ≥ \(Fmt.num(uncertainMinSustain, 2))" : ""))
        }
        if credibleHeardOnly { parts.append("explain only plausibly sounding keys") }
        if let l = lowBelow { parts.append("below \(PitchLabel.name(l)) from \(Fmt.num(lowThreshold, 2))") }
        if noPartialMapping { parts.append("no partial mapping of low targets") }
        if neighborGhost { parts.append("crosstalk from neighbors doesn't count as target") }
        if strikeWindow != a.strikeWindow { parts.append("strikeWindow \(Fmt.num(strikeWindow, 2)) s") }
        if repeatWindow != a.repeatWindow { parts.append("repeatWindow \(Fmt.num(repeatWindow, 2)) s") }
        if usesVerdicts {
            let d = VerifiedExpectationFilter.Verification(), x = verification
            var text = "verdicts of the sound templates (VerifiedExpectationFilter)"
            if x.thresholds.similarity != d.thresholds.similarity || x.thresholds.margin != d.thresholds.margin {
                text += ", sicher ab \(Fmt.num(x.thresholds.similarity, 2))/\(Fmt.num(x.thresholds.margin, 2))"
            }
            if x.thresholds.tone != d.thresholds.tone { text += ", noise below \(Fmt.num(x.thresholds.tone, 2))" }
            if x.weakExpectedEvidence != d.weakExpectedEvidence { text += ", weak below \(Fmt.num(x.weakExpectedEvidence, 2))" }
            if x.strongExpectedEvidence != d.strongExpectedEvidence { text += ", stark ab \(Fmt.num(x.strongExpectedEvidence, 2))" }
            if x.timeout != d.timeout { text += ", waiting time \(Fmt.num(x.timeout, 2)) s" }
            if x.thresholds.confidentTone != d.thresholds.confidentTone { text += ", confident only with tone ≥ \(Fmt.num(x.thresholds.confidentTone, 2))" }
            if x.thresholds.relaxedSimilarity != d.thresholds.relaxedSimilarity || x.thresholds.relaxedMargin != d.thresholds.relaxedMargin
                || x.thresholds.relaxedTone != d.thresholds.relaxedTone {
                text += x.thresholds.relaxedSimilarity.map {
                    ", second stage \(Fmt.num($0, 2))/\(Fmt.num(x.thresholds.relaxedMargin, 2)) with tone ≥ \(Fmt.num(x.thresholds.relaxedTone, 2))"
                } ?? ", without second stage"
            }
            if x.immediateHitConfidence != d.immediateHitConfidence {
                text += ", found immediately from " + (x.immediateHitConfidence.map { Fmt.num($0, 2) } ?? "threshold for unexpected notes")
            }
            if x.clusterWindow != d.clusterWindow { text += ", one strike = \(Fmt.num(x.clusterWindow, 2)) s" }
            if x.agreeingEventConfidence != d.agreeingEventConfidence || x.agreeingSimilarity != d.agreeingSimilarity {
                text += x.agreeingEventConfidence.map {
                    ", agreement from conf. \(Fmt.num($0, 2)) and similarity \(Fmt.num(x.agreeingSimilarity, 2))"
                } ?? ", without agreement rule"
            }
            if x.noiseUnexpectedConfidence != d.noiseUnexpectedConfidence {
                text += ", wrong key for “noise” from " + (x.noiseUnexpectedConfidence.map { Fmt.num($0, 2) } ?? "threshold for unexpected notes")
            }
            if x.foreignToneSimilarity != d.foreignToneSimilarity || x.foreignTone != d.foreignTone {
                text += x.foreignToneSimilarity.map {
                    ", clear foreign tone from similarity \(Fmt.num($0, 2)) and tone \(Fmt.num(x.foreignTone, 2)) = wrong key"
                } ?? ", without rule for clear foreign tones"
            }
            if x.overlapWindow != d.overlapWindow { text += ", “noise” counts only as uncertain for \(Fmt.num(x.overlapWindow, 2)) s after a clear tone" }
            if x.upgradesVerdict != d.upgradesVerdict { text += x.upgradesVerdict ? ", better second verdict counts" : ", only the first verdict counts" }
            if x.keepsPlainMistake != d.keepsPlainMistake {
                text += x.keepsPlainMistake ? ", wrong key from Basic Pitch takes precedence" : ", key of the uncertain verdict takes precedence"
            }
            if x.lowSimilarityNoise != d.lowSimilarityNoise {
                text += x.lowSimilarityNoise.map { ", below similarity \(Fmt.num($0, 2)) no wrong key and no weak hit" }
                    ?? ", without rule for very low similarity"
            }
            if x.secondVerdictGap != d.secondVerdictGap {
                text += x.secondVerdictGap.map { ", uncertain verdict waits for the second one (report > \(Fmt.num($0, 2)) s later)" }
                    ?? ", without waiting for the second verdict"
            }
            if x.precursorWindow != d.precursorWindow {
                text += x.precursorWindow.map { ", precursor up to \(Fmt.num($0, 2)) s: the same wrong key counts at the later strike" }
                    ?? ", without precursor rule"
            }
            if x.precursorNeedsStrongerFollower != d.precursorNeedsStrongerFollower {
                text += x.precursorNeedsStrongerFollower ? ", precursor only if the later strike is reported more strongly" : ", every precursor counts"
            }
            if x.secondVerdictByNoteOn != d.secondVerdictByNoteOn {
                text += x.secondVerdictByNoteOn ? ", second verdict assigned by note-on" : ", second verdict only by strike time"
            }
            parts.append(text)
        }
        return parts.isEmpty ? "like version 5" : parts.joined(separator: "; ")
    }

    /// Parameters of the filter for this variant (basis: the values of the chain).
    public func judge(from base: JudgeParameters) -> JudgeParameters {
        var p = base
        p.unexpectedThreshold = unexpectedThreshold
        p.sustainedUnexpectedConfidence = sustainedConfidence
        p.sustainedUnexpectedMinimum = sustainedMinimum
        if noPartialMapping { p.bassHarmonicToleranceBelow = nil }
        return p
    }
}

/// Why the filter rated an event that way.
public enum FilterReason: Sendable, Hashable, Codable {
    /// Counts as an expected key (possibly displayed via octave/partial).
    case expected(Int)
    /// Counts as an unexpected key (“wrong”).
    case wrong
    /// Partial of another tone (tracker marking).
    case ghost(of: Int)
    /// Uncertain (sustain under `minSustain`).
    case uncertain
    /// Confidence below the threshold for unexpected tones.
    case lowConfidence
    /// Explained by another tone.
    case explained(ExplainRule, by: Int)
    /// The simple filter would have counted (reason in the text); the `VerifiedExpectationFilter` did not
    /// pass on the report after the verdict of the sound template matching.
    case withheld(String)

    public var label: String {
        switch self {
        case .expected(let m): return "counted as \(PitchLabel.name(m))"
        case .wrong: return "missed"
        case .ghost(let g): return "partial of \(PitchLabel.name(g))"
        case .uncertain: return "uncertain"
        case .lowConfidence: return "confidence too low"
        case .explained(let r, let by): return "\(r.label) \(PitchLabel.name(by))"
        case .withheld(let plain): return "\(plain), not counted after the verdict"
        }
    }
}

/// Rules that `ExpectationFilter.isExplained` uses to explain an unexpected tone.
public enum ExplainRule: String, Sendable, Hashable, Codable, CaseIterable {
    /// Overtone (12, 19, 24, 28, 31, 34, 36) of a key found recently (`ringingKeys`).
    case overtoneOfRinging = "overtone of the found key"
    /// The overtone of a key on the Hearing Display (`heardKeys`).
    case overtoneOfHeard = "overtone of a sounding key"
    /// The overtone of a tone counted for a short time (≤ 0.4 s).
    case overtoneOfRecent = "overtone of a recently counted note"
    /// The overtone of a credible tone of the same block.
    case overtoneOfBatch = "overtone of a note in the same block"
    /// Quinte over a much stronger expected tone of the same block.
    case fifthArtifact = "fifth artifact above"
    /// Subtone (suboctave, -duodecimal, double suboctave) of a recently counted tone.
    case subharmonicOfRecent = "undertone of a recently counted note"
    /// Subtone of a stronger tone of the same block.
    case subharmonicOfBatch = "undertone of a note in the same block"

    public var label: String { rawValue }
}

/// Reimplementation of `ExpectationFilter.evaluate` (Recognition/Judges.swift) with justification for each
/// event and the switches from `LessonVariant`.
///
/// Why a replica? The real filter only says “counts” or “does not count”; which rule swallows a real wrong
/// key remains hidden (`isExplained` is private). The replica follows the same process line by line; with
/// `LessonVariant.app`, `FindKeysLab` compares it with the real filter on every run and reports any
/// deviation.
public struct FilterLab {
    public struct Decision: Sendable {
        public var event: NoteEvent
        public var counted: Int?
        public var unexpected: Bool
        public var reason: FilterReason
    }

    public let parameters: JudgeParameters
    public let variant: LessonVariant
    public var recentWindow: Double = 0.4
    private var recent: [(midi: Int, time: Double)] = []
    /// Strongest confidence ever per key in the last 1.5s (only for `credibleHeardOnly`).
    private var recentConfidence: [Int: (conf: Float, time: Double)] = [:]

    public init(parameters: JudgeParameters, variant: LessonVariant) {
        self.parameters = parameters
        self.variant = variant
    }

    /// Threshold for an unexpected tone of this key.
    func threshold(for midi: Int) -> Float {
        if let low = variant.lowBelow, midi < low { return min(variant.lowThreshold, parameters.unexpectedThreshold) }
        return parameters.unexpectedThreshold
    }

    /// Can an unexplained, unexpected event count as an error (without the explanation rules)?
    func acceptsUnexpected(_ e: NoteEvent) -> Bool {
        if e.uncertain {
            guard let u = variant.uncertainFrom else { return false }
            return e.confidence >= u && e.sustain >= variant.uncertainMinSustain
        }
        if e.confidence >= threshold(for: e.midi) { return true }
        if let c = variant.sustainedConfidence, e.confidence >= c, e.sustain >= variant.sustainedMinimum { return true }
        return false
    }

    /// Separate `ExpectationFilter.evaluate`; `heard` (heard indicator) and `ringing` (last found key) so
    /// that the reasoning can distinguish them. The app provides `heard ∪ ringing`.
    public mutating func evaluate(_ events: [NoteEvent], expected: Set<Int>, heard: Set<Int>, ringing: Set<Int>) -> [Decision] {
        let p = parameters
        let ons = events.filter { $0.kind == .on }.sorted { ($0.time, $0.midi) < ($1.time, $1.midi) }
        if variant.credibleHeardOnly {
            for e in ons where !e.isTentative {
                if (recentConfidence[e.midi]?.conf ?? 0) < e.confidence || e.time - (recentConfidence[e.midi]?.time ?? 0) > 1.5 {
                    recentConfidence[e.midi] = (e.confidence, e.time)
                }
            }
        }
        // Credible tones of this block (as in the original: only not preliminary events).
        var batch: [Int: NoteEvent] = [:]
        for e in ons where !e.isTentative {
            let credible = p.mapToExpected(e.midi, expected: expected) == e.midi
                ? max(e.confidence, e.activation) >= p.expectedThreshold
                : acceptsUnexpected(e)
            if credible, (batch[e.midi]?.sustain ?? -1) < e.sustain { batch[e.midi] = e }
        }
        var out: [Decision] = []
        for e in ons {
            recent.removeAll { e.time - $0.time > recentWindow }
            if let base = e.ghostOf {
                let m = p.ghostCounts(e, expected: expected)
                if let m { recent.append((m, e.time)) }
                out.append(Decision(event: e, counted: m, unexpected: false, reason: m.map { .expected($0) } ?? .ghost(of: base)))
                continue
            }
            let evidence = max(e.confidence, e.activation)
            if let mapped = p.mapToExpected(e.midi, expected: expected), evidence >= p.expectedThreshold,
               p.mappingIsCredible(e, to: mapped) {
                if variant.neighborGhost, p.isNeighborGhost(e, among: ons, expected: expected) {
                    out.append(Decision(event: e, counted: nil, unexpected: false, reason: .lowConfidence))
                    continue
                }
                recent.append((mapped, e.time))
                out.append(Decision(event: e, counted: mapped, unexpected: false, reason: .expected(mapped)))
                continue
            }
            guard acceptsUnexpected(e) else {
                out.append(Decision(event: e, counted: nil, unexpected: false, reason: e.uncertain ? .uncertain : .lowConfidence))
                continue
            }
            if let (rule, by) = explanation(e, expected: expected, heard: heard, ringing: ringing, batch: batch) {
                out.append(Decision(event: e, counted: nil, unexpected: false, reason: .explained(rule, by: by)))
                continue
            }
            recent.append((e.midi, e.time))
            out.append(Decision(event: e, counted: e.midi, unexpected: true, reason: .wrong))
        }
        return out
    }

    /// `ExpectationFilter.isExplained` with the rule that applied (the first in the order of the original;
    /// the sources of the overtone rule in a fixed order).
    func explanation(_ e: NoteEvent, expected: Set<Int>, heard: Set<Int>, ringing: Set<Int>,
                     batch: [Int: NoteEvent]) -> (ExplainRule, Int)? {
        let p = parameters
        let recentMidis = Set(recent.map(\.midi))
        let batchLower = Set(batch.filter { m, other in
            m < e.midi && !(isSubharmonicArtifact(other, of: e) && p.mapToExpected(m, expected: expected) == nil)
        }.keys)
        var heardKeys = heard
        if variant.credibleHeardOnly {
            heardKeys = heard.filter { m in
                recentConfidence[m].map { $0.conf >= p.unexpectedThreshold && e.time - $0.time < 1.5 } ?? false
            }
        }
        let sources: [(ExplainRule, Set<Int>)] = [(.overtoneOfRinging, ringing), (.overtoneOfHeard, heardKeys),
                                                  (.overtoneOfRecent, recentMidis), (.overtoneOfBatch, batchLower)]
        for (rule, set) in sources {
            if let l = set.sorted().first(where: { p.harmonicIntervals.contains(e.midi - $0) }) { return (rule, l) }
        }
        guard e.confidence < 0.9 else { return nil }
        if let ratio = p.fifthArtifactRatio, let m = batch.keys.sorted().first(where: { m in
            let other = batch[m]!
            return e.midi - m == 7 && e.sustain < ratio * other.sustain && p.mapToExpected(m, expected: expected) != nil
        }) { return (.fifthArtifact, m) }
        if let u = recentMidis.sorted().first(where: { p.subharmonicIntervals.contains($0 - e.midi) }) { return (.subharmonicOfRecent, u) }
        if let h = batch.values.sorted(by: { $0.midi < $1.midi }).first(where: { isSubharmonicArtifact(e, of: $0) }) {
            return (.subharmonicOfBatch, h.midi)
        }
        return nil
    }

    func isSubharmonicArtifact(_ low: NoteEvent, of high: NoteEvent) -> Bool {
        high.midi > low.midi && parameters.subharmonicIntervals.contains(high.midi - low.midi)
            && high.sustain >= low.sustain && low.confidence < 0.9
    }
}
