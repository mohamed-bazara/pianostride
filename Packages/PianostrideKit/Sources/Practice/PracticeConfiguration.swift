import Foundation
import Learning
import MusicCore
import Recognition

// MARK: - Mistake

/// Error setting up a practice session (German notifications for the app).
public enum PracticeError: LocalizedError, Hashable, Sendable {
    case emptyScore
    case invalidMeasureRange(ClosedRange<Int>, measureCount: Int)
    case nothingToPlay(HandSelection)
    case guidedNeedsPlan

    public var errorDescription: String? {
        switch self {
        case .emptyScore:
            return "The piece has no measures – there is nothing to practice."
        case .invalidMeasureRange(let r, let count):
            return "Measure \(r.lowerBound + 1)–\(r.upperBound + 1) doesn't exist; the piece has \(count) measure\(count == 1 ? "" : "s")."
        case .nothingToPlay(let hands):
            return "In this section the selection “\(hands.displayName)” has no notes."
        case .guidedNeedsPlan:
            return "Guided practice consists of several sessions. Please use the practice plan (SectionPlanner)."
        }
    }
}

// MARK: - Repetitions

/// How often a section is played consecutively.
public enum LoopRepetitions: Hashable, Sendable {
    case count(Int)
    case endless

    /// Is there another completed run after `completedPasses`?
    public func allowsPass(after completedPasses: Int) -> Bool {
        switch self {
        case .endless: return true
        case .count(let n): return completedPasses < max(1, n)
        }
    }
}

// MARK: - Auto-Tempo

/// Speed adjustment after each loop pass (FEATURE-SPEC §5).
///
/// "Clean" requires not only ≥ 95% accuracy with the notes but also proper timing (≥ 80% in time, which is
/// the ★★ threshold): Those who hit the notes but fall behind should not speed up further. "Weak" depends
/// solely on the notes—timing problems alone are not a reason to slow down as long as the notes are on
/// target. The target tempo (i.e., 125%) limits the upper limit; if the tempo is already above this (chosen
/// by the user), it remains unchanged instead of being reduced.
public struct AutoTempoRule: Hashable, Sendable {
    public var stepPercent: Double = 5
    public var cleanAccuracy: Double = 0.95
    public var cleanTiming: Double = 0.80
    public var weakAccuracy: Double = 0.75
    public var minimumPercent: Double = 25
    public var maximumPercent: Double = 125

    public init() {}

    public func nextTempo(after attempt: AttemptResult, current: Double, target: Double) -> Double {
        guard attempt.mode.isTimed, attempt.isScorable else { return current }
        let cap = min(maximumPercent, max(minimumPercent, target))
        if attempt.accuracy + 1e-9 >= cleanAccuracy && attempt.timing + 1e-9 >= cleanTiming {
            return current >= cap ? current : min(cap, current + stepPercent)
        }
        if attempt.accuracy < weakAccuracy {
            return max(minimumPercent, current - stepPercent)
        }
        return current
    }
}

// MARK: - Configuration

/// Everything that defines an exercise session.
public struct PracticeConfiguration: Sendable {
    public var score: Score
    /// Score text key for `AttemptResult.scoreKey` (persistence, lesson stars).
    public var scoreKey: String?
    /// `.wait`, `.tempo`, or `.runThrough`. `.guided` controls the app through `GuidedPlan`.
    public var mode: PracticeMode
    public var hands: HandSelection
    /// Tempo relative to the score (100 = notated tempo), 25–125.
    public var tempoPercent: Double
    public var targetTempoPercent: Double
    /// From the lesson step or the request *predefined* starting tempo (percentage). A clean pass through it
    /// is sufficient for ★★ (`AttemptResult.startTempoPercent`). Intentionally separated from `tempoPercent`:
    /// If the user slows down the tempo and restarts the session ("Again", metronome), the slowed-down tempo
    /// must not become the starting tempo. nil = no starting tempo reduction (★★ from
    /// `twoStarMinTempoRatio`).
    public var prescribedStartTempoPercent: Double?
    /// Loop area (0-based beat indices); nil = whole piece.
    public var measures: ClosedRange<Int>?
    public var repetitions: LoopRepetitions
    public var autoTempo: Bool
    public var autoTempoRule: AutoTempoRule
    public var metronome: Bool
    public var countInBars: Int
    /// Learning level 0...: determines recognition thresholds, time windows and chord distribution.
    public var level: Int
    public var inputProfile: InputProfile
    /// The untrained hand plays the app quietly (only tempo modes, self-volume mask active).
    public var playOtherHand: Bool
    /// Attack strength of the accompanying hand relative to the lead. 0.75: audibly quieter than the own
    /// hand, but not so quiet that it (flute, V11) sounds thin and distant (formerly 0.55).
    public var otherHandVelocityScale: Double
    /// Systematic shift of the recognition timestamp relative to the heard signal (s, from calibration).
    /// Added to all expected times.
    public var latencyCompensation: Double
    /// How long recognition events can still arrive after their timestamp (s). Decisions are
    /// “missed”/“incomplete” for this long so that a tone that is still in the recognition is not counted as
    /// missing.
    public var recognitionDelay: Double
    /// Evaluate duration of held notes (from stage 2, only when panel sustain is off; 🧪).
    public var evaluateDuration: Bool
    /// Death Mode: If you press the wrong key, the passage starts over immediately at the beginning of the
    /// section (piece start or loop/section start). Missed notes do nothing.
    public var restartOnMistake: Bool
    public var helpLevel: HelpLevel
    /// Wait without a strike (wait mode), from which the help will generously expand a stage.
    public var hesitationDelay: Double
    public var passRules: PassRules
    /// So far the best accuracy for this note text (praise only for genuine improvement).
    public var previousBestAccuracy: Double?

