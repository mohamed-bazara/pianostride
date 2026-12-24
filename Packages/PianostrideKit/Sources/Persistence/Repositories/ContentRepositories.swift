import Foundation
import GRDB

// MARK: - Review cards

/// Access to `srs_card`. The planning algorithm (FSRS) is located in the learning module; it only stores data
/// here and searches for it after expiration.
public struct SRSCardRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    public func fetch(_ id: String) async throws -> SRSCardRecord? {
        try await database.reader.read { db in try SRSCardRecord.fetchOne(db, key: id) }
    }

    /// All cards (optional only one type), sorted by ID.
    public func fetchAll(kind: String? = nil) async throws -> [SRSCardRecord] {
        try await database.reader.read { db in
            var request = SRSCardRecord.order(SRSCardRecord.Columns.id)
            if let kind { request = request.filter(SRSCardRecord.Columns.kind == kind) }
            return try request.fetchAll(db)
        }
    }

    public func save(_ card: SRSCardRecord) async throws {
        try await database.writer.write { db in try card.save(db) }
    }

    /// Stores multiple cards in a transaction (e.g., after a flash card round).
    public func save(_ cards: [SRSCardRecord]) async throws {
        try await database.writer.write { db in
            for card in cards { try card.save(db) }
        }
    }

    /// Only add the cards that don't exist yet; existing ones retain their learning progress. For "unlocking
    /// new content" without overwriting progress. Provides the number of newly added cards.
    @discardableResult
    public func insertMissing(_ cards: [SRSCardRecord]) async throws -> Int {
        try await database.writer.write { db in
            var inserted = 0
            for card in cards where try !SRSCardRecord.exists(db, key: card.id) {
                try card.insert(db)
                inserted += 1
            }
            return inserted
        }
    }

    @discardableResult
    public func delete(_ id: String) async throws -> Bool {
        try await database.writer.write { db in try SRSCardRecord.deleteOne(db, key: id) }
    }

    /// Due cards (due ≤ `date`), with the most overdue ones first.
    public func due(asOf date: Date, kind: String? = nil, limit: Int? = nil) async throws -> [SRSCardRecord] {
        try await database.reader.read { db in
            try Self.dueRequest(asOf: date, kind: kind, limit: limit).fetchAll(db)
        }
    }

    public func dueCount(asOf date: Date, kind: String? = nil) async throws -> Int {
        try await database.reader.read { db in
            try Self.dueRequest(asOf: date, kind: kind, limit: nil).fetchCount(db)
        }
    }

    /// Next due date in the future (for a timer "new cards due").
    public func nextDueDate(after date: Date, kind: String? = nil) async throws -> Date? {
        try await database.reader.read { db in
            var request = SRSCardRecord.filter(SRSCardRecord.Columns.due > date)
            if let kind { request = request.filter(SRSCardRecord.Columns.kind == kind) }
            return try Date.fetchOne(db, request.select(min(SRSCardRecord.Columns.due)))
        }
    }

    /// Number of cards per learning state (dashboard: "42 notes secured, 5 in learning").
    public func countsByState(kind: String? = nil) async throws -> [SRSCardState: Int] {
        try await database.reader.read { db in
            var arguments = StatementArguments()
            var whereClause = ""
            if let kind { whereClause = "WHERE kind = ?"; arguments += [kind] }
            let rows = try Row.fetchAll(db, sql: """
                SELECT state, COUNT(*) AS count FROM \(TableName.srsCard) \(whereClause) GROUP BY state
                """, arguments: arguments)
            var result: [SRSCardState: Int] = [:]
            for row in rows {
                if let state = SRSCardState(rawValue: row["state"]) { result[state] = row["count"] }
            }
            return result
        }
    }

    /// Observes the number of overdue cards at the time `date` (fixed; resets when the clock exceeds a due
    /// date, see `nextDueDate`).
    public func observeDueCount(asOf date: Date, kind: String? = nil) -> AsyncValueObservation<Int> {
        database.observe { db in try Self.dueRequest(asOf: date, kind: kind, limit: nil).fetchCount(db) }
    }

    static func dueRequest(asOf date: Date, kind: String?, limit: Int?) -> QueryInterfaceRequest<SRSCardRecord> {
        var request = SRSCardRecord
            .filter(SRSCardRecord.Columns.due <= date)
            .order(SRSCardRecord.Columns.due, SRSCardRecord.Columns.id)
        if let kind { request = request.filter(SRSCardRecord.Columns.kind == kind) }
        if let limit { request = request.limit(max(0, limit)) }
        return request
    }
}

