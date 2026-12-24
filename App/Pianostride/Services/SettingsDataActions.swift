import AppKit
import Foundation
import Observation
import os
import Persistence
import Security
import UniformTypeIdentifiers

/// Processes in the "Data" settings area: Backup (ZIP), Restore, CSV export, show data folder, and data
/// protection certificate (no network access required).
///
/// The actual work is done by `Persistence.BackupService` (tested); here are only dialogs, feedback, and
/// reloading of the areas after restoration.
@MainActor
@Observable
final class SettingsDataActions {
    struct Message: Equatable {
        var text: String
        var isError = false
    }

    struct PendingRestore: Identifiable {
        let id = UUID()
        var url: URL
        var summary: BackupSummary
        /// Time of the latest daily backup: The files differ only in date, the query shows both times (backup
        /// of all profiles).
        var newestDailyBackup: Date?
    }

    private(set) var busy = false
    var message: Message?
    var pendingRestore: PendingRestore?

    // MARK: Back up

    /// Always back up *all* profiles (such as the daily backup): This way, the file also contains the
    /// calibration that is present in the first profile, regardless of which profile is currently open.
    func createBackup(app: AppModel) async {
        guard app.data.error == nil, let main = app.data.deviceDatabase, let root = app.data.rootLayout else {
            return fail(noData)
        }
        let openDatabases = DailyBackupService.openDatabases(app: app)
        let preferences = DailyBackupService.collectPreferences(profileIDs: app.profiles.list.profiles.map(\.id))
        let panel = NSSavePanel()
        panel.title = "Create Backup"
        panel.prompt = "Save"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = BackupService.suggestedFileName()
        guard await Self.run(panel) == .OK, let url = panel.url else { return }
        // Registered like all data work: no switch, restart or deletion while the folders are being read.
        guard app.profiles.beginDataWork(.backup) else { return fail(app.profiles.busyText ?? DataWork.backup.busyText) }
        busy = true
        defer {
            busy = false
            app.profiles.endDataWork(.backup)
        }
        do {
            let manifest = try await Task.detached(priority: .userInitiated) {
                try BackupService(layout: root).createFullBackup(mainDatabase: main, openDatabases: openDatabases,
                                                                 preferences: preferences, to: url)
            }.value
            if let skipped = DailyBackupService.skippedNames(manifest, app: app) {
                fail("Backup saved: \(url.lastPathComponent) – but without \(skipped): that data could not be read.")
            } else {
                message = Message(text: "Backup saved: \(url.lastPathComponent) – all profiles with progress, own sheet music and recordings, plus the calibration.")
            }
        } catch {
            fail("The backup failed: \(Self.describe(error))")
        }
    }

    // MARK: Restore

    /// Select and verify the file; then the view will prompt (`pendingRestore`).
    func chooseRestore(app: AppModel) async {
        guard app.data.layout != nil else { return fail(noData) }
        let panel = NSOpenPanel()
        panel.title = "Restore Backup"
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        // The folder for daily backups is hidden – the dialog opens it immediately when it exists. Do not
        // check it on the main thread: Access to “Documents” may be waiting for the macOS permission dialog.
        let folder = app.dailyBackup.folder
        if await Task.detached(priority: .userInitiated, operation: { FileManager.default.fileExists(atPath: folder.path) }).value {
            panel.directoryURL = folder
        }
        guard await Self.run(panel) == .OK, let url = panel.url, let layout = app.data.layout else { return }
        let daily = DailyBackup(folder: app.dailyBackup.folder)
        do {
            let (summary, newestDaily) = try await Task.detached(priority: .userInitiated) {
                let summary = try BackupService(layout: layout).inspect(url)
                return (summary, summary.manifest.isFullBackup ? daily.newestBackupDate() : nil)
            }.value
            pendingRestore = PendingRestore(url: url, summary: summary, newestDailyBackup: newestDaily)
        } catch {
            fail("This file is not a readable Pianostride backup: \(Self.describe(error))")
        }
    }

