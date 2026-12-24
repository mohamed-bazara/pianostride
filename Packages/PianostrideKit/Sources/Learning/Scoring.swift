import Foundation
import MusicCore

// MARK: - Note result

/// Result of a single expected (or unexpected) note.
public enum NoteResult: String, Codable, Sendable, CaseIterable {
    /// Correct tone in the "in time" window (waiting mode: correct on the first attempt).
    case hit
    /// Right tone, but too early (still in the hit window).
    case early
    /// Right tone, but too late (still in the hit window).
    case late
    /// Expected tone not played.
    case missed
    /// Incorrect (additional) tone.
    case wrong

    /// The right tone, regardless of timing.
    public var isCorrectPitch: Bool { self == .hit || self == .early || self == .late }
}

/// Evaluation of a note according to tone, timing and duration (separately - FEATURE-SPEC §0.3).
///
/// When `.wrong` is true, `playedMIDI` is the wrong note and `expectedMIDI` – if known – is the note that was
/// expected at this position. Only then does feedback detect errors ("F instead of G").
public struct NoteOutcome: Codable, Hashable, Sendable {
    public var expectedMIDI: Int?
    public var playedMIDI: Int?
    public var result: NoteResult
    /// Seconds, < 0 = too early, > 0 = too late (only for hits).
    public var deviation: Double?
    /// Played / recorded duration (🧪, only if measurable).
    public var durationRatio: Double?
    /// Beat index (0-based, like `TimelineNote.measureIndex`).
    public var measureIndex: Int?
    public var hand: Hand?
    /// `VoiceEvent.id` of the expected note (for the mistake map and the reference to the fingering).
    public var eventID: Int?
    /// Time in seconds from the start of the trial (sequence, fatigue).
    public var time: Double?

    public init(expectedMIDI: Int?, playedMIDI: Int?, result: NoteResult, deviation: Double? = nil,
                durationRatio: Double? = nil, measureIndex: Int? = nil, hand: Hand? = nil,
                eventID: Int? = nil, time: Double? = nil) {
        self.expectedMIDI = expectedMIDI
        self.playedMIDI = playedMIDI
        self.result = result
        self.deviation = deviation
        self.durationRatio = durationRatio
        self.measureIndex = measureIndex
        self.hand = hand
        self.eventID = eventID
        self.time = time
    }

    /// Does this note count towards the expected notes (not with additional incorrect notes)?
    public var isExpected: Bool { result != .wrong && expectedMIDI != nil }
}

// MARK: - Attempt

/// A completed attempt in the player (a run-through, a loop run... ).
public struct AttemptResult: Codable, Hashable, Sendable {
    public var mode: PracticeMode
    public var hands: HandSelection
    public var tempoPercent: Double
    public var targetTempoPercent: Double
    public var outcomes: [NoteOutcome]
    /// Wait mode: Number of steps and how many correct on the first attempt.
    public var steps: Int?
    public var firstTryCorrect: Int?
    /// Practiced measures (0-based indices), nil = whole piece.
    public var measures: ClosedRange<Int>?
    /// Which score excerpt the piece belongs to (`ScoreRef.key` or piece ID).
    public var scoreKey: String?
    public var startedAt: Date
    public var duration: TimeInterval
    /// The predetermined starting pace of the session (e.g., 75% for a lesson step “75 → 100”). A clean
    /// passage at this pace is sufficient for ★★ (`PassRules.stars(for:)`); ★★★ require the target pace
    /// further. Optional, so that older saved attempts remain readable.
    public var startTempoPercent: Double?

    public init(mode: PracticeMode, hands: HandSelection = .both, tempoPercent: Double = 100,
                targetTempoPercent: Double = 100, outcomes: [NoteOutcome], steps: Int? = nil,
                firstTryCorrect: Int? = nil, measures: ClosedRange<Int>? = nil, scoreKey: String? = nil,
                startedAt: Date, duration: TimeInterval, startTempoPercent: Double? = nil) {
        self.startTempoPercent = startTempoPercent
        self.mode = mode
        self.hands = hands
        self.tempoPercent = tempoPercent
        self.targetTempoPercent = targetTempoPercent
        self.outcomes = outcomes
        self.steps = steps
        self.firstTryCorrect = firstTryCorrect
        self.measures = measures
        self.scoreKey = scoreKey
        self.startedAt = startedAt
        self.duration = duration
    }

