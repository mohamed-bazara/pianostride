import Foundation
import MusicCore

// MARK: - Configuration

/// Which keys of the Flash note show.
public enum NoteFlashClef: String, Codable, Sendable, CaseIterable {
    case treble, bass, both

    public var displayName: String {
        switch self {
        case .treble: return "Treble Clef"
        case .bass: return "Bass Clef"
        case .both: return "Both Clefs"
        }
    }
}

/// Which signs appear.
public enum AccidentalSetting: String, Codable, Sendable, CaseIterable {
    /// Only natural notes (white keys).
    case natural
    /// Black keys as ♯ (Cis, Dis, Fis ...).
    case sharps
    /// Black keys as ♭ (Des, Es, Ges ...).
    case flats
    /// Black keys sometimes as ♯, sometimes as ♭ (enharmonic).
    case mixed

    public var displayName: String {
        switch self {
        case .natural: return "Without ♯ and ♭"
        case .sharps: return "With ♯"
        case .flats: return "With ♭"
        case .mixed: return "♯ and ♭ mixed"
        }
    }
}

/// Pre-set tone ranges (all within C2–C7).
public enum NoteRangePreset: String, Codable, Sendable, CaseIterable {
    /// Only the landmark notes of the reading model (LEARNING PATH §1).
    case landmarks
    /// Fifth position C (RH C4–G4, LH C3–G3).
    case cPosition
    /// Fifth-floor level G (RH G4–D5, LH G2–D3).
    case gPosition
    /// Violin system without ledger lines (E4–F5).
    case trebleStaff
    /// Bass system without ledger lines (G2–A3).
    case bassStaff
    /// Staff plus ledger lines (treble A3–C6, bass C2–E4).
    case ledgerLines

    public var displayName: String {
        switch self {
        case .landmarks: return "Landmark Notes"
        case .cPosition: return "C Position"
        case .gPosition: return "G Position"
        case .trebleStaff: return "Treble Staff"
        case .bassStaff: return "Bass Staff"
        case .ledgerLines: return "With Ledger Lines"
        }
    }

    /// Landmark notes per key: Violin C4, G4, C5, G5 · Bass C4, F3, C3, F2.
    static func landmarks(for clef: Clef) -> [Int] {
        clef == .treble ? [60, 67, 72, 79] : [41, 48, 53, 60]
    }

    /// Area per key.
    public func range(for clef: Clef) -> ClosedRange<Int> {
        switch (self, clef) {
        case (.landmarks, .treble): return 60...79
        case (.landmarks, .bass): return 41...60
        case (.cPosition, .treble): return 60...67
        case (.cPosition, .bass): return 48...55
        case (.gPosition, .treble): return 67...74
        case (.gPosition, .bass): return 43...50
        case (.trebleStaff, .treble), (.bassStaff, .treble): return 64...77
        case (.trebleStaff, .bass), (.bassStaff, .bass): return 43...57
        case (.ledgerLines, .treble): return 57...84
        case (.ledgerLines, .bass): return 36...64
        }
    }
}

/// Game mode (duration/lives).
public enum NoteFlashMode: String, Codable, Sendable, CaseIterable {
    case seconds20, seconds60, minutes5, endless, zen

    /// Time limit (nil = without a clock).
    public var timeLimit: TimeInterval? {
        switch self {
        case .seconds20: return 20
        case .seconds60: return 60
        case .minutes5: return 300
        case .endless, .zen: return nil
        }
    }

    /// Living in endless mode.
    public var lives: Int? { self == .endless ? 3 : nil }

    /// Zen does not count points (accuracy and reaction time are still recorded).
    public var isScored: Bool { self != .zen }

    public var displayName: String {
        switch self {
        case .seconds20: return "20 seconds"
        case .seconds60: return "60 seconds"
        case .minutes5: return "5 minutes"
        case .endless: return "Endless (3 Lives)"
        case .zen: return "Zen"
        }
    }
}

/// Submode: one note, two notes (direction + distance) or short pattern (3–4 notes).
public enum NoteFlashSubmode: String, Codable, Sendable, CaseIterable {
    case single, interval, pattern

    public var displayName: String {
        switch self {
        case .single: return "Single Notes"
        case .interval: return "Intervals"
        case .pattern: return "Pattern"
        }
    }
}

