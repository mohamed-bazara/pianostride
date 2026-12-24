import Foundation
import MusicCore

// MARK: - (a) Fact cards

/// Learning state of a card.
public enum CardState: String, Codable, Sendable, CaseIterable {
    /// Never practiced.
    case new
    /// First passes within a session (minute intervals).
    case learning
    /// In the long-term rhythm (days).
    case review
    /// Again at short intervals after an error in the repetition.
    case relearning
}

/// Rating of an answer (as in Anki/FSRS).
public enum ReviewRating: Int, Codable, Sendable, CaseIterable, Comparable {
    case again = 1, hard, good, easy

    public static func < (l: ReviewRating, r: ReviewRating) -> Bool { l.rawValue < r.rawValue }

    /// Evaluation for correctness and response time.
    ///
    /// Why not have yourself rate it like in Anki? On the keyboard, the answer is a single key; the reaction
    /// time reliably indicates how confident you were compared to a button press. Thresholds for reading
    /// scores: under `fast` = easy, up to `slow` = good, above that = hard. Multiple attempts until the
    /// correct key count as "hard," and incorrect attempts as "try again."
    public static func from(correct: Bool, reactionTime: TimeInterval?, attempts: Int = 1,
                            fast: TimeInterval = 1.2, slow: TimeInterval = 3.0) -> ReviewRating {
        guard correct else { return .again }
        if attempts > 1 { return .hard }
        guard let t = reactionTime, t.isFinite, t >= 0 else { return .good }
        if t <= fast { return .easy }
        if t <= slow { return .good }
        return .hard
    }
}

/// A fact card with a memory model.
public struct Card: Codable, Hashable, Sendable, Identifiable {
    /// Canonical card ID (see `CardID`), for example, "note:treble:C5".
    public var id: String
    public var kind: CardKind
    public var state: CardState
    public var due: Date
    /// Memory stability in days: after `stability` days, the retrieval probability is 90%.
    public var stability: Double
    /// Difficulty 1 (easy) … 10 (hard).
    public var difficulty: Double
    public var reps: Int
    public var lapses: Int
    public var lastReview: Date?

    /// New card, due immediately.
    public init(id: String, kind: CardKind? = nil, createdAt: Date) {
        self.id = id
        self.kind = kind ?? CardID(id)?.kind ?? .term
        self.state = .new
        self.due = createdAt
        self.stability = 0
        self.difficulty = 0
        self.reps = 0
        self.lapses = 0
        self.lastReview = nil
    }

    public init(spec: CardSpec, createdAt: Date) {
        self.init(id: CardID(spec.id)?.canonical ?? spec.id, createdAt: createdAt)
    }

    public func isDue(at date: Date) -> Bool { due <= date }
}

/// Parameters of the simplified FSRS model (standard values from FSRS-4.5).
public struct FSRSParameters: Codable, Hashable, Sendable {
    /// Initial stability (days) for again/hard/good/easy.
    public var initialStability: [Double] = [0.4, 0.6, 2.4, 5.8]
    /// Initial difficulty with "good" and change depending on the evaluation level.
    public var initialDifficulty = 4.93
    public var difficultyStep = 0.94
    public var difficultyChange = 0.86
    /// Returns to the initial difficulty (prevents cards from sticking to 10).
    public var meanReversion = 0.01
    /// Stability increase in case of success.
    public var growth = 1.49
    public var stabilityDecay = 0.14
    public var retrievabilityGain = 0.94
    public var hardPenalty = 0.29
    public var easyBonus = 2.61
    /// Stability after forgetting.
    public var lapseFactor = 2.18
    public var lapseDifficultyExponent = 0.05
    public var lapseStabilityExponent = 0.34
    public var lapseRetrievabilityGain = 1.26

    public init() {}
}