    public var endedAt: Date { startedAt.addingTimeInterval(duration) }

    public var expectedCount: Int { outcomes.filter(\.isExpected).count }
    public var hitCount: Int { outcomes.filter { $0.result.isCorrectPitch }.count }
    public var onTimeCount: Int { outcomes.filter { $0.result == .hit }.count }
    public var earlyCount: Int { outcomes.filter { $0.result == .early }.count }
    public var lateCount: Int { outcomes.filter { $0.result == .late }.count }
    public var missedCount: Int { outcomes.filter { $0.result == .missed }.count }
    public var wrongCount: Int { outcomes.filter { $0.result == .wrong }.count }

    /// Is there anything to evaluate at all? (0 expected notes → no stars.)
    public var isScorable: Bool {
        if mode == .wait, let s = steps, s > 0 { return true }
        return expectedCount > 0
    }

    /// Wait mode: The percentage of steps that were correct on the first try.
    public var firstTryAccuracy: Double {
        if let s = steps, s > 0, let f = firstTryCorrect { return min(1, max(0, Double(f) / Double(s))) }
        guard expectedCount > 0 else { return 0 }
        return Double(onTimeCount) / Double(expectedCount)
    }

    /// Notes: Proportion of correct expected notes; incorrect notes count for half (as
    /// `TempoSummary.accuracy` does in Recognition, so that live display and stars match). In wait mode =
    /// `firstTryAccuracy`. 0 if nothing was expected.
    public var accuracy: Double {
        if mode == .wait { return firstTryAccuracy }
        guard expectedCount > 0 else { return 0 }
        return max(0, (Double(hitCount) - 0.5 * Double(wrongCount)) / Double(expectedCount))
    }

    /// Timing: Percentage of hits in the "in time" window. 0 without hits; not evaluated in waiting mode (1).
    public var timing: Double {
        if mode == .wait { return 1 }
        guard hitCount > 0 else { return 0 }
        return Double(onTimeCount) / Double(hitCount)
    }

    /// Duration: Average across all measured note lengths (nil = not measured). Generous: 70–140% of the
    /// notated duration counts fully (panel sustain, room reverb, 🧪).
    public var durationScore: Double? {
        let ratios = outcomes.compactMap(\.durationRatio).filter { $0.isFinite && $0 >= 0 }
        guard !ratios.isEmpty else { return nil }
        let scores = ratios.map { r -> Double in
            if r < 0.7 { return r / 0.7 }
            if r > 1.4 { return max(0, 1 - (r - 1.4)) }
            return 1
        }
        return scores.reduce(0, +) / Double(scores.count)
    }

    /// Speed relative to the target speed (1 = target speed).
    public var tempoRatio: Double {
        guard targetTempoPercent > 0 else { return 0 }
        return tempoPercent / targetTempoPercent
    }

    /// Average deviation of the hits (s), < 0 = tendency to be early.
    public var meanDeviation: Double? {
        let d = outcomes.compactMap { $0.result.isCorrectPitch ? $0.deviation : nil }
        return d.isEmpty ? nil : d.reduce(0, +) / Double(d.count)
    }
}

// MARK: - Stars