/// Note flash settings. JSON (`parameters`parameters`{"clef": "treble", "accidentals": "natural", "preset":
/// "cPosition", "range": ["C4", "G4"], "mode": "seconds60", "submode": "single", "weakSpots": false}`{"clef":
/// "treble", "accidentals": "natural", "preset": "cPosition", "range": ["C4", "G4"], "mode": "seconds60",
/// "submode": "single", "weakSpots": false}`range`range`preset`preset` and is limited to C2–C7.
public struct NoteFlashConfig: Codable, Hashable, Sendable {
    public var clef: NoteFlashClef
    public var accidentals: AccidentalSetting
    public var preset: NoteRangePreset
    public var customRange: ClosedRange<Int>?
    public var mode: NoteFlashMode
    public var submode: NoteFlashSubmode
    /// Weakness mode: difficult notes (cards) much more frequently.
    public var weakSpots: Bool

    public init(clef: NoteFlashClef = .treble, accidentals: AccidentalSetting = .natural,
                preset: NoteRangePreset = .cPosition, customRange: ClosedRange<Int>? = nil,
                mode: NoteFlashMode = .seconds60, submode: NoteFlashSubmode = .single, weakSpots: Bool = false) {
        self.clef = clef
        self.accidentals = accidentals
        self.preset = preset
        self.customRange = customRange.map(NoteFlashConfig.clamp)
        self.mode = mode
        self.submode = submode
        self.weakSpots = weakSpots
    }

    static func clamp(_ r: ClosedRange<Int>) -> ClosedRange<Int> {
        let lo = min(max(r.lowerBound, KeyboardRange.lowest), KeyboardRange.highest)
        let hi = min(max(r.upperBound, KeyboardRange.lowest), KeyboardRange.highest)
        return lo...max(lo, hi)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case clef, accidentals, preset, range, mode, submode, weakSpots
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var range: ClosedRange<Int>?
        if c.contains(.range) {
            let list = try c.decodeMIDIList(forKey: .range)
            guard list.count == 2, list[0] <= list[1] else {
                throw CurriculumError(.invalidValue(field: "range", reason: "Expected two notes from low to high, e.g. [\"C4\", \"G4\"]."))
            }
            range = list[0]...list[1]
        }
        self.init(clef: try c.value(.clef, default: .treble), accidentals: try c.value(.accidentals, default: .natural),
                  preset: try c.value(.preset, default: .cPosition), customRange: range,
                  mode: try c.value(.mode, default: .seconds60), submode: try c.value(.submode, default: .single),
                  weakSpots: try c.value(.weakSpots, default: false))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clef, forKey: .clef)
        try c.encode(accidentals, forKey: .accidentals)
        try c.encode(preset, forKey: .preset)
        if let r = customRange { try c.encode([r.lowerBound, r.upperBound], forKey: .range) }
        try c.encode(mode, forKey: .mode)
        try c.encode(submode, forKey: .submode)
        try c.encode(weakSpots, forKey: .weakSpots)
    }

    /// Key to performance: separate for each mode and setting (20 s with ♯ is not comparable to 60 s in the C
    /// position). The weakness mode does not count as a separate rating.
    public var bestScoreKey: String {
        let range = customRange.map { "\($0.lowerBound)-\($0.upperBound)" } ?? preset.rawValue
        return "noteFlash:\(mode.rawValue):\(submode.rawValue):\(clef.rawValue):\(accidentals.rawValue):\(range)"
    }

    /// All possible notes (notation + keys), sorted by pitch.
    public func candidates() -> [NoteFlashItem] {
        let clefs: [Clef] = clef == .both ? [.treble, .bass] : clef == .treble ? [.treble] : [.bass]
        var items: [NoteFlashItem] = []
        for c in clefs {
            let midis: [Int]
            if let r = customRange {
                // Free area at both keys: from the middle C at the top, below it at the bottom.
                if clef == .both { midis = r.filter { c == .treble ? $0 >= 60 : $0 < 60 } } else { midis = Array(r) }
            } else if preset == .landmarks {
                midis = NoteRangePreset.landmarks(for: c)
            } else {
                midis = Array(preset.range(for: c))
            }
            for m in midis where KeyboardRange.contains(m) {
                if !KeyboardRange.isBlackKey(m) {
                    items.append(NoteFlashItem(pitch: SpelledPitch.spelling(forMIDI: m), clef: c))
                    continue
                }
                switch accidentals {
                case .natural: continue
                case .sharps: items.append(NoteFlashItem(pitch: .spelling(forMIDI: m, preferFlats: false), clef: c))
                case .flats: items.append(NoteFlashItem(pitch: .spelling(forMIDI: m, preferFlats: true), clef: c))
                case .mixed:
                    items.append(NoteFlashItem(pitch: .spelling(forMIDI: m, preferFlats: false), clef: c))
                    items.append(NoteFlashItem(pitch: .spelling(forMIDI: m, preferFlats: true), clef: c))
                }
            }
        }
        // Middle C appears in both keys in "both" - this is intentional (landmark note).
        return items.sorted { ($0.pitch.midi, $0.pitch.diatonicIndex, $0.clef.rawValue) < ($1.pitch.midi, $1.pitch.diatonicIndex, $1.clef.rawValue) }
    }
}

