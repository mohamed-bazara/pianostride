import Foundation
import ImageIO
import UniformTypeIdentifiers

// Profiles like in Chrome: no login, just separate progress for up to five people on a Mac.
//
// Why so simple (no passwords, no account)? The app runs offline on a family Mac; a profile doesn't protect
// anything, it only separates medals, learning path, and practice history. Existing data is transferred
// without any file movement to the first profile (`ProfileList.mainID`): An update should never endanger
// learning progress, and a migration would be an unnecessary risk.

/// Colors for profile pictures from SF Symbols – intentionally a small, fixed selection that maps the surface
/// to the colors of the design. An unknown value (from a newer app version) is read as `.teal` when reading,
/// instead of making the entire profile list illegible.
public enum ProfileColor: String, CaseIterable, Sendable, Codable {
    case teal, ochre, berry, moss, sky, slate

    public init(from decoder: any Decoder) throws {
        self = ProfileColor(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .teal
    }
}

/// Profile picture: an SF symbol with color or your own image. The image itself is stored as a PNG in the
/// profile folder (`ProfileStore.avatarURL(for:)`), not in the JSON file.
public enum ProfileAvatar: Hashable, Sendable, Codable {
    case symbol(String, ProfileColor)
    case image

    /// Suggestions for selection (the interface may allow for additional symbols).
    public static let suggestedSymbols = ["person.fill", "music.note", "pianokeys", "star.fill", "heart.fill",
                                          "leaf.fill", "pawprint.fill", "sun.max.fill", "moon.fill", "bolt.fill"]

    /// Standard image of the n-th profile (0-based): Change the icon and color so that new profiles are
    /// distinguishable at a glance.
    public static func standard(index: Int) -> ProfileAvatar {
        let colors = ProfileColor.allCases
        let i = max(0, index)
        return .symbol(suggestedSymbols[i % suggestedSymbols.count], colors[i % colors.count])
    }

    private enum CodingKeys: String, CodingKey { case kind, symbol, color }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if try c.decodeIfPresent(String.self, forKey: .kind) == "image" {
            self = .image
            return
        }
        let symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? ""
        self = .symbol(symbol.isEmpty ? Self.suggestedSymbols[0] : symbol,
                       try c.decodeIfPresent(ProfileColor.self, forKey: .color) ?? .teal)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .symbol(let name, let color):
            try c.encode("symbol", forKey: .kind)
            try c.encode(name, forKey: .symbol)
            try c.encode(color, forKey: .color)
        case .image:
            try c.encode("image", forKey: .kind)
        }
    }
}

/// An entry in the profile list.
public struct ProfileEntry: Codable, Hashable, Sendable, Identifiable {
    /// `ProfileList.mainID` or a UUID (also folder name under `Profile/`).
    public let id: String
    public var name: String
    public var avatar: ProfileAvatar
    public let createdAt: Date

    public init(id: String, name: String, avatar: ProfileAvatar, createdAt: Date) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.createdAt = createdAt
    }

    public var isMain: Bool { id == ProfileList.mainID }
}

/// Error when creating, renaming or deleting profiles (texts for the surface).
public enum ProfileError: LocalizedError, Equatable, Sendable {
    case emptyName
    case duplicateName(String)
    case limitReached
    case mainProfileCannotBeDeleted
    case unknownProfile(String)
    case unreadableImage
    /// The app is just starting up again (profile change, reset, restore).
    case relaunching
    /// A data work (`DataWork`) is currently running; the text says which one.
    case busy(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Please enter a name."
        case .duplicateName(let name): return "There is already a profile “\(name)”."
        case .limitReached: return "There can be at most \(ProfileList.maxProfiles) profiles."
        case .mainProfileCannotBeDeleted:
            return "The first profile can't be deleted – it contains the microphone and keyboard calibration. You can reset and rename it."
        case .unknownProfile: return "This profile no longer exists."
        case .unreadableImage: return "The image can't be read. Please choose another one (e.g. JPEG or PNG)."
        case .relaunching: return "Pianostride is relaunching. Please wait a moment."
        case .busy(let text): return text
        }
    }
}

/// The profile list (`profiles.json`): pure values and rules, without file access.
public struct ProfileList: Codable, Hashable, Sendable {
    /// Format version of `profiles.json` (for future extensions).
    public static let currentVersion = 1
    public static let maxProfiles = 5
    /// Identification of the first profile: the previous data directly in the data folder.
    public static let mainID = "main"
    public static let defaultMainName = "Profile 1"

