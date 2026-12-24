import Foundation
import GRDB
import MusicCore
import Testing
@testable import Persistence

/// Backup and restoration with a real file database (`DatabasePool`, WAL) in temporary directories.
@Suite("Backup and restore")
struct BackupTests {
    // MARK: Aids

    /// Data folder with open database.
    struct Store {
        let layout: StorageLayout
        let db: AppDatabase
        var service: BackupService {
            BackupService(layout: layout, appVersion: "1.2.3", temporaryDirectory: layout.rootDirectory
                .deletingLastPathComponent().appendingPathComponent("tmp", isDirectory: true))
        }

        static func open(_ root: URL) throws -> Store {
            let layout = StorageLayout(rootDirectory: root)
            return Store(layout: layout, db: try AppDatabase.open(layout: layout))
        }

        /// User folder (without database and work folder) as path → content.
        func files() throws -> [String: Data] {
            try TestSupport.fileTree(layout.rootDirectory).filter { key, _ in BackupService.isDataEntry(key) }
        }

        func directories() throws -> Set<String> {
            try TestSupport.directoryTree(layout.rootDirectory).filter { BackupService.isDataEntry($0) }
        }

        /// Content of all tables in primary key order.
        func dump() throws -> [String: [String]] {
            try db.reader.read { db in
                var result: [String: [String]] = [:]
                for table in TableName.all {
                    result[table] = try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY rowid").map(\.description)
                }
                return result
            }
        }