// MARK: - Game results

/// Best performance of a game mode.
public struct GameBest: Hashable, Sendable {
    /// The best round (in case of a tie, the earliest — whoever was there first holds the record).
    public var best: GameScoreRecord
    /// Number of rounds played in this mode.
    public var playCount: Int

    public var game: String { best.game }
    public var modeKey: String { best.modeKey }

    public init(best: GameScoreRecord, playCount: Int) {
        self.best = best
        self.playCount = playCount
    }
}

/// Result of `GameScoreRepository.record(_:)`.
public struct SavedGameScore: Hashable, Sendable {
    public var score: GameScoreRecord
    /// Personal best so far in this mode (nil = first round).
    public var previousBest: Int?
    /// New record (really better than the previous one, or first round).
    public var isPersonalBest: Bool { previousBest.map { score.score > $0 } ?? true }
}

/// Access to `game_score`.
public struct GameScoreRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    /// Stores a round and reports whether it is a new record. Reading the old record and inserting it occur
    /// in a single transaction.
    @discardableResult
    public func record(_ score: GameScoreRecord) async throws -> SavedGameScore {
        try await database.writer.write { db in
            let previous = try Int.fetchOne(db, GameScoreRecord
                .filter(GameScoreRecord.Columns.game == score.game && GameScoreRecord.Columns.modeKey == score.modeKey)
                .select(max(GameScoreRecord.Columns.score)))
            var saved = score
            saved.id = nil
            try saved.insert(db)
            return SavedGameScore(score: saved, previousBest: previous)
        }
    }

    public func fetch(id: Int64) async throws -> GameScoreRecord? {
        try await database.reader.read { db in try GameScoreRecord.fetchOne(db, key: id) }
    }

    /// Latest rounds, newest first (optionally filtered).
    public func recent(game: String? = nil, modeKey: String? = nil, limit: Int = 20) async throws -> [GameScoreRecord] {
        try await database.reader.read { db in
            var request = GameScoreRecord.all()
            if let game { request = request.filter(GameScoreRecord.Columns.game == game) }
            if let modeKey { request = request.filter(GameScoreRecord.Columns.modeKey == modeKey) }
            return try request
                .order(GameScoreRecord.Columns.playedAt.desc, GameScoreRecord.Columns.id.desc)
                .limit(max(0, limit))
                .fetchAll(db)
        }
    }

    /// Best performance of a mode.
    public func best(game: String, modeKey: String) async throws -> GameScoreRecord? {
        try await database.reader.read { db in
            try GameScoreRecord
                .filter(GameScoreRecord.Columns.game == game && GameScoreRecord.Columns.modeKey == modeKey)
                .order(GameScoreRecord.Columns.score.desc, GameScoreRecord.Columns.playedAt, GameScoreRecord.Columns.id)
                .fetchOne(db)
        }
    }

    /// Best performance per game mode (optional one game only), sorted by game and mode.
    public func bestPerMode(game: String? = nil) async throws -> [GameBest] {
        try await database.reader.read { db in try Self.fetchBestPerMode(db, game: game) }
    }

    public func observeBestPerMode(game: String? = nil) -> AsyncValueObservation<[GameBest]> {
        database.observe { db in try Self.fetchBestPerMode(db, game: game) }
    }

    /// Window functions instead of `GROUP BY … MAX(score)`: SQLite would take the other columns from any row
    /// in case of a tie; `ROW_NUMBER` makes the rule (highest score, then earliest round) clear.
    public static func fetchBestPerMode(_ db: Database, game: String? = nil) throws -> [GameBest] {
        var arguments = StatementArguments()
        var whereClause = ""
        if let game { whereClause = "WHERE game = ?"; arguments += [game] }
        let rows = try Row.fetchAll(db, sql: """
            SELECT * FROM (
              SELECT g.*,
                     ROW_NUMBER() OVER (PARTITION BY game, modeKey ORDER BY score DESC, playedAt, id) AS rowNumber,
                     COUNT(*) OVER (PARTITION BY game, modeKey) AS playCount
              FROM \(TableName.gameScore) g
              \(whereClause)
            )
            WHERE rowNumber = 1
            ORDER BY game, modeKey
            """, arguments: arguments)
        return try rows.map { row in GameBest(best: try GameScoreRecord(row: row), playCount: row["playCount"]) }
    }

    @discardableResult
    public func delete(id: Int64) async throws -> Bool {
        try await database.writer.write { db in try GameScoreRecord.deleteOne(db, key: id) }
    }
}

