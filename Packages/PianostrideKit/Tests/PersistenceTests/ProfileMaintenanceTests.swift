import Foundation
import GRDB
import Testing
@testable import Persistence

/// Reset and delete profile: first save, then delete only the progress.
@Suite("Profiles: reset, delete, backup")
struct ProfileMaintenanceTests {
    static let stamp = "'2026-11-28 10:00:00.000'"

    /// Fill in each table with at least one row; the recording is attached to a trial.
    static func fill(_ db: AppDatabase) async throws {
        let attempt = try await TestSupport.insertAttempt(db, startedAt: try TestSupport.date(2026, 11, 28, 10))
        let attemptID = try #require(attempt.id)
        try await db.writer.write { db in
            try db.execute(sql: "INSERT INTO note_event (attemptID, expectedMIDI, result, time) VALUES (?, 60, 'hit', 0.5)",
                           arguments: [attemptID])
            try db.execute(sql: "INSERT INTO profile (id, createdAt, xp) VALUES (1, \(stamp), 120)")
            try db.execute(sql: "INSERT INTO lesson_progress (lessonID, stars, unlocked) VALUES ('s1.01', 2, 1)")
            try db.execute(sql: "INSERT INTO piece_progress (pieceID, variant, medal) VALUES ('p1', 'v1', 'gold')")
            try db.execute(sql: "INSERT INTO srs_card (id, kind, due) VALUES ('c1', 'note', \(stamp))")
            try db.execute(sql: """
                INSERT INTO game_score (game, modeKey, score, accuracy, avgReactionMs, playedAt)
                VALUES ('noteFlash', 'm', 10, 0.9, 300, \(stamp))
                """)
            try db.execute(sql: "INSERT INTO achievement (id, unlockedAt) VALUES ('first', \(stamp))")
            try db.execute(sql: "INSERT INTO daily_plan (day, planJSON) VALUES ('2026-11-28', '{}')")
            try db.execute(sql: "INSERT INTO library_item (id, title, filePath, fileHash, addedAt) VALUES ('x', 'Piece', 'x.musicxml', 'h', \(stamp))")
            try db.execute(sql: "INSERT INTO recording (attemptID, filePath, createdAt) VALUES (?, 'r.caf', \(stamp))",
                           arguments: [attemptID])
            try db.execute(sql: """
                INSERT INTO calibration_profile (inputDeviceUID, inputKind, noiseFloorDB, latencyMs, createdAt, isActive)
                VALUES ('mic', 'mic', -60, 20, \(stamp), 1)
                """)
        }
        for table in TableName.all { #expect(try TestSupport.count(db, table) > 0, "\(table) empty") }
    }

    @Test("Every table of the schema is assigned to exactly one role")
    func everyTableHasARole() throws {
        let db = try TestSupport.memoryDatabase()
        let tables = try db.reader.read { db in
            try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master WHERE type = 'table'
                AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'
                """)
        }
        #expect(Set(tables) == Set(TableName.all))
        #expect(Set(TableName.roles.keys) == Set(TableName.all))
        #expect(TableName.roles[TableName.calibrationProfile] == .device)
        #expect(Set(TableName.progressTablesInDeletionOrder).count == TableName.roles.values.filter { $0 == .progress }.count)
    }

    @Test("Resetting deletes only the progress: scores, recordings and calibration stay")
    func resetKeepsContentAndDevice() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let db = try AppDatabase.open(layout: StorageLayout(rootDirectory: dir))
            try await Self.fill(db)
            try await ProfileMaintenance.resetProgress(in: db)
            for (table, role) in TableName.roles {
                let count = try TestSupport.count(db, table)
                #expect(role == .progress ? count == 0 : count == 1, "\(table): \(count)")
            }
            // The recording will only lose the association with the deleted attempt.
            let link = try await db.reader.read { db in
                try Row.fetchOne(db, sql: "SELECT attemptID FROM recording")?["attemptID"] as Int?
            }
            #expect(try TestSupport.count(db, TableName.recording) == 1)
            #expect(link == nil)
            // After that, things continue normally: The profile is created anew with standard values.
            #expect(try await db.profile.fetchOrCreate().xp == 0)
            try db.close()
        }
    }

    @Test("Backup before resetting: open database complete, reason in the README")
    func backupBeforeReset() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let store = ProfileStore(rootLayout: StorageLayout(rootDirectory: dir))
            let id = UUID().uuidString
            let layout = store.layout(for: id)
            let db = try AppDatabase.open(layout: layout)
            try await Self.fill(db)
            try Data("notes".utf8).write(to: layout.libraryDirectory.appendingPathComponent("x.musicxml"))
            try Data("recording".utf8).write(to: layout.recordingsDirectory.appendingPathComponent("r.caf"))
            let folder = try ProfileMaintenance.backupBeforeChange(
                of: id, reason: "before resetting “Anna”", store: store, database: db, includeRecordings: false,
                now: try TestSupport.date(2026, 11, 28, 22))
            try await ProfileMaintenance.resetProgress(in: db)
            try db.close()

            #expect(folder.deletingLastPathComponent().lastPathComponent == ProfileMaintenance.safetyCopyDirectoryName)
            #expect(UpdateBackup.backups(in: store.rootLayout).isEmpty)
            #expect(folder.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
                    == dir.standardizedFileURL)
            let note = try String(contentsOf: folder.appendingPathComponent("LIESMICH.txt"), encoding: .utf8)
            #expect(note.contains("before resetting “Anna”"))
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Library/x.musicxml").path))
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Recordings").path))
            // The copy contains the state *before* resetting.
            let copy = try AppDatabase.open(at: folder.appendingPathComponent(StorageLayout.databaseFileName))
            #expect(try TestSupport.count(copy, TableName.lessonProgress) == 1)
            #expect(try TestSupport.count(copy, TableName.noteEvent) == 1)
            try copy.close()
        }
    }

    @Test("Deleting: backup with recordings, then the folder is gone; the first profile can never be deleted")
    func deleteProfile() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let root = StorageLayout(rootDirectory: dir)
            try root.createDirectories()
            let store = ProfileStore(rootLayout: root)
            let id = UUID().uuidString
            let layout = store.layout(for: id)
            let db = try AppDatabase.open(layout: layout)
            try await Self.fill(db)
            try db.close()
            try Data("recording".utf8).write(to: layout.recordingsDirectory.appendingPathComponent("r.caf"))

            let folder = try ProfileMaintenance.backupBeforeChange(of: id, reason: "before deleting “Anna”", store: store,
                                                                   database: nil, includeRecordings: true)
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Recordings/r.caf").path))
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(StorageLayout.databaseFileName).path))
            try ProfileMaintenance.removeProfileDirectory(of: id, store: store)
            #expect(!FileManager.default.fileExists(atPath: layout.rootDirectory.path))
            // The data folder itself and the shared calibration remain.
            #expect(FileManager.default.fileExists(atPath: root.calibrationDirectory.path))
            #expect(throws: ProfileError.mainProfileCannotBeDeleted) {
                try ProfileMaintenance.removeProfileDirectory(of: ProfileList.mainID, store: store)
            }
            #expect(throws: ProfileError.unknownProfile("..")) {
                try ProfileMaintenance.removeProfileDirectory(of: "..", store: store)
            }
            #expect(FileManager.default.fileExists(atPath: dir.path))
        }
    }

    @Test("Safety copies and backups before updates only clean up their own folder")
    func safetyCopiesAndUpdateBackupsArePrunedSeparately() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let root = StorageLayout(rootDirectory: dir)
            try root.createDirectories()
            let store = ProfileStore(rootLayout: root)
            let start = try TestSupport.date(2026, 11, 28, 10)
            func updateBackup(_ minute: Int) throws {
                _ = try UpdateBackup.makeBackup(in: root, note: "Update\n", now: start.addingTimeInterval(Double(minute) * 60),
                                                fileManager: .default) { _ in }
            }
            func safetyCopy(_ minute: Int) throws {
                _ = try ProfileMaintenance.backupBeforeChange(
                    of: ProfileList.mainID, reason: "before resetting “Anna”", store: store, database: nil,
                    includeRecordings: false, now: start.addingTimeInterval(3600 + Double(minute) * 60))
            }
            for minute in 0..<UpdateBackup.keep { try updateBackup(minute) }
            let updatesBefore = UpdateBackup.backups(in: root)
            // More resets than backups remain before updates: none of them disappear.
            for minute in 0..<(UpdateBackup.keep + 3) { try safetyCopy(minute) }
            #expect(UpdateBackup.backups(in: root) == updatesBefore)
            let copiesBefore = ProfileMaintenance.safetyCopies(in: root)
            #expect(copiesBefore.count == UpdateBackup.keep + 3)
            // Many updates after that do not overwrite a safety copy (the one before "delete profile" is the
            // only one).
            for minute in 100..<(100 + UpdateBackup.keep + 2) { try updateBackup(minute) }
            #expect(UpdateBackup.backups(in: root).count == UpdateBackup.keep)
            #expect(ProfileMaintenance.safetyCopies(in: root) == copiesBefore)
            // Own number: only the oldest safety copies are lost beyond `safetyCopyKeep`.
            for minute in 200..<(200 + ProfileMaintenance.safetyCopyKeep) { try safetyCopy(minute) }
            let copies = ProfileMaintenance.safetyCopies(in: root)
            #expect(copies.count == ProfileMaintenance.safetyCopyKeep)
            #expect(Set(copies).isDisjoint(with: copiesBefore))
            #expect(UpdateBackup.backups(in: root).count == UpdateBackup.keep)
        }
    }
}
