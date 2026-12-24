import Foundation
import GRDB

// MARK: - Lessons

/// Summary of progress of a learning path level.
///
/// Counts only lessons for which a progress entry exists (unlocked or practiced). The curriculum in the
/// Learning module knows how many lessons a stage has in total.
public struct StageProgress: Hashable, Sendable {
    public var stage: String
    public var lessonCount: Int
    public var unlockedCount: Int
    /// Passed (≥ 1 star) or skipped by classification test.
    public var completedCount: Int
    public var skippedCount: Int
    public var totalStars: Int
    /// Means of accuracy through lessons with at least one attempt.
    public var averageBestAccuracy: Double?

    public var maxStars: Int { lessonCount * 3 }
    public var completionRatio: Double { lessonCount == 0 ? 0 : Double(completedCount) / Double(lessonCount) }
}

/// Access to `lesson_progress`.
public struct LessonProgressRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    /// stage of a lesson ID: the part before the first colon ("s1.03" → "s1"); without the colon, the entire
    /// ID. Must match the SQL formula in `progressByStage`.
    public static func stage(ofLessonID id: String) -> String {
        guard let dot = id.firstIndex(of: ".") else { return id }
        return String(id[..<dot])
    }

    public func fetch(_ lessonID: String) async throws -> LessonProgressRecord? {
        try await database.reader.read { db in try LessonProgressRecord.fetchOne(db, key: lessonID) }
    }

    public func fetchAll() async throws -> [LessonProgressRecord] {
        try await database.reader.read { db in
            try LessonProgressRecord.order(LessonProgressRecord.Columns.lessonID).fetchAll(db)
        }
    }

    /// All lessons of a stage (prefix "<stage>." or exactly the ID "<stage>").
    public func fetchAll(stage: String) async throws -> [LessonProgressRecord] {
        try await database.reader.read { db in
            try LessonProgressRecord
                .filter(sql: "lessonID = :stage OR substr(lessonID, 1, length(:prefix)) = :prefix",
                        arguments: ["stage": stage, "prefix": stage + "."])
                .order(LessonProgressRecord.Columns.lessonID)
                .fetchAll(db)
        }
    }

    public func save(_ record: LessonProgressRecord) async throws {
        try await database.writer.write { db in try record.save(db) }
    }

    @discardableResult
    public func delete(_ lessonID: String) async throws -> Bool {
        try await database.writer.write { db in try LessonProgressRecord.deleteOne(db, key: lessonID) }
    }

    /// Records the result of a lesson run: best values (stars, accuracy, timing) only rise, attempts are
    /// counted, and `firstCompletedAt` is set on the first passed run. Creates the entry if needed. One
    /// transaction, so that parallel runs do not lose anything.
    @discardableResult
    public func recordResult(lessonID: String, stars: Int, accuracy: Double, timing: Double,
                             at date: Date) async throws -> LessonProgressRecord {
        try Check.range(stars, 0...3, "Stars")
        try Check.unitInterval(accuracy, "Accuracy")
        try Check.unitInterval(timing, "Timing")
        return try await database.writer.write { db in
            var record = try LessonProgressRecord.fetchOne(db, key: lessonID) ?? LessonProgressRecord(lessonID: lessonID)
            record.stars = max(record.stars, stars)
            record.bestAccuracy = max(record.bestAccuracy, accuracy)
            record.bestTiming = max(record.bestTiming, timing)
            record.attempts += 1
            record.lastPracticedAt = date
            record.unlocked = true
            if stars >= 1, record.firstCompletedAt == nil { record.firstCompletedAt = date }
            try record.save(db)
            return record
        }
    }

    /// Unlocks lessons (adds missing entries, existing ones remain).
    public func unlock(_ lessonIDs: [String]) async throws {
        try await database.writer.write { db in
            for id in lessonIDs {
                if var existing = try LessonProgressRecord.fetchOne(db, key: id) {
                    guard !existing.unlocked else { continue }
                    existing.unlocked = true
                    try existing.update(db)
                } else {
                    try LessonProgressRecord(lessonID: id, unlocked: true).insert(db)
                }
            }
        }
    }

    /// Leveling test: Lessons are considered completed and unlocked; stars already earned are retained.
    public func markSkippedByTest(_ lessonIDs: [String]) async throws {
        try await database.writer.write { db in
            for id in lessonIDs {
                var record = try LessonProgressRecord.fetchOne(db, key: id) ?? LessonProgressRecord(lessonID: id)
                record.unlocked = true
                record.skippedByTest = true
                try record.save(db)
            }
        }
    }

    /// Progress per stage, stages naturally sorted ("s2" before "s10").
    public func progressByStage() async throws -> [StageProgress] {
        let rows = try await database.reader.read { db in
            try StageRow.fetchAll(db, sql: """
                SELECT
                  CASE WHEN instr(lessonID, '.') > 0 THEN substr(lessonID, 1, instr(lessonID, '.') - 1)
                       ELSE lessonID END AS stage,
                  COUNT(*) AS lessonCount,
                  SUM(unlocked) AS unlockedCount,
                  SUM(CASE WHEN stars >= 1 OR skippedByTest THEN 1 ELSE 0 END) AS completedCount,
                  SUM(skippedByTest) AS skippedCount,
                  SUM(stars) AS totalStars,
                  AVG(CASE WHEN attempts > 0 THEN bestAccuracy END) AS averageBestAccuracy
                FROM \(TableName.lessonProgress)
                GROUP BY stage
                """)
        }
        return rows
            .map { StageProgress(stage: $0.stage, lessonCount: $0.lessonCount, unlockedCount: $0.unlockedCount,
                                 completedCount: $0.completedCount, skippedCount: $0.skippedCount,
                                 totalStars: $0.totalStars, averageBestAccuracy: $0.averageBestAccuracy) }
            .sorted { $0.stage.localizedStandardCompare($1.stage) == .orderedAscending }
    }

    /// Monitor all lesson progress (for the learning path screen).
    public func observeAll() -> AsyncValueObservation<[LessonProgressRecord]> {
        database.observe { db in try LessonProgressRecord.order(LessonProgressRecord.Columns.lessonID).fetchAll(db) }
    }

    private struct StageRow: Decodable, FetchableRecord {
        var stage: String
        var lessonCount: Int
        var unlockedCount: Int
        var completedCount: Int
        var skippedCount: Int
        var totalStars: Int
        var averageBestAccuracy: Double?
    }
}

