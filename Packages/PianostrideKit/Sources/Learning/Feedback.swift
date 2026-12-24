import Foundation
import MusicCore

/// What a hint offers as the next step (the button under the hint).
public enum HintAction: Codable, Hashable, Sendable {
    /// Measures (0-based indices such as `Timeline(measureRange:)`) in a loop at a tempo.
    case loop(measures: ClosedRange<Int>, tempoPercent: Int)
    case handsSeparately(Hand)
    /// New speed in percent.
    case slowDown(percent: Int)
    /// Note Flash with exactly these notes (≈ 2 minutes).
    case noteFlash(midis: [Int])
    case takeBreak
    /// Check the fingering in this measure (0-based index).
    case checkFingering(measure: Int)
    case thumbUnderExercise
}

/// Rules of the hint library (order = rank for equal priority).
public enum FeedbackRule: String, Codable, Sendable, CaseIterable {
    case nothingHeard, fatigue, praise, confusion, handLag, thumbCrossing, positionShift,
         timingCluster, repeatedNote, weakHand, errorCluster, slowDown
}

/// A concrete hint after a run-through.
public struct FeedbackHint: Hashable, Sendable {
    public var rule: FeedbackRule
    public var message: String
    public var action: HintAction?
    /// Higher = more important.
    public var priority: Int
    public var isPraise: Bool { rule == .praise }
}

/// Fingering set metadata on a note (from the score or the fingering set editor).
public struct FingeringMark: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        /// Position change (hand jumps into a new fifth position).
        case positionShift
        /// The thumb goes under (upward in RH, downward in LH).
        case thumbUnder
        /// Fingers crossed over the thumb.
        case fingerOver
    }

    /// `VoiceEvent.id` of the note AFTER the transition.
    public var eventID: Int
    public var kind: Kind

    public init(eventID: Int, kind: Kind) {
        self.eventID = eventID
        self.kind = kind
    }
}

/// Additional knowledge for the hints.
public struct FeedbackContext: Sendable {
    /// Number of measures in the emergency text (for loop boundaries).
    public var measureCount: Int?
    /// Printed measure numbers per index (pickup = 0); nil = index + 1.
    public var measureNumbers: [Int]?
    /// Key for the spelling of the note names.
    public var key: KeySignature
    public var fingeringMarks: [FingeringMark]
    /// Beginning of the exercise session and earlier attempts at it (fatigue).
    public var sessionStart: Date?
    public var sessionAttempts: [AttemptResult]
    /// Best accuracy so far in this score (nil = first attempt).
    public var previousBestAccuracy: Double?

    public init(measureCount: Int? = nil, measureNumbers: [Int]? = nil, key: KeySignature = .cMajor,
                fingeringMarks: [FingeringMark] = [], sessionStart: Date? = nil, sessionAttempts: [AttemptResult] = [],
                previousBestAccuracy: Double? = nil) {
        self.measureCount = measureCount
        self.measureNumbers = measureNumbers
        self.key = key
        self.fingeringMarks = fingeringMarks
        self.sessionStart = sessionStart
        self.sessionAttempts = sessionAttempts
        self.previousBestAccuracy = previousBestAccuracy
    }
}

/// Rule library for 1–2 concrete hints after a run-through (FEATURE-SPEC §6).
///
/// Why fixed rules instead of a model? The hints must be explainable, deterministic, and testable, and
/// everyone must offer an appropriate remedy. Each rule tests exactly one causal hypothesis; the engine sorts
/// by priority and outputs at most `maxHints`—summarizing rather than providing continuous feedback (learning
/// research). Praise is given only for real performance (first time ≥ 96% or a significant new best
/// performance), never as a band-aid.
public struct FeedbackEngine: Sendable {
    public var maxHints: Int
    /// From here on, a session is considered long (minutes).
    public var fatigueMinutes: Double
    /// Minimum time delay of one hand (s), from the time the "hand is reported as systematically later".
    public var handLagThreshold: Double

    public init(maxHints: Int = 2, fatigueMinutes: Double = 25, handLagThreshold: Double = 0.06) {
        self.maxHints = maxHints
        self.fatigueMinutes = fatigueMinutes
        self.handLagThreshold = handLagThreshold
    }