        func stagingDirectories() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: layout.rootDirectory.path)
                .filter { $0.hasPrefix(BackupService.stagingPrefix) }
        }

        func write(_ text: String, to relativePath: String) throws {
            let url = layout.rootDirectory.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    /// Fill in each table and user folders with sample data.
    static func populate(_ store: Store) async throws {
        let db = store.db
        let date = try TestSupport.date(2026, 10, 21, 18, 0)
        try await db.profile.update(now: date) { profile in
            profile.displayName = "Jürgen"
            profile.xp = 340
            profile.level = 3
            profile.lastPracticeDate = CalendarDay(year: 2026, month: 10, day: 21)
        }
        try await db.lessons.recordResult(lessonID: "s1.01", stars: 3, accuracy: 0.95, timing: 0.9, at: date)
        try await db.lessons.unlock(["s1.02"])
        try await db.pieces.recordResult(pieceID: "ode", medal: .silver, accuracy: 0.9, timing: 0.8, tempoPercent: 90, at: date)
        try await db.pieces.setRepertoire(pieceID: "ode", inRepertoire: true, nextReviewAt: date.addingTimeInterval(86_400))
        let attempt = try await TestSupport.insertAttempt(db, refID: "read.s1.01", startedAt: date, noteEvents: [
            NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .hit, deviationMs: 8, measureIndex: 0, hand: .right, time: 0),
            NoteEventRecord(expectedMIDI: 62, playedMIDI: nil, result: .missed, measureIndex: 0, hand: .right, time: 0.5),
        ])
        try await db.srs.save(SRSCardRecord(id: "note:treble:C5", due: date, stability: 1.5, state: .learning))
        try await db.games.record(GameScoreRecord(game: "noteFlash", modeKey: "treble", score: 42, accuracy: 0.9,
                                                  avgReactionMs: 800, playedAt: date))
        try await db.library.save(LibraryItemRecord(id: "menuett", title: "Minuet", composer: "Petzold",
                                                    filePath: "Bach/Minuet.musicxml", fileHash: "aa", userImported: true,
                                                    addedAt: date, tags: ["Baroque"]))
        _ = try await db.recordings.insert(RecordingRecord(attemptID: attempt.id, filePath: "2026/a.m4a",
                                                           durationSeconds: 12.5, createdAt: date, title: "Exercise"))
        _ = try await db.calibrations.save(CalibrationProfileRecord(
            inputDeviceUID: "BuiltInMic", inputKind: .mic, noiseFloorDB: -60, latencyMs: 30,
            templatesPath: "mic.json", createdAt: date, isActive: true))
        try await db.achievements.unlock("first-lesson", at: date)
        try await db.dailyPlans.savePlan(["s1.02"], for: try TestSupport.day(2026, 10, 21))

        try store.write("<score-partwise version=\"4.0\"/>", to: "Library/Bach/Minuet.musicxml")
        try store.write("Ärger", to: "Library/Ärger in the Bar.musicxml")
        try store.write("", to: "Library/empty.mxl")
        try FileManager.default.createDirectory(at: store.layout.libraryDirectory.appendingPathComponent("Empty Folder"),
                                                withIntermediateDirectories: true)
        var generator = SystemRandomNumberGenerator()
        let audio = Data((0..<200_000).map { _ in UInt8.random(in: 0...255, using: &generator) })
        try FileManager.default.createDirectory(at: store.layout.recordingsDirectory.appendingPathComponent("2026"),
                                                withIntermediateDirectories: true)
        try audio.write(to: store.layout.recordingsDirectory.appendingPathComponent("2026/a.m4a"))
        try store.write("{\"templates\":[]}", to: "Calibration/mic.json")
    }

    // MARK: Round trip

    @Test func backupThenRestoreIntoOpenDatabaseRestoresEverything() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = try Store.open(dir.appendingPathComponent("Pianostride", isDirectory: true))
            try await Self.populate(store)
            let expectedDump = try store.dump()
            let expectedFiles = try store.files()
            let expectedDirectories = try store.directories()
            #expect(expectedFiles.count == 5 && expectedDirectories.contains("Library/Empty Folder"))

            let archive = dir.appendingPathComponent("Pianostride Backup.zip")
            let now = try TestSupport.date(2026, 10, 22, 9, 0)
            let manifest = try store.service.createBackup(of: store.db, to: archive, now: now)
            #expect(manifest.appVersion == "1.2.3" && manifest.schemaVersion == 1 && manifest.migrations == ["v1"])
            #expect(manifest.createdAt == now)

            let summary = try store.service.inspect(archive)
            #expect(summary.manifest == manifest && summary.fileCount == 5)

            // The archive: Manifest, database (without WAL identifiers), folder.
            let reader = try ZipReader(url: archive)
            #expect(reader.entries.first?.path == BackupManifest.fileName)
            let dbEntry = try #require(reader.entry(at: StorageLayout.databaseFileName))
            let header = try reader.contents(of: dbEntry, maximumSize: 64 << 20).prefix(20)
            #expect(header.starts(with: Data("SQLite format 3".utf8)))
            #expect(header[18] == 1 && header[19] == 1, "The backup must be in rollback mode")
            #expect(reader.entry(at: "Library/Empty Folder")?.isDirectory == true)
            #expect(reader.entry(at: "Recordings/2026/a.m4a") != nil)

            // Keep practicing after the backup, change files …
            var observation = store.db.profile.observeProfile().makeAsyncIterator()
            #expect(try await observation.next()??.xp == 340)
            try await store.db.profile.update { $0.xp = 999 }
            #expect(try await observation.next()??.xp == 999)
            try await TestSupport.insertAttempt(store.db, startedAt: now)
            try await store.db.library.delete("menuett")
            try FileManager.default.removeItem(at: store.layout.recordingsDirectory.appendingPathComponent("2026/a.m4a"))
            try store.write("new", to: "Library/after the backup.xml")
            #expect(try store.dump() != expectedDump)

            // ... and back to the state of the backup.
            let report = try store.service.restore(from: archive, into: store.db)
            #expect(report.manifest == manifest && report.restoredFileCount == 5)
            #expect(try store.dump() == expectedDump)
            #expect(try store.files() == expectedFiles)
            #expect(try store.directories() == expectedDirectories)
            #expect(try store.stagingDirectories().isEmpty)
            // Learn about new content.
            #expect(try await observation.next()??.xp == 340)

            // The database remains fully usable (writing, foreign keys, cascading).
            #expect(try await store.db.practice.attempts(kind: .lesson, refID: "read.s1.01").count == 1)
            try await TestSupport.insertAttempt(store.db, startedAt: now)
            await #expect(throws: StorageError.self) {
                _ = try await store.db.practice.saveAttempt(AttemptRecord(sessionID: 12345, kind: .lesson, refID: "x",
                                                                          accuracy: 1, timing: 1, startedAt: now))
            }
            try store.db.close()
            let reopened = try AppDatabase.open(layout: store.layout)
            #expect(try await reopened.profile.fetch()?.displayName == "Jürgen")
            try reopened.close()
        }
    }

    @Test func restoreIntoAnotherDataFolder() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let source = try Store.open(dir.appendingPathComponent("A", isDirectory: true))
            try await Self.populate(source)
            let archive = dir.appendingPathComponent("a.zip")
            try source.service.createBackup(of: source.db, to: archive)
            // The goal already exists: it will be replaced.
            try source.service.createBackup(of: source.db, to: archive)

            let target = try Store.open(dir.appendingPathComponent("B", isDirectory: true))
            try await target.db.lessons.unlock(["s9.99"])
            try target.write("alt", to: "Recordings/alt.m4a")
            try target.service.restore(from: archive, into: target.db)
            #expect(try target.dump() == source.dump())
            #expect(try target.files() == source.files())
            #expect(try await target.db.lessons.fetch("s9.99") == nil)
            try source.db.close()
            try target.db.close()
        }
    }

    @Test func restoreAcceptsArchiveRecompressedAsFolder() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = try Store.open(dir.appendingPathComponent("Pianostride", isDirectory: true))
            try await Self.populate(store)
            let expected = try store.dump()
            let original = dir.appendingPathComponent("orig.zip")
            try store.service.createBackup(of: store.db, to: original)

            // As found: everything under "Backup/", plus __MACOSX-Bootloader and a foreign file.
            let reader = try ZipReader(url: original)
            let repacked = dir.appendingPathComponent("repacked.zip")
            let writer = try ZipWriter(creatingFileAt: repacked)
            try writer.addDirectory(at: "Backup")
            for entry in reader.entries {
                if entry.isDirectory {
                    try writer.addDirectory(at: "Backup/" + entry.path)
                } else {
                    try writer.addFile(at: "Backup/" + entry.path, data: try reader.contents(of: entry, maximumSize: 64 << 20))
                }
            }
            try writer.addFile(at: "__MACOSX/Backup/._manifest.json", data: Data([0, 5, 22, 7]))
            try writer.addFile(at: "Backup/Notes.txt", data: Data("fremd".utf8))
            try writer.finish()

            try await store.db.profile.update { $0.xp = 1 }
            try FileManager.default.removeItem(at: store.layout.libraryDirectory)
            let report = try store.service.restore(from: repacked, into: store.db)
            #expect(report.restoredFileCount == 5)
            #expect(try store.dump() == expected)
            #expect(FileManager.default.fileExists(atPath: store.layout.libraryDirectory
                .appendingPathComponent("Bach/Minuet.musicxml").path))
            #expect(!FileManager.default.fileExists(atPath: store.layout.rootDirectory
                .appendingPathComponent("Notes.txt").path))
            try store.db.close()
        }
    }

    // MARK: Incorrect backups leave everything unchanged

    /// Ensures that `restore` fails with `archive` and does not change the database or folder.
    func expectRestoreFailsUnchanged(_ store: Store, _ archive: URL, sourceLocation: SourceLocation = #_sourceLocation,
                                     _ matches: (any Error) -> Bool) throws {
        let dump = try store.dump()
        let files = try store.files()
        let directories = try store.directories()
        let error = #expect(throws: (any Error).self, sourceLocation: sourceLocation) {
            try store.service.restore(from: archive, into: store.db)
        }
        if let error {
            #expect(matches(error), "Unexpected error: \(error)", sourceLocation: sourceLocation)
            #expect((error as? LocalizedError)?.errorDescription?.isEmpty == false, sourceLocation: sourceLocation)
        }
        #expect(try store.dump() == dump, sourceLocation: sourceLocation)
        #expect(try store.files() == files, sourceLocation: sourceLocation)
        #expect(try store.directories() == directories, sourceLocation: sourceLocation)
        #expect(try store.stagingDirectories().isEmpty, sourceLocation: sourceLocation)
    }

    /// Writes an archive from manifest (JSON text) and database file.
    func makeArchive(_ url: URL, manifest: String?, database: URL?, extra: [String: Data] = [:]) throws {
        let writer = try ZipWriter(creatingFileAt: url)
        if let manifest { try writer.addFile(at: BackupManifest.fileName, data: Data(manifest.utf8)) }
        if let database { try writer.addFile(at: StorageLayout.databaseFileName, contentsOf: database) }
        for (path, data) in extra.sorted(by: { $0.key < $1.key }) { try writer.addFile(at: path, data: data) }
        try writer.finish()
    }

    func manifestJSON(schema: Int = 1, format: String = BackupManifest.formatIdentifier, formatVersion: Int = 1) throws -> String {
        let manifest = BackupManifest(appVersion: "9.9", schemaVersion: schema, migrations: ["v1"], createdAt: Date(),
                                      format: format, formatVersion: formatVersion)
        return String(decoding: try manifest.encoded(), as: UTF8.self)
    }

    @Test func brokenArchivesLeaveOriginalUntouched() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = try Store.open(dir.appendingPathComponent("Pianostride", isDirectory: true))
            try await Self.populate(store)
            let good = dir.appendingPathComponent("good.zip")
            try store.service.createBackup(of: store.db, to: good)
            let snapshot = dir.appendingPathComponent("snapshot.sqlite")
            _ = try BackupService.snapshot(store.db, to: snapshot)

            // 1. No ZIP file.
            let garbage = dir.appendingPathComponent("garbage.zip")
            try Data(repeating: 0x7A, count: 10_000).write(to: garbage)
            try expectRestoreFailsUnchanged(store, garbage) { $0 as? ZipError == .notAZipArchive }

            // 2. Missing file.
            try expectRestoreFailsUnchanged(store, dir.appendingPathComponent("missing.zip")) { $0 is ZipError }

            // 3. Damaged database in archive (CRC error during unpacking).
            var bytes = try Data(contentsOf: good)
            let reader = try ZipReader(url: good)
            let dbEntry = try #require(reader.entry(at: StorageLayout.databaseFileName))
            let dataStart = Int(dbEntry.localHeaderOffset) + ZipFormat.localHeaderSize + StorageLayout.databaseFileName.utf8.count
            bytes[dataStart + 5000] ^= 0x55
            let corrupted = dir.appendingPathComponent("corrupted.zip")
            try bytes.write(to: corrupted)
            try expectRestoreFailsUnchanged(store, corrupted) {
                $0 as? ZipError == .checksumMismatch(StorageLayout.databaseFileName)
            }

            // 4. Archive cut off at the end.
            let truncated = dir.appendingPathComponent("truncated.zip")
            try bytes.prefix(bytes.count / 2).write(to: truncated)
            try expectRestoreFailsUnchanged(store, truncated) { $0 is ZipError }

            // 5. Manifest missing / is broken / unknown format / newer versions.
            let noManifest = dir.appendingPathComponent("no-manifest.zip")
            try makeArchive(noManifest, manifest: nil, database: snapshot)
            try expectRestoreFailsUnchanged(store, noManifest) { $0 as? BackupError == .manifestMissing }
            let badJSON = dir.appendingPathComponent("bad-json.zip")
            try makeArchive(badJSON, manifest: "{\"format\": 3", database: snapshot)
            try expectRestoreFailsUnchanged(store, badJSON) {
                if case .manifestInvalid = $0 as? BackupError { return true } else { return false }
            }
            let missingField = dir.appendingPathComponent("missing-field.zip")
            try makeArchive(missingField, manifest: "{\"format\": \"tastenweg-backup\"}", database: snapshot)
            try expectRestoreFailsUnchanged(store, missingField) {
                if case .manifestInvalid(let detail) = $0 as? BackupError { return detail.contains("missing") }
                return false
            }
            let foreign = dir.appendingPathComponent("foreign.zip")
            try makeArchive(foreign, manifest: try manifestJSON(format: "other-app"), database: snapshot)
            try expectRestoreFailsUnchanged(store, foreign) { $0 as? BackupError == .unknownFormat("other-app") }
            let newerSchema = dir.appendingPathComponent("newer-schema.zip")
            try makeArchive(newerSchema, manifest: try manifestJSON(schema: 7), database: snapshot)
            try expectRestoreFailsUnchanged(store, newerSchema) {
                $0 as? BackupError == .newerSchema(backup: 7, supported: AppDatabase.schemaVersion)
            }
            let newerFormat = dir.appendingPathComponent("newer-format.zip")
            try makeArchive(newerFormat, manifest: try manifestJSON(formatVersion: 2), database: snapshot)
            try expectRestoreFailsUnchanged(store, newerFormat) {
                $0 as? BackupError == .newerFormat(backup: 2, supported: BackupManifest.currentFormatVersion)
            }

            // 6. Database missing.
            let noDatabase = dir.appendingPathComponent("no-db.zip")
            try makeArchive(noDatabase, manifest: try manifestJSON(), database: nil,
                            extra: ["Library/x.xml": Data("x".utf8)])
            try expectRestoreFailsUnchanged(store, noDatabase) { $0 as? BackupError == .databaseMissing }

            // 7. "Database" is not an SQLite file.
            let fakeDB = dir.appendingPathComponent("fake.sqlite")
            try Data(repeating: 0x13, count: 4096).write(to: fakeDB)
            let notSQLite = dir.appendingPathComponent("not-sqlite.zip")
            try makeArchive(notSQLite, manifest: try manifestJSON(), database: fakeDB)
            try expectRestoreFailsUnchanged(store, notSQLite) {
                if case .invalidDatabase = $0 as? BackupError { return true } else { return false }
            }

            // 8. Empty SQLite database without a table schema.
            let emptyDB = dir.appendingPathComponent("empty.sqlite")
            let emptyQueue = try DatabaseQueue(path: emptyDB.path)
            try await emptyQueue.write { db in try db.execute(sql: "CREATE TABLE fremd (x)") }
            try emptyQueue.close()
            let foreignDB = dir.appendingPathComponent("foreign-db.zip")
            try makeArchive(foreignDB, manifest: try manifestJSON(), database: emptyDB)
            try expectRestoreFailsUnchanged(store, foreignDB) {
                $0 as? BackupError == .invalidDatabase("not a Pianostride database")
            }

            // After that, the valid backup continues to work.
            try store.service.restore(from: good, into: store.db)
            try store.db.close()
        }
    }

    @Test func manipulatedDatabasesAreRejected() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = try Store.open(dir.appendingPathComponent("Pianostride", isDirectory: true))
            try await Self.populate(store)

            func manipulatedArchive(_ name: String, _ change: (Database) throws -> Void) throws -> URL {
                let copy = dir.appendingPathComponent("\(name).sqlite")
                _ = try BackupService.snapshot(store.db, to: copy)
                let queue = try DatabaseQueue(path: copy.path)
                try queue.writeWithoutTransaction { db in try change(db) }
                try queue.close()
                let archive = dir.appendingPathComponent("\(name).zip")
                try makeArchive(archive, manifest: try manifestJSON(), database: copy)
                return archive
            }

            // Path out of the data folder (set via SQL past the records).
            let traversal = try manipulatedArchive("traversal") { db in
                try db.execute(sql: "UPDATE library_item SET filePath = '../../../etc/passwd'")
            }
            try expectRestoreFailsUnchanged(store, traversal) {
                $0 as? BackupError == .invalidDatabase("illegal file path “../../../etc/passwd”")
            }
            let absolute = try manipulatedArchive("absolute") { db in
                try db.execute(sql: "UPDATE recording SET filePath = '/Users/x/secret.m4a'")
            }
            try expectRestoreFailsUnchanged(store, absolute) {
                if case .invalidDatabase = $0 as? BackupError { return true } else { return false }
            }

            // From a newer app version (unknown migration).
            let newer = try manipulatedArchive("newer") { db in
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v2'), ('v3')")
            }
            try expectRestoreFailsUnchanged(store, newer) {
                $0 as? BackupError == .newerSchema(backup: 3, supported: 1)
            }

            // Wandering references (foreign keys without a target).
            let orphans = try manipulatedArchive("orphans") { db in
                try db.execute(sql: "PRAGMA foreign_keys = OFF")
                try db.execute(sql: "DELETE FROM practice_session")
            }
            try expectRestoreFailsUnchanged(store, orphans) {
                if case .invalidDatabase(let detail) = $0 as? BackupError { return detail.contains("orphaned") }
                return false
            }

            // Missing table.
            let missingTable = try manipulatedArchive("missing-table") { db in
                try db.execute(sql: "DROP TABLE achievement")
            }
            try expectRestoreFailsUnchanged(store, missingTable) {
                $0 as? BackupError == .invalidDatabase("Table “achievement” is missing")
            }
            try store.db.close()
        }
    }

    @Test func restoreRefusesDatabaseOfAnotherFolder() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = try Store.open(dir.appendingPathComponent("A", isDirectory: true))
            try await Self.populate(store)
            let archive = dir.appendingPathComponent("a.zip")
            try store.service.createBackup(of: store.db, to: archive)
            let other = try Store.open(dir.appendingPathComponent("B", isDirectory: true))
            let memory = try TestSupport.memoryDatabase()
            for database in [other.db, memory] {
                let before = try store.files()
                #expect(throws: BackupError.restoreFailed("The database doesn't belong to this data folder")) {
                    try store.service.restore(from: archive, into: database)
                }
                #expect(try store.files() == before)
            }
            #expect(try TestSupport.count(other.db, TableName.lessonProgress) == 0)
            try store.db.close()
            try other.db.close()
        }
    }

    // MARK: Roll back

    @Test func failureWhileReplacingRollsBackFolders() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let root = dir.appendingPathComponent("Pianostride", isDirectory: true)
            let store = try Store.open(root)
            try await Self.populate(store)
            let archive = dir.appendingPathComponent("a.zip")
            try store.service.createBackup(of: store.db, to: archive)
            try store.write("nachher", to: "Library/nachher.xml")
            try await store.db.profile.update { $0.xp = 7 }
            let files = try store.files()
            let dump = try store.dump()

            // Closed database ⇒ the online backup (last step) fails only *after* the order exchange.
            try store.db.close()
            let error = #expect(throws: BackupError.self) {
                try store.service.restore(from: archive, into: store.db)
            }
            if case .restoreFailed(let detail)? = error {
                #expect(!detail.isEmpty)
            } else {
                Issue.record("Expected: restoreFailed, got: \(String(describing: error))")
            }
            #expect(try store.files() == files)
            #expect(try store.stagingDirectories().isEmpty)
            let reopened = try Store.open(root)
            #expect(try reopened.dump() == dump)
            try reopened.db.close()
        }
    }

    @Test func recoveryAfterCrashRollsBackOrKeepsCompletedRestore() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = try Store.open(dir.appendingPathComponent("Pianostride", isDirectory: true))
            let fm = FileManager.default
            let root = store.layout.rootDirectory

            /// State "Crash in the middle of the exchange": new folders are already in their place, the old
            /// ones under rollback/.
            func simulateCrash(token: Int32, markers: [String]) throws -> URL {
                let staging = root.appendingPathComponent(BackupService.stagingPrefix + UUID().uuidString)
                let rollback = staging.appendingPathComponent("rollback/Library", isDirectory: true)
                try fm.createDirectory(at: rollback, withIntermediateDirectories: true)
                try Data("alt".utf8).write(to: rollback.appendingPathComponent("alt.xml"))
                try? fm.removeItem(at: store.layout.libraryDirectory)
                try fm.createDirectory(at: store.layout.libraryDirectory, withIntermediateDirectories: true)
                try Data("new".utf8).write(to: store.layout.libraryDirectory.appendingPathComponent("new.xml"))
                try Data(String(token).utf8).write(to: staging.appendingPathComponent(BackupService.tokenFile))
                for marker in markers { try Data().write(to: staging.appendingPathComponent(marker)) }
                return staging
            }
            func libraryNames() throws -> [String] {
                try fm.contentsOfDirectory(atPath: store.layout.libraryDirectory.path).sorted()
            }

            // Exchange went through, database does not store the token → return old folders.
            _ = try simulateCrash(token: 1234, markers: [BackupService.swappingMarker])
            try store.service.recoverInterruptedRestore()
            #expect(try libraryNames() == ["alt.xml"])
            #expect(try store.stagingDirectories().isEmpty)

            // Online backup was completed (token in user_version), only COMMITTED is missing → the new state
            // remains.
            try await store.db.writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA user_version = 4242") }
            _ = try simulateCrash(token: 4242, markers: [BackupService.swappingMarker])
            try store.service.recoverInterruptedRestore()
            #expect(try libraryNames() == ["new.xml"])
            #expect(try store.stagingDirectories().isEmpty)

            // COMMITTED available → just clean up.
            _ = try simulateCrash(token: 1, markers: [BackupService.swappingMarker, BackupService.committedMarker])
            try store.service.recoverInterruptedRestore()
            #expect(try libraryNames() == ["new.xml"])

            // Just unpacked, not yet exchanged → Work folder gone, folder unchanged.
            _ = try simulateCrash(token: 1, markers: [])
            try store.service.recoverInterruptedRestore()
            #expect(try libraryNames() == ["new.xml"])
            #expect(try store.stagingDirectories().isEmpty)
            try store.db.close()
        }
    }

    // MARK: File name, CSV

    @Test func suggestedFileName() throws {
        let date = try TestSupport.date(2026, 10, 22, 18, 30)
        #expect(BackupService.suggestedFileName(for: date, calendar: TestSupport.calendar)
                == "Pianostride Backup 2026-10-22 18-30.zip")
    }

    @Test func practiceHistoryCSVExport() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let db = try TestSupport.memoryDatabase()
            let date = try TestSupport.date(2026, 10, 21, 18, 5, 9)
            try await TestSupport.insertAttempt(db, kind: .lesson, refID: "read.s1.01", accuracy: 0.856, timing: 0.5,
                                                startedAt: date, durationSeconds: 61.26)
            try await TestSupport.insertAttempt(db, kind: .game, refID: "=HYPERLINK(\"x\";\"y\")", accuracy: 1,
                                                timing: 0, startedAt: date.addingTimeInterval(60), durationSeconds: 5)
            try await TestSupport.insertAttempt(db, startedAt: try TestSupport.date(2026, 9, 1))

            let service = BackupService(layout: StorageLayout(rootDirectory: dir), appVersion: "1")
            let url = dir.appendingPathComponent("history.csv")
            let count = try await service.exportPracticeHistoryCSV(of: db, to: url, startingAt: try TestSupport.date(2026, 10, 1),
                                                                   calendar: TestSupport.calendar, decimalSeparator: ",")
            #expect(count == 2)
            let data = try Data(contentsOf: url)
            #expect(data.starts(with: [0xEF, 0xBB, 0xBF]))
            let text = String(decoding: data.dropFirst(3), as: UTF8.self)
            let lines = text.components(separatedBy: "\r\n")
            #expect(lines.count == 4 && lines[3].isEmpty)
            #expect(lines[0] == PracticeHistoryCSV.header.joined(separator: ";"))
            #expect(lines[1] == "2026-10-21;18:05:09;Lesson;Lesson;Note Reading;read.s1.01;Wait Mode;Both Hands;100;85,6;50,0;0;61,3")
            // Formula protection and quoting (semicolon and quotation marks in the field).
            #expect(lines[2].contains(";\"'=HYPERLINK(\"\"x\"\";\"\"y\"\")\";"))
            #expect(lines[2].contains(";Game;Other;"))

            let all = try await db.practice.history()
            let september = try TestSupport.date(2026, 9, 1)
            #expect(all.count == 3 && all.first?.startedAt == september)
            #expect(PracticeHistoryCSV.escape("-5", separator: ";") == "-5" && PracticeHistoryCSV.escape("-x", separator: ";") == "'-x")
            #expect(PracticeHistoryCSV.render([], decimalSeparator: ",") == PracticeHistoryCSV.header.joined(separator: ";") + "\r\n")
            #expect(PracticeHistoryCSV.render([], decimalSeparator: ".") == PracticeHistoryCSV.header.joined(separator: ",") + "\r\n")
        }
    }
}
