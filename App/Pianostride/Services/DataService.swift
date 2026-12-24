import Foundation
import Observation
import os
import Persistence

/// Opens the local database (SQLite in the sandbox container) on startup.
///
/// Order matters: First complete any possibly interrupted restore or roll back (`recoverInterruptedRestore`),
/// then open the app—otherwise, the app could access a partially replaced data folder. And only as long as
/// this instance holds the lock (`InstanceLock`, `AppModel.launch`): After a restart, the old instance will
/// run for a short while longer—the repair must never keep its working folder in an interrupted state.
///
/// Profiles (`ProfileSession`): `database` and `layout` belong to the selected profile, `deviceDatabase` and
/// `rootLayout` belong to the first profile – that’s where everything that belongs to the device is located
/// (calibration, backups before updates, diagnostics). If the first profile is selected, it’s the same
/// objects.
@MainActor
@Observable
final class DataService {
    /// Database of the selected profile: Progress, Library, Recordings.
    private(set) var database: AppDatabase?
    /// Database of the first profile, for device data only (calibration, `TableName.deviceTables`):
    /// Microphone and keyboard remain the same, regardless of who practices. The first profile selected is
    /// the same object as `database`.
    private(set) var deviceDatabase: AppDatabase?
    /// Data structure of the selected profile (`Calibration/` always shows on the common folder).
    private(set) var layout: StorageLayout?
    /// App data folder (= first profile): profile list, backups before updates, safety copy, diagnostics.
    private(set) var rootLayout: StorageLayout?
    private(set) var error: String?

    /// Identifier of the app version for which the backup before the update was last run (`UpdateBackup`).
    private static let lastBuildKey = "data.lastBuildSignature"
    /// Evidence in system log (`log show --predicate 'subsystem == "de.tastenweg.app"'`): The shell can't
    /// read the sandbox folder, and NSLog messages don't appear there.
    private static let log = Logger(subsystem: "de.tastenweg.app", category: "Data")

    func open() {
        var mainDatabase: AppDatabase?
        do {
            let root = try StorageLayout.standard()
            let layout = ProfileStore(rootLayout: root).layout(for: ProfileSession.currentID)
            try BackupService(layout: root).recoverInterruptedRestore()
            if layout != root {
                // Restoring to another profile works in its folder. As with the first profile before creating
                // the folders: a half‑replaced `Library/` should be rolled back, not created anew.
                try BackupService(layout: layout).recoverInterruptedRestore()
            }
            // Restoring all profiles also works in profiles that are not currently open. Their repair must
            // not prevent startup (it will run again no later than when the profile is opened).
            for id in BackupService.storedProfileIDs(in: ProfileStore(rootLayout: root)) where id != ProfileSession.currentID {
                do {
                    try BackupService(layout: ProfileStore(rootLayout: root).layout(for: id)).recoverInterruptedRestore()
                } catch {
                    Self.log.error("Interrupted restore of a profile not repaired: \(error.localizedDescription, privacy: .public)")
                }
            }
            // New app version: Back up the database, sound templates, and library, *before* they are opened
            // (and possibly migrated) – learning progress must never be lost due to an update. The version
            // identifier is recorded immediately after the backup: If this version cannot open the database,
            // it will not back it up again on the next launch (otherwise, copies of the unreadable file would
            // overwrite the good backup). If the backup fails, the old identifier remains – the next launch
            // will try again; the app will still start (no one would have been helped without data).
            if let build = UpdateBackup.currentBuildSignature() {
                do {
                    if let folder = try UpdateBackup.backupIfNewBuild(layout: root, build: build,
                                                                      lastBuild: UserDefaults.standard.string(forKey: Self.lastBuildKey)) {
                        Self.log.notice("Data backed up before the update: \(folder.lastPathComponent, privacy: .public)")
                    }
                    UserDefaults.standard.set(build, forKey: Self.lastBuildKey)
                } catch {
                    Self.log.error("Backup before the update failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            rootLayout = root
            let main = try AppDatabase.open(layout: root)
            mainDatabase = main
            database = layout == root ? main : try AppDatabase.open(layout: layout)
            deviceDatabase = main
            self.layout = layout
            if layout == root {
                Self.log.notice("Database opened")
            } else {
                Self.log.notice("Database opened (additional profile)")
            }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Self.log.error("Database not opened: \(self.error ?? "", privacy: .public)")
            // Without a database, the app remains usable (in-memory), but progress is not saved. If only the
            // selected profile cannot be opened, the calibration of the first one is retained.
            database = try? AppDatabase.inMemory()
            deviceDatabase = mainDatabase ?? database
        }
    }
}