    public func hints(for attempt: AttemptResult, context: FeedbackContext = FeedbackContext()) -> [FeedbackHint] {
        guard attempt.expectedCount > 0 || (attempt.steps ?? 0) > 0 else { return [] }
        let r = Rules(attempt: attempt, context: context, engine: self)
        if let silent = r.nothingHeard() { return [silent] }
        var all: [FeedbackHint] = []
        all += [r.fatigue(), r.praise(), r.confusion(), r.handLag(), r.thumbCrossing(), r.positionShift(),
                r.timingCluster(), r.weakHand(), r.slowDown()].compactMap { $0 }
        // Rules that depend on others (no double statements about the same measure/same note).
        if let note = r.repeatedNote(excluding: all) { all.append(note) }
        if let cluster = r.errorCluster(excluding: all) { all.append(cluster) }
        let order = FeedbackRule.allCases
        let sorted = all.sorted {
            $0.priority != $1.priority ? $0.priority > $1.priority
                : (order.firstIndex(of: $0.rule) ?? 0) < (order.firstIndex(of: $1.rule) ?? 0)
        }
        return Array(sorted.prefix(max(0, maxHints)))
    }
}

// MARK: - Rules

private struct Rules {
    let a: AttemptResult
    let ctx: FeedbackContext
    let engine: FeedbackEngine

    init(attempt: AttemptResult, context: FeedbackContext, engine: FeedbackEngine) {
        self.a = attempt
        self.ctx = context
        self.engine = engine
    }

    // MARK: Aids

    func name(_ midi: Int, octave: Bool = false) -> String {
        TheoryNames.displayName(midi: midi, key: ctx.key, withOctave: octave)
    }

    func number(_ index: Int) -> Int {
        if let numbers = ctx.measureNumbers, numbers.indices.contains(index) { return numbers[index] }
        return index + 1
    }

    var lastMeasureIndex: Int {
        if let c = ctx.measureCount, c > 0 { return c - 1 }
        return a.outcomes.compactMap(\.measureIndex).max() ?? 0
    }

    /// Loop over measure `index` and the following (a phrase rarely ends in the middle of time).
    func loopRange(_ index: Int) -> ClosedRange<Int> {
        let last = max(index, lastMeasureIndex)
        return index...min(index + 1, last)
    }

    func loopText(_ range: ClosedRange<Int>) -> String {
        range.count == 1 ? "measure \(number(range.lowerBound))" : "measures \(number(range.lowerBound))–\(number(range.upperBound))"
    }

    /// 70% of the current tempo, rounded to 5, at least 25%.
    var loopTempo: Int {
        let t = max(25, a.tempoPercent)
        return Int(min(t, max(25, (t * 0.7 / 5).rounded() * 5)))
    }

    var isTimed: Bool { a.mode.isTimed }

    func isError(_ o: NoteOutcome) -> Bool { o.result == .missed || o.result == .wrong }

    // MARK: NothingHeard

    func nothingHeard() -> FeedbackHint? {
        guard a.expectedCount > 0, a.hitCount == 0, a.wrongCount == 0, a.mode.isTimed || (a.firstTryCorrect ?? 0) == 0 else { return nil }
        return FeedbackHint(rule: .nothingHeard,
                            message: "I didn't hear any note. Is the keyboard loud enough and the microphone unobstructed?",
                            action: nil, priority: 100)
    }

    // MARK: Fatigue

    func fatigue() -> FeedbackHint? {
        guard let start = ctx.sessionStart else { return nil }
        let minutes = a.endedAt.timeIntervalSince(start) / 60
        guard minutes > engine.fatigueMinutes else { return nil }
        if minutes >= 60 {
            return FeedbackHint(rule: .fatigue,
                                message: "You have been practicing for over an hour. Take a proper break now – your hands and head keep learning during the break.",
                                action: .takeBreak, priority: 90)
        }
        let boundary = start.addingTimeInterval(engine.fatigueMinutes * 60)
        let all = (ctx.sessionAttempts + [a]).filter(\.isScorable)
        let early = all.filter { $0.startedAt < boundary }.map { 1 - $0.accuracy }
        let late = all.filter { $0.startedAt >= boundary }.map { 1 - $0.accuracy }
        guard !early.isEmpty, !late.isEmpty else { return nil }
        let e = early.reduce(0, +) / Double(early.count), l = late.reduce(0, +) / Double(late.count)
        guard l >= e + 0.10 else { return nil }
        return FeedbackHint(rule: .fatigue,
                            message: "After \(Int(engine.fatigueMinutes)) minutes mistakes are increasing – time for a short break (loosen up for 30–60 seconds).",
                            action: .takeBreak, priority: 90)
    }

