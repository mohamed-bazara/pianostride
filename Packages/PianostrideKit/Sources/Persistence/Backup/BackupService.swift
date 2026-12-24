import Foundation
import GRDB

/// Backup and restore all user data as a ZIP file.
///
/// Archive layout:
/// ```
/// manifest.json        format, schema and app version, date
/// tastenweg.sqlite     consistent snapshot of the database
/// Library/…            imported scores
/// Recordings/…         recordings
/// Calibration/…        sound templates of the calibration
/// ```
///
/// **Backup:** The database is copied with SQLite's online backup (`backup(to:)`) instead of copying the file
/// directly: In WAL mode, a portion of the data is stored in `-wal`, and writing continues during a
/// transaction—a file copy would be inconsistent. The archive is created in a temporary folder and is only
/// fully moved to the destination afterward; an older backup with the same name remains untouched until then.
/// (No writing alongside the destination: In the sandbox, the Backup dialog grants access only to the
/// selected file, not to its folder.)
///
/// **Restore** in two phases:
/// 1. *Check* (does nothing): Read the manifest and check versions, check space, unpack into a work folder
///    (CRC of each file), open the unpacked database, run `integrity_check`, migrations *on the copy*,
///    `foreign_key_check`, check tables and file paths.
/// 2. *Replace*: Swap folders using `rename` (atomically for each folder, because the working directory is in
///    the data directory and therefore on the same volume), then copy the database content via online backup
///    into the *open* database. Why not replace the SQLite file? The app maintains a `DatabasePool` with open
///    connections, `-wal` and `-shm` files; swapping files within this pool damages the database. The online
///    backup replaces the content in a transaction—if it fails, the old database remains, and the folders are
///    swapped back.
///
/// A log (marking files in the work folder) also makes a crash in the middle of a transaction repairable:
/// `recoverInterruptedRestore()` restores the old state on the next startup or only restores after a complete
/// transaction. How does it detect after a crash whether the database has already been replaced? File marks
/// alone are not enough — there is a window between the end of the online backup and writing `COMMITTED`.
/// Therefore, the committed copy inserts a random token into `PRAGMA user_version` (not used by GRDB, part of
/// the copied database copy): If the token is in the app database, the restoration is complete; otherwise, it
/// is rolled back. This way, the database itself serves as the commit entry.
///
/// Archives that the user has unpacked in the finder and compressed again as a *folder* contain everything
/// one level deeper ("backup/manifest.json"); these are also recognized (see `archiveRoot`).
///
/// All methods are **synchronous and blocking** (file I/O, potentially hundreds of MB). The app target calls
/// them in a background task (`Task.detached(priority: .userInitiated)`). Restorations must not run
/// simultaneously; after a restoration, the app reloads its state (observations are notified, but app model
/// caches are not).
public struct BackupService: Sendable {
    public let layout: StorageLayout
    public let appVersion: String
    /// Location for the archive that is created when backing up.
    public let temporaryDirectory: URL

    static let stagingPrefix = ".restore-"
    static let swappingMarker = "SWAPPING"
    static let committedMarker = "COMMITTED"
    /// Contains the `user_version` token of the stored database (see above).
    static let tokenFile = "TOKEN"

    public init(layout: StorageLayout, appVersion: String = BackupService.bundleAppVersion,
                temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.layout = layout
        self.appVersion = appVersion
        self.temporaryDirectory = temporaryDirectory
    }

