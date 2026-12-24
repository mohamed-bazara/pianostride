import Foundation
import GRDB

// MARK: - Lessons

/// Progress of a lesson of the learning path.
///
/// `lessonID` is hierarchical: "<stage>.<lesson>", e.g., "s1.03". The part before the first dot is the stage
/// (see `LessonProgressRepository.stage(ofLessonID:)`).
public struct LessonProgressRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = TableName.lessonProgress

    public var lessonID: String
    /// 0–3 stars (best result).
    public var stars: Int
    /// Best values 0…1.
    public var bestAccuracy: Double
    public var bestTiming: Double
    public var attempts: Int
    public var firstCompletedAt: Date?
    public var lastPracticedAt: Date?
    public var unlocked: Bool
    /// Skipped by classification test (counts as completed, without stars).
    public var skippedByTest: Bool

    public var id: String { lessonID }

    public init(lessonID: String, stars: Int = 0, bestAccuracy: Double = 0, bestTiming: Double = 0,
                attempts: Int = 0, firstCompletedAt: Date? = nil, lastPracticedAt: Date? = nil,
                unlocked: Bool = false, skippedByTest: Bool = false) {
        self.lessonID = lessonID
        self.stars = stars
        self.bestAccuracy = bestAccuracy
        self.bestTiming = bestTiming
        self.attempts = attempts
        self.firstCompletedAt = firstCompletedAt
        self.lastPracticedAt = lastPracticedAt
        self.unlocked = unlocked
        self.skippedByTest = skippedByTest
    }

    /// Passed (≥ 1 star) or skipped by classification test.
    public var isCompleted: Bool { stars >= 1 || skippedByTest }

    public enum Columns {
        public static let lessonID = Column(CodingKeys.lessonID)
        public static let stars = Column(CodingKeys.stars)
        public static let unlocked = Column(CodingKeys.unlocked)
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(lessonID, "Lesson ID")
        try Check.range(stars, 0...3, "Stars")
        try Check.unitInterval(bestAccuracy, "Best accuracy")
        try Check.unitInterval(bestTiming, "Best timing")
        try Check.nonNegative(attempts, "Number of attempts")
    }
}

// MARK: - Pieces

/// Medal for a piece (ranking: no < Bronze < Silver < Gold).
public enum Medal: String, Codable, Sendable, CaseIterable, Comparable, DatabaseValueConvertible {
    // `noMedal` instead of `none`: `.none` would be ambiguous with `Optional.none` when using `Medal?`.
    case noMedal = "none"
    case bronze, silver, gold

    public var rank: Int {
        switch self {
        case .noMedal: return 0
        case .bronze: return 1
        case .silver: return 2
        case .gold: return 3
        }
    }

    public var displayName: String {
        switch self {
        case .noMedal: return "No Medal"
        case .bronze: return "Bronze"
        case .silver: return "Silver"
        case .gold: return "Gold"
        }
    }

    public static func < (l: Medal, r: Medal) -> Bool { l.rank < r.rank }
}

/// Progress of a piece in a version (e.g., "original", "light", "rh").
public struct PieceProgressRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = TableName.pieceProgress

    public var pieceID: String
    public var variant: String
    public var medal: Medal
    public var bestAccuracy: Double
    public var bestTiming: Double
    /// Highest achieved speed as a percentage of the original speed (0 = none yet).
    public var bestTempoPercent: Int
    /// Section progress (format determined by the learning module), JSON text.
    public var sectionsJSON: String
    /// Recorded in the repertoire ⇒ is presented again for refreshment.
    public var inRepertoire: Bool
    public var lastPracticedAt: Date?
    public var nextReviewAt: Date?

    public init(pieceID: String, variant: String = "original", medal: Medal = .noMedal,
                bestAccuracy: Double = 0, bestTiming: Double = 0, bestTempoPercent: Int = 0,
                sectionsJSON: String = "[]", inRepertoire: Bool = false,
                lastPracticedAt: Date? = nil, nextReviewAt: Date? = nil) {
        self.pieceID = pieceID
        self.variant = variant
        self.medal = medal
        self.bestAccuracy = bestAccuracy
        self.bestTiming = bestTiming
        self.bestTempoPercent = bestTempoPercent
        self.sectionsJSON = sectionsJSON
        self.inRepertoire = inRepertoire
        self.lastPracticedAt = lastPracticedAt
        self.nextReviewAt = nextReviewAt
    }

    /// Decodes `sectionsJSON` into a type of learning module.
    public func sections<T: Decodable>(as type: T.Type) throws -> T {
        try JSONColumn.decode(type, from: sectionsJSON)
    }

    public mutating func setSections<T: Encodable>(_ sections: T) throws {
        sectionsJSON = try JSONColumn.encode(sections)
    }

    public enum Columns {
        public static let pieceID = Column(CodingKeys.pieceID)
        public static let variant = Column(CodingKeys.variant)
        public static let inRepertoire = Column(CodingKeys.inRepertoire)
        public static let nextReviewAt = Column(CodingKeys.nextReviewAt)
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(pieceID, "Piece ID")
        try Check.notEmpty(variant, "Version")
        try Check.unitInterval(bestAccuracy, "Best accuracy")
        try Check.unitInterval(bestTiming, "Best timing")
        try Check.nonNegative(bestTempoPercent, "Best tempo (%)")
        try JSONColumn.validate(sectionsJSON, field: "Sections")
    }
}