/// Thresholds of a lesson (FEATURE-SPEC §4). Values are fractions 0…1.
///
/// JSON in `Lesson.passRules`: only the fields that should differ, e.g., `{"threeStarNoteAccuracy": 0.94}` –
/// all others retain the default.
public struct PassRules: Codable, Hashable, Sendable {
    /// ★ in waiting mode: correct proportion on the first attempt (85%; ★★ from 90%, ★★★ from 96%, so that
    /// all three stages are reachable).
    public var oneStarFirstTryAccuracy: Double = 0.85
    /// ★★: Proportion of correct notes – in wait mode on the first attempt, in tempo mode together with
    /// timing and tempo. In tempo mode simultaneously the ★ threshold (safe notes).
    public var twoStarNoteAccuracy: Double = 0.90
    public var twoStarTiming: Double = 0.80
    public var twoStarMinTempoRatio: Double = 0.80
    /// ★★★: target tempo.
    public var threeStarNoteAccuracy: Double = 0.96
    public var threeStarTiming: Double = 0.90
    public var threeStarMinTempoRatio: Double = 1.0
    /// Lessons without tempo piece (quiz, listening, finding keys): Minimum value per component and average
    /// for ★★/★★★.
    public var practicePass: Double = 0.6
    public var practiceTwoStar: Double = 0.85
    public var practiceThreeStar: Double = 0.95

    public init() {}

    public static let standard = PassRules()

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case oneStarFirstTryAccuracy, twoStarNoteAccuracy, twoStarTiming, twoStarMinTempoRatio,
             threeStarNoteAccuracy, threeStarTiming, threeStarMinTempoRatio,
             practicePass, practiceTwoStar, practiceThreeStar
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PassRules()
        oneStarFirstTryAccuracy = try c.value(.oneStarFirstTryAccuracy, default: d.oneStarFirstTryAccuracy)
        twoStarNoteAccuracy = try c.value(.twoStarNoteAccuracy, default: d.twoStarNoteAccuracy)
        twoStarTiming = try c.value(.twoStarTiming, default: d.twoStarTiming)
        twoStarMinTempoRatio = try c.value(.twoStarMinTempoRatio, default: d.twoStarMinTempoRatio)
        threeStarNoteAccuracy = try c.value(.threeStarNoteAccuracy, default: d.threeStarNoteAccuracy)
        threeStarTiming = try c.value(.threeStarTiming, default: d.threeStarTiming)
        threeStarMinTempoRatio = try c.value(.threeStarMinTempoRatio, default: d.threeStarMinTempoRatio)
        practicePass = try c.value(.practicePass, default: d.practicePass)
        practiceTwoStar = try c.value(.practiceTwoStar, default: d.practiceTwoStar)
        practiceThreeStar = try c.value(.practiceThreeStar, default: d.practiceThreeStar)
    }

    /// All shares as (name, value) - for validation.
    var allThresholds: [(String, Double)] {
        [("oneStarFirstTryAccuracy", oneStarFirstTryAccuracy), ("twoStarNoteAccuracy", twoStarNoteAccuracy),
         ("twoStarTiming", twoStarTiming), ("twoStarMinTempoRatio", twoStarMinTempoRatio),
         ("threeStarNoteAccuracy", threeStarNoteAccuracy), ("threeStarTiming", threeStarTiming),
         ("threeStarMinTempoRatio", threeStarMinTempoRatio), ("practicePass", practicePass),
         ("practiceTwoStar", practiceTwoStar), ("practiceThreeStar", practiceThreeStar)]
    }

    private static let epsilon = 1e-9

    /// Stars (0–3) for a single attempt – only based on what is actually evaluated.
    ///
    /// - Wait mode: only the notes count (timing and duration are not evaluated there). On the first attempt,
    ///   correct ≥ `threeStarNoteAccuracy` (96 %) ★★★, ≥ `twoStarNoteAccuracy` (90 %) ★★, ≥
    ///   `oneStarFirstTryAccuracy` (85 %) ★. A flawless run always gives ★★★, even in a light lesson
    ///   (round 14). Medal evaluation continues to rate wait attempts only as ★ (`MasteryEvaluator`).
    /// - Tempo modes: ★★/★★★ based on notes, timing, and tempo. For ★★, the specified starting tempo
    ///   (`AttemptResult.startTempoPercent`, up to `twoStarMinTempoRatio` of the target) is sufficient; for
    ///   ★★★, the target tempo is required. A tempo attempt with correct notes (≥ `twoStarNoteAccuracy`,
    ///   unchanged at 90%) also counts as ★ – anyone who hits the notes in tempo can do so in the waiting
    ///   mode as well; forcing a detour through the waiting mode would be unnecessary.
    public func stars(for attempt: AttemptResult) -> Int {
        guard attempt.isScorable else { return 0 }
        if attempt.mode == .wait {
            let a = attempt.firstTryAccuracy + PassRules.epsilon
            if a >= threeStarNoteAccuracy { return 3 }
            if a >= twoStarNoteAccuracy { return 2 }
            return a >= oneStarFirstTryAccuracy ? 1 : 0
        }
        let acc = attempt.accuracy + PassRules.epsilon
        let timing = attempt.timing + PassRules.epsilon
        let ratio = attempt.tempoRatio + PassRules.epsilon
        let startRatio = attempt.targetTempoPercent > 0
            ? (attempt.startTempoPercent ?? 0) / attempt.targetTempoPercent : 0
        let twoStarRatio = min(twoStarMinTempoRatio, startRatio > 0 ? startRatio : twoStarMinTempoRatio)
        if ratio >= threeStarMinTempoRatio && acc >= threeStarNoteAccuracy && timing >= threeStarTiming { return 3 }
        if ratio >= twoStarRatio && acc >= twoStarNoteAccuracy && timing >= twoStarTiming { return 2 }
        return acc >= twoStarNoteAccuracy ? 1 : 0
    }
}

