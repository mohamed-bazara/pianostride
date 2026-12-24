import AppKit
import Foundation
import Observation
import os
import Persistence

/// The profile of this app run - fixed from start to finish.
///
/// Why does switching profiles restart the app instead of just switching? Almost every area keeps data of the
/// profile in memory (learning path, daily plan, training levels, guided pieces) and writes it back now and
/// then. A restart guarantees that no area writes data of the old profile into the database of the new one –
/// without having to rebuild every area. For the same reason the identifier may be read before
/// `DataService.open()` has run (the areas read UserDefaults in `init`).
@MainActor
enum ProfileSession {
    /// State of `profiles.json` at startup (read once; nil = no file, only the first profile).
    static let launch: (store: ProfileStore?, list: ProfileList?) = {
        guard !SnapshotRunner.isActive, let root = try? StorageLayout.standard() else { return (nil, nil) }
        let store = ProfileStore(rootLayout: root)
        let loaded = store.loadForLaunch()
        if let aside = loaded.setAside {
            Logger(subsystem: "de.tastenweg.app", category: "Profiles")
                .error("profiles.json unreadable, set aside: \(aside.lastPathComponent, privacy: .public)")
        }
        return (store, loaded.list)
    }()

    /// Identifier of the opened profile (`ProfileList.mainID` for the first one).
    static var currentID: String { launch.list?.selected.id ?? ProfileList.mainID }

    /// UserDefaults key of a value that belongs to each profile (`ProfileDefaultsKeys`).
    static func key(_ base: String) -> String { ProfileDefaultsKeys.key(base, profileID: currentID) }

    /// Fixed UserDefaults keys that belong to each profile (similar to learning level): LearningCoordinator
    /// (daily plan length, “fixed” toggles) and TrainingCoordinator (“Settings per user”). Everything
    /// else—audio, display, calibration, health, onboarding—belongs to the device and applies to all
    /// profiles. Enter new values per person here and read and write them using `key(_:)`.
    static let perProfileKeys: Set<String> = [
        "learning.lessonExtras", "learning.dailyMinutes",
        "training.noteFlash", "training.chordFlash", "training.earKind", "training.earLevel", "training.rhythmLevel",
        "training.rhythmMode", "training.scalesLevel", "training.readingLevel", "training.readingCheckDate",
        "training.accompany", PlayerController.deathModeKey,
    ]
    /// Prefixes of keys per piece (LibraryCoordinator: stages guided pieces).
    static let perProfilePrefixes = ["library.guided."]
}

/// Manage profiles: create, rename, change image, change (the interface only calls these methods).
///
/// Any change immediately writes to `profiles.json`. If the file does not exist yet, the list contains the
/// first profile with the name from the database (`loadMainName`) – this is only written upon the first
/// change, so that an update without using a profile leaves the data folder unchanged.
@MainActor
@Observable
final class ProfileService {
    private(set) var list: ProfileList
    /// Last error for the interface (e.g., restart not possible).
    private(set) var errorText: String?
    /// App-wide: Which data work is running (restore, reset, delete, backups), and is the app starting up
    /// again? As long as something is running, nothing else starts – no switching, no restarting, no second
    /// work (`DataWorkState`): The new instance of a restart would otherwise run alongside an old one that is
    /// still running. The work reports in and out with `beginDataWork`/`endDataWork`.
    private(set) var dataWork = DataWorkState()
    /// Is a restart happening right now (switching, resetting, or deleting the open profile)? Then nothing
    /// new starts: a second switch started another instance that would remain open after this one ended.
    var isRelaunching: Bool { dataWork.isRelaunching }
    /// Why it cannot be changed, reset, deleted or backed up (nil: it works).
    var busyText: String? { dataWork.blocker }
    /// Counts changes to profile pictures. A new picture replaces the file with the same name, the list
    /// remains the same (`.image` → `.image`) – without this character the display showed the old picture.
    private(set) var avatarRevision = 0
    @ObservationIgnored private var avatarImages: [String: NSImage] = [:]

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private let store: ProfileStore?
    /// Is there a `profiles.json` (at startup or since the first change)?
    @ObservationIgnored private var hasStoredList: Bool
    @ObservationIgnored private let log = Logger(subsystem: "de.tastenweg.app", category: "Profiles")

    init() {
        store = ProfileSession.launch.store
        hasStoredList = ProfileSession.launch.list != nil
        list = ProfileSession.launch.list ?? .standard(mainName: nil)
    }

    /// Identification of the opened profile.
    var currentID: String { ProfileSession.currentID }
    var current: ProfileEntry { list.profile(currentID) ?? list.main }