    public private(set) var version: Int
    /// The first profile is always at the front, followed in the order of installation.
    public private(set) var profiles: [ProfileEntry]
    public private(set) var selectedID: String
    /// At startup, ask who is practicing (the selection only shows the surface when there is more than one
    /// profile).
    public var askOnLaunch: Bool

    /// Without `profiles.json`: exactly one profile with the current data. The name comes from
    /// `profile.displayName` in the database, otherwise "Profile 1".
    public static func standard(mainName: String?, createdAt: Date = Date()) -> ProfileList {
        let trimmed = mainName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let main = ProfileEntry(id: mainID, name: trimmed.isEmpty ? defaultMainName : trimmed,
                                avatar: .standard(index: 0), createdAt: createdAt)
        return ProfileList(version: currentVersion, profiles: [main], selectedID: mainID, askOnLaunch: true)
    }

    private init(version: Int, profiles: [ProfileEntry], selectedID: String, askOnLaunch: Bool) {
        self.version = version
        self.profiles = profiles
        self.selectedID = selectedID
        self.askOnLaunch = askOnLaunch
    }

    private enum CodingKeys: String, CodingKey { case version, profiles, selectedID, askOnLaunch }

    /// Reads tolerantly and cleans up: Entries with an invalid identifier (which could be used as a folder
    /// name to access the data folder) are removed, duplicate identifiers count once, the first profile is
    /// always there and at the front, and an unknown selection becomes the first profile.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try c.decodeIfPresent([ProfileEntry].self, forKey: .profiles) ?? []
        var seen = Set<String>()
        var entries: [ProfileEntry] = []
        for var entry in decoded where Self.isValidID(entry.id) && seen.insert(entry.id).inserted {
            if entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entry.name = entry.isMain ? Self.defaultMainName : "Profile \(entries.count + 1)"
            }
            entries.append(entry)
        }
        if let i = entries.firstIndex(where: \.isMain) {
            entries.insert(entries.remove(at: i), at: 0)
        } else {
            entries.insert(Self.standard(mainName: nil).profiles[0], at: 0)
        }
        let selected = try c.decodeIfPresent(String.self, forKey: .selectedID) ?? Self.mainID
        self.init(version: try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion,
                  profiles: entries,
                  selectedID: entries.contains { $0.id == selected } ? selected : Self.mainID,
                  askOnLaunch: try c.decodeIfPresent(Bool.self, forKey: .askOnLaunch) ?? true)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(selectedID, forKey: .selectedID)
        try c.encode(askOnLaunch, forKey: .askOnLaunch)
    }

    /// Only `main` and UUIDs are allowed: The identifier is used as the folder name under `Profile/`.
    public static func isValidID(_ id: String) -> Bool {
        id == mainID || UUID(uuidString: id) != nil
    }

    public var selected: ProfileEntry { profile(selectedID) ?? profiles[0] }
    public var main: ProfileEntry { profiles[0] }
    public func profile(_ id: String) -> ProfileEntry? { profiles.first { $0.id == id } }
    public var canAddProfile: Bool { profiles.count < Self.maxProfiles }

    /// Trimmed name, if it is not empty and no other profile (without capitalization) is named that way.
    /// `excluding`: the profile that is being renamed.
    public func validatedName(_ raw: String, excluding id: String? = nil) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProfileError.emptyName }
        if profiles.contains(where: { $0.id != id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            throw ProfileError.duplicateName(name)
        }
        return name
    }

    /// Create a profile (up to `maxProfiles`). Without an image, it will get the next standard icon.
    @discardableResult
    public mutating func add(name: String, avatar: ProfileAvatar? = nil, id: String = UUID().uuidString,
                             now: Date = Date()) throws -> ProfileEntry {
        guard canAddProfile else { throw ProfileError.limitReached }
        precondition(Self.isValidID(id) && id != Self.mainID && profile(id) == nil, "Profile ID must be a new UUID")
        let entry = ProfileEntry(id: id, name: try validatedName(name), avatar: avatar ?? .standard(index: profiles.count),
                                 createdAt: now)
        profiles.append(entry)
        return entry
    }

    public mutating func rename(_ id: String, to name: String) throws {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.unknownProfile(id) }
        profiles[i].name = try validatedName(name, excluding: id)
    }

    public mutating func setAvatar(_ avatar: ProfileAvatar, for id: String) throws {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.unknownProfile(id) }
        profiles[i].avatar = avatar
    }

    public mutating func select(_ id: String) throws {
        guard profile(id) != nil else { throw ProfileError.unknownProfile(id) }
        selectedID = id
    }

    /// Remove a profile from the list (never the first); if it was selected, the first one applies
    /// afterwards.
    public mutating func remove(_ id: String) throws {
        guard id != Self.mainID else { throw ProfileError.mainProfileCannotBeDeleted }
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.unknownProfile(id) }
        profiles.remove(at: i)
        if selectedID == id { selectedID = Self.mainID }
    }
}