    // MARK: Praise

    func praise() -> FeedbackHint? {
        guard a.isScorable else { return nil }
        let acc = a.accuracy
        let pct = Int((acc * 100).rounded(.down))
        let timingOK = !isTimed || a.timing + 1e-9 >= 0.9
        if acc + 1e-9 >= 0.96 && timingOK && (ctx.previousBestAccuracy.map { $0 + 1e-9 < 0.96 } ?? true) {
            let extra = isTimed ? " and almost everything in tempo" : ""
            return FeedbackHint(rule: .praise, message: "\(pct)% correct notes for the first time\(extra) – you've got it!",
                                action: nil, priority: 75)
        }
        if let prev = ctx.previousBestAccuracy, acc >= 0.8, acc - prev >= 0.10 {
            return FeedbackHint(rule: .praise,
                                message: "New personal best: \(pct)% (previously \(Int((prev * 100).rounded(.down)))%). Practice is paying off.",
                                action: nil, priority: 75)
        }
        return nil
    }

    // MARK: Confusion

    /// Most common confusion (expected → played), at least twice.
    var topConfusion: (expected: Int, played: Int, count: Int)? {
        var counts: [[Int]: Int] = [:]
        for o in a.outcomes where o.result == .wrong {
            guard let e = o.expectedMIDI, let p = o.playedMIDI, e != p else { continue }
            counts[[e, p], default: 0] += 1
        }
        guard let best = counts.filter({ $0.value >= 2 }).sorted(by: {
            $0.value != $1.value ? $0.value > $1.value : ($0.key[0], $0.key[1]) < ($1.key[0], $1.key[1])
        }).first else { return nil }
        return (best.key[0], best.key[1], best.value)
    }

    func confusion() -> FeedbackHint? {
        guard let c = topConfusion else { return nil }
        let samePitchClass = (c.expected - c.played) % 12 == 0
        let message: String
        if samePitchClass {
            message = "You mixed up \(name(c.expected, octave: true)) and \(name(c.played, octave: true)) – the right octave is still missing. Note Flash with these notes (2 min)."
        } else {
            message = "You mixed up \(name(c.expected)) and \(name(c.played)) (\(c.count) times): Note Flash with these notes (2 min)."
        }
        return FeedbackHint(rule: .confusion, message: message,
                            action: .noteFlash(midis: [c.expected, c.played].sorted()), priority: 70)
    }

    // MARK: HandLag

    func handLag() -> FeedbackHint? {
        guard isTimed, a.hands == .both else { return nil }
        func mean(_ h: Hand) -> (Double, Int)? {
            let d = a.outcomes.filter { $0.hand == h && $0.result.isCorrectPitch }.compactMap(\.deviation)
            return d.count >= 4 ? (d.reduce(0, +) / Double(d.count), d.count) : nil
        }
        guard let (l, _) = mean(.left), let (r, _) = mean(.right) else { return nil }
        let diff = l - r
        guard abs(diff) >= engine.handLagThreshold else { return nil }
        let late: Hand = diff > 0 ? .left : .right
        let other: Hand = late == .left ? .right : .left
        let ms = Int((abs(diff) * 1000).rounded())
        let lateName = late == .left ? "The left hand" : "The right hand"
        return FeedbackHint(rule: .handLag,
                            message: "\(lateName) is often later than the \(other == .left ? "left" : "right") (avg. \(ms) ms). Practice only the \(late.displayName).",
                            action: .handsSeparately(late), priority: 65)
    }

    // MARK: Fingering (change of position, thumb crossing)

