import Foundation
import GRDB
import MusicCore

// MARK: - Practice session

/// Which started a practice session.
public enum PracticeSessionKind: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    /// "Today's turn" (daily plan).
    case daily
    case lesson, piece, game, exercise
    /// Free play without a template.
    case free

    public var displayName: String {
        switch self {
        case .daily: return "Daily Plan"
        case .lesson: return "Lesson"
        case .piece: return "Piece"
        case .game: return "Game"
        case .exercise: return "Exercise"
        case .free: return "Free Play"
        }
    }
}

/// A continuous period of practice. The basis for the practice minutes in the dashboard.
public struct PracticeSessionRecord: Codable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = TableName.practiceSession

    public var id: Int64?
    public var startedAt: Date
    /// nil = still running (or the app was terminated before it was completed).
    public var endedAt: Date?
    public var kind: PracticeSessionKind
    public var refID: String?
    /// Actually active training time (without breaks/idle) — counts for the dashboard, not `endedAt -
    /// startedAt`, because an app left open would otherwise "train" for hours.
    public var activeSeconds: Double
    public var xpEarned: Int

    public init(id: Int64? = nil, startedAt: Date, endedAt: Date? = nil, kind: PracticeSessionKind,
                refID: String? = nil, activeSeconds: Double = 0, xpEarned: Int = 0) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.kind = kind
        self.refID = refID
        self.activeSeconds = activeSeconds
        self.xpEarned = xpEarned
    }

    public var activeMinutes: Double { activeSeconds / 60 }

    public static let attempts = hasMany(AttemptRecord.self, using: ForeignKey(["sessionID"]))

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let startedAt = Column(CodingKeys.startedAt)
        public static let kind = Column(CodingKeys.kind)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public func willSave(_ db: Database) throws {
        try Check.nonNegative(activeSeconds, "Active practice time")
        try Check.nonNegative(xpEarned, "XP earned")
        if let endedAt, endedAt < startedAt {
            throw StorageError.invalidValue("The practice session ends before it begins")
        }
    }
}

// MARK: - Attempt

/// What was practiced.
public enum AttemptKind: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    case lesson, piece, game, exercise

    public var displayName: String {
        switch self {
        case .lesson: return "Lesson"
        case .piece: return "Piece"
        case .game: return "Game"
        case .exercise: return "Exercise"
        }
    }
}

/// Practice mode.
public enum PracticeMode: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    /// The app waits until the right tone comes.
    case wait
    /// The music continues at the set tempo.
    case tempo
    /// Free play without evaluating the tempo.
    case free

    public var displayName: String {
        switch self {
        case .wait: return "Wait Mode"
        case .tempo: return "Tempo Mode"
        case .free: return "Free"
        }
    }
}

