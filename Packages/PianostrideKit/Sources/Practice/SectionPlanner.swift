import Foundation
import Learning
import MusicCore

// MARK: - Sections

/// A practice section (2–4 measures, 0-based time signatures).
public struct PracticeSection: Hashable, Sendable, Identifiable {
    public var id: Int
    public var measures: ClosedRange<Int>
    /// How clearly the phrase concludes at the end (0 = no boundary visible; terminating 0).
    public var boundaryStrength: Double

    public init(id: Int, measures: ClosedRange<Int>, boundaryStrength: Double) {
        self.id = id
        self.measures = measures
        self.boundaryStrength = boundaryStrength
    }
}

/// Automatically breaks down a score into sections and generates the guided practice plan.
///
/// Method: every measure boundary gets a strength from musical evidence – rest at the end of the measure
/// (+2), long final melody note (+2), melody on the tonic (+1), bass on the tonic (+0.5), rest at the start
/// of the next measure (+0.5). Dynamic programming then picks the division into pieces of 2–4 measures with
/// the best total: sum of the strengths at the chosen boundaries, minus a fixed cost per section (otherwise
/// the shortest ones would always win), plus a slight preference for four measures (the most common phrase
/// length).
///
/// Rejected: fixed four-beat blocks – they break up phrases with pickups or three-beat measures and impose
/// boundaries right in the middle of a sustained closing note. Similarly rejected: only sharing at pauses –
/// many children's songs have no pauses but long closing notes.
///
/// A pickup belongs to the first section and does not count towards its length.
public enum SectionPlanner {
    public struct Options: Hashable, Sendable {
        public var minLength = 2
        public var maxLength = 4
        /// Costs per section (in units of boundary strength).
        public var sectionCost = 2.5
        /// Bonus/malus per section length (index = length).
        public var lengthPreference: [Int: Double] = [1: -1, 2: 0, 3: -0.25, 4: 0.5]

        public init() {}
    }

    public static func sections(for score: Score, options: Options = Options()) -> [PracticeSection] {
        let count = score.measures.count
        guard count > 0 else { return [] }
        let strengths = boundaryStrengths(for: score)
        let first = hasPickup(score) && count > 1 ? 1 : 0
        let counted = count - first
        let minLen = max(1, min(options.minLength, options.maxLength))
        let maxLen = max(minLen, options.maxLength)
        guard counted > maxLen || counted >= minLen * 2 else {
            return [PracticeSection(id: 0, measures: 0...(count - 1), boundaryStrength: 0)]
        }

        // best[i] = best value for the counted measures first..<first+i
        var best = [Double](repeating: -.infinity, count: counted + 1)
        var choice = [Int](repeating: 0, count: counted + 1)
        best[0] = 0
        for i in 1...counted {
            for len in minLen...maxLen where len <= i && best[i - len] > -.infinity {
                let last = first + i - 1
                let strength = last == count - 1 ? 0 : strengths[last]
                let value = best[i - len] + strength - options.sectionCost + (options.lengthPreference[len] ?? 0)
                if value > best[i] + 1e-9 {
                    best[i] = value
                    choice[i] = len
                }
            }
        }
        guard best[counted] > -.infinity else {
            return [PracticeSection(id: 0, measures: 0...(count - 1), boundaryStrength: 0)]
        }
        var bounds: [(Int, Int)] = []
        var i = counted
        while i > 0 {
            let len = choice[i]
            bounds.append((first + i - len, first + i - 1))
            i -= len
        }
        bounds.reverse()
        if first > 0, !bounds.isEmpty { bounds[0].0 = 0 }
        return bounds.enumerated().map { idx, b in
            PracticeSection(id: idx, measures: b.0...b.1, boundaryStrength: b.1 == count - 1 ? 0 : strengths[b.1])
        }
    }

    /// Section for the “excerpt” in the daily plan (5 min.): the first one that has not yet been played with
    /// ★★ or more in any pass – this is how the piece progresses day by day. Once all are done, go through
    /// them in order by day (`dayIndex`). `passed` = measure ranges of the ★★ passes (nil = entire piece).
    public static func dailyExcerpt(sections: [PracticeSection], passed: [ClosedRange<Int>?],
                                    dayIndex: Int) -> PracticeSection? {
        guard !sections.isEmpty else { return nil }
        func isPassed(_ s: PracticeSection) -> Bool {
            passed.contains { range in
                guard let range else { return true }
                return range.lowerBound <= s.measures.lowerBound && range.upperBound >= s.measures.upperBound
            }
        }
        if let open = sections.first(where: { !isPassed($0) }) { return open }
        let n = sections.count
        return sections[((dayIndex % n) + n) % n]
    }

