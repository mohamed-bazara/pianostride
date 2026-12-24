import Foundation
import GRDB
import Testing
@testable import Persistence

/// Backup of all profiles (ZIP content, round trip with real databases) and the rules of daily backup in
/// "Documents" (storage, 20-hour rule, helper name).
@Suite("Daily backup of all profiles")
struct DailyBackupTests {
    static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    static func dump(_ db: AppDatabase) throws -> [String: [String]] {
        try BackupTests.Store(layout: StorageLayout(rootDirectory: URL(fileURLWithPath: "/")), db: db).dump()
    }

    @Test("Two profiles: everything is in the ZIP, and restoring brings both back with list, pictures and values")
    func fullBackupRoundTrip() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let root = StorageLayout(rootDirectory: dir.appendingPathComponent("Data", isDirectory: true))
            let main = try BackupTests.Store.open(root.rootDirectory)
            try await BackupTests.populate(main)
            let store = ProfileStore(rootLayout: root)
            var list = ProfileList.standard(mainName: "Jürgen", createdAt: try TestSupport.date(2026, 11, 1))
            let lina = try list.add(name: "Lina", now: try TestSupport.date(2026, 11, 2))
            try store.save(list)
            try Self.write("main-image", to: root.rootDirectory.appendingPathComponent(ProfileStore.mainAvatarFileName))

            let linaLayout = store.layout(for: lina.id)
            let linaDB = try AppDatabase.open(layout: linaLayout)
            try await linaDB.lessons.recordResult(lessonID: "s1.03", stars: 2, accuracy: 0.8, timing: 0.7,
                                                  at: try TestSupport.date(2026, 11, 3))
            try Self.write("<score/>", to: linaLayout.libraryDirectory.appendingPathComponent("Lina.musicxml"))
            try Self.write("recording", to: linaLayout.recordingsDirectory.appendingPathComponent("a.m4a"))
            try Self.write("lina-image", to: linaLayout.rootDirectory.appendingPathComponent(ProfileStore.avatarFileName))
            let linaBefore = try Self.dump(linaDB)
            try linaDB.close()  // // Not opened: will be briefly opened for the snapshot
            let mainBefore = try main.dump()
            let mainFiles = try main.files()

            let preferences = BackupPreferences(values: [
                "learning.lessonExtras": .data(Data([1, 2, 3])),
                "library.guided.ode.original": .array([.int(1), .int(2)]),
                "profile.\(lina.id).training.earLevel": .int(3),
                "profile.\(lina.id).training.readingCheckDate": .date(Date(timeIntervalSince1970: 1_700_000_000.25)),
            ])
            let archive = dir.appendingPathComponent("everything.zip")
            let manifest = try main.service.createFullBackup(mainDatabase: main.db, preferences: preferences, to: archive,
                                                             now: try TestSupport.date(2026, 11, 28, 20))
            #expect(manifest.profiles == [lina.id])

            let paths = Set(try ZipReader(url: archive).entries.map(\.path))
            let prefix = "Profile/\(lina.id)/"
            for path in ["manifest.json", "tastenweg.sqlite", "profiles.json", "avatar-main.png", "preferences.json",
                         "Calibration/mic.json", "Library/Bach/Minuet.musicxml", "Recordings/2026/a.m4a",
                         prefix + "tastenweg.sqlite", prefix + "Library/Lina.musicxml", prefix + "Recordings/a.m4a",
                         prefix + "avatar.png"] {
                #expect(paths.contains(path), "missing: \(path)")
            }
            #expect(!paths.contains { $0.hasPrefix(prefix + "Calibration") }, "The calibration belongs only to the first profile")
            let summary = try main.service.inspect(archive)
            #expect(summary.manifest.isFullBackup)
            #expect(summary.fileCount == mainFiles.count + 2)

