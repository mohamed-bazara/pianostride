import Foundation
import GRDB

/// Backup and restoration of *all* profiles in a ZIP file (daily backup and "Backup ...").
///
/// Archiving in addition to the first profile at the root (see `BackupService`):
/// ```
/// profiles.json, avatar-main.png      profile list and picture of the first profile
/// preferences.json                    progress values from UserDefaults (`BackupPreferences`)
/// Profile/<id>/tastenweg.sqlite       snapshot of the database of every other profile
/// Profile/<ID>/Library/…, Recordings/…, avatar.png
/// ```
/// `manifest.json` lists the identifiers (`BackupManifest.profiles`). Older app versions only read the root
/// and thus play the first profile – they didn’t know any more anyway.
///
/// Why always all profiles? The calibration lives in the first profile, the progress in each single one: a
/// backup of only the open profile would be incomplete, and whoever restores after losing data wants
/// everything back.
///
/// `layout` must be the app's data folder (first profile).
extension BackupService {
    /// Subfolder of another profile, which are co-secured (`Calibration/` is shared).
    static let profileDirectoryNames = [StorageLayout.libraryDirectoryName, StorageLayout.recordingsDirectoryName]

    static func profilePrefix(_ id: String) -> String { "\(ProfileStore.profilesDirectoryName)/\(id)/" }

    /// Identifiers of the other profiles with their own folder under `Profile/` (sorted).
    public static func storedProfileIDs(in store: ProfileStore, fileManager fm: FileManager = .default) -> [String] {
        let names = (try? fm.contentsOfDirectory(atPath: store.profilesDirectory.path)) ?? []
        return names.filter { ProfileList.isValidID($0) && $0 != ProfileList.mainID }.sorted()
    }

    // MARK: - Back up

    /// Writes a backup of all profiles after `destination` (will be replaced if present).
    ///
    /// - Parameters:
    ///   - mainDatabase: the opened database of the first profile.
    ///   - openDatabases: other already opened databases by profile identifier (never open a second pool on
    ///     the same file); the others are only briefly opened for the snapshot.
    ///   - preferences: Learning level values from UserDefaults that should be included in the file.
    @discardableResult
    public func createFullBackup(mainDatabase: AppDatabase, openDatabases: [String: AppDatabase] = [:],
                                 preferences: BackupPreferences? = nil, to destination: URL,
                                 now: Date = Date()) throws -> BackupManifest {
        let fm = FileManager.default
        let store = ProfileStore(rootLayout: layout)
        let work = temporaryDirectory.appendingPathComponent("tastenweg-backup-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            throw BackupError.backupFailed("Working folder: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: work) }

