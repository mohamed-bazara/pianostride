import Foundation
import Learning
import Recognition

/// Reimplement `FindKeysProgress` (Learning) with an explanation of why a message is not considered an error.
/// Same flow as the original; `FindKeysLab.simulate` runs the original along with the new implementation on
/// each run and counts deviations.
public struct ProgressLab: Sendable {
    public enum IgnoreReason: String, Sendable, Hashable, Codable {
        /// Rule 1: same strike as a found key (≤ strikeWindow).
        case foundStrike = "strike of the found key"
        /// Rule 2: the key just found once more or its decay (octave, partial).
        case ringing = "decay of the found key"
        /// Rule 4: same strike as another error (≤ strikeWindow).
        case wrongStrike = "strike window of another mistake"
        /// Rule 4: the same wrong key within repeatWindow.
        case repeatWrong = "repeat window of the same key"
    }

    public enum Outcome: Sendable, Hashable {
        case found(Int)
        case held
        case ignored(IgnoreReason)
        case complete

        /// Does it correspond to the result of the original (without justification)?
        func matches(_ o: FindKeysProgress.Outcome) -> Bool {
            switch (self, o) {
            case (.found(let a), .found(let b)): return a == b
            case (.held, .held), (.ignored, .ignored), (.complete, .complete): return true
            default: return false
            }
        }
    }

    public struct WrongNote: Sendable, Hashable, Codable {
        public var midi: Int
        public var time: Double
        public var target: Int?
    }

    public let step: FindKeysStep
    public var strikeWindow: Double = 0.12
    public var repeatWindow: Double = 1.0
    public var minRepeatGap: Double = 0.25
    public var ringWindow: Double = 2.0
    /// Like `FindKeysProgress.partialIntervals` (there package-internally).
    static let partialIntervals: Set<Int> = [19, 28, 31, 34]

    public private(set) var foundOrder: [Int] = []
    /// Targets found, with key and strike time.
    public private(set) var foundLog: [(index: Int, midi: Int, time: Double)] = []
    public private(set) var committedWrong: [WrongNote] = []
    /// Held errors that have cancelled a found key of the same strike (Rule 3).
    public private(set) var cancelledWrong: [WrongNote] = []
    private var pendingWrong: [WrongNote] = []
    private var lastFound: (index: Int, midi: Int, time: Double)?

    public init(step: FindKeysStep) { self.step = step }

    public var foundCount: Int { foundOrder.count }
    public var isComplete: Bool { foundOrder.count == step.targets.count }
    public var nextTarget: Int? {
        guard step.ordered else { return nil }
        return foundOrder.count < step.targets.count ? foundOrder.count : nil
    }
    public var openTargets: [Int] { step.targets.indices.filter { !foundOrder.contains($0) } }
    public var expectedKeys: Set<Int> {
        let open = step.ordered ? (nextTarget.map { [step.targets[$0]] } ?? []) : openTargets.map { step.targets[$0] }
        return Set(open.flatMap { t in step.anyOctave ? (36...96).filter { step.matches(played: $0, target: t) } : [t] })
    }
    public var ringingKeys: Set<Int> {
        guard let last = lastFound, !isComplete else { return [] }
        return [last.midi]
    }

    public func matchingTarget(_ midi: Int) -> Int? {
        if step.ordered {
            guard let n = nextTarget, step.matches(played: midi, target: step.targets[n]) else { return nil }
            return n
        }
        return openTargets.first { step.matches(played: midi, target: step.targets[$0]) }
    }

    public mutating func register(_ midi: Int, at time: Double) -> Outcome {
        guard !isComplete else { return .complete }
        committedWrong += pendingWrong.filter { $0.time + strikeWindow < time }
        pendingWrong.removeAll { $0.time + strikeWindow < time }
        let target = matchingTarget(midi)
        if let last = lastFound {
            if abs(time - last.time) <= strikeWindow { return .ignored(.foundStrike) }
            let gap = time - last.time
            let interval = midi - last.midi
            let sameKey = interval == 0 || step.matches(played: midi, target: step.targets[last.index])
            let ringing = gap <= ringWindow && (interval % 12 == 0 || Self.partialIntervals.contains(interval))
            if (sameKey || ringing) && (target == nil || gap < minRepeatGap) { return .ignored(.ringing) }
        }
        if let target {
            foundOrder.append(target)
            foundLog.append((target, midi, time))
            lastFound = (target, midi, time)
            cancelledWrong += pendingWrong.filter { abs($0.time - time) <= strikeWindow }
            pendingWrong.removeAll { abs($0.time - time) <= strikeWindow }
            if isComplete { _ = flush(now: .infinity) }
            return .found(target)
        }
        let known = pendingWrong + committedWrong
        if known.contains(where: { abs($0.time - time) <= strikeWindow }) { return .ignored(.wrongStrike) }
        if known.contains(where: { $0.midi == midi && abs(time - $0.time) <= repeatWindow }) { return .ignored(.repeatWrong) }
        pendingWrong.append(WrongNote(midi: midi, time: time, target: nextTarget.map { step.targets[$0] }))
        return .held
    }