// MARK: - Library

/// Access to the library index `library_item`.
///
/// Manages only the index; the import process itself stores or deletes the actual score files in
/// `StorageLayout.libraryDirectory`. Why not here? File and database changes cannot be combined into *a
/// single* transaction; the import process must determine the order itself (first file, then index; and in
/// the case of deletion, the reverse).
public struct LibraryRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    public func fetch(_ id: String) async throws -> LibraryItemRecord? {
        try await database.reader.read { db in try LibraryItemRecord.fetchOne(db, key: id) }
    }

    /// All entries, alphabetically by title (correctly spelled: "Annoyance" is under A).
    public func fetchAll() async throws -> [LibraryItemRecord] {
        try await database.reader.read { db in try Self.allByTitle().fetchAll(db) }
    }

    /// Entries of a learning path level.
    public func items(stage: Int) async throws -> [LibraryItemRecord] {
        try await database.reader.read { db in
            try Self.allByTitle().filter(LibraryItemRecord.Columns.stage == stage).fetchAll(db)
        }
    }

    /// Entries imported by the user, newest first.
    public func userImported() async throws -> [LibraryItemRecord] {
        try await database.reader.read { db in
            try LibraryItemRecord.filter(Column("userImported") == true)
                .order(LibraryItemRecord.Columns.addedAt.desc, LibraryItemRecord.Columns.id)
                .fetchAll(db)
        }
    }

    /// Entry with the same file content (detects duplicate import).
    public func item(withFileHash hash: String) async throws -> LibraryItemRecord? {
        try await database.reader.read { db in
            try LibraryItemRecord.filter(LibraryItemRecord.Columns.fileHash == hash)
                .order(LibraryItemRecord.Columns.addedAt, LibraryItemRecord.Columns.id)
                .fetchOne(db)
        }
    }

    /// Arrangements (versions) of a piece.
    public func variants(of id: String) async throws -> [LibraryItemRecord] {
        try await database.reader.read { db in
            try LibraryItemRecord.filter(LibraryItemRecord.Columns.variantOf == id)
                .order(Column("variantName"), LibraryItemRecord.Columns.id)
                .fetchAll(db)
        }
    }

    /// Entries with a keyword (exact comparison in JSON array).
    public func items(taggedWith tag: String) async throws -> [LibraryItemRecord] {
        try await database.reader.read { db in
            try Self.allByTitle()
                .filter(sql: "EXISTS (SELECT 1 FROM json_each(\(TableName.libraryItem).tags) WHERE json_each.value = ?)",
                        arguments: [tag])
                .fetchAll(db)
        }
    }

    /// Free text search in title, composer, editor and keywords.
    ///
    /// Do it consciously in Swift instead of with SQL `LIKE`: `LIKE` ignores case only for ASCII (`ä` ≠ `Ä`)
    /// and does not support accent tolerance. The library has at most a few hundred entries — loading
    /// everything is cheap.
    public func search(_ text: String) async throws -> [LibraryItemRecord] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try await fetchAll()
        guard !query.isEmpty else { return all }
        return all.filter { item in
            ([item.title, item.composer, item.arranger].compactMap { $0 } + item.tags)
                .contains { $0.localizedStandardContains(query) }
        }
    }

    public func save(_ item: LibraryItemRecord) async throws {
        try await database.writer.write { db in try item.save(db) }
    }

    /// Stores multiple entries in a transaction (e.g., comparing the supplied catalog when the app starts).
    /// Store originals before editing, otherwise the foreign key `variantOf` will be used.
    public func save(_ items: [LibraryItemRecord]) async throws {
        try await database.writer.write { db in
            for item in items { try item.save(db) }
        }
    }

    /// Removes an entry. Edits are retained as separate pieces (`variantOf` becomes NULL); the piece progress
    /// is also retained.
    @discardableResult
    public func delete(_ id: String) async throws -> Bool {
        try await database.writer.write { db in try LibraryItemRecord.deleteOne(db, key: id) }
    }

    public func observeAll() -> AsyncValueObservation<[LibraryItemRecord]> {
        database.observe { db in try Self.allByTitle().fetchAll(db) }
    }

    static func allByTitle() -> QueryInterfaceRequest<LibraryItemRecord> {
        LibraryItemRecord.order(LibraryItemRecord.Columns.title.collating(.localizedCaseInsensitiveCompare),
                                LibraryItemRecord.Columns.id)
    }
}