        do {
            let mainSnapshot = work.appendingPathComponent(StorageLayout.databaseFileName)
            let migrations = try Self.snapshot(mainDatabase, to: mainSnapshot)
            var profiles: [(id: String, snapshot: URL)] = []
            var skipped: [String] = []
            for id in Self.storedProfileIDs(in: store, fileManager: fm) {
                let snapshot = work.appendingPathComponent("profile-\(id).sqlite")
                do {
                    if let open = openDatabases[id] {
                        _ = try Self.snapshot(open, to: snapshot)
                    } else {
                        let source = store.layout(for: id).databaseURL
                        // A profile that was never opened has no database – and nothing to back up.
                        guard fm.fileExists(atPath: source.path) else { continue }
                        let queue = try DatabaseQueue(path: source.path)
                        defer { try? queue.close() }
                        _ = try Self.snapshot(queue, to: snapshot)
                    }
                    profiles.append((id, snapshot))
                } catch {
                    // A damaged database of another profile cannot prevent every backup – otherwise there
                    // would be none left for all the others either. The manifest indicates the missing
                    // profile.
                    try? fm.removeItem(at: snapshot)
                    skipped.append(id)
                }
            }
            var manifest = BackupManifest(appVersion: appVersion, schemaVersion: AppDatabase.schemaVersion,
                                          migrations: migrations, createdAt: now, profiles: profiles.map(\.id))
            manifest.skippedProfiles = skipped.isEmpty ? nil : skipped

            let archiveURL = work.appendingPathComponent("backup.zip")
            let writer = try ZipWriter(creatingFileAt: archiveURL)
            try writer.addFile(at: BackupManifest.fileName, data: try manifest.encoded(), modificationDate: now)
            try writer.addFile(at: StorageLayout.databaseFileName, contentsOf: mainSnapshot, modificationDate: now)
            try Self.addDirectories(StorageLayout.dataDirectoryNames, of: layout.rootDirectory, prefix: "",
                                    to: writer, now: now)
            for name in [ProfileStore.fileName, ProfileStore.mainAvatarFileName] {
                try Self.addFileIfPresent(layout.rootDirectory.appendingPathComponent(name), as: name, to: writer)
            }
            if let preferences {
                try writer.addFile(at: BackupPreferences.fileName, data: try preferences.encoded(), modificationDate: now)
            }
            for (id, snapshot) in profiles {
                let prefix = Self.profilePrefix(id)
                let directory = store.layout(for: id).rootDirectory
                try writer.addFile(at: prefix + StorageLayout.databaseFileName, contentsOf: snapshot, modificationDate: now)
                try Self.addDirectories(Self.profileDirectoryNames, of: directory, prefix: prefix, to: writer, now: now)
                try Self.addFileIfPresent(directory.appendingPathComponent(ProfileStore.avatarFileName),
                                          as: prefix + ProfileStore.avatarFileName, to: writer)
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

    /// User folder `names` under `directory` to the archive (missing as empty folders).
    static func addDirectories(_ names: [String], of directory: URL, prefix: String, to writer: ZipWriter,
                               now: Date) throws {
        for name in names {
            let source = directory.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue {
                try writer.addDirectoryTree(source, as: prefix + name)
            } else {
                try writer.addDirectory(at: prefix + name, modificationDate: now)
            }
        }
    }

    static func addFileIfPresent(_ source: URL, as path: String, to writer: ZipWriter) throws {
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        try writer.addFile(at: path, contentsOf: source)
    }

    // MARK: - Restore

    /// Replaces the data of *all* profiles with a backup from `createFullBackup`.
    ///
    /// Process is similar to `restore(from:into:)`, but for each profile separately: First, everything is
    /// unpacked and each database is checked (this doesn't change anything) – replacement only occurs once
    /// all parts are in order: the first profile first (where calibration and usually the main progress are
    /// stored), then the subsequent ones. Each part uses its own journal in its own folder, so a crash is
    /// repaired for each profile on the next startup. After that, the profile list and profile images are
    /// written.
    ///
    /// Profiles that exist here but not in the backup will remain and be in the list (as long as there is
    /// space): Restore should not delete anything that the backup does not know at all.
    ///
    /// Before anything is replaced, it backs up the current state of all profiles in a “safety copy”
    /// (`safetyCopyArchiveName`, along with the current profile list): The daily backups differ only in date,
    /// and anyone who selects the wrong one should be able to restore it—even after the seven days that the
    /// daily backup is retained. If the copy fails, nothing is replaced.
    ///
    /// The app must restart afterwards: it only reads the profile list and UserDefaults values when it
    /// starts.
    ///
    /// If another profile fails after the first has already been replaced, proceed with the others; the list
    /// and images will be written for everything that succeeds (the failed one will retain its current
    /// state). Then `FullRestoreIncomplete` appears with the report: even after that, the app must take over
    /// the values and restart – otherwise it would keep the old state in memory and write it to the replaced
    /// database.
    ///
    /// - Parameters:
    ///   - mainDatabase: the opened database of the first profile (at `layout.databaseURL`).
    ///   - openDatabases: other open databases according to profile identification; the others will be opened
    ///     briefly.
    ///   - currentPreferences: the previous learning status values from UserDefaults, for the safety copy.
    ///   - currentProfileID: remains selected if the profile still exists afterwards (otherwise the first
    ///     one).
    @discardableResult
    public func restoreFull(from archive: URL, mainDatabase: AppDatabase, openDatabases: [String: AppDatabase] = [:],
                            currentPreferences: BackupPreferences? = nil, currentProfileID: String = ProfileList.mainID,
                            now: Date = Date()) throws -> FullRestoreReport {
        let fm = FileManager.default
        let store = ProfileStore(rootLayout: layout)
        try requireDatabase(mainDatabase)
        for (id, database) in openDatabases {
            try BackupService(layout: store.layout(for: id), appVersion: appVersion).requireDatabase(database)
        }
        try recoverInterruptedRestore()
        for id in Self.storedProfileIDs(in: store, fileManager: fm) {
            try BackupService(layout: store.layout(for: id), appVersion: appVersion).recoverInterruptedRestore()
        }

        // Phase 1: check.
        let reader = try ZipReader(url: archive)
        let root = try Self.archiveRoot(reader)
        let manifest = try Self.readManifest(reader, root: root)
        guard let profileIDs = manifest.profiles else {
            throw BackupError.manifestInvalid("not a backup of all profiles")
        }
        let mainEntries = try Self.requireDatabaseEntry(reader, root: root)
        var profileEntries: [(id: String, entries: [(entry: ZipEntry, path: String)])] = []
        for id in profileIDs {
            profileEntries.append((id, try Self.requireDatabaseEntry(reader, root: root + Self.profilePrefix(id))))
        }
        let archivedList = try Self.readProfileList(reader, root: root)
        if let archivedList {
            // Profiles that are only available here remain - if they no longer fit into the list, it's better
            // not to replace them at all.
            _ = try Self.mergedProfileList(archived: archivedList, local: try? store.load(), currentProfileID: currentProfileID)
        }
        let preferences = try reader.entry(at: root + BackupPreferences.fileName).map {
            try BackupPreferences.decode(try reader.contents(of: $0, maximumSize: 16 << 20))
        }
        let needed = profileEntries.reduce(Self.neededSpace(mainEntries)) { $0 + Self.neededSpace($1.entries) }
        try checkFreeSpace(needed: needed)

        // The current state before anything is replaced (or even just unpacked).
        let safetyCopy = try makeSafetyCopy(before: manifest, mainDatabase: mainDatabase, openDatabases: openDatabases,
                                            preferences: currentPreferences, store: store, now: now)

        try layout.createDirectories()
        var created: [URL] = []
        var staged: [(id: String, service: BackupService, part: StagedRestore)] = []
        defer { for item in staged { item.part.discard() } }
        do {
            staged.append((ProfileList.mainID, self,
                           try stage(reader, entries: mainEntries, directoryNames: StorageLayout.dataDirectoryNames)))
            for (id, entries) in profileEntries {
                let profileLayout = store.layout(for: id)
                if !fm.fileExists(atPath: profileLayout.rootDirectory.path) { created.append(profileLayout.rootDirectory) }
                try fm.createDirectory(at: profileLayout.rootDirectory, withIntermediateDirectories: true)
                let service = BackupService(layout: profileLayout, appVersion: appVersion)
                staged.append((id, service, try service.stage(reader, entries: entries,
                                                              directoryNames: Self.profileDirectoryNames)))
            }
        } catch {
            for item in staged { item.part.discard() }
            staged.removeAll()
            for folder in created { try? fm.removeItem(at: folder) }
            throw error
        }

        // Phase 2: replace, profile by profile.
        var restoredFiles = 0
        var notRestored: Set<String> = []
        var problems: [String] = []
        for (index, item) in staged.enumerated() {
            do {
                if item.id == ProfileList.mainID {
                    try commit(item.part, into: mainDatabase)
                } else if let open = openDatabases[item.id] {
                    try item.service.commit(item.part, into: open)
                } else {
                    try item.service.layout.createDirectories()
                    let database = try AppDatabase.open(layout: item.service.layout)
                    defer { try? database.close() }
                    try item.service.commit(item.part, into: database)
                }
                restoredFiles += item.part.fileCount
            } catch {
                guard index > 0 else {
                    // Nothing replaced yet: also remove the just created, empty profile folders again.
                    for folder in created { try? fm.removeItem(at: folder) }
                    throw error
                }
                // The first profile has already been replaced: continue with the others. This one retains its
                // current state – if it doesn’t already exist here, its newly created folder is empty and
                // will disappear again.
                notRestored.insert(item.id)
                let name = archivedList?.profile(item.id)?.name ?? item.id
                problems.append("Profile “\(name)” (\(Self.describe(error)))")
                let folder = item.service.layout.rootDirectory.standardizedFileURL
                if created.contains(where: { $0.standardizedFileURL == folder }) {
                    item.part.discard()
                    try? fm.removeItem(at: folder)
                }
            }
        }

        // From here the first profile is replaced: Every error ends like a success with values and a restart.
        var list: ProfileList?
        do {
            list = try restoreProfileFiles(reader, root: root, archivedList: archivedList, store: store,
                                           notRestored: notRestored, currentProfileID: currentProfileID)
        } catch {
            problems.append("Profile list and pictures (\(Self.describe(error)))")
            list = try? store.load()
        }
        let report = FullRestoreReport(manifest: manifest, restoredFileCount: restoredFiles, profiles: list,
                                       preferences: preferences, safetyCopy: safetyCopy,
                                       restoredProfileIDs: staged.map(\.id).filter { !notRestored.contains($0) })
        if !problems.isEmpty { throw FullRestoreIncomplete(report: report, problems: problems) }
        return report
    }

    /// File in the safety copy before restoration: Replay all profiles as you did with “Backup …”, i.e., with
    /// “Select backup …”.
    public static let safetyCopyArchiveName = "All profiles before restoring.zip"
    /// The previous profile list, readable next to the ZIP file.
    public static let previousProfileListName = "profiles-before-restore.json"

    /// Safety copy of all profiles before `restoreFull` (folder "safety copy", own storage).
    func makeSafetyCopy(before manifest: BackupManifest, mainDatabase: AppDatabase, openDatabases: [String: AppDatabase],
                        preferences: BackupPreferences?, store: ProfileStore, now: Date) throws -> URL {
        let fm = FileManager.default
        let date = manifest.createdAt.formatted(.dateTime.day().month(.twoDigits).year().hour().minute()
            .locale(Locale(identifier: "en_GB")))
        let note = "Backup made before restoring the backup from \(date).\n"
            + "“\(Self.safetyCopyArchiveName)” contains all profiles from before. To get them back: Settings → Data → "
            + "“Choose Backup …” and choose this file.\n"
            + "“\(Self.previousProfileListName)” is the profile list from before.\n"
        do {
            return try UpdateBackup.makeBackup(in: layout, directoryName: ProfileMaintenance.safetyCopyDirectoryName,
                                               keep: ProfileMaintenance.safetyCopyKeep, note: note, now: now,
                                               fileManager: fm) { target in
                try createFullBackup(mainDatabase: mainDatabase, openDatabases: openDatabases, preferences: preferences,
                                     to: target.appendingPathComponent(Self.safetyCopyArchiveName), now: now)
                try UpdateBackup.copyIfPresent(store.fileURL, to: target.appendingPathComponent(Self.previousProfileListName),
                                               fileManager: fm)
            }
        } catch BackupError.backupFailed(let detail) {
            throw BackupError.safetyCopyFailed(detail)
        } catch {
            throw BackupError.safetyCopyFailed(Self.describe(error))
        }
    }

    static func readProfileList(_ reader: ZipReader, root: String) throws -> ProfileList? {
        guard let entry = reader.entry(at: root + ProfileStore.fileName), !entry.isDirectory else { return nil }
        do {
            return try ProfileStore.decoder.decode(ProfileList.self, from: try reader.contents(of: entry, maximumSize: 1 << 20))
        } catch {
            throw BackupError.manifestInvalid("\(ProfileStore.fileName) unreadable")
        }
    }

    /// Profile list after restoring all profiles: the backup list, followed at the back by the profiles that
    /// exist only here (`local`). If a profile is marked as a backup, it receives a free name (`Lina (2)`)—it
    /// must not be deleted. If this exceeds `ProfileList.maxProfiles`, it is an error
    /// (`BackupError.tooManyProfiles`): `restoreFull` checks this before anything is replaced.
    ///
    /// - Parameter notRestored: saved profiles whose data could not be replaced – the entry here applies (the
    ///   data are the previous ones); if the profile did not exist here, it is omitted.
    static func mergedProfileList(archived: ProfileList, local: ProfileList?, notRestored: Set<String> = [],
                                  currentProfileID: String) throws -> ProfileList {
        var list = archived
        for id in notRestored where id != ProfileList.mainID { try? list.remove(id) }
        if let local {
            let missing = local.profiles.filter { list.profile($0.id) == nil }
            if list.profiles.count + missing.count > ProfileList.maxProfiles {
                let localOnly = missing.filter { archived.profile($0.id) == nil }
                throw BackupError.tooManyProfiles(archived: archived.profiles.count, localOnly: localOnly.map(\.name))
            }
            for entry in missing {
                try list.add(name: uniqueName(entry.name, in: list), avatar: entry.avatar, id: entry.id, now: entry.createdAt)
            }
        }
        try? list.select(list.profile(currentProfileID) != nil ? currentProfileID : ProfileList.mainID)
        return list
    }

    /// `name`, if there is no profile in `list` that is named that way (without uppercase/lowercase),
    /// otherwise "name (2)", "name (3)" ...
    static func uniqueName(_ name: String, in list: ProfileList) -> String {
        if (try? list.validatedName(name)) != nil { return name }
        var n = 2
        while (try? list.validatedName("\(name) (\(n))")) == nil { n += 1 }
        return "\(name) (\(n))"
    }

    /// Writes the profile list and profile images from the backup (`mergedProfileList`). Without a profile
    /// list in the backup, the current one remains unchanged.
    private func restoreProfileFiles(_ reader: ZipReader, root: String, archivedList: ProfileList?,
                                     store: ProfileStore, notRestored: Set<String>,
                                     currentProfileID: String) throws -> ProfileList? {
        guard let archivedList else { return try? store.load() }
        let fm = FileManager.default
        let list = try Self.mergedProfileList(archived: archivedList, local: try? store.load(), notRestored: notRestored,
                                              currentProfileID: currentProfileID)
        // Images only for restored profiles: A failed attempt also retains its previous image.
        for entry in list.profiles where archivedList.profile(entry.id) != nil && !notRestored.contains(entry.id) {
            guard let target = store.avatarURL(for: entry.id) else { continue }
            let path = entry.isMain ? ProfileStore.mainAvatarFileName : Self.profilePrefix(entry.id) + ProfileStore.avatarFileName
            if let archived = reader.entry(at: root + path), !archived.isDirectory {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try reader.contents(of: archived, maximumSize: 16 << 20).write(to: target, options: .atomic)
            } else {
                try? fm.removeItem(at: target)
            }
        }
        try store.save(list)
        return list
    }
}

/// Result of restoring all profiles.
public struct FullRestoreReport: Hashable, Sendable {
    public var manifest: BackupManifest
    /// Number of restored files in the user folders of all profiles.
    public var restoredFileCount: Int
    /// The written profile list (nil, if there was neither in the backup nor here).
    public var profiles: ProfileList?
    /// Learning status values to write back to UserDefaults (the app filters the keys).
    public var preferences: BackupPreferences?
    /// Folder of the safety copy with the previous state (in "safety copy").
    public var safetyCopy: URL?
    /// Replacement profiles (first one first): only the values from `preferences` apply to them.
    public var restoredProfileIDs: [String] = []
}

/// Restoring all profiles where the first profile has already been replaced but not everything was
/// successful.
///
/// The app still takes over the values (`report.preferences` for `report.restoredProfileIDs`) and starts over
/// - as if it were successful: otherwise it would keep the old state in memory and write it into the replaced
/// database.
public struct FullRestoreIncomplete: LocalizedError, Sendable {
    public var report: FullRestoreReport
    /// What didn't work, e.g., "Profile 'Lina' (basic)".
    public var problems: [String]

    public var errorDescription: String? {
        "The backup was only partly restored – what didn't work: \(problems.joined(separator: "; ")). "
            + "Everything else has been replaced; the previous state is in the safety copies."
    }
}