    @discardableResult
    public mutating func flush(now: Double) -> [WrongNote] {
        let due = pendingWrong.filter { $0.time + strikeWindow <= now }
        guard !due.isEmpty else { return [] }
        pendingWrong.removeAll { $0.time + strikeWindow <= now }
        committedWrong += due
        return due
    }
}

/// Play a recording (or a mixed test sequence) as a lesson "Finding keys" - like `LessonFindKeysView` +
/// `NoteListener`: for each event block `ExpectationFilter.evaluate` with the expected keys of the task and
/// `sounding = heardKeys ∪ ringingKeys`, then for each counted key `register`, then `flush(now: arrival − 0.6
/// s)`.
///
/// The additions (`FilterLab`, `ProgressLab`) are used so that every decision has a justification. The
/// originals run with: `ExpectationFilter` when the variant only changes values it knows; `FindKeysProgress`
/// always (with the same number of counted keys and windows). Any deviation ends up in
/// `filterMismatches`/`progressMismatches` – they must be 0.
public enum FindKeysLab {
    public struct TraceEntry: Sendable {
        public var event: NoteEvent
        public var arrival: Double
        public var decision: FilterLab.Decision
        /// Result of the count if the filter counted the key.
        public var outcome: ProgressLab.Outcome?
        /// Goal that the task was waiting for (ordered).
        public var target: Int?
        /// Only with sound templates: what the simple filter wanted for this event (if it wanted to count
        /// it).
        public var plain: String?
        /// Only with sound templates: Decision from the judgment itself (judgment key, not a tracker event).
        public var fromVerdict = false
    }

    public struct Result: Sendable {
        public var step: FindKeysStep
        public var variant: LessonVariant
        public var found: [(index: Int, midi: Int, time: Double)]
        public var committed: [ProgressLab.WrongNote]
        public var cancelled: [ProgressLab.WrongNote]
        public var trace: [TraceEntry]
        /// Events where the re-build decided differently than `ExpectationFilter` (nil = not checked).
        public var filterMismatches: Int?
        public var progressMismatches: Int
        /// Only with sound templates: all judgments that the filter has received.
        public var verdicts: [Recognition.StrikeVerdict] = []
        public var complete: Bool { found.count == step.targets.count }

        /// Judgment that is closest to a time point (± `window` s), as text; nil without judgment.
        public func verdictText(near time: Double, window: Double = 0.08) -> String? {
            verdicts.filter { abs($0.time - time) <= window }.min { abs($0.time - time) < abs($1.time - time) }
                .map { FindKeysLab.describe($0, thresholds: variant.verification.thresholds) }
        }
    }

    /// Verdict of the sound template matching in one line: key, similarity/distance (second best), tone,
    /// classification.
    public static func describe(_ v: Recognition.StrikeVerdict, thresholds t: Recognition.StrikeVerdict.Thresholds = .init()) -> String {
        let kind = v.isConfident(t) ? "sicher" : v.isNoise(t) ? "noise" : "uncertain"
        return "verdict \(PitchLabel.name(v.key)) \(Fmt.num(Double(v.similarity), 2))/\(Fmt.num(Double(v.margin), 2)) "
            + "(2nd \(PitchLabel.name(v.secondKey)), tone \(Fmt.num(Double(v.toneSimilarity), 2)), \(kind))"
    }