// MARK: - Pieces

/// Access to `piece_progress`.
public struct PieceProgressRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    private static func key(_ pieceID: String, _ variant: String) -> [String: any DatabaseValueConvertible] {
        ["pieceID": pieceID, "variant": variant]
    }

    public func fetch(pieceID: String, variant: String = "original") async throws -> PieceProgressRecord? {
        try await database.reader.read { db in
            try PieceProgressRecord.fetchOne(db, key: Self.key(pieceID, variant))
        }
    }

    /// All versions of a piece.
    public func fetchAll(pieceID: String) async throws -> [PieceProgressRecord] {
        try await database.reader.read { db in
            try PieceProgressRecord.filter(PieceProgressRecord.Columns.pieceID == pieceID)
                .order(PieceProgressRecord.Columns.variant).fetchAll(db)
        }
    }

    public func fetchAll() async throws -> [PieceProgressRecord] {
        try await database.reader.read { db in
            try PieceProgressRecord.order(PieceProgressRecord.Columns.pieceID, PieceProgressRecord.Columns.variant)
                .fetchAll(db)
        }
    }

    public func save(_ record: PieceProgressRecord) async throws {
        try await database.writer.write { db in try record.save(db) }
    }

    @discardableResult
    public func delete(pieceID: String, variant: String = "original") async throws -> Bool {
        try await database.writer.write { db in try PieceProgressRecord.deleteOne(db, key: Self.key(pieceID, variant)) }
    }

    /// Book a pass: medals and best scores only increase.
    @discardableResult
    public func recordResult(pieceID: String, variant: String = "original", medal: Medal,
                             accuracy: Double, timing: Double, tempoPercent: Int,
                             at date: Date) async throws -> PieceProgressRecord {
        try Check.unitInterval(accuracy, "Accuracy")
        try Check.unitInterval(timing, "Timing")
        try Check.nonNegative(tempoPercent, "Tempo (%)")
        return try await database.writer.write { db in
            var record = try PieceProgressRecord.fetchOne(db, key: Self.key(pieceID, variant))
                ?? PieceProgressRecord(pieceID: pieceID, variant: variant)
            record.medal = max(record.medal, medal)
            record.bestAccuracy = max(record.bestAccuracy, accuracy)
            record.bestTiming = max(record.bestTiming, timing)
            record.bestTempoPercent = max(record.bestTempoPercent, tempoPercent)
            record.lastPracticedAt = date
            try record.save(db)
            return record
        }
    }

    /// Add a piece to the repertoire (or remove it) and set the next refresh date.
    @discardableResult
    public func setRepertoire(pieceID: String, variant: String = "original", inRepertoire: Bool,
                              nextReviewAt: Date?) async throws -> PieceProgressRecord {
        try await database.writer.write { db in
            var record = try PieceProgressRecord.fetchOne(db, key: Self.key(pieceID, variant))
                ?? PieceProgressRecord(pieceID: pieceID, variant: variant)
            record.inRepertoire = inRepertoire
            record.nextReviewAt = nextReviewAt
            try record.save(db)
            return record
        }
    }

    /// Set the next renewal date for an existing entry.
    @discardableResult
    public func scheduleReview(pieceID: String, variant: String = "original",
                               at date: Date) async throws -> PieceProgressRecord {
        try await database.writer.write { db in
            guard var record = try PieceProgressRecord.fetchOne(db, key: Self.key(pieceID, variant)) else {
                throw StorageError.notFound("Piece progress “\(pieceID)” (\(variant))")
            }
            record.nextReviewAt = date
            try record.save(db)
            return record
        }
    }

    /// All repertoire pieces, due first (never scheduled at the very front — in SQLite NULL is smaller than
    /// any value, `ASC` sorts NULL first).
    public func repertoire() async throws -> [PieceProgressRecord] {
        try await database.reader.read { db in
            try PieceProgressRecord
                .filter(PieceProgressRecord.Columns.inRepertoire == true)
                .order(PieceProgressRecord.Columns.nextReviewAt.asc, PieceProgressRecord.Columns.pieceID)
                .fetchAll(db)
        }
    }

    /// Repertoire pieces that are due for refreshment: Appointment made or never scheduled (nil = just
    /// recorded, Learning has not yet planned).
    public func repertoireDue(asOf date: Date) async throws -> [PieceProgressRecord] {
        try await database.reader.read { db in
            let next = PieceProgressRecord.Columns.nextReviewAt
            return try PieceProgressRecord
                .filter(PieceProgressRecord.Columns.inRepertoire == true)
                .filter(next == nil || next <= date)
                .order(next.asc, PieceProgressRecord.Columns.pieceID)
                .fetchAll(db)
        }
    }
}