// MARK: - Step results and lesson stars

/// What a block of a lesson reports as a result.
public enum StepOutcome: Codable, Hashable, Sendable {
    /// Instructional card read, demo listened to, setup confirmed.
    case viewed
    /// An attempt in the player (play, accompany).
    case attempt(AttemptResult)
    /// Quiz answered.
    case answered(correct: Bool, firstTry: Bool)
    /// Task block (finding keys, hearing, rhythm): correctly solved out of a total of.
    case tasks(correct: Int, total: Int)
    /// Play with points (and optionally accuracy 0...1).
    case game(points: Int, accuracy: Double?)
    /// Completed without evaluation (Improvisation).
    case done
}

/// Evaluation of a component over all its attempts.
public struct StepEvaluation: Hashable, Sendable {
    /// Mandatory criterion fulfilled.
    public var completed: Bool
    /// Best result 0…1 (nil = the block is not evaluated, e.g. an explanation card).
    public var score: Double?
    /// Best stars with player blocks (none otherwise).
    public var stars: Int?
    public var attempts: Int
}

/// Stars of a lesson from all the blocks and attempts.
///
/// Rules (documented so that content stays predictable):
/// 1. Without all the mandatory components, there are 0 stars.
/// 2. If the lesson includes mandatory components at a specific tempo (play in tempo mode, accompany), these
///    receive ★★/★★★: for each score (`ScoreRef`), the best attempt counts; the lesson receives the minimum
///    score across all scores (a piece played at tempo and one only in waiting mode would otherwise earn
///    stars for unpracticed work). Completion means at least ★.
/// 3. Otherwise (quiz, hearing, find keys, wait mode) the average of the evaluated components decides: ≥
///    `practiceThreeStar` ★★★, ≥ `practiceTwoStar` ★★, otherwise ★.
/// 4. Without evaluable blocks (only explanation cards), ★ is the maximum (`maxStars`).
public enum LessonScoring {
    public static func evaluate(step: LessonStep, outcomes: [StepOutcome], rules: PassRules) -> StepEvaluation {
        let count = outcomes.count
        switch step {
        case .explain, .listen, .setup:
            return StepEvaluation(completed: !outcomes.isEmpty, score: nil, stars: nil, attempts: count)
        case .improvise:
            return StepEvaluation(completed: !outcomes.isEmpty, score: nil, stars: nil, attempts: count)
        case .play, .accompany:
            let attempts = outcomes.compactMap { o -> AttemptResult? in
                if case .attempt(let a) = o { return a }
                return nil
            }
            let stars = attempts.map { rules.stars(for: $0) }.max() ?? 0
            let best = attempts.map(\.accuracy).max()
            return StepEvaluation(completed: stars >= 1, score: best ?? (attempts.isEmpty ? nil : 0),
                                  stars: stars, attempts: attempts.count)
        case .quiz:
            var best: Double?
            var completed = false
            for o in outcomes {
                guard case .answered(let correct, let firstTry) = o else { continue }
                let s = correct ? (firstTry ? 1.0 : 0.5) : 0.0
                best = max(best ?? 0, s)
                completed = completed || correct
            }
            return StepEvaluation(completed: completed, score: best, stars: nil, attempts: count)
        case .findKeys:
            // Finding the keys is achieved as soon as all targets are found (the view only reports this
            // then). Wrong keys only lower the stars: An insecure beginner – or a sound that slips through as
            // a tone – must not block the lesson (Earlier versions).
            let ratios = outcomes.compactMap { o -> Double? in
                guard case .tasks(let correct, let total) = o else { return nil }
                return total > 0 ? min(1, max(0, Double(correct) / Double(total))) : nil
            }
            return StepEvaluation(completed: !ratios.isEmpty, score: ratios.max(), stars: nil, attempts: count)
        case .ear, .rhythm:
            let ratios = outcomes.compactMap { o -> Double? in
                guard case .tasks(let correct, let total) = o else { return nil }
                return total > 0 ? min(1, max(0, Double(correct) / Double(total))) : nil
            }
            let best = ratios.max()
            return StepEvaluation(completed: (best ?? 0) + 1e-9 >= rules.practicePass, score: best,
                                  stars: nil, attempts: count)
        case .game(let g):
            var best: Double?
            for o in outcomes {
                switch o {
                case .game(let points, let accuracy):
                    let s: Double
                    if let target = g.targetScore, target > 0 {
                        s = min(1, max(0, Double(points) / Double(target)))
                    } else {
                        s = accuracy.map { min(1, max(0, $0)) } ?? 1
                    }
                    best = max(best ?? 0, s)
                case .tasks(let c, let t) where t > 0:
                    best = max(best ?? 0, Double(c) / Double(t))
                default: continue
                }
            }
            return StepEvaluation(completed: best != nil, score: best, stars: nil, attempts: count)
        }
    }

