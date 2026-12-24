import Foundation

/// Directory structure of local data:
///
/// ```
/// <Application Support>/Tastenweg/
///   tastenweg.sqlite (+ -wal, -shm)   database
///   Library/                         scores imported by the user
///   Recordings/                      own recordings
///   Calibration/                     sound templates of the 61-key calibration
///   profiles.json, avatar-main.png   profile list and picture of the first profile (`ProfileStore`)
///   Profile/<UUID>/                  other profiles: own database, Library/, Recordings/
/// ```
///
/// Another profile gets its own `StorageLayout` with `Profile/<UUID>/` as the root, but with the same
/// `Calibration/` as the first profile: the calibration belongs to the microphone and keyboard, not to the
/// person (`ProfileStore.layout(for:)`).
///
/// Why does the database only store paths *relative* to `Library/` or `Recordings/`? The sandbox container
/// path depends on the username and bundle ID; after restoring on another Mac or under another user, absolute
/// paths would be immediately invalid. Relative paths make the database and folders movable together —
/// exactly what the ZIP backup needs.
public struct StorageLayout: Sendable, Hashable {
    public static let databaseFileName = "tastenweg.sqlite"
    public static let libraryDirectoryName = "Library"
    public static let recordingsDirectoryName = "Recordings"
    public static let calibrationDirectoryName = "Calibration"
    /// Name of the subdirectory in Application Support.
    public static let appDirectoryName = "Tastenweg"

    public let rootDirectory: URL
    /// Calibration sound templates. Standard: `Calibration/` under the root; other profiles are shown in the
    /// common folder of the first profile.
    public let calibrationDirectory: URL

    public init(rootDirectory: URL, calibrationDirectory: URL? = nil) {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.calibrationDirectory = calibrationDirectory?.standardizedFileURL
            ?? self.rootDirectory.appendingPathComponent(Self.calibrationDirectoryName, isDirectory: true)
    }

    /// Default location: `Application Support/Tastenweg` — in the sandbox, it is automatically in the app's
    /// container. Create the folders.
    ///
    /// Note: In `swift test` (without sandbox), this would be the user's actual Application Support folder —
    /// tests therefore always use `StorageLayout(rootDirectory:)` with a temporary directory.
    public static func standard(fileManager: FileManager = .default) throws -> StorageLayout {
        let base: URL
        do {
            base = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true)
        } catch {
            throw StorageError.storageUnavailable(error.localizedDescription)
        }
        let layout = StorageLayout(rootDirectory: base.appendingPathComponent(appDirectoryName, isDirectory: true))
        try layout.createDirectories(fileManager: fileManager)
        return layout
    }

    public var databaseURL: URL { rootDirectory.appendingPathComponent(Self.databaseFileName) }
    public var libraryDirectory: URL {
        rootDirectory.appendingPathComponent(Self.libraryDirectoryName, isDirectory: true)
    }
    public var recordingsDirectory: URL {
        rootDirectory.appendingPathComponent(Self.recordingsDirectoryName, isDirectory: true)
    }

    /// The user data folders next to the database (order = order in the backup).
    public static let dataDirectoryNames = [libraryDirectoryName, recordingsDirectoryName, calibrationDirectoryName]

    /// Creates the root, library, recordings and calibration folders (idempotent).
    public func createDirectories(fileManager: FileManager = .default) throws {
        do {
            for dir in [rootDirectory, libraryDirectory, recordingsDirectory, calibrationDirectory] {
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        } catch {
            throw StorageError.storageUnavailable(error.localizedDescription)
        }
    }

    /// Absolute URL of a library file from `library_item.filePath`.
    public func libraryFileURL(forRelativePath path: String) throws -> URL {
        try Self.resolve(path, in: libraryDirectory)
    }

    /// Absolute URL of a recording from `recording.filePath`.
    public func recordingFileURL(forRelativePath path: String) throws -> URL {
        try Self.resolve(path, in: recordingsDirectory)
    }

    /// Absolute URL of `calibration_profile.templatesPath`.
    public func calibrationFileURL(forRelativePath path: String) throws -> URL {
        try Self.resolve(path, in: calibrationDirectory)
    }

    /// Checks for a relative path: no absolute paths, no `..`, no empty components. Protects against a
    /// manipulated backup accessing files outside the data directory via `filePath`.
    public static func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            throw StorageError.unsafePath(path)
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else {
            throw StorageError.unsafePath(path)
        }
    }

    static func resolve(_ path: String, in directory: URL) throws -> URL {
        try validateRelativePath(path)
        return directory.appendingPathComponent(path)
    }
}
