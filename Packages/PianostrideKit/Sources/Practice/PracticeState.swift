import Foundation
import Learning
import MusicCore

/// Phase of an exercise session (for the UI).
public enum PracticePhase: Hashable, Sendable {
    /// Set up, not yet started (or after `stop()`).
    case ready
    /// Tempo modes: count-in is running; strikes are not yet being counted.
    case countIn(beatsLeft: Int)
    /// Speed modes: Cursor is moving.
    case playing
    /// Wait mode: waiting for the next step.
    case waitingForStep
    /// The app is playing; inputs are being ignored.
    case demonstrating
    case paused
    /// All passes played; result of the last pass.
    case finished(AttemptResult)

    public var isActive: Bool {
        switch self {
        case .countIn, .playing, .waitingForStep, .demonstrating: return true
        case .ready, .paused, .finished: return false
        }
    }
}

/// Highlight of a note (`VoiceEvent.id`) in the score or among the falling notes.
public enum HighlightKind: String, Hashable, Sendable {
    /// Playing now.
    case current
    /// Next up.
    case upcoming
    case correct
    /// Wait mode: this step was just played incorrectly. Tempo mode: a wrong note was in place at this point
    /// (will be replaced by correct/missed when resolving the note).
    case wrong
    case missed
}

/// Small arrow at the note head (‹ early, › late, FEATURE-SPEC §6).
public enum TimingMark: String, Hashable, Sendable {
    case early, late
}

/// Where the session is located in the piece (for cursor and time display).
public struct PracticePosition: Hashable, Sendable {
    /// Seconds per piece at original tempo (like `TimelineNote.onsetSeconds`).
    public var seconds: Double
    /// Musical position in full notes from the beginning of the piece.
    public var wholeNotes: Double
    /// 0-based beat index.
    public var measureIndex: Int

    public init(seconds: Double, wholeNotes: Double, measureIndex: Int) {
        self.seconds = seconds
        self.wholeNotes = wholeNotes
        self.measureIndex = measureIndex
    }

    public static let start = PracticePosition(seconds: 0, wholeNotes: 0, measureIndex: 0)
}

/// Progress in the current pass.
public struct PracticeProgress: Hashable, Sendable {
    /// Rated scores (tempo) or completed steps (waiting mode).
    public var done: Int
    public var total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }

    public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    public static let zero = PracticeProgress(done: 0, total: 0)
}

/// Running count of the current throughput (decent live display).
public struct LiveStats: Hashable, Sendable {
    public var hits = 0
    public var early = 0
    public var late = 0
    public var missed = 0
    public var wrong = 0
    /// Wait mode: successful steps and getting them right on the first try.
    public var stepsCompleted = 0
    public var firstTryCorrect = 0
    /// Wait mode: Time between the first and last note of the last created chord (s).
    public var lastChordSpread: Double?

    public init() {}

    /// The right tones (regardless of timing).
    public var correct: Int { hits + early + late }
    /// Error: missed and incorrect notes.
    public var errors: Int { missed + wrong }
}

/// Evaluation of a completed pass.
public struct PassSummary: Hashable, Sendable {
    /// 0-based number of passage in this session.
    public var index: Int
    public var attempt: AttemptResult
    public var stars: Int
    /// At most two hints from the rule library.
    public var hints: [FeedbackHint]
    /// Tempo for the next pass (after auto-tempo).
    public var nextTempoPercent: Double
}