/// A note to be displayed.
public struct NoteFlashItem: Codable, Hashable, Sendable {
    public var pitch: SpelledPitch
    public var clef: Clef
    public var midi: Int { pitch.midi }
}

/// A task: 1 note (single), 2 (interval) or 3–4 (pattern), all in the same key.
public struct NoteFlashTask: Codable, Hashable, Sendable {
    public var notes: [NoteFlashItem]
    public var clef: Clef { notes.first?.clef ?? .treble }
    public var midis: [Int] { notes.map(\.midi) }
}

// MARK: - Generator

/// Generates Note Flash tasks.
///
/// Weighting: `weights[midi]` (from the cards, see `WeaknessWeights`) multiplies the base probability; in
/// weakness mode it is squared, so weak notes appear much more often, without the other ones disappearing
/// completely.
public struct NoteFlashGenerator: Sendable {
    public let config: NoteFlashConfig
    public let candidates: [NoteFlashItem]
    public var weights: [Int: Double]
    private var rng: SeededRandom
    private var lastMIDI: Int?

    public init(config: NoteFlashConfig, weights: [Int: Double] = [:], seed: UInt64) {
        self.config = config
        self.candidates = config.candidates()
        self.weights = weights
        self.rng = SeededRandom(seed: seed)
    }

    private func weight(_ item: NoteFlashItem) -> Double {
        let w = max(0.05, weights[item.midi] ?? 1)
        return config.weakSpots ? w * w : w
    }

    /// Next task; nil only if there are no notes to choose from.
    public mutating func next() -> NoteFlashTask? {
        guard !candidates.isEmpty else { return nil }
        // No direct repetition: the first note differs from the last of the requirement.
        let fresh = candidates.filter { $0.midi != lastMIDI }
        let pool = fresh.isEmpty ? candidates : fresh
        guard let first = rng.pickWeighted(pool, weight: weight) else { return nil }
        var notes = [first]
        switch config.submode {
        case .single: break
        case .interval:
            // Second note: Second to octave, same key.
            let options = candidates.filter {
                $0.clef == first.clef && $0.midi != first.midi
                    && (1...7).contains(abs($0.pitch.diatonicIndex - first.pitch.diatonicIndex))
            }
            if let second = rng.pickWeighted(options, weight: weight) { notes.append(second) }
        case .pattern:
            let length = rng.nextInt(in: 3...4)
            while notes.count < length, let current = notes.last {
                // Patterns of steps and thirds (this is how you read pentatonic sequences and triads).
                let options = candidates.filter {
                    $0.clef == current.clef && $0.midi != current.midi
                        && (1...2).contains(abs($0.pitch.diatonicIndex - current.pitch.diatonicIndex))
                }
                guard let n = rng.pickWeighted(options, weight: weight) else { break }
                notes.append(n)
            }
        }
        lastMIDI = notes.last?.midi
        return NoteFlashTask(notes: notes)
    }
}

// MARK: - Points

/// Points for a round (FEATURE-SPEC §8.1): 100 + speed bonus (full +100 up to 0.8 s, linear to 0 at 3 s) ×
/// combo (+10% for every 5 hits in a row, up to ×3); wrong −25 and combo removed.
///
/// The reaction time is adjusted for the detection latency—otherwise, the performance at the microphone (≈
/// 100–150 ms detection) would be worse than with a cable, even though you read as quickly. The score never
/// drops below 0 (beginners should not play "into the negatives").
public struct NoteFlashScoring: Codable, Hashable, Sendable {
    public static let basePoints = 100
    public static let maxSpeedBonus = 100
    public static let fullBonusTime: TimeInterval = 0.8
    public static let zeroBonusTime: TimeInterval = 3.0
    public static let wrongPenalty = 25
    public static let comboStep = 5
    public static let maxMultiplier = 3.0

    public let mode: NoteFlashMode
    public let latency: TimeInterval
    public private(set) var score = 0
    public private(set) var streak = 0
    public private(set) var longestStreak = 0
    public private(set) var hits = 0
    public private(set) var misses = 0
    public private(set) var livesLeft: Int?

    public init(mode: NoteFlashMode, latency: TimeInterval = 0) {
        self.mode = mode
        self.latency = max(0, latency)
        self.livesLeft = mode.lives
    }