            // After that, a lot is lost or changes...
            try await main.db.lessons.recordResult(lessonID: "s1.05", stars: 1, accuracy: 0.5, timing: 0.5,
                                                   at: try TestSupport.date(2026, 11, 29))
            try FileManager.default.removeItem(at: root.libraryDirectory.appendingPathComponent("Bach"))
            try FileManager.default.removeItem(at: linaLayout.rootDirectory)
            var changed = list
            try changed.rename(lina.id, to: "Wrong")
            let local = try changed.add(name: "New")
            try store.save(changed)
            try FileManager.default.removeItem(at: root.rootDirectory.appendingPathComponent(ProfileStore.mainAvatarFileName))

            // ... and comes back with the backup.
            let report = try main.service.restoreFull(from: archive, mainDatabase: main.db, currentProfileID: lina.id)
            #expect(try main.dump() == mainBefore)
            #expect(try main.files() == mainFiles)
            let restoredLina = try AppDatabase.open(layout: linaLayout)
            #expect(try Self.dump(restoredLina) == linaBefore)
            try restoredLina.close()
            #expect(try String(contentsOf: linaLayout.libraryDirectory.appendingPathComponent("Lina.musicxml"), encoding: .utf8) == "<score/>")
            #expect(try String(contentsOf: linaLayout.recordingsDirectory.appendingPathComponent("a.m4a"), encoding: .utf8) == "recording")
            #expect(try String(contentsOf: linaLayout.rootDirectory.appendingPathComponent(ProfileStore.avatarFileName), encoding: .utf8) == "lina-image")
            #expect(try String(contentsOf: root.rootDirectory.appendingPathComponent(ProfileStore.mainAvatarFileName), encoding: .utf8) == "main-image")
            let restoredList = try #require(try store.load())
            #expect(restoredList.profile(lina.id)?.name == "Lina")
            #expect(restoredList.profile(local.id)?.name == "New", "profiles that exist only here stay")
            #expect(restoredList.selectedID == lina.id)
            #expect(report.profiles == restoredList)
            #expect(report.preferences == preferences)

