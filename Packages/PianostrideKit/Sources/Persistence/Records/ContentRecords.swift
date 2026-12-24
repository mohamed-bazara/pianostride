import Foundation
import GRDB

// MARK: - Review cards (spaced repetition)

/// Learning state of a card (states like those of FSRS).
public enum SRSCardState: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    case new, learning, review, relearning
}

/// A repeat sign, e.g., "note:treble:C5" (read the note in the violin clef).
///
/// The fields correspond to the FSRS model (stability, difficulty); the algorithm itself is located in the
/// learning module — only this is stored here.
public struct SRSCardRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = TableName.srsCard

    /// Readable ID "<kind>:<context>:<content>".
    public var id: String
    /// Kind of card, e.g. "note", "chord", "interval" (open set, defined by Learning).
    public var kind: String
    public var due: Date
    public var stability: Double
    public var difficulty: Double
    public var reps: Int
    public var lapses: Int
    public var lastReview: Date?
    public var state: SRSCardState

    public init(id: String, kind: String? = nil, due: Date, stability: Double = 0, difficulty: Double = 0,
                reps: Int = 0, lapses: Int = 0, lastReview: Date? = nil, state: SRSCardState = .new) {
        self.id = id
        // Without specification: Type = prefix before the first ":" of the ID.
        self.kind = kind ?? String(id.split(separator: ":", maxSplits: 1).first ?? Substring(id))
        self.due = due
        self.stability = stability
        self.difficulty = difficulty
        self.reps = reps
        self.lapses = lapses
        self.lastReview = lastReview
        self.state = state
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let kind = Column(CodingKeys.kind)
        public static let due = Column(CodingKeys.due)
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(id, "Card ID")
        try Check.notEmpty(kind, "Card type")
        try Check.nonNegative(stability, "Stability")
        try Check.finite(difficulty, "Difficulty")
        try Check.nonNegative(reps, "Repetitions")
        try Check.nonNegative(lapses, "Failures")
    }
}

// MARK: - Game results

/// Result of a game round (flash note, listening training, rhythm ...).
///
/// Contract: `score` is defined such that *higher is better* (also in reaction games — in those games the
/// game converts time into points). Only this way can performance be determined generically for each game
/// mode.
public struct GameScoreRecord: Codable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = TableName.gameScore

    public var id: Int64?
    /// Game, e.g., "noteFlash".
    public var game: String
    /// Game mode/variant, e.g. "treble.c4-g4.60s".
    public var modeKey: String
    public var score: Int
    public var accuracy: Double
    public var avgReactionMs: Double
    public var playedAt: Date
    public var detailsJSON: String

    public init(id: Int64? = nil, game: String, modeKey: String, score: Int, accuracy: Double,
                avgReactionMs: Double, playedAt: Date, detailsJSON: String = "{}") {
        self.id = id
        self.game = game
        self.modeKey = modeKey
        self.score = score
        self.accuracy = accuracy
        self.avgReactionMs = avgReactionMs
        self.playedAt = playedAt
        self.detailsJSON = detailsJSON
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let game = Column(CodingKeys.game)
        public static let modeKey = Column(CodingKeys.modeKey)
        public static let score = Column(CodingKeys.score)
        public static let playedAt = Column(CodingKeys.playedAt)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(game, "Game")
        try Check.notEmpty(modeKey, "Game mode")
        try Check.unitInterval(accuracy, "Accuracy")
        try Check.nonNegative(avgReactionMs, "Reaction time")
        try JSONColumn.validate(detailsJSON, field: "Game details")
    }
}

// MARK: - Library