    /// Combo factor for the next hit.
    public var multiplier: Double {
        min(NoteFlashScoring.maxMultiplier, 1 + 0.1 * Double(streak / NoteFlashScoring.comboStep))
    }

    public var isGameOver: Bool { livesLeft == 0 }

    /// Speed bonus for a (already cleaned) reaction time.
    public static func speedBonus(reactionTime t: TimeInterval) -> Int {
        guard t.isFinite else { return 0 }
        if t <= fullBonusTime { return maxSpeedBonus }
        if t >= zeroBonusTime { return 0 }
        let share = (zeroBonusTime - t) / (zeroBonusTime - fullBonusTime)
        return Int((Double(maxSpeedBonus) * share).rounded())
    }

    /// Adjusted reaction time (never negative).
    public func adjusted(_ reactionTime: TimeInterval) -> TimeInterval { max(0, reactionTime - latency) }

    /// Evaluate an answer and return the point change (Zen: always 0).
    @discardableResult
    public mutating func register(correct: Bool, reactionTime: TimeInterval) -> Int {
        guard !isGameOver else { return 0 }
        if correct {
            let points = Double(NoteFlashScoring.basePoints + NoteFlashScoring.speedBonus(reactionTime: adjusted(reactionTime)))
            let delta = mode.isScored ? Int((points * multiplier).rounded()) : 0
            hits += 1
            streak += 1
            longestStreak = max(longestStreak, streak)
            score += delta
            return delta
        }
        misses += 1
        streak = 0
        if let l = livesLeft { livesLeft = max(0, l - 1) }
        guard mode.isScored else { return 0 }
        let delta = -min(NoteFlashScoring.wrongPenalty, score)
        score += delta
        return delta
    }
}

// MARK: - Round evaluation

/// A completed task.
public struct NoteFlashAnswer: Codable, Hashable, Sendable {
    public var targets: [Int]
    public var played: [Int]
    public var reactionTime: TimeInterval

    public init(targets: [Int], played: [Int], reactionTime: TimeInterval) {
        self.targets = targets
        self.played = played
        self.reactionTime = reactionTime
    }

    /// Correct = exactly the target notes in the correct order (an octave counts: reading also means hitting
    /// the correct pitch).
    public var isCorrect: Bool { !targets.isEmpty && played == targets }
}

/// Summary of a round.
public struct NoteFlashSummary: Hashable, Sendable {
    public var score: Int
    public var answered: Int
    public var correct: Int
    public var accuracy: Double
    /// Average cleaned reaction time of the correct answers (s).
    public var meanReactionTime: Double?
    /// Up to 5 hardest notes (MIDI), hardest first.
    public var hardestNotes: [Int]
    public var longestStreak: Int
}

public enum NoteFlashRound {
    /// Evaluate a round. Difficulty per note = error rate × 2 + average reaction time / 3 s – errors weigh
    /// heavier than hesitation, but hesitation distinguishes notes without errors.
    public static func summarize(_ answers: [NoteFlashAnswer], mode: NoteFlashMode,
                                 latency: TimeInterval = 0) -> NoteFlashSummary {
        var scoring = NoteFlashScoring(mode: mode, latency: latency)
        var perNote: [Int: (count: Int, errors: Int, time: Double)] = [:]
        for a in answers {
            scoring.register(correct: a.isCorrect, reactionTime: a.reactionTime)
            let rt = scoring.adjusted(a.reactionTime)
            for (i, t) in a.targets.enumerated() {
                var e = perNote[t] ?? (0, 0, 0)
                e.count += 1
                if i >= a.played.count || a.played[i] != t { e.errors += 1 }
                e.time += rt.isFinite ? rt : NoteFlashScoring.zeroBonusTime
                perNote[t] = e
            }
        }
        let correct = answers.filter(\.isCorrect)
        let times = correct.map { scoring.adjusted($0.reactionTime) }.filter(\.isFinite)
        let difficulty = perNote.mapValues { e in
            Double(e.errors) / Double(e.count) * 2 + (e.time / Double(e.count)) / NoteFlashScoring.zeroBonusTime
        }
        let hardest = difficulty.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5).map(\.key)
        return NoteFlashSummary(
            score: scoring.score, answered: answers.count, correct: correct.count,
            accuracy: answers.isEmpty ? 0 : Double(correct.count) / Double(answers.count),
            meanReactionTime: times.isEmpty ? nil : times.reduce(0, +) / Double(times.count),
            hardestNotes: Array(hardest), longestStreak: scoring.longestStreak)
    }
}