    /// Is the first measure a pickup (shorter than the time signature)?
    public static func hasPickup(_ score: Score) -> Bool {
        guard let m = score.measures.first else { return false }
        return m.duration < m.time.measureDuration
    }

    /// Strength of the phrase boundary after each measure (index = measure).
    public static func boundaryStrengths(for score: Score) -> [Double] {
        let timeline = Timeline(score: score)
        let byMeasure = Dictionary(grouping: timeline.notes, by: \.measureIndex)
        let rightHand = timeline.notes.filter { $0.hand == .right }
        let melodySource = rightHand.isEmpty ? timeline.notes : rightHand
        let melody = Dictionary(grouping: melodySource, by: \.measureIndex)

        return score.measures.indices.map { m in
            let info = score.measures[m]
            let tonic = ((info.key.tonic.midi % 12) + 12) % 12
            var s = 0.0
            let end = info.end
            // Pause at the bar line: no melody note sounds until the bar line.
            let soundingAtEnd = melodySource.contains { $0.onset < end && $0.onset + $0.duration >= end }
            let melodyHere = melody[m] ?? []
            if !soundingAtEnd && (!melodyHere.isEmpty || m > 0) { s += 2 }
            // Long final note: last melody note (ties merged) ≥ half a measure or ≥ a half note.
            let lastOnset = melodyHere.map(\.onset).max()
            let last = lastOnset.flatMap { o in melodyHere.filter { $0.onset == o }.max { $0.midi < $1.midi } }
                ?? melodySource.first { $0.onset < info.offset && $0.onset + $0.duration > info.offset }
            let longThreshold = min(Fraction(1, 2), info.time.measureDuration / 2)
            if let last, last.duration >= longThreshold { s += 2 }
            if let last, ((last.midi % 12) + 12) % 12 == tonic { s += 1 }
            // Bass on the root note at the last strike of the measure.
            if let o = (byMeasure[m] ?? []).map(\.onset).max(),
               let bass = (byMeasure[m] ?? []).filter({ $0.onset == o }).min(by: { $0.midi < $1.midi }),
               ((bass.midi % 12) + 12) % 12 == tonic, (byMeasure[m] ?? []).count > 1 {
                s += 0.5
            }
            // The following rhythm begins with a pause (new phrase starts).
            if m + 1 < score.measures.count {
                let next = score.measures[m + 1].offset
                let soundingAtNext = melodySource.contains { $0.onset <= next && $0.onset + $0.duration > next }
                if !soundingAtNext && !(melody[m + 1] ?? []).isEmpty { s += 0.5 }
            }
            return s
        }
    }

    /// Guided practice plan (FEATURE-SPEC §5): per section first each hand alone slowly, then both hands slow
    /// → medium → target tempo; after that, sections are chained in pairs until the whole piece works in
    /// run-through mode.
    public static func guidedPlan(for score: Score, sections: [PracticeSection]? = nil,
                                  targetTempoPercent: Double = 100,
                                  options: GuidedPlan.Options = GuidedPlan.Options()) -> GuidedPlan {
        let parts = sections ?? self.sections(for: score)
        var stages: [GuidedStage] = []
        let target = PracticeConfiguration.clampTempo(targetTempoPercent)
        let tempos = options.tempoSteps.map { PracticeConfiguration.clampTempo(($0 * target).rounded()) }
        let slow = tempos.first ?? target

        for section in parts {
            let hasRight = !Timeline(score: score, hands: .right, measureRange: section.measures).notes.isEmpty
            let hasLeft = !Timeline(score: score, hands: .left, measureRange: section.measures).notes.isEmpty
            guard hasRight || hasLeft else { continue }
            let label = sectionLabel(section, in: score)
            if hasRight && hasLeft {
                stages.append(GuidedStage(kind: .section(section.id), measures: section.measures, hands: .right,
                                          tempoPercent: slow, mode: .tempo, title: "\(label): right hand, \(Int(slow))%",
                                          requirement: options.requirement))
                stages.append(GuidedStage(kind: .section(section.id), measures: section.measures, hands: .left,
                                          tempoPercent: slow, mode: .tempo, title: "\(label): left hand, \(Int(slow))%",
                                          requirement: options.requirement))
            }
            let hands: HandSelection = hasRight && hasLeft ? .both : (hasRight ? .right : .left)
            for t in tempos {
                stages.append(GuidedStage(kind: .section(section.id), measures: section.measures, hands: hands,
                                          tempoPercent: t, mode: .tempo,
                                          title: "\(label): \(hands.displayName), \(Int(t))%",
                                          requirement: options.requirement))
            }
        }

        // Chain: combine in pairs until a block encompasses the entire piece.
        var blocks = parts.map(\.measures)
        let allHands: HandSelection = Timeline(score: score, hands: .left).notes.isEmpty ? .right
            : (Timeline(score: score, hands: .right).notes.isEmpty ? .left : .both)
        while blocks.count > 1 {
            var merged: [ClosedRange<Int>] = []
            var i = 0
            while i < blocks.count {
                if i + 1 < blocks.count {
                    let joined = blocks[i].lowerBound...blocks[i + 1].upperBound
                    merged.append(joined)
                    let isWhole = blocks.count == 2
                    let title = isWhole ? "Whole piece at the target tempo"
                        : "Link measures \(number(joined.lowerBound, score))–\(number(joined.upperBound, score))"
                    stages.append(GuidedStage(kind: isWhole ? .wholePiece : .chain(joined), measures: joined, hands: allHands,
                                              tempoPercent: target, mode: isWhole ? .runThrough : .tempo, title: title,
                                              requirement: options.requirement))
                } else {
                    merged.append(blocks[i])
                }
                i += 2
            }
            blocks = merged
        }
        return GuidedPlan(sections: parts, stages: stages)
    }

