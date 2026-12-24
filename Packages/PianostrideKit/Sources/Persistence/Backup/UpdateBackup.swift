import Foundation

/// Secures the data before a newly installed app version opens it for the first time.
///
/// Why? An update must never endanger learning progress. The database changes only through named, additive migrations
/// (`AppDatabase.makeConfiguration`: no `eraseDatabaseOnSchemaChange`), but an error in a future migration or
/// a program error should be reversible.
///
/// It is backed up *before* opening – that is, before any migration of the new version – as a simple copy of
/// the closed database (`tastenweg.sqlite` with `-wal`/`-shm`) as well as the folders `Calibration` (sound
/// templates) and `Library` (imported sheet music). `Recordings` is excluded for space reasons. Since
/// profiles exist, `profiles.json`, `avatar-main.png`, and `Profile/` are added (each profile contains
/// everything except `Recordings` in that folder, for the same reason). The latest `keep` backups are
/// retained, older ones are deleted – only folders whose name follows the pattern of the backups; everything
/// else in that folder remains untouched.
///
/// The same mechanism (`makeBackup`) backs up a profile before it is reset or deleted (`ProfileMaintenance`)
/// – but into its own folder with its own number: each type only cleans up its own folder, otherwise ten
/// resets would overwrite all backups before updates (or ten updates would be the only copy of a deleted
/// profile).
public enum UpdateBackup {
    /// Subdirectories of `StorageLayout.rootDirectory` (not part of the ZIP backup).
    public static let directoryName = "Sicherungen vor Updates"
    /// Ten instead of five: Each newly installed version occupies a place; the backup before an
    /// update should still be there after several intermediate versions.
    public static let keep = 10
    static let copiedDirectories = [StorageLayout.calibrationDirectoryName, StorageLayout.libraryDirectoryName]
    /// Files next to the database that are backed up (profile list, image of the first profile).
    static let copiedFiles = [ProfileStore.fileName, ProfileStore.mainAvatarFileName]
    static let databaseSuffixes = ["", "-wal", "-shm"]

    /// Ensures that `build` differs from `lastBuild` (even on the first run with this function, `lastBuild ==
    /// nil`) and that there is already a database.
    /// - Returns: the new backup folder, otherwise none.
    @discardableResult
    public static func backupIfNewBuild(layout: StorageLayout, build: String, lastBuild: String?, now: Date = Date(),
                                        fileManager fm: FileManager = .default) throws -> URL? {
        guard build != lastBuild, fm.fileExists(atPath: layout.databaseURL.path) else { return nil }
        let note = "Backup made before the first launch of a new app version.\nBefore: \(lastBuild ?? "unknown")\nNew: \(build)\n"
        return try makeBackup(in: layout, note: note, now: now, fileManager: fm) { target in
            try copyDatabaseFiles(of: layout, to: target, fileManager: fm)
            for name in copiedDirectories {
                try copyIfPresent(layout.rootDirectory.appendingPathComponent(name, isDirectory: true),
                                  to: target.appendingPathComponent(name, isDirectory: true), fileManager: fm)
            }
            for name in copiedFiles {
                try copyIfPresent(layout.rootDirectory.appendingPathComponent(name),
                                  to: target.appendingPathComponent(name), fileManager: fm)
            }
            try copyProfiles(of: layout, to: target, fileManager: fm)
        }
    }