            // The current state was secured beforehand: all profiles as ZIP and the profile list “wrong”.
            let copy = try #require(report.safetyCopy)
            #expect(ProfileMaintenance.safetyCopies(in: root).map(\.standardizedFileURL) == [copy.standardizedFileURL])
            let before = try main.service.inspect(copy.appendingPathComponent(BackupService.safetyCopyArchiveName))
            #expect(before.manifest.isFullBackup)
            #expect(before.manifest.profiles == [], "Lina's folder was already gone before restoring")
            let previousList = try ProfileStore.decoder.decode(
                ProfileList.self, from: Data(contentsOf: copy.appendingPathComponent(BackupService.previousProfileListName)))
            // (Comparison without attachment time: JSON saves it in seconds.)
            #expect(previousList.profiles.map(\.id) == changed.profiles.map(\.id))
            #expect(previousList.profiles.map(\.name) == ["Jürgen", "Wrong", "New"])
            #expect(try main.stagingDirectories().isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: linaLayout.rootDirectory.path)
                .allSatisfy { !$0.hasPrefix(BackupService.stagingPrefix) })
            #expect(!FileManager.default.fileExists(atPath: linaLayout.rootDirectory.appendingPathComponent("Calibration").path))

            // An old backup without profiles is not a backup for all profiles.
            let old = dir.appendingPathComponent("alt.zip")
            try main.service.createBackup(of: main.db, to: old)
            #expect(try main.service.inspect(old).manifest.isFullBackup == false)
            #expect(throws: BackupError.self) {
                try main.service.restoreFull(from: old, mainDatabase: main.db)
            }
            try main.db.close()
        }
    }

    @Test("An unreadable database of another profile doesn't prevent the backup of the others")
    func unreadableProfileIsSkipped() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let main = try BackupTests.Store.open(dir.appendingPathComponent("Data", isDirectory: true))
            let store = ProfileStore(rootLayout: main.layout)
            let id = UUID().uuidString
            try Self.write("not SQLite", to: store.layout(for: id).databaseURL)
            let archive = dir.appendingPathComponent("everything.zip")
            let manifest = try main.service.createFullBackup(mainDatabase: main.db, to: archive)
            #expect(manifest.profiles == [])
            #expect(manifest.skippedProfiles == [id])
            #expect(try main.service.inspect(archive).manifest.skippedProfiles == [id])
            try main.db.close()
        }
    }

    @Test("Profile list after restoring: profiles that exist only here stay, with the same name as “Lina (2)”")
    func mergedProfileListKeepsLocalProfiles() throws {
        let date = try TestSupport.date(2026, 11, 1)
        var archived = ProfileList.standard(mainName: "Jürgen", createdAt: date)
        let lina = try archived.add(name: "Lina", now: date)
        var local = archived
        try local.rename(lina.id, to: "Lina alt")
        let otherLina = try local.add(name: "lina", now: date)  // // Different profile, same name as in the backup
        let max = try local.add(name: "Max", now: date)

        let merged = try BackupService.mergedProfileList(archived: archived, local: local, currentProfileID: max.id)
        #expect(merged.profiles.map(\.id) == [ProfileList.mainID, lina.id, otherLina.id, max.id])
        #expect(merged.profiles.map(\.name) == ["Jürgen", "Lina", "lina (2)", "Max"])
        #expect(merged.selectedID == max.id)
        #expect(merged.profile(otherLina.id)?.avatar == otherLina.avatar)

        // Not restored: The entry here applies; if the profile did not exist here, it is omitted.
        var withNew = archived
        let onlyArchived = try withNew.add(name: "New", now: date)
        let partial = try BackupService.mergedProfileList(archived: withNew, local: local,
                                                          notRestored: [lina.id, onlyArchived.id], currentProfileID: lina.id)
        #expect(partial.profile(lina.id)?.name == "Lina alt")
        #expect(partial.profile(onlyArchived.id) == nil)
        #expect(partial.selectedID == lina.id)

        // More than five together: errors with the names of the profiles that are only available here.
        var full = archived
        for name in ["A", "B", "C"] { try full.add(name: name, now: date) }
        #expect(throws: BackupError.tooManyProfiles(archived: 5, localOnly: ["lina", "Max"])) {
            try BackupService.mergedProfileList(archived: full, local: local, currentProfileID: ProfileList.mainID)
        }
        #expect(BackupService.uniqueName("Lina", in: merged) == "Lina (3)", "“lina (2)” is already taken")
        #expect(BackupService.uniqueName("Ole", in: merged) == "Ole")
    }

    @Test("If the profiles that exist only here no longer fit in the list, nothing is replaced")
    func restoreRefusesWhenProfilesWouldNotFit() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let main = try BackupTests.Store.open(dir.appendingPathComponent("Data", isDirectory: true))
            try await BackupTests.populate(main)
            let store = ProfileStore(rootLayout: main.layout)
            var list = ProfileList.standard(mainName: "Jürgen", createdAt: try TestSupport.date(2026, 11, 1))
            for name in ["A", "B", "C", "D"] { try list.add(name: name) }
            try store.save(list)
            let archive = dir.appendingPathComponent("everything.zip")
            try main.service.createFullBackup(mainDatabase: main.db, to: archive)

            var local = list
            try local.remove(local.profiles[4].id)
            let lina = try local.add(name: "Lina")
            try store.save(local)
            try await main.db.lessons.recordResult(lessonID: "s1.05", stars: 1, accuracy: 0.5, timing: 0.5,
                                                   at: try TestSupport.date(2026, 11, 29))
            let before = try main.dump()

            #expect(throws: BackupError.tooManyProfiles(archived: 5, localOnly: ["Lina"])) {
                try main.service.restoreFull(from: archive, mainDatabase: main.db)
            }
            #expect(try main.dump() == before)
            #expect(try store.load()?.profile(lina.id) != nil)
            #expect(ProfileMaintenance.safetyCopies(in: main.layout).isEmpty)
            try main.db.close()
        }
    }

    @Test("If another profile fails after the first, list and values still arrive – with a report in the error")
    func partialRestoreStillWritesListAndPreferences() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let main = try BackupTests.Store.open(dir.appendingPathComponent("Data", isDirectory: true))
            try await BackupTests.populate(main)
            let store = ProfileStore(rootLayout: main.layout)
            var list = ProfileList.standard(mainName: "Jürgen", createdAt: try TestSupport.date(2026, 11, 1))
            let lina = try list.add(name: "Lina")
            try store.save(list)
            let linaLayout = store.layout(for: lina.id)
            let linaDB = try AppDatabase.open(layout: linaLayout)
            try await linaDB.lessons.recordResult(lessonID: "s1.03", stars: 2, accuracy: 0.8, timing: 0.7,
                                                  at: try TestSupport.date(2026, 11, 3))
            try linaDB.close()
            let preferences = BackupPreferences(values: ["learning.lessonExtras": .data(Data([1]))])
            let archive = dir.appendingPathComponent("everything.zip")
            try main.service.createFullBackup(mainDatabase: main.db, preferences: preferences, to: archive)
            let mainBefore = try main.dump()

            // After that: new progress in the first profile, and Lina's database can no longer be opened.
            try await main.db.lessons.recordResult(lessonID: "s1.05", stars: 1, accuracy: 0.5, timing: 0.5,
                                                   at: try TestSupport.date(2026, 11, 29))
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: linaLayout.databaseURL.path + suffix) }
            try Self.write("not SQLite", to: linaLayout.databaseURL)
            var local = list
            try local.rename(lina.id, to: "Lina here")
            try store.save(local)

            let incomplete = try #require(throws: FullRestoreIncomplete.self) {
                try main.service.restoreFull(from: archive, mainDatabase: main.db, currentProfileID: lina.id)
            }
            #expect(try main.dump() == mainBefore, "the first profile has been replaced")
            #expect(incomplete.report.restoredProfileIDs == [ProfileList.mainID])
            #expect(incomplete.report.preferences == preferences)
            #expect(incomplete.problems.count == 1)
            #expect(incomplete.problems.first?.contains("Lina") == true)
            let written = try #require(try store.load())
            #expect(written.profile(lina.id)?.name == "Lina here", "the failed profile keeps its entry")
            #expect(written.selectedID == lina.id)
            #expect(incomplete.report.profiles == written)
            #expect(try String(contentsOf: linaLayout.databaseURL, encoding: .utf8) == "not SQLite")
            try main.db.close()
        }
    }

    @Test("Denied access to “Documents” is detected, also as an underlying error")
    func permissionDeniedIsRecognized() {
        #expect(DailyBackup.isPermissionDenied(CocoaError(.fileWriteNoPermission)))
        #expect(DailyBackup.isPermissionDenied(CocoaError(.fileReadNoPermission)))
        #expect(DailyBackup.isPermissionDenied(POSIXError(.EPERM)))
        #expect(DailyBackup.isPermissionDenied(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        #expect(DailyBackup.isPermissionDenied(CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.EPERM)])))
        #expect(!DailyBackup.isPermissionDenied(CocoaError(.fileWriteOutOfSpace)))
        #expect(!DailyBackup.isPermissionDenied(POSIXError(.ENOSPC)))
        #expect(DailyBackup.permissionHint.contains("Files & Folders → Pianostride → Documents"))
    }

    @Test("UserDefaults values: types are preserved, also via JSON")
    func preferenceValues() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000.125)
        let defaults: [String: Any] = ["b": true, "i": 3, "d": 1.5, "s": "Ode", "data": Data([7]), "date": date,
                                       "arr": ["a", "b"], "fremd": ["k": "v"]]
        let prefs = BackupPreferences(defaults: defaults, keys: ["b", "i", "d", "s", "data", "date", "arr", "fremd", "missing"])
        #expect(prefs.values == ["b": .bool(true), "i": .int(3), "d": .double(1.5), "s": .string("Ode"),
                                 "data": .data(Data([7])), "date": .date(date), "arr": .array([.string("a"), .string("b")])])
        let decoded = try BackupPreferences.decode(try prefs.encoded())
        #expect(decoded == prefs)
        #expect(decoded.values["b"]?.propertyList as? Bool == true)
        #expect(decoded.values["date"]?.propertyList as? Date == date)
    }

    @Test("Retention: the 7 newest stay, foreign files and recent helper files stay untouched")
    func retentionKeepsSevenAndIgnoresForeignFiles() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let folder = dir.appendingPathComponent(DailyBackup.folderName, isDirectory: true)
            let daily = DailyBackup(folder: folder)
            let calendar = TestSupport.calendar
            for day in 1...9 {
                try Self.write("alt \(day)", to: folder.appendingPathComponent(
                    // Days 5 and 6 come from the German version of the app: found, sorted and pruned by date like the others.
                    day == 5 || day == 6 ? "Tastenweg-Sicherung 2026-11-0\(day).zip"
                        : DailyBackup.fileName(for: try TestSupport.date(2026, 11, day), calendar: calendar)))
            }
            let foreign = ["notes.txt", "Tastenweg-Sicherung 2026-11-01 (Kopie).zip", "Tastenweg-Sicherung 2026-11-02.zip.alt"]
            for name in foreign { try Self.write("fremd", to: folder.appendingPathComponent(name)) }
            let now = try TestSupport.date(2026, 11, 10, 12)
            let stale = folder.appendingPathComponent(".unfertig-\(UUID().uuidString).zip")
            let fresh = folder.appendingPathComponent(".unfertig-\(UUID().uuidString).zip")
            try Self.write("half", to: stale)
            try Self.write("half", to: fresh)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: stale.path)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: fresh.path)

            let written = try daily.write(now: now, calendar: calendar) { url in try Self.write("new", to: url) }
            #expect(written.lastPathComponent == "Pianostride Backup 2026-11-10.zip")
            #expect(daily.backups().map(\.lastPathComponent) == (4...10).reversed().map {
                "\($0 == 5 || $0 == 6 ? "Tastenweg-Sicherung" : "Pianostride Backup") 2026-11-\(String(format: "%02d", $0)).zip"
            })
            for name in foreign { #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)) }
            #expect(!FileManager.default.fileExists(atPath: stale.path))
            #expect(FileManager.default.fileExists(atPath: fresh.path))

            // The second backup replaces the first on the same day.
            try daily.write(now: now.addingTimeInterval(8 * 3600), calendar: calendar) { url in try Self.write("newer", to: url) }
            #expect(daily.backups().count == DailyBackup.keep)
            #expect(try String(contentsOf: written, encoding: .utf8) == "newer")

            // If the writing fails, neither the help file nor the backup will be left behind.
            struct Aborted: Error {}
            let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            #expect(throws: Aborted.self) {
                try daily.write(now: try TestSupport.date(2026, 11, 11, 12), calendar: calendar) { url in
                    try Self.write("half", to: url)
                    throw Aborted()
                }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
        }
    }

    @Test("20-hour rule")
    func twentyHourRule() async throws {
        let now = try TestSupport.date(2026, 11, 28, 22)
        #expect(DailyBackup.isDue(lastBackup: nil, now: now))
        #expect(!DailyBackup.isDue(lastBackup: now.addingTimeInterval(-(20 * 3600 - 60)), now: now))
        #expect(DailyBackup.isDue(lastBackup: now.addingTimeInterval(-20 * 3600), now: now))
        #expect(DailyBackup.isDue(lastBackup: now.addingTimeInterval(3600), now: now), "The clock had been set ahead")

        try await TestSupport.withTemporaryDirectory { dir in
            let daily = DailyBackup(folder: dir.appendingPathComponent(DailyBackup.folderName, isDirectory: true))
            #expect(daily.isDue(now: now))
            try daily.write(now: now, calendar: TestSupport.calendar) { url in try Self.write("zip", to: url) }
            #expect(!daily.isDue(now: now.addingTimeInterval(19 * 3600)))
            #expect(daily.isDue(now: now.addingTimeInterval(20 * 3600)))
        }
    }

    @Test("Folder in the real home folder under Documents")
    func standardFolder() {
        let folder = DailyBackup.standardFolder(home: URL(fileURLWithPath: "/Users/test", isDirectory: true))
        #expect(folder.path == "/Users/test/Documents/.Tastenweg.nosync")
        #expect(DailyBackup.fileName(for: Date(timeIntervalSince1970: 0), calendar: TestSupport.calendar)
            == "Pianostride Backup 1970-01-01.zip")
    }
}