    static func number(_ index: Int, _ score: Score) -> Int {
        score.measures.indices.contains(index) ? score.measures[index].number : index + 1
    }

    static func sectionLabel(_ s: PracticeSection, in score: Score) -> String {
        let a = number(s.measures.lowerBound, score), b = number(s.measures.upperBound, score)
        return "Section \(s.id + 1) (\(a == b ? "Measure \(a)" : "Measures \(a)–\(b)"))"
    }
}

// MARK: - Guided plan

/// A stage of guided practice (one or more sessions, until the requirement is met).
public struct GuidedStage: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case section(Int)
        case chain(ClosedRange<Int>)
        case wholePiece
    }

    /// When a stage is completed. Consciously unaware of the stars: ★★ requires ≥ 80% of the target tempo and
    /// would never be achievable on the slow stages (60%).
    public struct Requirement: Hashable, Sendable {
        public var accuracy: Double = 0.9
        public var timing: Double = 0.8
        public init() {}
    }

    public var kind: Kind
    public var measures: ClosedRange<Int>
    public var hands: HandSelection
    public var tempoPercent: Double
    public var mode: PracticeMode
    public var title: String
    public var requirement: Requirement

    /// Does the attempt fulfill these stages (same hands, measures covered, tempo not slower)?
    public func isPassed(by attempt: AttemptResult) -> Bool {
        guard attempt.mode.isTimed, attempt.isScorable, attempt.hands == hands || attempt.hands == .both else { return false }
        if let m = attempt.measures, !(m.lowerBound <= measures.lowerBound && m.upperBound >= measures.upperBound) {
            return false
        }
        return attempt.tempoPercent + 1e-9 >= tempoPercent
            && attempt.accuracy + 1e-9 >= requirement.accuracy
            && attempt.timing + 1e-9 >= requirement.timing
    }
}

public struct GuidedPlan: Hashable, Sendable {
    public struct Options: Hashable, Sendable {
        /// Speed steps relative to the target speed (slow → medium → target).
        public var tempoSteps: [Double] = [0.6, 0.8, 1.0]
        public var requirement = GuidedStage.Requirement()
        public init() {}
    }

    public var sections: [PracticeSection]
    public var stages: [GuidedStage]

    /// Session configuration for a stage based on the general settings.
    public func configuration(for stageIndex: Int, base: PracticeConfiguration) -> PracticeConfiguration? {
        guard stages.indices.contains(stageIndex) else { return nil }
        let s = stages[stageIndex]
        var c = base
        c.mode = s.mode
        c.hands = s.hands
        c.tempoPercent = s.tempoPercent
        // The plan sets the step-by-step pace, not the user.
        c.prescribedStartTempoPercent = s.tempoPercent
        c.measures = s.kind == .wholePiece ? nil : s.measures
        c.repetitions = s.mode == .runThrough ? .count(1) : .count(3)
        c.autoTempo = false
        c.playOtherHand = s.hands != .both && base.playOtherHand
        return c
    }
}

/// Progress in the guided plan (saved; the app saves after each attempt).
public struct GuidedProgress: Hashable, Sendable {
    public let plan: GuidedPlan
    public private(set) var stageIndex = 0

    public init(plan: GuidedPlan, stageIndex: Int = 0) {
        self.plan = plan
        self.stageIndex = min(max(0, stageIndex), plan.stages.count)
    }

    public var currentStage: GuidedStage? { plan.stages.indices.contains(stageIndex) ? plan.stages[stageIndex] : nil }
    public var isComplete: Bool { stageIndex >= plan.stages.count }

    /// Try it; true = stage passed, move on to the next.
    @discardableResult
    public mutating func record(_ attempt: AttemptResult) -> Bool {
        guard let stage = currentStage, stage.isPassed(by: attempt) else { return false }
        stageIndex += 1
        return true
    }
}
