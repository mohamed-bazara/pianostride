import Learning
import MusicCore
import Practice
import SwiftUI

// Contracts between the app areas.
//
// Why a separate contract file? The learning path (path/lesson), Library, "Today," and Training all start the
// player or a game. With these fixed types, these areas can be built independently of each other; the
// implementations are located in Views/Player, Views/Training, or Views/Lesson. Modify signatures here only
// additively.

/// Where an exercise comes from (for storage and progress).
enum PracticeContext: Hashable, Sendable {
    /// Step `stepIndex` of the lesson `lessonID`.
    case lesson(lessonID: String, stepIndex: Int)
    /// Library piece (public domain or own import) with variant.
    case piece(pieceID: String, variant: String)
    /// Daily plan block.
    case daily(blockID: String)
    /// Free practice (e.g., workshop piece).
    case free
}

/// Request to the player: what is being practiced and how.
struct PracticeRequest: Hashable, Identifiable {
    let id = UUID()
    var title: String
    var subtitle: String?
    var score: Score
    var mode: PracticeMode = .wait
    var hands: HandSelection = .both
    var tempoPercent: Double = 100
    var targetTempoPercent: Double = 100
    /// Loop range (measure indices, 0-based); nil = whole piece.
    var measures: ClosedRange<Int>?
    var repetitions: LoopRepetitions = .count(1)
    var autoTempo = false
    var metronome = true
    var countInBars = 1
    var helpLevel: HelpLevel = .a
    /// Learning level (0...8) for tolerances.
    var level = 0
    var passRules: PassRules?
    var context: PracticeContext = .free
    /// Can the user freely change the player mode/hands/tempo (Library: yes, Lesson: restricted)?
    var allowsCustomization = true

    static func == (l: PracticeRequest, r: PracticeRequest) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// Result of a player session.
struct PracticeOutcome {
    var result: AttemptResult?
    var stars: Int
    var hints: [FeedbackHint]
    var cancelled: Bool

    static let cancelled = PracticeOutcome(result: nil, stars: 0, hints: [], cancelled: true)
}

/// Start a training game (from lesson, daily plan or training overview).
enum GameLaunch: Hashable {
    case noteFlash(NoteFlashConfig)
    case ear(kind: EarTaskKind, level: Int, count: Int)
    /// `mode` = Exercise type from the lesson (reading/performing); `nil` = fixed rhythm is read, generated
    /// patterns follow the setting in training.
    case rhythm(level: Int, count: Int, patternTNT: String?, mode: RhythmExerciseMode? = nil)
    case chordFlash(level: Int)
    case sightReading(level: Int)
    case scales(level: Int)
    case improvise(ImproviseStep)
    case accompany(AccompanyStep)
    /// From a lesson step.
    case lessonGame(GameStep)
}

/// Result of a game.
struct GameOutcome {
    var score: Int?
    var accuracy: Double?
    var passed: Bool
    var cancelled: Bool
    /// Complete evaluation if the game evaluates notes (e.g. Accompaniment Builder, Sight-Reading) – lessons
    /// can award stars from it.
    var attempt: AttemptResult? = nil

    static let cancelled = GameOutcome(score: nil, accuracy: nil, passed: false, cancelled: true)
}
