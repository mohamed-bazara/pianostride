import Foundation
import GRDB
import MusicCore

/// A line of the exercise progress (attempt + session type), e.g., for CSV export.
public struct PracticeHistoryRow: Hashable, Sendable, Decodable, FetchableRecord {
    public var attemptID: Int64
    public var sessionID: Int64
    public var sessionKind: PracticeSessionKind
    public var kind: AttemptKind
    public var refID: String
    public var mode: PracticeMode
    public var hands: HandSelection
    public var tempoPercent: Int
    public var accuracy: Double
    public var timing: Double
    public var stars: Int
    public var startedAt: Date
    public var durationSeconds: Double
}

/// Practice sessions, attempts and note events.
public struct PracticeRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    // MARK: Sessions

    /// Start a new practice session and submit it with the assigned ID.
    public func startSession(kind: PracticeSessionKind, refID: String? = nil,
                             at date: Date) async throws -> PracticeSessionRecord {
        try await database.writer.write { db in
            var session = PracticeSessionRecord(startedAt: date, kind: kind, refID: refID)
            try session.insert(db)
            return session
        }
    }

    /// Ends a session (end, active time, earned XP).
    @discardableResult
    public func finishSession(id: Int64, endedAt: Date, activeSeconds: Double,
                              xpEarned: Int) async throws -> PracticeSessionRecord {
        try await updateSession(id: id) { session in
            session.endedAt = endedAt
            session.activeSeconds = activeSeconds
            session.xpEarned = xpEarned
        }
    }

    /// Changes a session into a transaction (e.g., saves active time in between so that a crash doesn't lose
    /// the entire practice time).
    @discardableResult
    public func updateSession(id: Int64,
                              _ change: @escaping @Sendable (inout PracticeSessionRecord) -> Void) async throws -> PracticeSessionRecord {
        try await database.writer.write { db in
            guard var session = try PracticeSessionRecord.fetchOne(db, key: id) else {
                throw StorageError.notFound("Practice session \(id)")
            }
            change(&session)
            session.id = id
            try session.update(db)
            return session
        }
    }

    public func session(id: Int64) async throws -> PracticeSessionRecord? {
        try await database.reader.read { db in try PracticeSessionRecord.fetchOne(db, key: id) }
    }

    /// Sessions beginning in the semi-open interval [from, to), chronologically.
    public func sessions(from: Date, to: Date) async throws -> [PracticeSessionRecord] {
        try await database.reader.read { db in
            let started = PracticeSessionRecord.Columns.startedAt
            return try PracticeSessionRecord.filter(started >= from && started < to)
                .order(started, PracticeSessionRecord.Columns.id).fetchAll(db)
        }
    }

    /// The last `limit` sessions, newest first.
    public func recentSessions(limit: Int) async throws -> [PracticeSessionRecord] {
        try await database.reader.read { db in
            try PracticeSessionRecord
                .order(PracticeSessionRecord.Columns.startedAt.desc, PracticeSessionRecord.Columns.id.desc)
                .limit(max(0, limit)).fetchAll(db)
        }
    }

    /// Deletes a session along with attempts and note events (cascade). Recordings are retained but lose
    /// their connection to the attempt.
    @discardableResult
    public func deleteSession(id: Int64) async throws -> Bool {
        try await database.writer.write { db in try PracticeSessionRecord.deleteOne(db, key: id) }
    }

    public func observeRecentSessions(limit: Int) -> AsyncValueObservation<[PracticeSessionRecord]> {
        database.observe { db in
            try PracticeSessionRecord
                .order(PracticeSessionRecord.Columns.startedAt.desc, PracticeSessionRecord.Columns.id.desc)
                .limit(max(0, limit)).fetchAll(db)
        }
    }

    // MARK: Attempts

    /// Stores an attempt with all note events atomically (all or nothing). The `attemptID` of the events is
    /// set here. Returns the attempt with ID.
    public func saveAttempt(_ attempt: AttemptRecord,
                            noteEvents: [NoteEventRecord] = []) async throws -> AttemptRecord {
        try await database.writer.write { db in
            guard try PracticeSessionRecord.exists(db, key: attempt.sessionID) else {
                throw StorageError.notFound("Practice session \(attempt.sessionID) for the attempt")
            }
            var saved = attempt
            saved.id = nil
            try saved.insert(db)
            guard let attemptID = saved.id else {
                throw StorageError.invalidValue("Attempt received no ID")
            }
            for var event in noteEvents {
                event.id = nil
                event.attemptID = attemptID
                try event.insert(db)
            }
            return saved
        }
    }

    public func attempt(id: Int64) async throws -> AttemptRecord? {
        try await database.reader.read { db in try AttemptRecord.fetchOne(db, key: id) }
    }

    /// Attempts at a session, chronologically.
    public func attempts(sessionID: Int64) async throws -> [AttemptRecord] {
        try await database.reader.read { db in
            try AttemptRecord.filter(AttemptRecord.Columns.sessionID == sessionID)
                .order(AttemptRecord.Columns.startedAt, AttemptRecord.Columns.id).fetchAll(db)
        }
    }

    /// Try for a lesson/piece/game, latest first.
    public func attempts(kind: AttemptKind, refID: String, limit: Int? = nil) async throws -> [AttemptRecord] {
        try await database.reader.read { db in
            let request = AttemptRecord
                .filter(AttemptRecord.Columns.kind == kind && AttemptRecord.Columns.refID == refID)
                .order(AttemptRecord.Columns.startedAt.desc, AttemptRecord.Columns.id.desc)
            if let limit { return try request.limit(max(0, limit)).fetchAll(db) }
            return try request.fetchAll(db)
        }
    }

    /// Sequence of note events of an experiment in chronological order.
    public func noteEvents(attemptID: Int64) async throws -> [NoteEventRecord] {
        try await database.reader.read { db in
            try NoteEventRecord.filter(NoteEventRecord.Columns.attemptID == attemptID)
                .order(NoteEventRecord.Columns.time, NoteEventRecord.Columns.id).fetchAll(db)
        }
    }

    /// Deletes a try along with note events.
    @discardableResult
    public func deleteAttempt(id: Int64) async throws -> Bool {
        try await database.writer.write { db in try AttemptRecord.deleteOne(db, key: id) }
    }

    /// Training progress (all attempts with session type), chronologically; optionally limited to attempt
    /// start in [from, to).
    public func history(from: Date? = nil, to: Date? = nil) async throws -> [PracticeHistoryRow] {
        try await database.reader.read { db in
            var conditions: [String] = []
            var arguments = StatementArguments()
            if let from { conditions.append("a.startedAt >= ?"); arguments += [from] }
            if let to { conditions.append("a.startedAt < ?"); arguments += [to] }
            let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
            return try PracticeHistoryRow.fetchAll(db, sql: """
                SELECT a.id AS attemptID, a.sessionID, s.kind AS sessionKind, a.kind, a.refID, a.mode, a.hands,
                       a.tempoPercent, a.accuracy, a.timing, a.stars, a.startedAt, a.durationSeconds
                FROM \(TableName.attempt) a
                JOIN \(TableName.practiceSession) s ON s.id = a.sessionID
                \(whereClause)
                ORDER BY a.startedAt, a.id
                """, arguments: arguments)
        }
    }
}