    public init(score: Score, mode: PracticeMode, hands: HandSelection = .both, tempoPercent: Double = 100,
                targetTempoPercent: Double = 100, measures: ClosedRange<Int>? = nil,
                repetitions: LoopRepetitions = .count(1), autoTempo: Bool = false, metronome: Bool = true,
                countInBars: Int? = nil, level: Int = 0, inputProfile: InputProfile = .microphone,
                playOtherHand: Bool = false, latencyCompensation: Double = 0, scoreKey: String? = nil) {
        self.score = score
        self.scoreKey = scoreKey
        self.mode = mode
        self.hands = hands
        self.tempoPercent = tempoPercent
        self.targetTempoPercent = targetTempoPercent
        self.prescribedStartTempoPercent = nil
        self.measures = measures
        self.repetitions = repetitions
        self.autoTempo = autoTempo
        self.autoTempoRule = AutoTempoRule()
        self.metronome = metronome
        self.countInBars = countInBars ?? PracticeConfiguration.defaultCountInBars(level: level)
        self.level = level
        self.inputProfile = inputProfile
        self.playOtherHand = playOtherHand
        self.otherHandVelocityScale = 0.75
        self.latencyCompensation = latencyCompensation
        self.recognitionDelay = 0.15
        self.evaluateDuration = level >= 2
        self.restartOnMistake = false
        self.helpLevel = PracticeConfiguration.defaultHelpLevel(level: level)
        self.hesitationDelay = 3
        self.passRules = .standard
        self.previousBestAccuracy = nil
    }

    /// count-in: stage 0–1 two measures, then one (FEATURE-SPEC §5).
    public static func defaultCountInBars(level: Int) -> Int { level < 2 ? 2 : 1 }

    /// Help guide automatically according to learning level (A in stage 0–1, then B, C, from stage 6 D).
    public static func defaultHelpLevel(level: Int) -> HelpLevel {
        switch level {
        case ..<2: return .a
        case 2..<4: return .b
        case 4..<6: return .c
        default: return .d
        }
    }

    /// The run-through mode always plays the whole piece once, without loop and auto tempo.
    public var effectiveMeasures: ClosedRange<Int>? { mode == .runThrough ? nil : measures }
    public var effectiveRepetitions: LoopRepetitions { mode == .runThrough ? .count(1) : repetitions }
    public var effectiveAutoTempo: Bool { autoTempo && mode == .tempo }

    /// Equalizer thresholds: Learning level (threshold for incorrect tones) combined with the input profile
    /// (bass octave tolerance only in microphone mode, a slightly lower error threshold in cable mode). The
    /// profile difference comes from `LiveListenerConfiguration` so that the two places do not drift apart.
    public var judgeParameters: JudgeParameters {
        var p = JudgeParameters.forLevel(level)
        let profile = LiveListenerConfiguration.preset(inputProfile).judge
        let mic = LiveListenerConfiguration.preset(.microphone).judge
        p.bassOctaveToleranceBelow = profile.bassOctaveToleranceBelow
        p.bassHarmonicToleranceBelow = profile.bassHarmonicToleranceBelow
        p.unexpectedThreshold = max(0.3, p.unexpectedThreshold + (profile.unexpectedThreshold - mic.unexpectedThreshold))
        return p
    }

    public var timingWindows: TimingWindows { .forLevel(level) }

    /// Allowed chord spacing in wait mode: beginners 500 ms, later tighter (FEATURE-SPEC §3).
    public var chordWindow: Double {
        switch level {
        case ..<3: return 0.5
        case 3..<6: return 0.35
        default: return 0.25
        }
    }

    public var clampedTempoPercent: Double { PracticeConfiguration.clampTempo(tempoPercent) }

    static func clampTempo(_ percent: Double) -> Double {
        guard percent.isFinite else { return 100 }
        return min(125, max(25, percent))
    }

    /// Check whether the session can be arranged like this.
    public func validate() throws {
        guard !score.measures.isEmpty else { throw PracticeError.emptyScore }
        if mode == .guided { throw PracticeError.guidedNeedsPlan }
        if let r = effectiveMeasures, r.lowerBound < 0 || r.upperBound >= score.measures.count {
            throw PracticeError.invalidMeasureRange(r, measureCount: score.measures.count)
        }
        if Timeline(score: score, hands: hands, measureRange: effectiveMeasures).notes.isEmpty {
            throw PracticeError.nothingToPlay(hands)
        }
    }
}
