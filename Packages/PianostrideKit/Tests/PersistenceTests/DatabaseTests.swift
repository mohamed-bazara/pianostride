import Foundation
import GRDB
import Testing
@testable import Persistence

@Suite("Database and migration")
struct DatabaseTests {
    @Test func inMemoryDatabaseHasAllTablesAfterMigration() throws {
        let db = try TestSupport.memoryDatabase()
        let (missing, applied, completed, foreignKeys) = try db.reader.read { db in
            (try TableName.all.filter { try !db.tableExists($0) },
             try AppDatabase.migrator.appliedIdentifiers(db),
             try AppDatabase.migrator.hasCompletedMigrations(db),
             try Bool.fetchOne(db, sql: "PRAGMA foreign_keys"))
        }
        #expect(missing.isEmpty, "Missing tables: \(missing)")
        #expect(applied == ["v1"])
        #expect(completed)
        #expect(foreignKeys == true)
        #expect(AppDatabase.schemaVersion == 1)
        #expect(AppDatabase.migrationIdentifiers == ["v1"])
    }

    @Test func indexesExist() throws {
        let db = try TestSupport.memoryDatabase()
        let (noteIndexes, calibration, attemptIndexes) = try db.reader.read { db in
            (try db.indexes(on: TableName.noteEvent).map(\.name),
             try db.indexes(on: TableName.calibrationProfile),
             try db.indexes(on: TableName.attempt).map(\.name))
        }
        #expect(noteIndexes.contains("note_event_on_expectedMIDI_result"))
        #expect(noteIndexes.contains { $0.contains("attemptID") })
        #expect(calibration.contains { $0.name == "calibration_profile_one_active_per_device" && $0.isUnique })
        #expect(attemptIndexes.contains("attempt_on_kind_refID"))
    }

    @Test func fileDatabaseUsesWALAndCreatesDirectories() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let layout = StorageLayout(rootDirectory: dir.appendingPathComponent("Data/Tastenweg"))
            let db = try AppDatabase.open(layout: layout)
            let mode = try await db.reader.read { db in try String.fetchOne(db, sql: "PRAGMA journal_mode") }
            #expect(mode == "wal")
            #expect(db.writer is DatabasePool)
            for url in [layout.libraryDirectory, layout.recordingsDirectory, layout.calibrationDirectory] {
                var isDir: ObjCBool = false
                #expect(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue)
            }
            #expect(FileManager.default.fileExists(atPath: layout.databaseURL.path))
            try db.close()

            // Second opening: Migration is idempotent, data remains.
            let reopened = try AppDatabase.open(layout: layout)
            _ = try await reopened.profile.fetchOrCreate(now: Date(timeIntervalSince1970: 1_000_000))
            try reopened.close()
            let third = try AppDatabase.open(at: layout.databaseURL)
            #expect(try await third.profile.fetch()?.createdAt == Date(timeIntervalSince1970: 1_000_000))
            try third.close()
        }
    }

    @Test func openingAGarbageFileFailsWithReadableError() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let url = dir.appendingPathComponent("broken.sqlite")
            try Data(repeating: 0x42, count: 8192).write(to: url)
            let error = #expect(throws: StorageError.self) { _ = try AppDatabase.open(at: url) }
            if case .databaseUnavailable? = error {
                #expect(error?.errorDescription?.hasPrefix("The database could not be opened") == true)
            } else {
                Issue.record("Expected: databaseUnavailable, got: \(String(describing: error))")
            }
        }
    }

    @Test func databaseOfNewerAppIsRejectedUnchanged() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let url = dir.appendingPathComponent("newer.sqlite")
            let first = try AppDatabase.open(at: url)
            try await first.writer.write { db in
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v2')")
            }
            try first.close()
            #expect(throws: StorageError.databaseFromNewerApp) { _ = try AppDatabase.open(at: url) }
            let queue = try DatabaseQueue(path: url.path)
            let identifiers = try await queue.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
            #expect(identifiers.sorted() == ["v1", "v2"])
            try queue.close()
        }
    }

    @Test func storageLayoutRejectsUnsafePaths() throws {
        let layout = StorageLayout(rootDirectory: URL(fileURLWithPath: "/tmp/pianostride-test"))
        for bad in ["", "/etc/passwd", "../x", "a/../../b", "a//b", "./a", "a\\b", "a/./b", "x/.."] {
            #expect(throws: StorageError.unsafePath(bad)) { try StorageLayout.validateRelativePath(bad) }
        }
        let ok = try layout.libraryFileURL(forRelativePath: "Bach/Minuet in G.musicxml")
        #expect(ok.path == "/tmp/pianostride-test/Library/Bach/Minuet in G.musicxml")
        #expect(try layout.recordingFileURL(forRelativePath: "2026/a.m4a").path.hasSuffix("Recordings/2026/a.m4a"))
        #expect(try layout.calibrationFileURL(forRelativePath: "mic.json").path.hasSuffix("Calibration/mic.json"))
    }
}

@Suite("Calendar day")
struct CalendarDayTests {
    @Test func parsingAndValidation() throws {
        #expect(CalendarDay(string: "2026-10-21")?.string == "2026-10-21")
        #expect(CalendarDay(string: "2026-02-30") == nil)
        #expect(CalendarDay(string: "2028-02-29") != nil)
        #expect(CalendarDay(string: "2026-1-01") == nil)
        #expect(CalendarDay(string: "not a date") == nil)
        #expect(CalendarDay(year: 2026, month: 13, day: 1) == nil)
        #expect(try TestSupport.day(2026, 1, 9) < TestSupport.day(2026, 1, 10))
    }

    @Test func dayArithmeticAcrossDaylightSavingTime() throws {
        let cal = TestSupport.calendar
        // 10/25/2026: Change to daylight saving time (the day has 25 hours).
        let saturday = try TestSupport.day(2026, 10, 24)
        #expect(saturday.adding(days: 1, calendar: cal).string == "2026-10-25")
        #expect(saturday.adding(days: 2, calendar: cal).string == "2026-10-26")
        #expect(saturday.adding(days: -30, calendar: cal).string == "2026-09-24")
        #expect(try TestSupport.day(2026, 10, 25).weekStart(calendar: cal).string == "2026-10-19")
        #expect(try TestSupport.day(2026, 10, 26).weekStart(calendar: cal).string == "2026-10-26")
        // A time just before midnight in Berlin is already/still a different day in UTC.
        let lateEvening = try TestSupport.date(2026, 10, 21, 23, 30)
        #expect(CalendarDay(lateEvening, calendar: cal).string == "2026-10-21")
        let earlyMorning = try TestSupport.date(2026, 7, 1, 0, 30)
        #expect(CalendarDay(earlyMorning, calendar: cal).string == "2026-07-01")
    }

    @Test func storedAsTextInDatabase() async throws {
        let db = try TestSupport.memoryDatabase()
        let day = try TestSupport.day(2026, 10, 22)
        try await db.dailyPlans.save(DailyPlanRecord(day: day, planJSON: "[\"a\"]"))
        let raw = try await db.reader.read { db in try String.fetchOne(db, sql: "SELECT day FROM daily_plan") }
        #expect(raw == "2026-10-22")
    }
}