// MARK: - Recordings

/// Access to `recording` (index only; the audio file is managed by the recorder).
public struct RecordingRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    /// Create a recording and submit it with ID.
    public func insert(_ recording: RecordingRecord) async throws -> RecordingRecord {
        try await database.writer.write { db in
            if let attemptID = recording.attemptID, try !AttemptRecord.exists(db, key: attemptID) {
                throw StorageError.notFound("Attempt \(attemptID) for the recording")
            }
            var saved = recording
            saved.id = nil
            try saved.insert(db)
            return saved
        }
    }

    /// Changes an existing recording (e.g., title).
    public func update(_ recording: RecordingRecord) async throws {
        guard recording.id != nil else { throw StorageError.notFound("Recording without ID") }
        try await database.writer.write { db in
            do {
                try recording.update(db)
            } catch is RecordError {
                throw StorageError.notFound("Recording \(recording.id.map(String.init) ?? "?")")
            }
        }
    }

    public func fetch(id: Int64) async throws -> RecordingRecord? {
        try await database.reader.read { db in try RecordingRecord.fetchOne(db, key: id) }
    }

    /// All recordings, latest first.
    public func fetchAll() async throws -> [RecordingRecord] {
        try await database.reader.read { db in try Self.newestFirst().fetchAll(db) }
    }

    public func recordings(attemptID: Int64) async throws -> [RecordingRecord] {
        try await database.reader.read { db in
            try Self.newestFirst().filter(RecordingRecord.Columns.attemptID == attemptID).fetchAll(db)
        }
    }

    @discardableResult
    public func delete(id: Int64) async throws -> Bool {
        try await database.writer.write { db in try RecordingRecord.deleteOne(db, key: id) }
    }

    public func observeAll() -> AsyncValueObservation<[RecordingRecord]> {
        database.observe { db in try Self.newestFirst().fetchAll(db) }
    }

    static func newestFirst() -> QueryInterfaceRequest<RecordingRecord> {
        RecordingRecord.order(RecordingRecord.Columns.createdAt.desc, RecordingRecord.Columns.id.desc)
    }
}