/// Index entry of a piece in the score library (the scores themselves are available as files).
public struct LibraryItemRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = TableName.libraryItem

    public var id: String
    public var title: String
    public var composer: String?
    public var arranger: String?
    /// Origin (e.g., IMSLP/Mutopia page) as text — deliberately not a `URL`, so that even incomplete
    /// information from metadata can be stored.
    public var sourceURL: String?
    public var license: String?
    /// Content checked (measure totals, 61-key range, plausible fingering).
    public var verified: Bool
    public var verifiedNote: String?
    public var difficulty: Int
    /// Learning path level, from which the piece fits.
    public var stage: Int?
    /// Key as display text, for example, "G major".
    public var keyName: String?
    /// Original tempo in BPM.
    public var tempo: Double?
    /// Relative to `StorageLayout.libraryDirectory` (user imports) or to the bundle content.
    public var filePath: String
    /// SHA-256 of the file content (hex) to detect duplicate imports.
    public var fileHash: String
    /// ID of the original, if this is a modification (e.g., "light").
    public var variantOf: String?
    public var variantName: String?
    public var userImported: Bool
    public var addedAt: Date
    /// Keywords; stored as a JSON array (GRDB automatically encodes arrays as JSON).
    public var tags: [String]

    public init(id: String, title: String, composer: String? = nil, arranger: String? = nil,
                sourceURL: String? = nil, license: String? = nil, verified: Bool = false,
                verifiedNote: String? = nil, difficulty: Int = 1, stage: Int? = nil,
                keyName: String? = nil, tempo: Double? = nil, filePath: String, fileHash: String,
                variantOf: String? = nil, variantName: String? = nil, userImported: Bool = false,
                addedAt: Date, tags: [String] = []) {
        self.id = id
        self.title = title
        self.composer = composer
        self.arranger = arranger
        self.sourceURL = sourceURL
        self.license = license
        self.verified = verified
        self.verifiedNote = verifiedNote
        self.difficulty = difficulty
        self.stage = stage
        self.keyName = keyName
        self.tempo = tempo
        self.filePath = filePath
        self.fileHash = fileHash
        self.variantOf = variantOf
        self.variantName = variantName
        self.userImported = userImported
        self.addedAt = addedAt
        self.tags = tags
    }

    public static let variants = hasMany(LibraryItemRecord.self, using: ForeignKey(["variantOf"]))

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let title = Column(CodingKeys.title)
        public static let stage = Column(CodingKeys.stage)
        public static let fileHash = Column(CodingKeys.fileHash)
        public static let variantOf = Column(CodingKeys.variantOf)
        public static let addedAt = Column(CodingKeys.addedAt)
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(id, "Library ID")
        try Check.notEmpty(title, "Title")
        try Check.notEmpty(fileHash, "File checksum")
        try StorageLayout.validateRelativePath(filePath)
        try Check.nonNegative(difficulty, "Difficulty")
        if let tempo { guard tempo.isFinite, tempo > 0 else { throw StorageError.invalidValue("Tempo must be positive") } }
        if variantOf == id { throw StorageError.invalidValue("A piece can't be an arrangement of itself") }
    }
}

// MARK: - Recordings

/// Your own recording (audio file under `Recordings/`).
public struct RecordingRecord: Codable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = TableName.recording

    public var id: Int64?
    /// Attempt in which it was recorded (nil = free recording or attempt deleted).
    public var attemptID: Int64?
    /// Relative to `StorageLayout.recordingsDirectory`.
    public var filePath: String
    public var durationSeconds: Double
    public var createdAt: Date
    public var title: String?

    public init(id: Int64? = nil, attemptID: Int64? = nil, filePath: String, durationSeconds: Double,
                createdAt: Date, title: String? = nil) {
        self.id = id
        self.attemptID = attemptID
        self.filePath = filePath
        self.durationSeconds = durationSeconds
        self.createdAt = createdAt
        self.title = title
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let attemptID = Column(CodingKeys.attemptID)
        public static let createdAt = Column(CodingKeys.createdAt)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public func willSave(_ db: Database) throws {
        try StorageLayout.validateRelativePath(filePath)
        try Check.nonNegative(durationSeconds, "Recording duration")
    }
}