    public static func simulate(step: FindKeysStep, deliveries: [Delivery], judge base: JudgeParameters,
                                variant: LessonVariant, start: Double = -.infinity) -> Result {
        if variant.usesVerdicts { return simulateVerified(step: step, deliveries: deliveries, judge: base, variant: variant, start: start) }
        var judge = variant.judge(from: base)
        // Version 6: no partial representation for "every octave counts", deep levels of the target are
        // considered sounding.
        if variant.anyOctaveSources && step.anyOctave { judge.bassHarmonicToleranceBelow = nil }
        var lab = FilterLab(parameters: judge, variant: variant)
        var real = ExpectationFilter(parameters: judge)
        let checkFilter = variant.filterMatchesApp
        var progress = ProgressLab(step: step)
        progress.strikeWindow = variant.strikeWindow
        progress.repeatWindow = variant.repeatWindow
        var original = FindKeysProgress(step: step)
        original.strikeWindow = variant.strikeWindow
        original.repeatWindow = variant.repeatWindow
        var filterMismatches = 0
        var progressMismatches = 0
        var trace: [TraceEntry] = []

        // This evaluation does not consider deliveries that only carry the verdicts of the sound template
        // comparison.
        for d in deliveries where d.arrival >= start && !d.events.isEmpty {
            guard !progress.isComplete else { break }
            let expected = progress.expectedKeys
            let target = progress.nextTarget.map { step.targets[$0] }
            if expected != original.expectedKeys || progress.ringingKeys != original.ringingKeys { progressMismatches += 1 }
            let sources = variant.anyOctaveSources
                ? FindKeysProgress.activeSources(original.partialSources, reported: d.events.filter { $0.kind == .on }.map(\.midi))
                : []
            let ringing = progress.ringingKeys.union(sources)
            let decisions = lab.evaluate(d.events, expected: expected, heard: d.sounding, ringing: ringing)
            if checkFilter {
                let reference = real.evaluate(d.events, expected: expected, sounding: d.sounding.union(ringing))
                if reference.count != decisions.count {
                    filterMismatches += max(reference.count, decisions.count)
                } else {
                    for (a, b) in zip(decisions, reference) where a.counted != b.counted || a.unexpected != b.unexpected
                        || a.event != b.event { filterMismatches += 1 }
                }
            }
            for decision in decisions {
                var entry = TraceEntry(event: decision.event, arrival: d.arrival, decision: decision, target: target)
                if let m = decision.counted {
                    let o = progress.register(m, at: decision.event.time)
                    if !o.matches(original.register(m, at: decision.event.time)) { progressMismatches += 1 }
                    entry.outcome = o
                    // Like the app: after scoring, record what is definitely over (recognition ≤ 0.6 s).
                    progress.flush(now: d.arrival - 0.6)
                    original.flush(now: d.arrival - 0.6)
                }
                trace.append(entry)
            }
        }
        progress.flush(now: .infinity)
        original.flush(now: .infinity)
        let a = progress.committedWrong.map { "\($0.midi)@\($0.time)" }
        let b = original.committedWrong.map { "\($0.midi)@\($0.time)" }
        if a != b { progressMismatches += 1 }
        if progress.foundOrder != original.foundOrder { progressMismatches += 1 }
        return Result(step: step, variant: variant, found: progress.foundLog, committed: progress.committedWrong,
                      cancelled: progress.cancelledWrong, trace: trace,
                      filterMismatches: checkFilter ? filterMismatches : nil, progressMismatches: progressMismatches)
    }

    /// So long after the strike, the lesson with sound templates detects an error no earlier than (instead of
    /// 0.6 s): Decisions arrive up to 0.45 s later (`Verification.timeout`).
    public static let verifiedCommitDelay = 0.8

