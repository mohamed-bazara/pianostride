import Foundation

/// Counts a "find keys" task from recognized tones: found, “wrong”, or meaningless.
///
/// Principle: **A strike results in at most one outcome.** The detection often reports a strike multiple
/// times—the same key directly and additionally via its octave (G♯3 for G♯2), a partial, a fifth (A♯4 to
/// D♯4), or again shortly afterward. Earlier versions: Each of these additional reports counted the lesson as
/// “wrong” because the target key was already checked the second time (“All three-note groups”: 15 out of 15
/// found, 6 “wrong”, even though everything was correct).
///
/// Rules:
/// 1. Reports whose strike time is at most `strikeWindow` away from a found key belong to that strike and do
///    not count – neither as a mistake nor as another target.
/// 2. Check the most recently found key again (also in other octaves when "every octave counts") and then its
///    octaves and partials (release tail) up to `ringWindow`: no error. They are only counted as a new target
///    if they are truly next in line and come at least `minRepeatGap` later. For the filter to be able to
///    explain partials of a key struck again, the task passes them on as ringing (`ringingKeys`), *not* as
///    expected: Otherwise, it would take away the octave from a low target key ("All Cs downwards": C2 sounds
///    mainly like C3 on the keyboard – if C3 were expected, it would count as C3 and C2 would never be
///    found).
/// 3. A possible error is only identified once its strike is safely over: as soon as a message of a later
///    strike arrives, otherwise via `flush(now:)`. If the correct key is pressed during the same strike, it
///    was only a secondary message (e.g., the neighbor key a frame before the one played).
/// 4. Multiple error messages of a strike is *one* error; the same wrong key within `repeatWindow` again is
///    the same.
///
/// Times are strike times of the recognition (`NoteEvent.time`) on a shared axis.
public struct FindKeysProgress: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// Target key found (index into `step.targets`).
        case found(Int)
        /// Possible error - counts only after `flush(now:)`, if nothing correct follows.
        case held
        /// Additional notification of a strike that has already been valued.
        case ignored
        /// Task already complete.
        case complete
    }

    public struct WrongNote: Sendable, Hashable {
        public var midi: Int
        public var time: Double
        /// Target key whose turn it was (ordered) or nil.
        public var target: Int?
    }

    public let step: FindKeysStep
    /// Reports with strike times this close together belong to one strike (seconds). 0.08 instead of 0.12:
    /// secondary reports of a strike lie within a few frames in real recordings, while wrong keys played in
    /// quick succession were merged more often with 0.12 s (`diag-mistakes`: fewer false “found”, no
    /// additional false “wrong”).
    public var strikeWindow: Double = 0.08
    /// Same wrong key so soon again: Repeated message, no further error. 0.5 instead of 1.0 s –
    /// hitting the same wrong key twice intentionally within a second interval counts as two errors (Test
    /// version 5, repetitions: 6 of 21 strikes would otherwise have been lost).
    public var repeatWindow: Double = 0.5
    /// Minimum distance for the key just found (or its octave, its partial) to count as the next target.
    public var minRepeatGap: Double = 0.25
    /// Octaves and partials of the last key found are considered their release tail (seconds) for as long as
    /// they are valid.
    public var ringWindow: Double = 2.0
    /// partials above the key, which are not octaves (duodecimal, major third, fifth, and minor seventh two
    /// octaves above). Octaves cover the comparison modulo 12.
    static let partialIntervals: Set<Int> = [19, 28, 31, 34]

    /// Found goals (indices) in the order of finding.
    public private(set) var foundOrder: [Int] = []
    /// Fixed errors.
    public private(set) var committedWrong: [WrongNote] = []
    private var pendingWrong: [WrongNote] = []
    private var lastFound: (index: Int, midi: Int, time: Double)?

    public init(step: FindKeysStep) { self.step = step }

    public var found: Set<Int> { Set(foundOrder) }
    public var foundCount: Int { foundOrder.count }
    public var wrongCount: Int { committedWrong.count }
    public var isComplete: Bool { foundOrder.count == step.targets.count }
    /// Pending possible errors (not yet counted).
    public var hasPendingWrong: Bool { !pendingWrong.isEmpty }

    /// Next goal (ordered); unordered nil.
    public var nextTarget: Int? {
        guard step.ordered else { return nil }
        return foundOrder.count < step.targets.count ? foundOrder.count : nil
    }

    /// Still open goals (indices).
    public var openTargets: [Int] { step.targets.indices.filter { !found.contains($0) } }

    /// Keys that would now count as targets (next or all open; for "every octave" all positions).
    public var expectedKeys: Set<Int> {
        let open = step.ordered ? (nextTarget.map { [step.targets[$0]] } ?? []) : openTargets.map { step.targets[$0] }
        return Set(open.flatMap { t in step.anyOctave ? (36...96).filter { step.matches(played: $0, target: t) } : [t] })
    }

    /// Can recognition count a deep target note even over one of its higher partials
    /// (`JudgeParameters.bassHarmonicToleranceBelow`: duodecimal, large third, fifth over two octaves)? Only
    /// for fixed notes. With “every octave counts,” every octave of the target is already expected; the
    /// partial representation made other notes hit there. For example, for F♯, C♯4, A♯4, C♯5, A♯5, and C♯6
    /// were counted as “F♯ found” because they are partials of F♯2 or F♯3 (round 9, when checking “across the
    /// keyboard”).
    public var allowsPartialMatches: Bool { !step.anyOctave }

    /// With "every octave counts": the low registers of the target (below C4). The filter should treat them
    /// like sounding keys, so that their partials (duodecimal, major third, and fifth over two octaves) are
    /// not counted as hits (`allowsPartialMatches`) nor as “wrong” notes. On the PSR-F52, a low key is often
    /// heard primarily through these partials (Round 9, lesson simulation: otherwise, there would be more
    /// false “wrong” hits).
    public var partialSources: Set<Int> {
        guard step.anyOctave else { return [] }
        return expectedKeys.filter { $0 < 60 }
    }

    /// The partial sources that apply to an event block: only positions whose tone class was actually
    /// reported in the block (the strike of this tone class explains its partials). The filter, which was
    /// always valid, otherwise removed real wrong keys – G4 or E4 in the quiz “Play a C” as a partial of C2
    ///.
    public static func activeSources(_ sources: Set<Int>, reported midis: some Sequence<Int>) -> Set<Int> {
        guard !sources.isEmpty else { return [] }
        let classes = Set(midis.map { (($0 % 12) + 12) % 12 })
        return sources.filter { classes.contains($0 % 12) }
    }

    /// Keys that the filter should treat additionally as sounding (last found key): Your octaves and partials
    /// are then considered explained, even if they are struck again.
    public var ringingKeys: Set<Int> {
        guard let last = lastFound, !isComplete else { return [] }
        return [last.midi]
    }

    /// Which open goal does this tone hit (ordered: only the next)?
    public func matchingTarget(_ midi: Int) -> Int? {
        if step.ordered {
            guard let n = nextTarget, step.matches(played: midi, target: step.targets[n]) else { return nil }
            return n
        }
        return openTargets.first { step.matches(played: midi, target: step.targets[$0]) }
    }

    /// Value a recognized tone.
    public mutating func register(_ midi: Int, at time: Double) -> Outcome {
        guard !isComplete else { return .complete }
        // 3. Possible errors of earlier strikes are confirmed: messages arrive in the order they were sent.
        committedWrong += pendingWrong.filter { $0.time + strikeWindow < time }
        pendingWrong.removeAll { $0.time + strikeWindow < time }
        let target = matchingTarget(midi)
        if let last = lastFound {
            // 1. Same strike as the found key.
            if abs(time - last.time) <= strikeWindow { return .ignored }
            // 2. The just found key again or your release tail (Octave, partial).
            let gap = time - last.time
            let interval = midi - last.midi
            let sameKey = interval == 0 || step.matches(played: midi, target: step.targets[last.index])
            let ringing = gap <= ringWindow && (interval % 12 == 0 || Self.partialIntervals.contains(interval))
            if (sameKey || ringing) && (target == nil || gap < minRepeatGap) { return .ignored }
        }
        if let target {
            foundOrder.append(target)
            lastFound = (target, midi, time)
            // 3. The additional reports of this strike were not errors.
            pendingWrong.removeAll { abs($0.time - time) <= strikeWindow }
            if isComplete { _ = flush(now: .infinity) }
            return .found(target)
        }
        // 4. A strike, a mistake; the same wrong key counted again does not count as new.
        let known = pendingWrong + committedWrong
        if known.contains(where: { abs($0.time - time) <= strikeWindow }) { return .ignored }
        if known.contains(where: { $0.midi == midi && abs(time - $0.time) <= repeatWindow }) { return .ignored }
        pendingWrong.append(WrongNote(midi: midi, time: time, target: nextTarget.map { step.targets[$0] }))
        return .held
    }

    /// Settle mistakes whose strike window ends before `now`. Returns the newly counted ones.
    @discardableResult
    public mutating func flush(now: Double) -> [WrongNote] {
        let due = pendingWrong.filter { $0.time + strikeWindow <= now }
        guard !due.isEmpty else { return [] }
        pendingWrong.removeAll { $0.time + strikeWindow <= now }
        committedWrong += due
        return due
    }

    /// From the front.
    public mutating func reset() {
        foundOrder = []
        committedWrong = []
        pendingWrong = []
        lastFound = nil
    }
}