    /// Version from the app bundle (not available in `swift test`).
    public static var bundleAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0-dev"
    }

    /// Suggested file name in the Backup dialog, for example, “Pianostride backup 2026-10-22 18-30.zip” (no
    /// colon: displayed as an underscore in the Finder).
    public static func suggestedFileName(for date: Date = Date(), calendar: Calendar = .pianostride()) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let stamp = String(format: "%04d-%02d-%02d %02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                           c.hour ?? 0, c.minute ?? 0)
        return "Pianostride Backup \(stamp).zip"
    }

    // MARK: - Back up

    /// Write a complete backup after `destination` (will be replaced if present).
    @discardableResult
    public func createBackup(of database: AppDatabase, to destination: URL, now: Date = Date()) throws -> BackupManifest {
        let fm = FileManager.default
        let work = temporaryDirectory.appendingPathComponent("tastenweg-backup-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            throw BackupError.backupFailed("Working folder: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: work) }

        do {
            let snapshotURL = work.appendingPathComponent(StorageLayout.databaseFileName)
            let migrations = try Self.snapshot(database, to: snapshotURL)
            let manifest = BackupManifest(appVersion: appVersion, schemaVersion: AppDatabase.schemaVersion,
                                          migrations: migrations, createdAt: now)

            let archiveURL = work.appendingPathComponent("backup.zip")
            let writer = try ZipWriter(creatingFileAt: archiveURL)
            try writer.addFile(at: BackupManifest.fileName, data: try manifest.encoded(), modificationDate: now)
            try writer.addFile(at: StorageLayout.databaseFileName, contentsOf: snapshotURL, modificationDate: now)
            for name in StorageLayout.dataDirectoryNames {
                let directory = layout.rootDirectory.appendingPathComponent(name, isDirectory: true)
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    try writer.addDirectoryTree(directory, as: name)
                } else {
                    try writer.addDirectory(at: name, modificationDate: now)
                }
            }
            try writer.finish()

            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: archiveURL, to: destination)
            return manifest
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.backupFailed(error.localizedDescription)
        }
    }

    /// Consistent copy of the database as a standalone file (without `-wal`). Provides the applied
    /// migrations.
    static func snapshot(_ database: AppDatabase, to url: URL) throws -> [String] {
        try snapshot(database.writer, to: url)
    }

    /// As above, for any connection (e.g., the briefly opened database of another profile).
    static func snapshot(_ source: some DatabaseReader, to url: URL) throws -> [String] {
        let snapshot = try DatabaseQueue(path: url.path)
        try source.backup(to: snapshot)
        // Otherwise, the copy will take over the WAL license plate of the source; the file in the archive
        // should be complete without accompanying files.
        try snapshot.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA journal_mode = DELETE") }
        let migrations = try snapshot.read { db in try AppDatabase.migrator.appliedMigrations(db) }
        try snapshot.close()
        return migrations
    }

    // MARK: - Check

    /// Read the manifest and scope of a backup, without changing anything.
    public func inspect(_ archive: URL) throws -> BackupSummary {
        let reader = try ZipReader(url: archive)
        let root = try Self.archiveRoot(reader)
        let manifest = try Self.readManifest(reader, root: root)
        var included = Self.includedEntries(reader, root: root)
        for id in manifest.profiles ?? [] {
            included += Self.includedEntries(reader, root: root + Self.profilePrefix(id))
        }
        let files = included.filter { !$0.entry.isDirectory && Self.isDataEntry($0.path) }
        return BackupSummary(manifest: manifest, fileCount: files.count,
                             totalBytes: Int64(clamping: included.reduce(UInt64(0)) { $0 + $1.entry.uncompressedSize }))
    }

    /// Prefix under which the backup is located in the archive: "" (normal) or "<folder>/", if exactly one
    /// `manifest.json` is located one level deeper. Ambiguous archives (multiple candidates) are rejected
    /// instead of failing.
    static func archiveRoot(_ reader: ZipReader) throws -> String {
        if let entry = reader.entry(at: BackupManifest.fileName), !entry.isDirectory { return "" }
        let suffix = "/" + BackupManifest.fileName
        let candidates = reader.entries
            .filter { !$0.isDirectory && $0.path.hasSuffix(suffix) && !$0.path.hasPrefix("__MACOSX/") }
            .map { String($0.path.dropLast(BackupManifest.fileName.count)) }
            .filter { !$0.dropLast().contains("/") }
        guard candidates.count == 1, let root = candidates.first else { throw BackupError.manifestMissing }
        return root
    }

    static func readManifest(_ reader: ZipReader, root: String) throws -> BackupManifest {
        guard let entry = reader.entry(at: root + BackupManifest.fileName), !entry.isDirectory else {
            throw BackupError.manifestMissing
        }
        let manifest = try BackupManifest.decode(try reader.contents(of: entry, maximumSize: 1 << 20))
        try manifest.validate()
        return manifest
    }

    /// Entries that belong to the backup (database and user folders), with paths relative to the archive
    /// root. Everything else (e.g., `__MACOSX/` from the Finder, foreign files) will be ignored.
    static func includedEntries(_ reader: ZipReader, root: String) -> [(entry: ZipEntry, path: String)] {
        reader.entries.compactMap { entry in
            guard entry.path.hasPrefix(root) else { return nil }
            let path = String(entry.path.dropFirst(root.count))
            guard path == StorageLayout.databaseFileName || isDataEntry(path) else { return nil }
            return (entry, path)
        }
    }

    /// Does the archive path belong to one of the user folders?
    static func isDataEntry(_ path: String) -> Bool {
        StorageLayout.dataDirectoryNames.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    // MARK: - Restore

    /// Replaces database content and user folders with the backup.
    ///
    /// - Parameter database: the app's *open* database (at `layout.databaseURL`).
    /// - Throws: `ZipError`/`BackupError` from the testing phase — then nothing has changed;
    ///   `BackupError.restoreFailed` if the replacement failed and was rolled back;
    ///   `BackupError.rollbackFailed` only if the rollback also failed (the working directory remains for
    ///   `recoverInterruptedRestore()`).
    @discardableResult
    public func restore(from archive: URL, into database: AppDatabase) throws -> RestoreReport {
        try requireDatabase(database)
        try recoverInterruptedRestore()
        try layout.createDirectories()

        // Phase 1: check — does nothing outside of the workflow.
        let reader = try ZipReader(url: archive)
        let root = try Self.archiveRoot(reader)
        let manifest = try Self.readManifest(reader, root: root)
        let included = try Self.requireDatabaseEntry(reader, root: root)
        // Unpacked files plus the database size again: The online backup initially writes the new content
        // into the WAL of the app database.
        try checkFreeSpace(needed: Self.neededSpace(included))

        let staged = try stage(reader, entries: included, directoryNames: StorageLayout.dataDirectoryNames)
        defer { staged.discard() }
        // Phase 2: replace.
        try commit(staged, into: database)
        return RestoreReport(manifest: manifest, restoredFileCount: staged.fileCount)
    }

    /// Does the database belong to this data folder? The database and folder are replaced together; if it
    /// belongs to another (or is only stored in memory), the file paths and files did not match after that.
    func requireDatabase(_ database: AppDatabase) throws {
        let resolve = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        guard resolve(database.writer.path) == resolve(layout.databaseURL.path) else {
            throw BackupError.restoreFailed("The database doesn't belong to this data folder")
        }
    }

    /// The entries under `root` (database and user folders); throws an error if the database is missing.
    static func requireDatabaseEntry(_ reader: ZipReader, root: String) throws -> [(entry: ZipEntry, path: String)] {
        guard let entry = reader.entry(at: root + StorageLayout.databaseFileName), !entry.isDirectory else {
            throw BackupError.databaseMissing
        }
        return includedEntries(reader, root: root)
    }

    /// Space requirement: unpacked files plus the database again (online backup only writes to WAL).
    static func neededSpace(_ included: [(entry: ZipEntry, path: String)]) -> UInt64 {
        included.reduce(UInt64(0)) { total, item in
            total + item.entry.uncompressedSize * (item.path == StorageLayout.databaseFileName ? 2 : 1)
        }
    }

    /// Unpacked and inspected, nothing yet replaced (`stage`); `discard()` clears the work folder, unless a
    /// failed rewind still needs it.
    final class StagedRestore {
        let staging: URL
        let content: URL
        let database: DatabaseQueue
        let directoryNames: [String]
        let fileCount: Int
        var keepStaging = false

        init(staging: URL, content: URL, database: DatabaseQueue, directoryNames: [String], fileCount: Int) {
            self.staging = staging
            self.content = content
            self.database = database
            self.directoryNames = directoryNames
            self.fileCount = fileCount
        }

        func discard() {
            try? database.close()
            if !keepStaging { try? FileManager.default.removeItem(at: staging) }
        }
    }

    /// Phase 1 for a data folder: unpack (only `directoryNames` and the database) and check and migrate the
    /// database. Does not change anything outside the new working folder.
    func stage(_ reader: ZipReader, entries: [(entry: ZipEntry, path: String)],
               directoryNames: [String]) throws -> StagedRestore {
        let fm = FileManager.default
        let staging = layout.rootDirectory.appendingPathComponent(Self.stagingPrefix + UUID().uuidString,
                                                                  isDirectory: true)
        let content = staging.appendingPathComponent("content", isDirectory: true)
        let isWanted = { (path: String) in directoryNames.contains { path == $0 || path.hasPrefix($0 + "/") } }
        let wanted = entries.filter { $0.path == StorageLayout.databaseFileName || isWanted($0.path) }
        do {
            try fm.createDirectory(at: content, withIntermediateDirectories: true)
            for (entry, path) in wanted {
                // Paths were checked when opening the archive (no "..", nothing absolute).
                try reader.extract(entry, to: content.appendingPathComponent(path, isDirectory: entry.isDirectory))
            }
            for name in directoryNames {
                try fm.createDirectory(at: content.appendingPathComponent(name, isDirectory: true),
                                       withIntermediateDirectories: true)
            }
        } catch let error as ZipError {
            try? fm.removeItem(at: staging)
            throw error
        } catch {
            try? fm.removeItem(at: staging)
            throw BackupError.restoreFailed("Unpacking: \(error.localizedDescription)")
        }
        do {
            let queue = try Self.openAndValidate(content.appendingPathComponent(StorageLayout.databaseFileName))
            let files = wanted.filter { !$0.entry.isDirectory && isWanted($0.path) }.count
            return StagedRestore(staging: staging, content: content, database: queue, directoryNames: directoryNames,
                                 fileCount: files)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Phase 2 for a data folder: Swap the folders, then copy the contents via online backup into the *open*
    /// database. If anything fails, the folders are swapped back (see type comment).
    func commit(_ staged: StagedRestore, into database: AppDatabase) throws {
        let staging = staged.staging
        do {
            let token = Int32.random(in: 1...Int32.max)
            try staged.database.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA user_version = \(token)") }
            try Data(String(token).utf8).write(to: staging.appendingPathComponent(Self.tokenFile))
            try Data().write(to: staging.appendingPathComponent(Self.swappingMarker))
            try swapDirectories(staging: staging, content: staged.content, names: staged.directoryNames)
            try staged.database.backup(to: database.writer)
            try Data().write(to: staging.appendingPathComponent(Self.committedMarker))
        } catch {
            do {
                try rollBack(staging: staging)
            } catch let rollbackError {
                staged.keepStaging = true
                throw BackupError.rollbackFailed("\(error.localizedDescription); \(rollbackError.localizedDescription)")
            }
            throw BackupError.restoreFailed(error.localizedDescription)
        }
        // The online backup passes through GRDB; observations (SwiftUI) will only learn about the change from
        // this notification.
        try? database.writer.write { db in try db.notifyChanges(in: DatabaseRegion.fullDatabase) }
    }

    /// Opens the unpacked database, checks it, and migrates it to the current schema.
    static func openAndValidate(_ url: URL) throws -> DatabaseQueue {
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(path: url.path, configuration: AppDatabase.makeConfiguration())
        } catch {
            throw BackupError.invalidDatabase(Self.describe(error))
        }
        do {
            let (integrity, applied) = try queue.read { db in
                (try String.fetchAll(db, sql: "PRAGMA integrity_check"), try AppDatabase.migrator.appliedIdentifiers(db))
            }
            guard integrity == ["ok"] else {
                throw BackupError.invalidDatabase("Integrity check: \(integrity.prefix(3).joined(separator: "; "))")
            }
            guard applied.contains("v1") else {
                throw BackupError.invalidDatabase("not a Pianostride database")
            }
            if try queue.read({ db in try AppDatabase.migrator.hasBeenSuperseded(db) }) {
                let unknown = applied.subtracting(AppDatabase.migrationIdentifiers).count
                throw BackupError.newerSchema(backup: AppDatabase.schemaVersion + unknown,
                                              supported: AppDatabase.schemaVersion)
            }
            try AppDatabase.migrator.migrate(queue)
            try queue.read { db in
                for table in TableName.all where try !db.tableExists(table) {
                    throw BackupError.invalidDatabase("Table “\(table)” is missing")
                }
                let violations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
                guard violations.isEmpty else {
                    throw BackupError.invalidDatabase("\(violations.count) orphaned references")
                }
                try validateStoredPaths(db)
            }
            return queue
        } catch {
            try? queue.close()
            if let error = error as? BackupError { throw error }
            throw BackupError.invalidDatabase(Self.describe(error))
        }
    }

    /// File paths in the database must remain relative (see `StorageLayout`): A manipulated backup should not
    /// show the app any foreign files.
    static func validateStoredPaths(_ db: Database) throws {
        let queries = [
            "SELECT filePath FROM \(TableName.libraryItem)",
            "SELECT filePath FROM \(TableName.recording)",
            "SELECT templatesPath FROM \(TableName.calibrationProfile) WHERE templatesPath IS NOT NULL",
        ]
        for sql in queries {
            for path in try String.fetchAll(db, sql: sql) {
                do {
                    try StorageLayout.validateRelativePath(path)
                } catch {
                    throw BackupError.invalidDatabase("illegal file path “\(path)”")
                }
            }
        }
    }

    // MARK: - Change folder / Journal

    private func swapDirectories(staging: URL, content: URL, names: [String]) throws {
        let fm = FileManager.default
        let rollback = staging.appendingPathComponent("rollback", isDirectory: true)
        try fm.createDirectory(at: rollback, withIntermediateDirectories: true)
        for name in names {
            let current = layout.rootDirectory.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: current.path) {
                try fm.moveItem(at: current, to: rollback.appendingPathComponent(name, isDirectory: true))
            }
            try fm.moveItem(at: content.appendingPathComponent(name, isDirectory: true), to: current)
        }
    }

    /// Restore the old folders from `rollback/`. Idempotent: Works just like after a crash after an error in
    /// the middle of the swap.
    private func rollBack(staging: URL) throws {
        let fm = FileManager.default
        let rollback = staging.appendingPathComponent("rollback", isDirectory: true)
        let discard = staging.appendingPathComponent("discard", isDirectory: true)
        for name in StorageLayout.dataDirectoryNames {
            let saved = rollback.appendingPathComponent(name, isDirectory: true)
            guard fm.fileExists(atPath: saved.path) else { continue }
            let current = layout.rootDirectory.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: current.path) {
                try fm.createDirectory(at: discard, withIntermediateDirectories: true)
                try fm.moveItem(at: current, to: discard.appendingPathComponent(name, isDirectory: true))
            }
            try fm.moveItem(at: saved, to: current)
        }
    }

    /// Restores a restoration interrupted by a crash and cleans up old work folders. Launch when the app
    /// starts, *before* accessing user folders; `restore` launches it itself.
    ///
    /// - Without the `SWAPPING` label, only unpacking was done → delete the work folder.
    /// - With `COMMITTED` everything is done → just clean up.
    /// - If the app database contains the recovery token, the online backup (the last step) has already been
    ///   done → done, just clean up.
    /// - Otherwise, the folder exchange or the backup would fail: The database remains unchanged (online
    ///   backup is transactional), so retrieve the old folders.
    public func recoverInterruptedRestore() throws {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: layout.rootDirectory, includingPropertiesForKeys: nil)
        else { return }
        for staging in children where staging.lastPathComponent.hasPrefix(Self.stagingPrefix) {
            let swapping = fm.fileExists(atPath: staging.appendingPathComponent(Self.swappingMarker).path)
            let committed = fm.fileExists(atPath: staging.appendingPathComponent(Self.committedMarker).path)
            if swapping && !committed && !databaseCarriesToken(of: staging) {
                do {
                    try rollBack(staging: staging)
                } catch {
                    throw BackupError.rollbackFailed(error.localizedDescription)
                }
            }
            try? fm.removeItem(at: staging)
        }
    }

    /// Is the token from `staging/TOKEN` present in the `user_version` of the app database? For this, open a
    /// separate, short-lived connection (also works without issues next to an open `DatabasePool`). If in
    /// doubt, use `false` ⇒ roll back.
    func databaseCarriesToken(of staging: URL) -> Bool {
        guard let text = try? String(contentsOf: staging.appendingPathComponent(Self.tokenFile), encoding: .utf8),
              let token = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              FileManager.default.fileExists(atPath: layout.databaseURL.path),
              let queue = try? DatabaseQueue(path: layout.databaseURL.path) else { return false }
        defer { try? queue.close() }
        let version = try? queue.read { db in try Int32.fetchOne(db, sql: "PRAGMA user_version") }
        return version == token
    }

    func checkFreeSpace(needed: UInt64) throws {
        guard let values = try? layout.rootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else { return }
        let neededBytes = Int64(clamping: needed)
        if neededBytes > available {
            throw BackupError.insufficientSpace(needed: neededBytes, available: available)
        }
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? DatabaseError { return error.message ?? error.description }
        return error.localizedDescription
    }
}