    /// Time outliers: |Deviation| > max(80 ms, 2.5 × median of the |deviations|).
    var timingOutlierIDs: Set<Int> {
        guard isTimed else { return [] }
        let devs = a.outcomes.compactMap { $0.result.isCorrectPitch ? $0.deviation.map(abs) : nil }.sorted()
        guard !devs.isEmpty else { return [] }
        let median = devs[devs.count / 2]
        let limit = max(0.08, 2.5 * median)
        return Set(a.outcomes.filter { o in o.result.isCorrectPitch && (o.deviation.map { abs($0) > limit } ?? false) }
            .compactMap(\.eventID))
    }

    /// Error rate at marked locations vs. elsewhere. Provides the measure of the first affected location.
    func concentrated(at kinds: Set<FingeringMark.Kind>, countTiming: Bool, countPitch: Bool) -> Int? {
        let marked = Set(ctx.fingeringMarks.filter { kinds.contains($0.kind) }.map(\.eventID))
        guard !marked.isEmpty else { return nil }
        let outliers = countTiming ? timingOutlierIDs : []
        let expected = a.outcomes.filter { $0.eventID != nil && ($0.isExpected || $0.result == .wrong) }
        func bad(_ o: NoteOutcome) -> Bool {
            (countPitch && isError(o)) || (o.eventID.map { outliers.contains($0) } ?? false)
        }
        // Count only once per event (incorrect notes have the ID of the expected note).
        var byEvent: [Int: (bad: Bool, measure: Int?)] = [:]
        for o in expected {
            guard let id = o.eventID else { continue }
            let prev = byEvent[id]
            byEvent[id] = ((prev?.bad ?? false) || bad(o), prev?.measure ?? o.measureIndex)
        }
        let atMarks = byEvent.filter { marked.contains($0.key) }
        let elsewhere = byEvent.filter { !marked.contains($0.key) }
        let badAtMarks = atMarks.filter { $0.value.bad }
        guard badAtMarks.count >= 2, !atMarks.isEmpty else { return nil }
        let rateMarks = Double(badAtMarks.count) / Double(atMarks.count)
        let rateElse = elsewhere.isEmpty ? 0 : Double(elsewhere.filter { $0.value.bad }.count) / Double(elsewhere.count)
        guard rateMarks >= 0.4, rateMarks >= 2 * rateElse else { return nil }
        return badAtMarks.sorted { $0.key < $1.key }.first?.value.measure ?? 0
    }

    func positionShift() -> FeedbackHint? {
        guard let m = concentrated(at: [.positionShift], countTiming: true, countPitch: true) else { return nil }
        return FeedbackHint(rule: .positionShift,
                            message: "Most mistakes happen at the position shifts (e.g. measure \(number(m))). Watch the fingering there – it often helps to move the hand one note earlier.",
                            action: .checkFingering(measure: m), priority: 62)
    }

    func thumbCrossing() -> FeedbackHint? {
        guard isTimed, concentrated(at: [.thumbUnder, .fingerOver], countTiming: true, countPitch: false) != nil else { return nil }
        return FeedbackHint(rule: .thumbCrossing,
                            message: "The flow hesitates at the thumb under. A short thumb-under exercise helps: the hand glides, the thumb leads.",
                            action: .thumbUnderExercise, priority: 63)
    }

    // MARK: TimingCluster

    func timingCluster() -> FeedbackHint? {
        guard isTimed else { return nil }
        var best: (measure: Int, early: Bool, notes: [Int])?
        let byMeasure = Dictionary(grouping: a.outcomes.filter { $0.measureIndex != nil && $0.result.isCorrectPitch },
                                   by: { $0.measureIndex ?? 0 })
        for m in byMeasure.keys.sorted() {
            guard let outs = byMeasure[m], outs.count >= 2 else { continue }
            for early in [true, false] {
                let hits = outs.filter { $0.result == (early ? .early : .late) }
                guard hits.count >= 2, Double(hits.count) >= 0.5 * Double(outs.count) else { continue }
                if best == nil || hits.count > (best?.notes.count ?? 0) {
                    best = (m, early, hits.compactMap(\.expectedMIDI))
                }
            }
        }
        guard let b = best else { return nil }
        let when = b.early ? "too early" : "too late"
        let what: String
        if let first = b.notes.first, b.notes.allSatisfy({ $0 == first }) {
            what = "the \(name(first)) came \(when) \(b.notes.count == 2 ? "twice" : "\(b.notes.count) times")"
        } else {
            what = "\(b.notes.count) notes came \(when)"
        }
        let range = loopRange(b.measure)
        return FeedbackHint(rule: .timingCluster,
                            message: "In measure \(number(b.measure)), \(what). Practice \(loopText(range)) in a loop at \(loopTempo)%.",
                            action: .loop(measures: range, tempoPercent: loopTempo), priority: 60)
    }