    /// Maximum possible stars for a lesson (1, if there is nothing to rate).
    public static func maxStars(for lesson: Lesson) -> Int {
        let graded = lesson.steps.contains { step in
            switch step {
            case .explain, .listen, .setup, .improvise: return false
            default: return true
            }
        }
        return graded ? 3 : 1
    }

    /// Stars of the lesson (0–3). `outcomes` is grouped by step index.
    public static func stars(for lesson: Lesson, outcomes: [Int: [StepOutcome]], rules: PassRules? = nil) -> Int {
        let rules = rules ?? lesson.effectivePassRules
        guard !lesson.steps.isEmpty else { return 0 }
        let evaluations = lesson.steps.indices.map {
            evaluate(step: lesson.steps[$0], outcomes: outcomes[$0] ?? [], rules: rules)
        }
        let required = lesson.requiredStepIndices
        guard required.allSatisfy({ evaluations[$0].completed }) else { return 0 }

        // Rule 2: Group tempo elements according to the note text.
        var timedGroups: [String: Int] = [:]
        for i in required {
            switch lesson.steps[i] {
            case .play(let p) where p.mode.isTimed:
                timedGroups[p.scoreRef.key] = max(timedGroups[p.scoreRef.key] ?? 0, evaluations[i].stars ?? 0)
            case .accompany:
                timedGroups["accompany:\(i)"] = evaluations[i].stars ?? 0
            default: continue
            }
        }
        // Voluntary speed trials on the same emergency text count (e.g., bonus run).
        for i in lesson.steps.indices where !required.contains(i) {
            if case .play(let p) = lesson.steps[i], let current = timedGroups[p.scoreRef.key] {
                timedGroups[p.scoreRef.key] = max(current, evaluations[i].stars ?? 0)
            }
        }
        if let level = timedGroups.values.min() { return max(1, level) }

        // Rule 3: Average of the evaluated components.
        let scores = lesson.steps.indices.compactMap { i -> Double? in
            guard required.contains(i) || !(outcomes[i] ?? []).isEmpty else { return nil }
            return evaluations[i].score
        }
        guard !scores.isEmpty else { return 1 }
        let mean = scores.reduce(0, +) / Double(scores.count)
        if mean + 1e-9 >= rules.practiceThreeStar { return 3 }
        if mean + 1e-9 >= rules.practiceTwoStar { return 2 }
        return 1
    }
}

