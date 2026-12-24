import Foundation
import Observation
import os
import Persistence

/// Daily backup of all profiles to `~/Documents/.Tastenweg.nosync` (`Persistence.DailyBackup`).
///
/// When? 15 seconds after startup and then hourly, it is checked whether the latest backup is older than 20
/// hours. Why the delay? At startup, the database, microphone, and initial view should not have to wait;
/// after a profile change, the old instance will no longer run until then. The actual work runs in the
/// background (`Task.detached`), never on the main thread.
///
/// Errors (e.g., no access to “Documents”) appear in the system log and in Settings → Data – the app keeps
/// running: A missing backup is no reason to block practice.
@MainActor
@Observable
final class DailyBackupService {
    static let startDelay: Duration = .seconds(15)
    static let checkInterval: Duration = .seconds(3600)

    /// Time of the latest daily backup (nil: none yet or not yet checked).
    private(set) var lastBackup: Date?
    private(set) var errorText: String?
    private(set) var isRunning = false

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "de.tastenweg.app", category: "Data")

    let folder = DailyBackup.standardFolder()
    /// For the display: The folder is hidden, the path tells where it is located.
    let displayPath = "~/Documents/\(DailyBackup.folderName)"

    /// Once per program start (from `AppModel.launch()`, after `DataService.open()`).
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: Self.startDelay)
            while !Task.isCancelled {
                await self?.runIfDue()
                try? await Task.sleep(for: Self.checkInterval)
            }
        }
    }

    /// Secure if the latest backup is older than 20 hours (`DailyBackup.isDue`).
    func runIfDue() async {
        let daily = DailyBackup(folder: folder)
        let (due, newest) = await Task.detached(priority: .utility) {
            let newest = daily.newestBackupDate()
            return (DailyBackup.isDue(lastBackup: newest, now: Date()), newest)
        }.value
        lastBackup = newest
        if due { await backupNow() }
    }

    /// Read the time of the latest backup (for the display in the settings). Not in snapshot mode and not
    /// while the launch is still waiting on “Who is practicing today?” or another instance: Even reading
    /// “Documents” can trigger the macOS permission dialog—it should not be before profile selection.
    func refresh() async {
        guard !SnapshotRunner.isActive, let app, !app.awaitingProfileChoice, !app.waitingForOtherInstance else { return }
        let daily = DailyBackup(folder: folder)
        lastBackup = await Task.detached(priority: .utility) { daily.newestBackupDate() }.value
    }

    /// Secure immediately ("Secure now" and due backup).
    func backupNow() async {
        // If another data operation is running (e.g., a restoration: the backup is reading half-swapped
        // folders), the backup waits until the next check. When restarting (profile change), the new instance
        // backs up.
        guard !isRunning, let app, app.profiles.dataWork.isIdle else { return }
        guard app.data.error == nil, let root = app.data.rootLayout, let main = app.data.deviceDatabase else {
            errorText = "The data folder is not available right now – no backup was made."
            return
        }
        let openDatabases = Self.openDatabases(app: app)
        let preferences = Self.collectPreferences(profileIDs: app.profiles.list.profiles.map(\.id))
        let daily = DailyBackup(folder: folder)
        let now = Date()
        guard app.profiles.beginDataWork(.dailyBackup) else { return }
        isRunning = true
        defer {
            isRunning = false
            app.profiles.endDataWork(.dailyBackup)
        }
        do {
            let (file, manifest) = try await Task.detached(priority: .utility) {
                var manifest: BackupManifest?
                let file = try daily.write(now: now) { url in
                    manifest = try BackupService(layout: root).createFullBackup(
                        mainDatabase: main, openDatabases: openDatabases, preferences: preferences, to: url, now: now)
                }
                return (file, manifest)
            }.value
            lastBackup = now
            errorText = manifest.flatMap { Self.skippedNames($0, app: app) }
                .map { "The last backup does not contain \($0): that data could not be read." }
            log.notice("Daily backup written: \(file.lastPathComponent, privacy: .public)")
            if let skipped = manifest?.skippedProfiles {
                log.error("Daily backup without profile(s): \(skipped.joined(separator: ", "), privacy: .public)")
            }
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            // After a rejected privacy request, macOS doesn't ask again: say where you allow it.
            let hint = DailyBackup.isPermissionDenied(error) ? " \(DailyBackup.permissionHint)" : ""
            errorText = "The daily backup failed: \(text)\(hint)"
            log.error("Daily backup failed: \(text, privacy: .public)")
        }
    }

    /// Show the latest backup (or the folder) in Finder – the folder is hidden. Not on the main thread: The
    /// first access to “Documents” may be waiting for the macOS permission dialog.
    func revealTarget() async -> URL? {
        let folder = folder
        return await Task.detached(priority: .userInitiated) {
            DailyBackup(folder: folder).backups().first ?? (FileManager.default.fileExists(atPath: folder.path) ? folder : nil)
        }.value
    }

    // MARK: Together with “Backup …” and “Restore”

    /// "the profile 'Lina'" or "the profiles 'Lina', 'Max'", if the backup had to exclude the profiles.
    static func skippedNames(_ manifest: BackupManifest, app: AppModel) -> String? {
        guard let skipped = manifest.skippedProfiles, !skipped.isEmpty else { return nil }
        let names = skipped.map { "“\(app.profiles.list.profile($0)?.name ?? $0)”" }.joined(separator: ", ")
        return skipped.count == 1 ? "the profile \(names)" : "the profiles \(names)"
    }

    /// Open databases except for the first profile's (never use a second pool on the same file).
    static func openDatabases(app: AppModel) -> [String: AppDatabase] {
        guard app.profiles.currentID != ProfileList.mainID, let database = app.data.database else { return [:] }
        return [app.profiles.currentID: database]
    }

    /// Learning state values for all profiles from UserDefaults
    /// (`ProfileSession.perProfileKeys`/`perProfilePrefixes`).
    static func collectPreferences(profileIDs: [String]) -> BackupPreferences {
        let all = UserDefaults.standard.dictionaryRepresentation()
        var keys: [String] = []
        for id in Set(profileIDs + [ProfileList.mainID]) {
            keys += ProfileDefaultsKeys.keys(ofProfile: id, baseKeys: ProfileSession.perProfileKeys,
                                             basePrefixes: ProfileSession.perProfilePrefixes, in: all.keys)
        }
        return BackupPreferences(defaults: all, keys: keys)
    }

    /// Restores the values of a backup: First, the previous values of the backed-up profiles are removed (the
    /// state should match that of the backup), then the backed-up – learning-state only – keys of these
    /// profiles (`ProfileDefaultsKeys.isProfileKey`) are restored. Profiles that do not know the backup are
    /// retained.
    static func applyPreferences(_ preferences: BackupPreferences?, profileIDs: [String]) {
        guard let preferences else { return }
        let defaults = UserDefaults.standard
        let ids = Set(profileIDs + [ProfileList.mainID])
        let existing = defaults.dictionaryRepresentation().keys
        for id in ids {
            for key in ProfileDefaultsKeys.keys(ofProfile: id, baseKeys: ProfileSession.perProfileKeys,
                                                basePrefixes: ProfileSession.perProfilePrefixes, in: existing) {
                defaults.removeObject(forKey: key)
            }
        }
        for (key, value) in preferences.values
        where ProfileDefaultsKeys.isProfileKey(key, of: ids, baseKeys: ProfileSession.perProfileKeys,
                                               basePrefixes: ProfileSession.perProfilePrefixes) {
            defaults.set(value.propertyList, forKey: key)
        }
    }
}