    func confirmRestore(app: AppModel) async {
        guard let pending = pendingRestore else { return }
        pendingRestore = nil
        // Registered app-wide (`DataWorkState`): the daily backup reads the same folders that a restore
        // swaps, and a profile switch or restart in the middle would make the new instance “repair” the work
        // folders of this restore while it is still running.
        guard app.profiles.beginDataWork(.restore) else {
            return fail("\(app.profiles.busyText ?? "Another task is working on the data right now.") Please try again afterwards.")
        }
        if pending.summary.manifest.isFullBackup {
            let restored = await restoreAllProfiles(pending, app: app)
            // Sign off first, then restart: a restart during data work is blocked.
            app.profiles.endDataWork(.restore)
            if restored { app.profiles.relaunch() }
            return
        }
        defer { app.profiles.endDataWork(.restore) }
        guard let database = app.data.database, let layout = app.data.layout else { return fail(noData) }
        busy = true
        defer { busy = false }
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try BackupService(layout: layout).restore(from: pending.url, into: database)
            }.value
            // All areas read their data again.
            app.learning.load()
            await app.library.load()
            await app.workshop.reloadDashboard()
            let date = report.manifest.createdAt.formatted(.dateTime.day().month(.wide).year().hour().minute()
                .locale(Locale(identifier: "en_GB")))
            message = Message(text: "Backup from \(date) restored. If an area still shows old data, relaunch Pianostride once.")
        } catch {
            fail("Restoring failed, your existing data is unchanged: \(Self.describe(error))")
        }
    }

    /// Backup all profiles (daily backup, “Backup …”): replace all profiles, profile list, and learning
    /// progress values, then restart – the app only reads the profile list and UserDefaults when starting
    /// (`ProfileSession`). Older backups without profiles continue via `confirmRestore` to the opened
    /// profile.
    /// - Returns: true if restored and the app needs to restart (`confirmRestore` does this).
    private func restoreAllProfiles(_ pending: PendingRestore, app: AppModel) async -> Bool {
        guard app.data.error == nil, let main = app.data.deviceDatabase, let root = app.data.rootLayout else {
            fail(noData)
            return false
        }
        let openDatabases = DailyBackupService.openDatabases(app: app)
        let currentID = app.profiles.currentID
        // For the safety copy before replacement (`restoreFull`): also the previous learning status values.
        let preferences = DailyBackupService.collectPreferences(profileIDs: app.profiles.list.profiles.map(\.id))
        busy = true
        defer { busy = false }
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try BackupService(layout: root).restoreFull(from: pending.url, mainDatabase: main,
                                                            openDatabases: openDatabases, currentPreferences: preferences,
                                                            currentProfileID: currentID)
            }.value
            DailyBackupService.applyPreferences(report.preferences, profileIDs: report.restoredProfileIDs)
            message = Message(text: "Backup restored; the previous state is in the safety copies. Pianostride is relaunching now.")
            return true
        } catch let incomplete as FullRestoreIncomplete {
            // The first profile has already been replaced: take over the values and start over like after a
            // success – the ongoing areas would otherwise write their old status into the restored database.
            DailyBackupService.applyPreferences(incomplete.report.preferences, profileIDs: incomplete.report.restoredProfileIDs)
            let text = Self.describe(incomplete)
            Self.log.error("Restore incomplete: \(text, privacy: .public)")
            fail("\(text) Pianostride is relaunching now.")
            return true
        } catch {
            fail("Restoring failed: \(Self.describe(error))")
            return false
        }
    }

    // MARK: Daily backup

    /// Text for the line "Daily backup to documents."
    static func dailyBackupText(_ service: DailyBackupService) -> String {
        if let error = service.errorText { return error }
        let when = service.lastBackup.map {
            "Last on \($0.formatted(.dateTime.day().month().year().hour().minute().locale(Locale(identifier: "en_GB"))))."
        } ?? "None yet – the first one is created shortly after launch."
        return "\(when) Folder: \(service.displayPath) (hidden, not in iCloud; Time Machine includes it). "
            + "All profiles, one file per day, the \(DailyBackup.keep) newest are kept."
    }

    func revealDailyBackup(app: AppModel) async {
        guard let target = await app.dailyBackup.revealTarget() else {
            return fail("The folder \(app.dailyBackup.displayPath) doesn't exist yet – choose “Back Up Now” first.")
        }
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    // MARK: CSV

    func exportCSV(app: AppModel) async {
        guard let database = app.data.database, let layout = app.data.layout else { return fail(noData) }
        let panel = NSSavePanel()
        panel.title = "Export Practice History"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Pianostride Practice History.csv"
        guard await Self.run(panel) == .OK, let url = panel.url else { return }
        busy = true
        defer { busy = false }
        do {
            let rows = try await BackupService(layout: layout).exportPracticeHistoryCSV(of: database, to: url)
            message = Message(text: rows == 1 ? "1 practice entry exported." : "\(rows) practice entries exported.")
        } catch {
            fail("The export failed: \(Self.describe(error))")
        }
    }

    // MARK: Data folder

    func revealDataFolder(app: AppModel) {
        guard let root = app.data.layout?.rootDirectory else { return fail(noData) }
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }

    // MARK: Backups before updates

    /// Text for the line “Backups before Updates” and the latest backup (`UpdateBackup`).
    static func updateBackupSummary(layout: StorageLayout?) -> (text: String, newest: URL?) {
        guard let layout else { return ("The data folder is not available right now.", nil) }
        let backups = UpdateBackup.backups(in: layout)
        guard let newest = backups.first else {
            return ("None yet. The first one is created when a new version launches for the first time.", nil)
        }
        return ("\(backups.count) saved, the newest from \(backupLabel(newest.lastPathComponent)). Before every update "
                + "the app copies learning progress, calibration, sound templates and sheet music; the \(UpdateBackup.keep) newest are kept "
                + "(safety copies don't count).",
                newest)
    }

    /// "2026-11-20 23-05-00" → "20.11.2026, 23:05".
    static func backupLabel(_ name: String) -> String {
        let parts = name.prefix(19).split(whereSeparator: { $0 == "-" || $0 == " " })
        guard parts.count == 6 else { return name }
        return "\(parts[2]).\(parts[1]).\(parts[0]), \(parts[3]):\(parts[4])"
    }

    func revealNewestUpdateBackup(app: AppModel) {
        guard let newest = Self.updateBackupSummary(layout: app.data.rootLayout).newest else { return }
        NSWorkspace.shared.activateFileViewerSelecting([newest])
    }

    // MARK: Safety copies

    /// Text for the "safety copy" line (before "Reset progress" and "Delete profile", own folder next to
    /// backups before updates, `ProfileMaintenance.safetyCopies`).
    static func safetyCopySummary(layout: StorageLayout?) -> (text: String, newest: URL?) {
        guard let layout else { return ("The data folder is not available right now.", nil) }
        let copies = ProfileMaintenance.safetyCopies(in: layout)
        guard let newest = copies.first else {
            return ("None yet. Before “Reset Progress”, “Delete Profile” and restoring a backup, "
                    + "the app puts a copy here.", nil)
        }
        return ("\(copies.count) saved, the newest from \(backupLabel(newest.lastPathComponent)). Before resetting "
                + "or deleting a profile, the app copies its data (including recordings when deleting); before "
                + "restoring a backup, all profiles; the \(ProfileMaintenance.safetyCopyKeep) newest are kept, "
                + "updates don't push any out.", newest)
    }

    func revealNewestSafetyCopy(app: AppModel) {
        guard let newest = Self.safetyCopySummary(layout: app.data.rootLayout).newest else { return }
        NSWorkspace.shared.activateFileViewerSelecting([newest])
    }

    // MARK: Privacy

    /// Check the permissions of the running app (not just the project file).
    static let entitlementStatus: (sandbox: Bool, network: Bool) = {
        guard let task = SecTaskCreateFromSelf(nil) else { return (false, false) }
        func flag(_ name: String) -> Bool {
            (SecTaskCopyValueForEntitlement(task, name as CFString, nil) as? Bool) ?? false
        }
        return (flag("com.apple.security.app-sandbox"),
                flag("com.apple.security.network.client") || flag("com.apple.security.network.server"))
    }()

    /// What the data protection certificate shows. Network protection is only available in the app sandbox:
    /// Without a sandbox (e.g., unsigned developer version), an app cannot go online, even without network
    /// permissions – in that case, there is no green checkmark. `text` is a short line, `info` is the
    /// explanation behind the ⓘ.
    static var networkProof: (ok: Bool, title: String, text: String, info: String) {
        let status = entitlementStatus
        if !status.sandbox {
            return (false, "Network protection not active", "This version runs without the App Sandbox.",
                    "Without the App Sandbox, macOS doesn't block network access. Pianostride itself opens no connection, but that is only verified in the official version.")
        }
        if status.network {
            return (false, "Network permission present", "Please use the official version.",
                    "This version may access the network – that is not intended.")
        }
        return (true, "No network permission", "Pianostride can't access the internet.",
                "macOS itself enforces this (App Sandbox without network access).")
    }

    // MARK: Aids

    private let noData = "The data folder is not available right now."
    private static let log = Logger(subsystem: "de.tastenweg.app", category: "Data")

    private func fail(_ text: String) { message = Message(text: text, isError: true) }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Dialog as a sheet on the settings window (if there is one), otherwise modal.
    private static func run(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow { return await panel.beginSheetModal(for: window) }
        return panel.runModal()
    }
}