/// Reads and writes `profiles.json` and knows the profile folders.
public struct ProfileStore: Sendable {
    public static let fileName = "profiles.json"
    public static let profilesDirectoryName = "Profile"
    /// Image of the first profile directly in the data folder (its data are also there).
    public static let mainAvatarFileName = "avatar-main.png"
    public static let avatarFileName = "avatar.png"
    /// Profile pictures are resized to this edge length: large enough for any display, small enough for
    /// backup cameras.
    public static let avatarMaxPixelSize = 512

    /// App data folder (= layout of the first profile).
    public let rootLayout: StorageLayout

    public init(rootLayout: StorageLayout) {
        self.rootLayout = rootLayout
    }

    public var fileURL: URL { rootLayout.rootDirectory.appendingPathComponent(Self.fileName) }
    public var profilesDirectory: URL {
        rootLayout.rootDirectory.appendingPathComponent(Self.profilesDirectoryName, isDirectory: true)
    }

    /// Folder of a profile: the first profile is the data folder itself. An invalid identifier gives nil – it
    /// must never become a path (deletion!).
    public func directory(for id: String) -> URL? {
        guard ProfileList.isValidID(id) else { return nil }
        if id == ProfileList.mainID { return rootLayout.rootDirectory }
        return profilesDirectory.appendingPathComponent(id, isDirectory: true)
    }

    /// Data structure of a profile: own database, `Library/` and `Recordings/`, but always the common
    /// `Calibration/` (sound templates belong to the device). Unallowed identifier → first profile.
    public func layout(for id: String) -> StorageLayout {
        guard id != ProfileList.mainID, let dir = directory(for: id) else { return rootLayout }
        return StorageLayout(rootDirectory: dir, calibrationDirectory: rootLayout.calibrationDirectory)
    }

    public func avatarURL(for id: String) -> URL? {
        if id == ProfileList.mainID { return rootLayout.rootDirectory.appendingPathComponent(Self.mainAvatarFileName) }
        return directory(for: id)?.appendingPathComponent(Self.avatarFileName)
    }

    /// The saved list; nil if `profiles.json` does not (yet) exist. Throws an error if the file is unreadable
    /// – the caller decides how to proceed (the file remains unchanged).
    public func load(fileManager fm: FileManager = .default) throws -> ProfileList? {
        guard fm.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try Self.decoder.decode(ProfileList.self, from: data)
    }

    /// List for app startup: like `load`, but an unreadable file is saved aside under
    /// “profiles-unreadable-<time>.json” and it proceeds with nil (only the first profile). Why not just
    /// continue with the broken file? When saving next, it would be overwritten; this way it remains for
    /// reference, and the folders for the other profiles remain untouched anyway.
    public func loadForLaunch(now: Date = Date(), fileManager fm: FileManager = .default) -> (list: ProfileList?, setAside: URL?) {
        do {
            return (try load(fileManager: fm), nil)
        } catch {
            let aside = rootLayout.rootDirectory.appendingPathComponent(
                "profiles-unreadable-\(UpdateBackup.folderName(for: now)).json")
            if (try? fm.moveItem(at: fileURL, to: aside)) != nil { return (nil, aside) }
            return (nil, nil)
        }
    }

    /// Type atomically (first a helper file, then replace): A crash in the middle of typing never leaves a
    /// half-finished list.
    public func save(_ list: ProfileList) throws {
        try FileManager.default.createDirectory(at: rootLayout.rootDirectory, withIntermediateDirectories: true)
        try Self.encoder.encode(list).write(to: fileURL, options: .atomic)
    }

    /// Copies an image as PNG (maximum `avatarMaxPixelSize` pixels edge length) into the profile folder. The
    /// original remains where it is; an existing profile picture is replaced.
    public func importAvatarImage(from source: URL, for id: String) throws {
        guard let target = avatarURL(for: id) else { throw ProfileError.unknownProfile(id) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.avatarMaxPixelSize,
        ]
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
        else { throw ProfileError.unreadableImage }
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".avatar-\(UUID().uuidString).png")
        defer { try? fm.removeItem(at: temporary) }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw ProfileError.unreadableImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ProfileError.unreadableImage }
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: target)
        }
    }

    /// Removes the profile picture (for example, when switching back to an icon).
    public func removeAvatarImage(for id: String) {
        guard let url = avatarURL(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
