import Foundation
import GRDB

/// Reset or delete profile - always after making a safety copy.
///
/// Why a copy, even though the user confirmed? A click on the wrong name would otherwise delete weeks of
/// learning progress. The copy ends up in “safety copy” (same mechanism as `UpdateBackup`, own reason in
/// LIESMICH) and can be retrieved as described there (docs/RESTORE.md).
public enum ProfileMaintenance {
    /// Subfolder of `StorageLayout.rootDirectory`, next to "Backups before updates". Why separate? Both types
    /// are sorted by number; in a single folder, ten resets would overwrite every backup before an update—and
    /// ten updates would overwrite the only copy of a deleted profile, including recordings.
    public static let safetyCopyDirectoryName = "Sicherheitskopien"
    /// Twenty: Resetting and deleting are rare, deliberate steps; a copy should still be there even after
    /// many more have been made. Updates do not count here.
    public static let safetyCopyKeep = 20

    /// Safety copies, newest first.
    public static func safetyCopies(in layout: StorageLayout, fileManager fm: FileManager = .default) -> [URL] {
        UpdateBackup.backups(in: layout, directoryName: safetyCopyDirectoryName, fileManager: fm)
    }

    /// Safeguards the database, `Library/`, and profile picture of a profile, with `Recordings/`, if the
    /// profile is deleted afterwards (`includeRecordings`) - otherwise the recordings will remain.
    ///
    /// - Parameter database: the *open* database of the profile (copy via the SQLite backup API, consistent
    ///   even while the app uses it); nil if it is closed (then file copy).
    /// - Parameter reason: "before resetting "Anna"" - is in the LIESMICH.
    @discardableResult
    public static func backupBeforeChange(of profileID: String, reason: String, store: ProfileStore,
                                          database: AppDatabase?, includeRecordings: Bool, now: Date = Date(),
                                          fileManager fm: FileManager = .default) throws -> URL {
        let layout = store.layout(for: profileID)
        let note = "Backup \(reason).\nProfile ID: \(profileID)\n"
            + "Contains the database, Library\(includeRecordings ? ", Recordings" : "") and the picture of this profile.\n"
        return try UpdateBackup.makeBackup(in: store.rootLayout, directoryName: safetyCopyDirectoryName,
                                           keep: safetyCopyKeep, note: note, now: now, fileManager: fm) { target in
            if let database {
                _ = try BackupService.snapshot(database, to: target.appendingPathComponent(StorageLayout.databaseFileName))
            } else {
                try UpdateBackup.copyDatabaseFiles(of: layout, to: target, fileManager: fm)
            }
            try UpdateBackup.copyIfPresent(layout.libraryDirectory,
                                           to: target.appendingPathComponent(StorageLayout.libraryDirectoryName,
                                                                             isDirectory: true), fileManager: fm)
            if includeRecordings {
                try UpdateBackup.copyIfPresent(layout.recordingsDirectory,
                                               to: target.appendingPathComponent(StorageLayout.recordingsDirectoryName,
                                                                                 isDirectory: true), fileManager: fm)
            }
            if let avatar = store.avatarURL(for: profileID) {
                try UpdateBackup.copyIfPresent(avatar, to: target.appendingPathComponent(avatar.lastPathComponent),
                                               fileManager: fm)
            }
        }
    }

    /// Resets the progress to zero: empties all progress tables (`TableName.roles`) in *one* transaction.
    /// Schema, device data (calibration) and user content (scores, recordings) stay.
    public static func resetProgress(in database: AppDatabase) async throws {
        try await database.writer.write { db in
            for table in TableName.progressTablesInDeletionOrder {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
    }

    /// Delete the folder of another profile (database, Library, Recordings, Image). The first profile can
    /// never be deleted: it is the data folder itself and contains the shared calibration.
    public static func removeProfileDirectory(of profileID: String, store: ProfileStore,
                                              fileManager fm: FileManager = .default) throws {
        guard profileID != ProfileList.mainID else { throw ProfileError.mainProfileCannotBeDeleted }
        guard let directory = store.directory(for: profileID) else { throw ProfileError.unknownProfile(profileID) }
        guard fm.fileExists(atPath: directory.path) else { return }
        try fm.removeItem(at: directory)
    }
}