    /// Like `simulate`, but with the REAL `VerifiedExpectationFilter` and the judgments from the sound
    /// template comparison: Deliveries in arrival order → `ingest` (events, expected keys, sounding keys as
    /// before) / `resolve` (judgments) / `flush(now: Ankunft)` → `register` for each counted key, then
    /// `flush(now: Ankunft − 0,8 s)`.
    ///
    /// `FilterLab` runs only for the justification with (“what did the simple filter want?”); it evaluates
    /// what the actual filter outputs. The counting runs twice as in `simulate` (rebuild and original).
    static func simulateVerified(step: FindKeysStep, deliveries: [Delivery], judge base: JudgeParameters,
                                 variant: LessonVariant, start: Double) -> Result {
        let judge = variant.judge(from: base).forFindKeys(partialMatches: !step.anyOctave)
        var filter = VerifiedExpectationFilter(parameters: judge, usesVerdicts: true, verification: variant.verification)
        var lab = FilterLab(parameters: judge, variant: variant)
        var progress = ProgressLab(step: step)
        progress.strikeWindow = variant.strikeWindow
        progress.repeatWindow = variant.repeatWindow
        var original = FindKeysProgress(step: step)
        original.strikeWindow = variant.strikeWindow
        original.repeatWindow = variant.repeatWindow
        var progressMismatches = 0
        var trace: [TraceEntry] = []
        /// Simple decisions that the real filter has not yet issued (→ index in `trace`).
        var waiting: [String: Int] = [:]
        // For the explanations, all verdicts of the recording (including those after the end of the task).
        let verdicts = deliveries.flatMap(\.verdicts)
        func key(_ e: NoteEvent, _ counted: Int) -> String { "\(e.midi)@\(e.time)→\(counted)" }

        func take(_ decisions: [ExpectationFilter.Decision], arrival: Double, target: Int?) {
            for decision in decisions {
                guard let m = decision.counted else { continue }
                let o = progress.register(m, at: decision.event.time)
                if !o.matches(original.register(m, at: decision.event.time)) { progressMismatches += 1 }
                progress.flush(now: arrival - verifiedCommitDelay)
                original.flush(now: arrival - verifiedCommitDelay)
                if let i = waiting.removeValue(forKey: key(decision.event, m)) {
                    trace[i].outcome = o
                    trace[i].arrival = arrival
                    trace[i].decision.unexpected = decision.unexpected
                } else {
                    let d = FilterLab.Decision(event: decision.event, counted: m, unexpected: decision.unexpected,
                                               reason: decision.unexpected ? .wrong : .expected(m))
                    trace.append(TraceEntry(event: decision.event, arrival: arrival, decision: d, outcome: o, target: target, fromVerdict: true))
                }
            }
        }

        for d in deliveries where d.arrival >= start {
            guard !progress.isComplete else { break }
            let expected = progress.expectedKeys
            let target = progress.nextTarget.map { step.targets[$0] }
            if expected != original.expectedKeys || progress.ringingKeys != original.ringingKeys { progressMismatches += 1 }
            var decisions: [ExpectationFilter.Decision] = []
            if !d.events.isEmpty {
                let sources = variant.anyOctaveSources
                    ? FindKeysProgress.activeSources(original.partialSources, reported: d.events.filter { $0.kind == .on }.map(\.midi))
                    : []
                let ringing = progress.ringingKeys.union(sources)
                for p in lab.evaluate(d.events, expected: expected, heard: d.sounding, ringing: ringing) {
                    var entry = TraceEntry(event: p.event, arrival: d.arrival, decision: p, target: target)
                    if let m = p.counted {
                        entry.plain = "\(PitchLabel.name(p.event.midi)) \(Fmt.num(p.event.confidence, 2)) \(p.reason.label)"
                        waiting[key(p.event, m)] = trace.count
                    }
                    trace.append(entry)
                }
                decisions += filter.ingest(d.events, expected: expected, sounding: d.sounding.union(ringing))
            }
            decisions += filter.resolve(d.verdicts)
            decisions += filter.flush(now: d.arrival)
            take(decisions, arrival: d.arrival, target: target)
        }
        // End of recording: What is still waiting for a verdict is decided by the simple filter.
        if !progress.isComplete {
            take(filter.flush(now: .infinity), arrival: deliveries.last?.arrival ?? 0, target: progress.nextTarget.map { step.targets[$0] })
        }
        progress.flush(now: .infinity)
        original.flush(now: .infinity)
        // What the simple filter wanted to count, the real one but never released.
        for i in waiting.values { trace[i].decision.reason = .withheld(trace[i].decision.reason.label) }
        let a = progress.committedWrong.map { "\($0.midi)@\($0.time)" }
        let b = original.committedWrong.map { "\($0.midi)@\($0.time)" }
        if a != b { progressMismatches += 1 }
        if progress.foundOrder != original.foundOrder { progressMismatches += 1 }
        return Result(step: step, variant: variant, found: progress.foundLog, committed: progress.committedWrong,
                      cancelled: progress.cancelledWrong, trace: trace, filterMismatches: nil,
                      progressMismatches: progressMismatches, verdicts: verdicts)
    }
}