    /// Create a new backup folder in `directoryName` (default: `Sicherungen vor Updates`), fill it with
    /// `fill`, write `note` as READ ME, and delete old backups from *this* folder (`keep`).
    ///
    /// If `fill` fails, the folder is deleted again: a half backup is worse than none - it looked complete.
    static func makeBackup(in layout: StorageLayout, directoryName: String = UpdateBackup.directoryName,
                           keep: Int = UpdateBackup.keep, note: String, now: Date, fileManager fm: FileManager,
                           fill: (URL) throws -> Void) throws -> URL {
        let root = layout.rootDirectory.appendingPathComponent(directoryName, isDirectory: true)
        var target = root.appendingPathComponent(folderName(for: now), isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = root.appendingPathComponent("\(folderName(for: now)) (\(n))", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        do {
            try fill(target)
            try note.write(to: target.appendingPathComponent("LIESMICH.txt"), atomically: true, encoding: .utf8)
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
        prune(root, keeping: target, keep: keep, fileManager: fm)
        return target
    }

    /// Copies the *closed* database with `-wal`/`-shm` (an opened backed-up `BackupService.snapshot`).
    static func copyDatabaseFiles(of layout: StorageLayout, to target: URL, fileManager fm: FileManager) throws {
        for suffix in databaseSuffixes {
            try copyIfPresent(URL(fileURLWithPath: layout.databaseURL.path + suffix),
                              to: target.appendingPathComponent(StorageLayout.databaseFileName + suffix), fileManager: fm)
        }
    }

    static func copyIfPresent(_ source: URL, to destination: URL, fileManager fm: FileManager) throws {
        guard fm.fileExists(atPath: source.path) else { return }
        try fm.copyItem(at: source, to: destination)
    }

    /// `Profile/<UUID>/` for each profile without `Recordings` and without the folder for an ongoing
    /// recovery.
    static func copyProfiles(of layout: StorageLayout, to target: URL, fileManager fm: FileManager) throws {
        let profiles = layout.rootDirectory.appendingPathComponent(ProfileStore.profilesDirectoryName, isDirectory: true)
        let ids = (try? fm.contentsOfDirectory(atPath: profiles.path)) ?? []
        for id in ids.sorted() where ProfileList.isValidID(id) && id != ProfileList.mainID {
            let source = profiles.appendingPathComponent(id, isDirectory: true)
            let destination = target.appendingPathComponent(ProfileStore.profilesDirectoryName, isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for name in (try fm.contentsOfDirectory(atPath: source.path)).sorted()
            where name != StorageLayout.recordingsDirectoryName && !name.hasPrefix(BackupService.stagingPrefix) {
                try fm.copyItem(at: source.appendingPathComponent(name), to: destination.appendingPathComponent(name))
            }
        }
    }

    /// Backup folder in `directoryName` (default: `Sicherungen vor Updates`), newest first.
    public static func backups(in layout: StorageLayout, directoryName: String = UpdateBackup.directoryName,
                               fileManager fm: FileManager = .default) -> [URL] {
        let root = layout.rootDirectory.appendingPathComponent(directoryName, isDirectory: true)
        return sortedBackups(in: root, fileManager: fm)
    }

    /// Only folders that have created this function: "2026-11-20 18-30-05", optionally with "(2)".
    static func isBackupName(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2}( \(\d+\))?$"#, options: .regularExpression) != nil
    }

    static func sortedBackups(in root: URL, fileManager fm: FileManager) -> [URL] {
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        // Folder names start with date and time: The order of the names is chronological.
        return names.filter(isBackupName).sorted(by: >).map { root.appendingPathComponent($0, isDirectory: true) }
    }

    /// Delete the oldest backups in `root` beyond `keep` – never the newly created ones (`keeping`), even if
    /// the clock has been reset and their name is therefore not the latest. Only this one folder.
    static func prune(_ root: URL, keeping current: URL? = nil, keep: Int = UpdateBackup.keep, fileManager fm: FileManager) {
        let current = current?.standardizedFileURL.path
        let old = sortedBackups(in: root, fileManager: fm).filter { $0.standardizedFileURL.path != current }
        for folder in old.dropFirst(keep - (current == nil ? 0 : 1)) { try? fm.removeItem(at: folder) }
    }

    /// "2026-11-20 18-30-05" (no colon: displayed as a dash in the finder).
    static func folderName(for date: Date) -> String {
        let c = Calendar.pianostride().dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02d %02d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// Identification of the current app version: size and change time of the program file. The version
    /// number in the bundle does not change between test versions, but the program file does change with each
    /// build.
    public static func currentBuildSignature(bundle: Bundle = .main, fileManager fm: FileManager = .default) -> String? {
        guard let url = bundle.executableURL, let attributes = try? fm.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, let date = attributes[.modificationDate] as? Date else { return nil }
        return "\(size.intValue)-\(Int(date.timeIntervalSince1970))"
    }
}