/// Planner for fact cards according to the FSRS basic idea.
///
/// Model (simplified, deterministic, without "fuzz"):
/// - Probability of retrieval after t days: R(t, S) = (1 + F·t/S)^D with D = −0.5, F = 19/81, so that R(S, S)
///   = 0.9.
/// - Interval for desired holding rate r: I = S/F · (r^(1/D) − 1); when r = 0.9, I = S.
/// - Success: S' = S · (1 + e^w8 · (11 − D) · S^(−w9) · (e^(w10·(1−R)) − 1) · Penalty/Bonus). Heavy cards
///   (high D), already stable cards (large S), and easily drawable (R ≈ 1) grow more slowly – repeating “too
///   early” yields little.
/// - Error: S' = w11 · D^(−w12) · ((S+1)^w13 − 1) · e^(w14·(1−R)), at most S.
/// - Difficulty: D' = D - w6·(G - 3), then easier retreat to the initial difficulty, 1...10.
///
/// Limits: Repetition intervals are at least 1 day and no more than 365 days. Learning/relearning steps occur
/// within the session (in minutes) so that a new note appears multiple times in a row. Why FSRS instead of
/// SM-2 (Anki classic)? SM-2 does not know the probability of retrieval; FSRS explains why reviewing after a
/// long break is more effective and can be later calibrated with your own data (parameters are a Struct).
public struct FSRSScheduler: Sendable {
    public static let decay = -0.5
    public static let factor = 19.0 / 81.0
    private static let day: TimeInterval = 86_400

    public var parameters: FSRSParameters
    public var desiredRetention: Double
    public var minimumInterval: Double
    public var maximumInterval: Double
    /// Learning steps (minutes) for new cards at again/hard.
    public var learningSteps: [Double]
    /// New learning step (minutes) after an error.
    public var relearningStep: Double

    public init(parameters: FSRSParameters = FSRSParameters(), desiredRetention: Double = 0.9,
                minimumInterval: Double = 1, maximumInterval: Double = 365,
                learningSteps: [Double] = [1, 10], relearningStep: Double = 10) {
        self.parameters = parameters
        self.desiredRetention = min(0.99, max(0.7, desiredRetention))
        self.minimumInterval = max(1, minimumInterval)
        self.maximumInterval = max(self.minimumInterval, maximumInterval)
        self.learningSteps = learningSteps.isEmpty ? [1] : learningSteps
        self.relearningStep = relearningStep
    }

    /// Probability of retrieval after `elapsedDays` with stability `stability`.
    public static func retrievability(elapsedDays: Double, stability: Double) -> Double {
        guard stability > 0 else { return 0 }
        return pow(1 + factor * max(0, elapsedDays) / stability, decay)
    }

    public func retrievability(of card: Card, at date: Date) -> Double {
        guard card.state != .new, let last = card.lastReview else { return 0 }
        return FSRSScheduler.retrievability(elapsedDays: date.timeIntervalSince(last) / FSRSScheduler.day,
                                            stability: card.stability)
    }

    /// Interval (days, rounded and limited) for stability.
    public func interval(forStability s: Double) -> Double {
        let raw = s / FSRSScheduler.factor * (pow(desiredRetention, 1 / FSRSScheduler.decay) - 1)
        let rounded = raw.isFinite ? raw.rounded() : maximumInterval
        return min(maximumInterval, max(minimumInterval, rounded))
    }

    private func clampDifficulty(_ d: Double) -> Double { min(10, max(1, d)) }

    private func initialDifficulty(_ g: ReviewRating) -> Double {
        clampDifficulty(parameters.initialDifficulty - Double(g.rawValue - 3) * parameters.difficultyStep)
    }

    private func nextDifficulty(_ d: Double, _ g: ReviewRating) -> Double {
        let changed = d - parameters.difficultyChange * Double(g.rawValue - 3)
        let reverted = parameters.meanReversion * initialDifficulty(.good) + (1 - parameters.meanReversion) * changed
        return clampDifficulty(reverted)
    }

    private func successStability(_ s: Double, _ d: Double, _ r: Double, _ g: ReviewRating) -> Double {
        let p = parameters
        let modifier = g == .hard ? p.hardPenalty : g == .easy ? p.easyBonus : 1
        let gain = exp(p.growth) * (11 - d) * pow(s, -p.stabilityDecay) * (exp(p.retrievabilityGain * (1 - r)) - 1) * modifier
        return s * (1 + max(0, gain))
    }

    private func lapseStability(_ s: Double, _ d: Double, _ r: Double) -> Double {
        let p = parameters
        let next = p.lapseFactor * pow(d, -p.lapseDifficultyExponent) * (pow(s + 1, p.lapseStabilityExponent) - 1)
            * exp(p.lapseRetrievabilityGain * (1 - r))
        return max(0.1, min(next, s))
    }