// MARK: - Overnight check

/// “Consolidated”: passed again on a later calendar day without practicing it earlier that day.
///
/// Why the first attempt of the day? After three warm-up runs, a success says little about long-term memory;
/// the cold first attempt tests what has remained overnight.
public enum OvernightCheck {
    /// `records`: all attempts (any order) with timestamp and whether the criterion was met. Returns the
    /// timestamp of the passed check (nil = not yet).
    public static func passedAt(_ records: [(date: Date, success: Bool)], calendar: Calendar) -> Date? {
        let sorted = records.sorted { $0.date < $1.date }
        guard let firstSuccess = sorted.first(where: \.success) else { return nil }
        let firstDay = calendar.startOfDay(for: firstSuccess.date)
        var seenDays = Set<Date>()
        for r in sorted {
            let day = calendar.startOfDay(for: r.date)
            guard seenDays.insert(day).inserted else { continue }  // // Just the first attempt of the day
            if day > firstDay && r.success { return r.date }
        }
        return nil
    }

    public static func passed(_ records: [(date: Date, success: Bool)], calendar: Calendar) -> Bool {
        passedAt(records, calendar: calendar) != nil
    }
}

// MARK: - Championship (medals for pieces)

public enum MasteryLevel: Int, Codable, Sendable, CaseIterable, Comparable {
    case none = 0, bronze, silver, gold

    public static func < (l: MasteryLevel, r: MasteryLevel) -> Bool { l.rawValue < r.rawValue }

    public var displayName: String {
        switch self {
        case .none: return "No medal yet"
        case .bronze: return "Bronze"
        case .silver: return "Silver"
        case .gold: return "Gold"
        }
    }
}

/// The status of the championship of a piece including the next hurdle (for display).
public struct MasteryStatus: Hashable, Sendable {
    public var level: MasteryLevel
    /// Best stars per section (same order as the sections).
    public var sectionStars: [Int]
    /// Best accuracy of a run-through at target tempo (nil = none yet).
    public var bestFullTempoRunThrough: Double?
    /// Silver reached, overnight check for gold is out.
    public var overnightCheckPending: Bool
    /// What is missing next (German), nil for gold.
    public var nextRequirement: String?
}

/// Medals (FEATURE-SPEC §7):
/// - Bronze: all sections ★★.
/// - Silver: run-through ≥ 90% at 100% (target) pace. Such a run-through also demonstrates the sections,
///   therefore silver does not require bronze separately.
/// - Gold: Silver + overnight check (later calendar day, first attempt of the day) with ≥ 96%.
public struct MasteryEvaluator: Sendable {
    public var rules: PassRules
    public var silverAccuracy: Double
    public var goldAccuracy: Double
    public var calendar: Calendar
    /// Which hands are needed for the medal (RH pieces: `.right`).
    public var requiredHands: HandSelection

    public init(rules: PassRules = .standard, silverAccuracy: Double = 0.90, goldAccuracy: Double = 0.96,
                calendar: Calendar, requiredHands: HandSelection = .both) {
        self.rules = rules
        self.silverAccuracy = silverAccuracy
        self.goldAccuracy = goldAccuracy
        self.calendar = calendar
        self.requiredHands = requiredHands
    }