    // MARK: RepeatedNote (reading error)

    func repeatedNote(excluding existing: [FeedbackHint]) -> FeedbackHint? {
        let confusedExpected: Int? = existing.contains { $0.rule == .confusion } ? topConfusion?.expected : nil
        // Each note counts once per position (wrong note + missed note of the same position = 1 error).
        var places: [Int: Set<String>] = [:]
        for (i, o) in a.outcomes.enumerated() where isError(o) {
            if let e = o.expectedMIDI { places[e, default: []].insert(o.eventID.map { "e\($0)" } ?? "i\(i)") }
        }
        let counts = places.mapValues(\.count)
        guard let best = counts.filter({ $0.value >= 3 && $0.key != confusedExpected })
            .sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).first else { return nil }
        return FeedbackHint(rule: .repeatedNote,
                            message: "The \(name(best.key)) was wrong \(best.value) times – briefly practice reading this note in Note Flash.",
                            action: .noteFlash(midis: [best.key]), priority: 55)
    }

    // MARK: WeakHand

    func weakHand() -> FeedbackHint? {
        guard a.hands == .both else { return nil }
        func rate(_ h: Hand) -> (Double, Int)? {
            let outs = a.outcomes.filter { $0.hand == h && $0.isExpected }
            guard outs.count >= 4 else { return nil }
            return (Double(outs.filter { $0.result == .missed }.count + a.outcomes.filter { $0.hand == h && $0.result == .wrong }.count)
                    / Double(outs.count), outs.count)
        }
        guard let (l, _) = rate(.left), let (r, _) = rate(.right) else { return nil }
        let weak: Hand
        if l >= 0.2 && l >= 2 * r { weak = .left } else if r >= 0.2 && r >= 2 * l { weak = .right } else { return nil }
        return FeedbackHint(rule: .weakHand,
                            message: "The \(weak.displayName) makes most of the mistakes. Practice it on its own first, then together again.",
                            action: .handsSeparately(weak), priority: 45)
    }

    // MARK: ErrorCluster

    func errorCluster(excluding existing: [FeedbackHint]) -> FeedbackHint? {
        let taken: Set<Int> = Set(existing.compactMap {
            if case .loop(let m, _)? = $0.action { return m.lowerBound }
            return nil
        })
        var best: (measure: Int, errors: Int)?
        let byMeasure = Dictionary(grouping: a.outcomes.filter { $0.measureIndex != nil }, by: { $0.measureIndex ?? 0 })
        for m in byMeasure.keys.sorted() where !taken.contains(m) {
            guard let outs = byMeasure[m] else { continue }
            let errors = outs.filter(isError).count
            let expected = max(1, outs.filter(\.isExpected).count)
            guard errors >= 3, Double(errors) >= 0.4 * Double(expected) else { continue }
            if best == nil || errors > (best?.errors ?? 0) { best = (m, errors) }
        }
        guard let b = best else { return nil }
        let range = loopRange(b.measure)
        let tempo = isTimed ? loopTempo : Int(a.tempoPercent.rounded())
        let tail = isTimed ? " in a loop at \(tempo)%" : " in a loop"
        return FeedbackHint(rule: .errorCluster,
                            message: "Measure \(number(b.measure)) is still shaky. Practice \(loopText(range))\(tail).",
                            action: .loop(measures: range, tempoPercent: tempo), priority: 50)
    }

    // MARK: SlowDown

    func slowDown() -> FeedbackHint? {
        guard isTimed, a.isScorable, a.accuracy < 0.7, a.tempoPercent > 30 else { return nil }
        let target = Int(max(25, (a.tempoPercent * 0.8 / 5).rounded() * 5))
        guard target < Int(a.tempoPercent.rounded()) else { return nil }
        return FeedbackHint(rule: .slowDown,
                            message: "You missed many notes. Reduce the tempo to \(target)% – you learn faster slowly and cleanly.",
                            action: .slowDown(percent: target), priority: 40)
    }
}