    /// Submit a review and return the updated card.
    public func review(_ card: Card, rating: ReviewRating, at now: Date) -> Card {
        var c = card
        let elapsed = card.lastReview.map { max(0, now.timeIntervalSince($0) / FSRSScheduler.day) } ?? 0
        let r = card.state == .new ? 0 : FSRSScheduler.retrievability(elapsedDays: elapsed, stability: card.stability)
        c.reps += 1
        c.lastReview = now

        switch card.state {
        case .new:
            c.stability = parameters.initialStability[rating.rawValue - 1]
            c.difficulty = initialDifficulty(rating)
            switch rating {
            case .again, .hard:
                c.state = .learning
                c.due = now.addingTimeInterval(60 * learningSteps[min(rating == .again ? 0 : 1, learningSteps.count - 1)])
            case .good, .easy:
                c.state = .review
                c.due = now.addingTimeInterval(interval(forStability: c.stability) * FSRSScheduler.day)
            }
        case .learning, .relearning:
            c.difficulty = nextDifficulty(card.difficulty, rating)
            switch rating {
            case .again:
                c.stability = max(0.1, min(card.stability, parameters.initialStability[0]))
                c.due = now.addingTimeInterval(60 * (card.state == .learning ? learningSteps[0] : relearningStep))
            case .hard:
                c.due = now.addingTimeInterval(60 * (card.state == .learning ? learningSteps[learningSteps.count - 1] : relearningStep))
            case .good, .easy:
                // Short-term success: New cards reach the initial stability of "good"/"easy"; after an error,
                // the (reduced) stability remains, and "easy" slightly increases it.
                if card.state == .learning {
                    c.stability = max(card.stability, parameters.initialStability[rating.rawValue - 1])
                } else {
                    c.stability = rating == .easy ? card.stability * 1.5 : card.stability
                }
                c.state = .review
                c.due = now.addingTimeInterval(interval(forStability: c.stability) * FSRSScheduler.day)
            }
        case .review:
            c.difficulty = nextDifficulty(card.difficulty, rating)
            if rating == .again {
                c.lapses += 1
                c.stability = lapseStability(card.stability, card.difficulty, r)
                c.state = .relearning
                c.due = now.addingTimeInterval(60 * relearningStep)
            } else {
                c.stability = successStability(card.stability, card.difficulty, r, rating)
                c.due = now.addingTimeInterval(interval(forStability: c.stability) * FSRSScheduler.day)
            }
        }
        return c
    }

    /// Preview: Distance to the next maturity per rating (seconds).
    public func preview(_ card: Card, at now: Date) -> [ReviewRating: TimeInterval] {
        var out: [ReviewRating: TimeInterval] = [:]
        for g in ReviewRating.allCases { out[g] = review(card, rating: g, at: now).due.timeIntervalSince(now) }
        return out
    }

    /// Due cards, the most endangered (lowest R) first; new cards last.
    public func dueCards(_ cards: [Card], at date: Date, limit: Int? = nil) -> [Card] {
        let due = cards.filter { $0.isDue(at: date) }.sorted { a, b in
            if (a.state == .new) != (b.state == .new) { return b.state == .new }
            let ra = retrievability(of: a, at: date), rb = retrievability(of: b, at: date)
            return ra != rb ? ra < rb : a.id < b.id
        }
        return limit.map { Array(due.prefix(max(0, $0))) } ?? due
    }
}

// MARK: - (b) Piece and lesson refresher

/// Result of a refresher.
public enum RefreshOutcome: String, Codable, Sendable {
    case good, ok, weak

    /// Out of stars: ★★★ good, ★★ okay, otherwise weak.
    public static func from(stars: Int) -> RefreshOutcome { stars >= 3 ? .good : stars == 2 ? .ok : .weak }

    /// From a precision of 0...1: ≥ 90% good, ≥ 75% ok.
    public static func from(accuracy: Double) -> RefreshOutcome {
        accuracy + 1e-9 >= 0.9 ? .good : accuracy + 1e-9 >= 0.75 ? .ok : .weak
    }
}

/// A piece or a lesson to refresh yourself.
public struct RefreshItem: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case lesson, piece }

    public var id: String
    public var kind: Kind
    /// Position in the interval ladder (0 = 1 day).
    public var ladderIndex: Int
    /// Gold piece in the repertoire (own rhythm 14–42 days).
    public var isRepertoire: Bool
    /// Current repertoire interval in days.
    public var repertoireInterval: Int
    public var due: Date
    public var lastPracticed: Date?
    public var lastOutcome: RefreshOutcome?

    public func isDue(at date: Date) -> Bool { due <= date }
}