    private func handsOK(_ a: AttemptResult) -> Bool {
        a.hands == .both || a.hands == requiredHands
    }

    private func coversWholePiece(_ a: AttemptResult, measureCount: Int) -> Bool {
        guard let m = a.measures else { return true }
        return m.lowerBound <= 0 && m.upperBound >= measureCount - 1
    }

    private func isFullTempoRunThrough(_ a: AttemptResult, measureCount: Int) -> Bool {
        a.mode.isTimed && handsOK(a) && coversWholePiece(a, measureCount: measureCount)
            && a.isScorable && a.tempoRatio + 1e-9 >= 1.0
    }

    /// Stars of a trial for medals. For bronze ("all sections ★★") to retain its significance, a waiting
    /// trial counts for at most ★, and ★★ always require the `twoStarMinTempoRatio` of the target tempo – the
    /// accelerated start tempo of the lessons applies only to lesson stars.
    private func medalStars(_ a: AttemptResult) -> Int {
        guard a.mode.isTimed else { return min(1, rules.stars(for: a)) }
        var strict = a
        strict.startTempoPercent = nil
        return rules.stars(for: strict)
    }

    /// `sections`: 0-based beat indices per section; empty = the whole piece as one section.
    public func status(attempts: [AttemptResult], sections: [ClosedRange<Int>], measureCount: Int) -> MasteryStatus {
        let effectiveSections = sections.isEmpty ? [0...max(0, measureCount - 1)] : sections
        let sectionStars = effectiveSections.map { section -> Int in
            attempts.filter { a in
                guard handsOK(a) else { return false }
                guard let m = a.measures else { return true }
                return m.lowerBound <= section.lowerBound && m.upperBound >= section.upperBound
            }.map(medalStars).max() ?? 0
        }
        let bronze = measureCount > 0 && sectionStars.allSatisfy { $0 >= 2 }

        let fullTempo = attempts.filter { isFullTempoRunThrough($0, measureCount: measureCount) }
        let best = fullTempo.map(\.accuracy).max()
        let silverAttempts = fullTempo.filter { $0.accuracy + 1e-9 >= silverAccuracy }
        let silver = !silverAttempts.isEmpty

        var gold = false
        if let firstSilver = silverAttempts.map(\.startedAt).min() {
            let silverDay = calendar.startOfDay(for: firstSilver)
            // First attempt per calendar day (any mode and section = "Practice").
            var firstOfDay: [Date: AttemptResult] = [:]
            for a in attempts.sorted(by: { $0.startedAt < $1.startedAt }) {
                let day = calendar.startOfDay(for: a.startedAt)
                if firstOfDay[day] == nil { firstOfDay[day] = a }
            }
            gold = firstOfDay.contains { day, a in
                day > silverDay && isFullTempoRunThrough(a, measureCount: measureCount)
                    && a.accuracy + 1e-9 >= goldAccuracy
            }
        }

        let level: MasteryLevel = gold ? .gold : silver ? .silver : bronze ? .bronze : .none
        let next: String?
        switch level {
        case .none:
            let open = sectionStars.enumerated().filter { $0.element < 2 }.count
            next = "\(open) of \(sectionStars.count) section\(sectionStars.count == 1 ? "" : "s") still to complete with ★★ in tempo mode for bronze."
        case .bronze:
            next = "One run-through at the target tempo with at least \(Int((silverAccuracy * 100).rounded()))% for silver."
        case .silver:
            next = "Play it through first thing on another day, with at least \(Int((goldAccuracy * 100).rounded()))% for gold."
        case .gold:
            next = nil
        }
        return MasteryStatus(level: level, sectionStars: sectionStars, bestFullTempoRunThrough: best,
                             overnightCheckPending: level == .silver, nextRequirement: next)
    }

    public func level(attempts: [AttemptResult], sections: [ClosedRange<Int>], measureCount: Int) -> MasteryLevel {
        status(attempts: attempts, sections: sections, measureCount: measureCount).level
    }
}