    /// Without `profiles.json`: Name of the first profile from `profile.displayName` (after
    /// `DataService.open()`).
    func loadMainName() async {
        guard !hasStoredList, let db = app?.data.deviceDatabase,
              let name = try? await db.profile.fetch()?.displayName,
              !hasStoredList else { return } // // Changed and saved in the meantime: do not overwrite
        list = .standard(mainName: name, createdAt: list.main.createdAt)
    }

    /// Profile picture file (only available for `ProfileAvatar.image`).
    func avatarImageURL(for id: String) -> URL? { store?.avatarURL(for: id) }

    /// Own profile picture, read once and then remembered (the ad asks for it every time you draw).
    func avatarImage(for id: String) -> NSImage? {
        _ = avatarRevision // // Observe: redraw after a new picture
        if let cached = avatarImages[id] { return cached }
        guard let url = avatarImageURL(for: id), let image = NSImage(contentsOf: url) else { return nil }
        avatarImages[id] = image
        return image
    }

    private func forgetAvatarImage(of id: String) {
        avatarImages[id] = nil
        avatarRevision += 1
    }

    // MARK: Change

    @discardableResult
    func add(name: String, avatar: ProfileAvatar? = nil) throws -> ProfileEntry {
        var changed = list
        let entry = try changed.add(name: name, avatar: avatar)
        try commit(changed)
        return entry
    }

    func rename(_ id: String, to name: String) throws {
        var changed = list
        try changed.rename(id, to: name)
        try commit(changed)
    }

    /// Symbol with color as profile picture (a separate image is removed).
    func setSymbol(_ symbol: String, color: ProfileColor, for id: String) throws {
        var changed = list
        try changed.setAvatar(.symbol(symbol, color), for: id)
        try commit(changed)
        store?.removeAvatarImage(for: id)
        forgetAvatarImage(of: id)
    }

    /// Own image: resized as PNG and copied into the profile folder (the original remains).
    func setImage(from url: URL, for id: String) throws {
        guard let store else { throw StorageError.storageUnavailable("no data folder") }
        var changed = list
        try changed.setAvatar(.image, for: id)
        try store.importAvatarImage(from: url, for: id)
        try commit(changed)
        forgetAvatarImage(of: id)
    }

    func setAskOnLaunch(_ ask: Bool) throws {
        var changed = list
        changed.askOnLaunch = ask
        try commit(changed)
    }

    // MARK: Reset and delete

    /// Resets the progress of a profile to zero – after a safety copy. Scores, recordings and the shared
    /// calibration stay (`TableName.roles`). If it is the open profile, the app restarts: learning path,
    /// daily plan and training would otherwise keep the old state in memory.
    /// - Returns: the safety copy folder.
    @discardableResult
    func resetProgress(of id: String) async throws -> URL {
        guard let store, let entry = list.profile(id) else { throw ProfileError.unknownProfile(id) }
        try requireOpenData()
        try beginWork(.reset)
        let folder: URL
        do {
            // Continue using open databases (never use a second pool on the same file), otherwise open
            // briefly.
            let openDatabase = id == currentID ? app?.data.database : id == ProfileList.mainID ? app?.data.deviceDatabase : nil
            let database = try openDatabase ?? AppDatabase.open(layout: store.layout(for: id))
            defer { if openDatabase == nil { try? database.close() } }
            folder = try ProfileMaintenance.backupBeforeChange(
                of: id, reason: "before resetting “\(entry.name)”", store: store, database: database,
                includeRecordings: false)
            try await ProfileMaintenance.resetProgress(in: database)
        } catch {
            endDataWork(.reset)
            throw error
        }
        // Sign off first, then restart (if needed): a restart in the middle of data work is blocked.
        endDataWork(.reset)
        removeDefaults(of: id)
        log.notice("Profile reset, backup: \(folder.lastPathComponent, privacy: .public)")
        if id == currentID { relaunch() }
        return folder
    }

    /// Delete another profile (never the first one – it contains the shared calibration) after a safety copy
    /// along with recordings. First, the list is written, then the folder is deleted: If this breaks in the
    /// middle, only an invisible folder remains at most, never a profile without data. If it was the opened
    /// profile, the app starts with the first new one.
    @discardableResult
    func delete(_ id: String) throws -> URL {
        guard id != ProfileList.mainID else { throw ProfileError.mainProfileCannotBeDeleted }
        guard let store, let entry = list.profile(id) else { throw ProfileError.unknownProfile(id) }
        try requireOpenData()
        try beginWork(.delete)
        let isCurrent = id == currentID
        let folder: URL
        do {
            defer { endDataWork(.delete) } // // Before the restart below
            folder = try ProfileMaintenance.backupBeforeChange(
                of: id, reason: "before deleting “\(entry.name)”", store: store,
                database: isCurrent ? app?.data.database : nil, includeRecordings: true)
            var changed = list
            try changed.remove(id)
            try commit(changed)
            try ProfileMaintenance.removeProfileDirectory(of: id, store: store)
        }
        removeDefaults(of: id)
        forgetAvatarImage(of: id)
        log.notice("Profile deleted, backup: \(folder.lastPathComponent, privacy: .public)")
        if isCurrent { relaunch() }
        return folder
    }