/// Review of pieces/lessons using an adaptive interval ladder.
///
/// Ranks 1, 3, 7, 14, 30, 60 days: good → next step, ok → same step, weak → one step back. The repertoire
/// (Gold) switches to its own rhythm of 14–42 days: good ×1.5 (up to 42), weak back to 14. Why no FSRS cards
/// for pieces? Motoric skill has no “recall probability” like a fact, and the evidence for fixed intervals is
/// weak (research) – a simple, understandable ladder that follows the results is more honest.
public struct RefreshScheduler: Sendable {
    public var ladder: [Int]
    public var repertoireRange: ClosedRange<Int>
    public var calendar: Calendar

    public init(ladder: [Int] = [1, 3, 7, 14, 30, 60], repertoireRange: ClosedRange<Int> = 14...42, calendar: Calendar) {
        self.ladder = ladder.isEmpty ? [1] : ladder
        self.repertoireRange = repertoireRange
        self.calendar = calendar
    }

    /// Due date `days` calendar days later, at the beginning of the day (so that "due today" applies all day
    /// long).
    private func date(_ days: Int, after date: Date) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: days, to: start) ?? start.addingTimeInterval(Double(days) * 86_400)
    }

    /// Record anew (e.g. after the first ★): due the next day.
    public func introduce(id: String, kind: RefreshItem.Kind, at now: Date) -> RefreshItem {
        RefreshItem(id: id, kind: kind, ladderIndex: 0, isRepertoire: false, repertoireInterval: repertoireRange.lowerBound,
                    due: date(ladder[0], after: now), lastPracticed: now, lastOutcome: nil)
    }

    public func interval(for item: RefreshItem) -> Int {
        item.isRepertoire ? item.repertoireInterval : ladder[min(max(0, item.ladderIndex), ladder.count - 1)]
    }

    /// Enter a result.
    public func record(_ item: RefreshItem, outcome: RefreshOutcome, at now: Date) -> RefreshItem {
        var i = item
        i.lastPracticed = now
        i.lastOutcome = outcome
        if i.isRepertoire {
            switch outcome {
            case .good: i.repertoireInterval = min(repertoireRange.upperBound, Int((Double(i.repertoireInterval) * 1.5).rounded()))
            case .ok: break
            case .weak: i.repertoireInterval = repertoireRange.lowerBound
            }
            i.repertoireInterval = min(max(i.repertoireInterval, repertoireRange.lowerBound), repertoireRange.upperBound)
        } else {
            switch outcome {
            case .good: i.ladderIndex = min(i.ladderIndex + 1, ladder.count - 1)
            case .ok: break
            case .weak: i.ladderIndex = max(i.ladderIndex - 1, 0)
            }
        }
        i.due = date(interval(for: i), after: now)
        return i
    }

    /// The piece has reached gold → repertoire rhythm.
    public func promoteToRepertoire(_ item: RefreshItem, at now: Date) -> RefreshItem {
        var i = item
        i.isRepertoire = true
        i.repertoireInterval = repertoireRange.lowerBound
        i.due = date(i.repertoireInterval, after: now)
        return i
    }

    /// Due entries, the most overdue first.
    public func dueItems(_ items: [RefreshItem], at date: Date) -> [RefreshItem] {
        items.filter { $0.isDue(at: date) }.sorted { $0.due != $1.due ? $0.due < $1.due : $0.id < $1.id }
    }
}

// MARK: - (c) Weaknesses-weights for the Note Flash

/// Weights per MIDI note from cards and error heatmaps.
///
/// Weight = 1 + 3·(1 − R) + 0.4·min(Error, 5) + (Difficulty − 1)/9 · 1.5 (+ 1.5 for new cards) + 4 · Error
/// rate of the heatmap. Lower bound 1: High notes occur less often, but never not at all – otherwise a
/// forgotten fact would no longer be noticed.
public enum WeaknessWeights {
    public static func noteFlashWeights(cards: [Card], scheduler: FSRSScheduler = FSRSScheduler(), at date: Date,
                                        clef: Clef? = nil, heatmap: [Int: Double] = [:]) -> [Int: Double] {
        var out: [Int: Double] = [:]
        for card in cards {
            guard case .note(let c, let pitch)? = CardID(card.id), clef == nil || clef == c else { continue }
            var w = 1.0
            if card.state == .new {
                w += 1.5
            } else {
                w += 3 * (1 - scheduler.retrievability(of: card, at: date))
                w += 0.4 * Double(min(card.lapses, 5))
                w += max(0, card.difficulty - 1) / 9 * 1.5
            }
            out[pitch.midi] = max(out[pitch.midi] ?? 0, w)
        }
        for (midi, rate) in heatmap where rate.isFinite {
            out[midi] = (out[midi] ?? 1) + 4 * min(1, max(0, rate))
        }
        return out
    }
}