/// A rated passage (lesson, piece, game round or exercise).
///
/// `refID` identifies *what* was practiced — lesson, piece, performance, or practice ID. The prefix before
/// the first period indicates the attempt to master a skill ("read.", "rhythm.", "ear.", "chord.", "tech.",
/// see `Skill`).
public struct AttemptRecord: Codable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = TableName.attempt

    public var id: Int64?
    public var sessionID: Int64
    public var kind: AttemptKind
    public var refID: String
    public var mode: PracticeMode
    public var hands: HandSelection
    public var tempoPercent: Int
    /// Percentage of correctly played notes, 0...1.
    public var accuracy: Double
    /// Timing quality, 0...1 (in wait mode, Learning provides its own measure, such as smoothness).
    public var timing: Double
    public var stars: Int
    public var startedAt: Date
    public var durationSeconds: Double
    /// Additional details (format determined by the learning module), JSON text.
    public var detailsJSON: String

    public init(id: Int64? = nil, sessionID: Int64, kind: AttemptKind, refID: String,
                mode: PracticeMode = .wait, hands: HandSelection = .both, tempoPercent: Int = 100,
                accuracy: Double, timing: Double, stars: Int = 0, startedAt: Date,
                durationSeconds: Double = 0, detailsJSON: String = "{}") {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.refID = refID
        self.mode = mode
        self.hands = hands
        self.tempoPercent = tempoPercent
        self.accuracy = accuracy
        self.timing = timing
        self.stars = stars
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.detailsJSON = detailsJSON
    }

    public var skill: Skill { Skill.classify(kind: kind, refID: refID) }

    public func details<T: Decodable>(as type: T.Type) throws -> T {
        try JSONColumn.decode(type, from: detailsJSON)
    }

    public mutating func setDetails<T: Encodable>(_ details: T) throws {
        detailsJSON = try JSONColumn.encode(details)
    }

    public static let session = belongsTo(PracticeSessionRecord.self, using: ForeignKey(["sessionID"]))
    public static let noteEvents = hasMany(NoteEventRecord.self, using: ForeignKey(["attemptID"]))

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let sessionID = Column(CodingKeys.sessionID)
        public static let kind = Column(CodingKeys.kind)
        public static let refID = Column(CodingKeys.refID)
        public static let startedAt = Column(CodingKeys.startedAt)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(refID, "Reference ID of the attempt")
        try Check.range(tempoPercent, 1...1000, "Tempo (%)")
        try Check.unitInterval(accuracy, "Accuracy")
        try Check.unitInterval(timing, "Timing")
        try Check.range(stars, 0...3, "Stars")
        try Check.nonNegative(durationSeconds, "Duration")
        try JSONColumn.validate(detailsJSON, field: "Attempt details")
    }
}

// MARK: - Note event

/// Evaluation of a single note.
public enum NoteResult: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    /// Correct and on time.
    case hit
    /// Expected, but not played.
    case missed
    /// Wrong key (instead of the expected or additional).
    case wrong
    /// Correct key, but too early / too late (speed mode only).
    case early, late

    /// Pitch errors (for the error heatmap); early/late are timing errors.
    public var isPitchError: Bool { self == .missed || self == .wrong }

    public var displayName: String {
        switch self {
        case .hit: return "Accuracy"
        case .missed: return "Missed"
        case .wrong: return "Wrong key"
        case .early: return "Too early"
        case .late: return "Too late"
        }
    }
}

/// A note event of a trial (for error analysis and heatmap).
public struct NoteEventRecord: Codable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = TableName.noteEvent

    public var id: Int64?
    /// Set by `PracticeRepository.saveAttempt`; otherwise arbitrary (e.g., 0).
    public var attemptID: Int64
    /// Expected key (nil = unexpected extra note).
    public var expectedMIDI: Int?
    /// Played key (nil = not played).
    public var playedMIDI: Int?
    public var result: NoteResult
    /// Time deviation (+ = too late) in milliseconds.
    public var deviationMs: Double?
    public var measureIndex: Int?
    public var hand: Hand?
    /// Seconds since the start of the attempt.
    public var time: Double

    public init(id: Int64? = nil, attemptID: Int64 = 0, expectedMIDI: Int?, playedMIDI: Int?,
                result: NoteResult, deviationMs: Double? = nil, measureIndex: Int? = nil,
                hand: Hand? = nil, time: Double) {
        self.id = id
        self.attemptID = attemptID
        self.expectedMIDI = expectedMIDI
        self.playedMIDI = playedMIDI
        self.result = result
        self.deviationMs = deviationMs
        self.measureIndex = measureIndex
        self.hand = hand
        self.time = time
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let attemptID = Column(CodingKeys.attemptID)
        public static let time = Column(CodingKeys.time)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public func willSave(_ db: Database) throws {
        guard expectedMIDI != nil || playedMIDI != nil else {
            throw StorageError.invalidValue("Note event without an expected and without a played key")
        }
        try Check.midi(expectedMIDI, "Expected key (MIDI)")
        try Check.midi(playedMIDI, "Played key (MIDI)")
        try Check.finite(time, "Point in time")
        if let deviationMs { try Check.finite(deviationMs, "Time deviation") }
    }
}