    // MARK: Data work (app-wide)

    /// Report a data task. - Returns: false if something is already running or the app is restarting
    /// (`busyText`).
    func beginDataWork(_ work: DataWork) -> Bool { dataWork.begin(work) }
    func endDataWork(_ work: DataWork) { dataWork.end(work) }

    private func beginWork(_ work: DataWork) throws {
        try requireIdle()
        guard beginDataWork(work) else { throw ProfileError.busy(busyText ?? work.busyText) }
    }

    /// If the app starts over or is running data processing, it doesn't change anything (the new instance
    /// takes over or the work must be finished first).
    private func requireIdle() throws {
        if isRelaunching { throw ProfileError.relaunching }
        if let text = busyText { throw ProfileError.busy(text) }
    }

    /// If the app runs without a database (error on startup, only in memory), the safety copy would be empty.
    private func requireOpenData() throws {
        guard app?.data.layout != nil, app?.data.error == nil else {
            throw StorageError.storageUnavailable("the database is not open right now")
        }
    }

    /// Removes the UserDefaults values of the profile (`ProfileSession.perProfileKeys`); device values
    /// remain.
    private func removeDefaults(of id: String) {
        let defaults = UserDefaults.standard
        let keys = ProfileDefaultsKeys.keys(ofProfile: id, baseKeys: ProfileSession.perProfileKeys,
                                            basePrefixes: ProfileSession.perProfilePrefixes,
                                            in: defaults.dictionaryRepresentation().keys)
        for key in keys { defaults.removeObject(forKey: key) }
    }

    // MARK: Switch

    /// Recognizes the profile and restarts the app (see `ProfileSession`). Same profile: nothing to do.
    func switchTo(_ id: String) throws {
        guard id != currentID else { return }
        try requireIdle()
        var changed = list
        try changed.select(id)
        try commit(changed)
        log.notice("Profile switch, relaunch")
        relaunch()
    }

    /// "Who is practicing today?" was the choice made by the already opened profile. If another profile is
    /// still on the list (a restart there failed), the open one will be noticed again—otherwise, the next
    /// restart will open a different profile than the one being practiced with at the moment.
    func keepCurrentSelected() {
        guard list.selectedID != currentID else { return }
        var changed = list
        do {
            try changed.select(currentID)
            try commit(changed)
        } catch {
            log.error("Selection not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Start a new instance of the app and terminate it as soon as the new one is running. If the start
    /// fails, this instance remains open (with an error message) – it’s better to have the old profile than
    /// no app at all. The new instance does not ask again “Who is practicing today?”
    /// (`ProfileLaunch.setMarker` markers, fallback path `relaunchArguments`) and only opens the data once it
    /// has been terminated (`InstanceLock`, `AppModel.launch`).
    /// - Returns: false if data processing is currently in progress or a restart is already underway (nothing
    ///   will happen then).
    @discardableResult
    func relaunch() -> Bool {
        // Never two restarts (the second new instance remains open) and none in the middle of data work.
        guard dataWork.isIdle else {
            log.error("Relaunch declined: \(self.dataWork.blocker ?? "", privacy: .public)")
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ProfileLaunch.relaunchArguments
        // In the sandbox, macOS doesn't pass on the arguments: markers for the new instance.
        ProfileLaunch.setMarker(in: .standard)
        dataWork.isRelaunching = true
        errorText = nil
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            let message = error?.localizedDescription
            Task { @MainActor [weak self] in
                if let message {
                    ProfileLaunch.clearMarker(in: .standard)
                    self?.dataWork.isRelaunching = false
                    self?.errorText = "The app could not relaunch: \(message). Please quit it by hand and open it again."
                    self?.log.error("Relaunch failed: \(message, privacy: .public)")
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
        return true
    }

    func clearError() { errorText = nil }

    private func commit(_ changed: ProfileList) throws {
        guard let store else { throw StorageError.storageUnavailable("no data folder") }
        try store.save(changed)
        list = changed
        hasStoredList = true
    }
}
