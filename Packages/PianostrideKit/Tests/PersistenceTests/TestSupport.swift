import Foundation
import GRDB
import Testing
@testable import Persistence

/// Common help from Persistence tests.
///
/// All time stamps are based on a fixed calendar (Europe/Berlin) so that daily and weekly analyses are
/// independent of the computer's time zone and the summer time change (10/25/2026) can be tested.
enum TestSupport {
    static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    static let calendar = Calendar.pianostride(timeZone: berlin)

    /// Local Berlin time → `Date`.
    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0,
                     _ second: Int = 0) throws -> Date {
        let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        return try #require(calendar.date(from: comps))
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) throws -> CalendarDay {
        try #require(CalendarDay(year: year, month: month, day: day))
    }

    /// Fresh in-memory database with current schema.
    static func memoryDatabase() throws -> AppDatabase {
        try AppDatabase.inMemory()
    }

    /// Creates an empty temporary directory that is deleted after `body`.
    static func withTemporaryDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PianostridePersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await body(url)
    }

    /// All regular files under `directory` as a relative path (NFC) → Contents.
    static func fileTree(_ directory: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let base = directory.standardizedFileURL.resolvingSymlinksInPath().path
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        else { return result }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            let relative = String(full.dropFirst(base.count + 1)).precomposedStringWithCanonicalMapping
            result[relative] = try Data(contentsOf: url)
        }
        return result
    }

    /// All subdirectories below `directory` (relative, NFC).
    static func directoryTree(_ directory: URL) throws -> Set<String> {
        var result = Set<String>()
        let base = directory.standardizedFileURL.resolvingSymlinksInPath().path
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        else { return result }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { continue }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            result.insert(String(full.dropFirst(base.count + 1)).precomposedStringWithCanonicalMapping)
        }
        return result
    }

    /// Create a session and a trial (for tests that only require one trial).
    @discardableResult
    static func insertAttempt(_ db: AppDatabase, kind: AttemptKind = .lesson, refID: String = "s1.01",
                              accuracy: Double = 0.8, timing: Double = 0.7, startedAt: Date,
                              durationSeconds: Double = 60, sessionActiveSeconds: Double = 60,
                              noteEvents: [NoteEventRecord] = []) async throws -> AttemptRecord {
        let session = try await db.practice.startSession(kind: .lesson, refID: refID, at: startedAt)
        let sessionID = try #require(session.id)
        try await db.practice.finishSession(id: sessionID, endedAt: startedAt.addingTimeInterval(sessionActiveSeconds),
                                            activeSeconds: sessionActiveSeconds, xpEarned: 10)
        let attempt = AttemptRecord(sessionID: sessionID, kind: kind, refID: refID, accuracy: accuracy,
                                    timing: timing, startedAt: startedAt, durationSeconds: durationSeconds)
        return try await db.practice.saveAttempt(attempt, noteEvents: noteEvents)
    }

    /// Number of rows of a table.
    static func count(_ db: AppDatabase, _ table: String) throws -> Int {
        try db.reader.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
    }
}
