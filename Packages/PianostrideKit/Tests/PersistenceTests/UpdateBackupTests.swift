import Foundation
import GRDB
import Testing
@testable import Persistence

/// Backup before the first launch of a new app version (progress must never be lost).
@Suite("Backup before updates")
struct UpdateBackupTests {
    static func makeData(_ root: URL) throws -> StorageLayout {
        let layout = StorageLayout(rootDirectory: root)
        try layout.createDirectories()
        try Data("database".utf8).write(to: layout.databaseURL)
        try Data("wal".utf8).write(to: URL(fileURLWithPath: layout.databaseURL.path + "-wal"))
        let template = layout.calibrationDirectory.appendingPathComponent("Microphone", isDirectory: true)
        try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
        try Data("c4".utf8).write(to: template.appendingPathComponent("60.caf"))
        try Data("recording".utf8).write(to: layout.recordingsDirectory.appendingPathComponent("big.caf"))
        return layout
    }

    @Test func backsUpDatabaseAndTemplatesBeforeANewBuildOpensThem() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            let layout = try Self.makeData(root)
            let date = try TestSupport.date(2026, 11, 20, 18, 30)
            let folder = try #require(try UpdateBackup.backupIfNewBuild(layout: layout, build: "new", lastBuild: "alt", now: date))
            #expect(folder.lastPathComponent == "2026-11-20 18-30-00")
            #expect(try String(contentsOf: folder.appendingPathComponent("tastenweg.sqlite"), encoding: .utf8) == "database")
            #expect(try String(contentsOf: folder.appendingPathComponent("tastenweg.sqlite-wal"), encoding: .utf8) == "wal")
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Calibration/Microphone/60.caf").path))
            // Large recordings are left out; the originals are untouched.
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Recordings").path))
            #expect(try String(contentsOf: layout.databaseURL, encoding: .utf8) == "database")
            #expect(UpdateBackup.backups(in: layout) == [folder])
        }
    }

    @Test func backsUpProfilesWithoutTheirRecordings() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            let layout = try Self.makeData(root)
            let store = ProfileStore(rootLayout: layout)
            try Data("{}".utf8).write(to: store.fileURL)
            try Data("image".utf8).write(to: root.appendingPathComponent(ProfileStore.mainAvatarFileName))
            let id = UUID().uuidString
            let profile = store.layout(for: id)
            try profile.createDirectories()
            try Data("anna".utf8).write(to: profile.databaseURL)
            try Data("notes".utf8).write(to: profile.libraryDirectory.appendingPathComponent("x.musicxml"))
            try Data("recording".utf8).write(to: profile.recordingsDirectory.appendingPathComponent("r.caf"))
            let folder = try #require(try UpdateBackup.backupIfNewBuild(layout: layout, build: "new", lastBuild: "alt"))
            let files = try TestSupport.fileTree(folder)
            #expect(files[ProfileStore.fileName] == Data("{}".utf8))
            #expect(files[ProfileStore.mainAvatarFileName] == Data("image".utf8))
            #expect(files["Profile/\(id)/tastenweg.sqlite"] == Data("anna".utf8))
            #expect(files["Profile/\(id)/Library/x.musicxml"] == Data("notes".utf8))
            #expect(!files.keys.contains { $0.contains("Recordings") })
            // Another profile does not have its own calibration folder: the common one is backed up once.
            #expect(files["Calibration/Microphone/60.caf"] == Data("c4".utf8))
            #expect(!files.keys.contains { $0.hasPrefix("Profile/\(id)/Calibration") })
        }
    }

    @Test func sameBuildOrNoDatabaseMeansNoBackup() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            let empty = StorageLayout(rootDirectory: root.appendingPathComponent("empty", isDirectory: true))
            try empty.createDirectories()
            #expect(try UpdateBackup.backupIfNewBuild(layout: empty, build: "new", lastBuild: nil) == nil)
            let layout = try Self.makeData(root.appendingPathComponent("data", isDirectory: true))
            #expect(try UpdateBackup.backupIfNewBuild(layout: layout, build: "same", lastBuild: "same") == nil)
            // First start with this feature (no marked version): save.
            #expect(try UpdateBackup.backupIfNewBuild(layout: layout, build: "new", lastBuild: nil) != nil)
        }
    }

    @Test func keepsOnlyTheNewestBackups() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            let layout = try Self.makeData(root)
            for minute in 0..<(UpdateBackup.keep + 2) {
                _ = try UpdateBackup.backupIfNewBuild(layout: layout, build: "b\(minute)", lastBuild: "a",
                                                      now: try TestSupport.date(2026, 11, 20, 18, minute))
            }
            let names = UpdateBackup.backups(in: layout).map(\.lastPathComponent)
            #expect(names.count == UpdateBackup.keep)
            #expect(names.first == String(format: "2026-11-20 18-%02d-00", UpdateBackup.keep + 1))
            #expect(!names.contains("2026-11-20 18-00-00"))
            #expect(!names.contains("2026-11-20 18-01-00"))
        }
    }

    @Test func onlyOwnFoldersArePrunedAndTheNewOneStays() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            let layout = try Self.makeData(root)
            let fm = FileManager.default
            let folder = layout.rootDirectory.appendingPathComponent(UpdateBackup.directoryName, isDirectory: true)
            try fm.createDirectory(at: folder.appendingPathComponent("Important", isDirectory: true), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("note.txt"))
            for minute in 0..<UpdateBackup.keep {
                _ = try UpdateBackup.backupIfNewBuild(layout: layout, build: "b\(minute)", lastBuild: "a",
                                                      now: try TestSupport.date(2026, 11, 20, 18, minute))
            }
            // Clock reset: The new backup has the oldest name, but it stays; the oldest other one goes.
            let early = try #require(try UpdateBackup.backupIfNewBuild(layout: layout, build: "back", lastBuild: "a",
                                                                      now: try TestSupport.date(2026, 11, 19, 8, 0)))
            let names = UpdateBackup.backups(in: layout).map(\.lastPathComponent)
            #expect(names.count == UpdateBackup.keep)
            #expect(names.contains(early.lastPathComponent))
            #expect(!names.contains("2026-11-20 18-00-00"))
            // Anything in the folder that isn't yours isn't considered a backup and will never be deleted.
            #expect(fm.fileExists(atPath: folder.appendingPathComponent("Important").path))
            #expect(fm.fileExists(atPath: folder.appendingPathComponent("note.txt").path))
            #expect(!UpdateBackup.isBackupName("Important"))
            #expect(UpdateBackup.isBackupName("2026-11-20 18-30-00 (2)"))
        }
    }

    @Test func backupOfARealDatabaseOpensWithTheProgress() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            let layout = StorageLayout(rootDirectory: root)
            try layout.createDirectories()
            // Real database (WAL) with learning progress, then closed - like before the first start of a new
            // version.
            do {
                let database = try AppDatabase.open(layout: layout)
                try await database.writer.write { db in
                    try db.execute(sql: "INSERT INTO lesson_progress (lessonID, stars, attempts, unlocked) VALUES ('stage0-l3', 3, 5, 1)")
                }
            }
            let folder = try #require(try UpdateBackup.backupIfNewBuild(layout: layout, build: "new", lastBuild: "alt"))
            let restored = try AppDatabase.open(at: folder.appendingPathComponent(StorageLayout.databaseFileName))
            let stars = try await restored.writer.read { db in
                try Int.fetchOne(db, sql: "SELECT stars FROM lesson_progress WHERE lessonID = 'stage0-l3'")
            }
            #expect(stars == 3)
        }
    }

    @Test func buildSignatureComesFromTheExecutable() {
        // In `swift test`, Bundle.main is the test program - it has a program file.
        #expect(UpdateBackup.currentBuildSignature() != nil)
    }
}
