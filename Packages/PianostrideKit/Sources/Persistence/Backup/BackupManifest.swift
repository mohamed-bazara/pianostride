import Foundation

/// Description of a backup (`manifest.json` in the ZIP).
///
/// Two separate version numbers because they protect different things:
/// - `formatVersion` describes the *structure of the archive* (which files where). Only if it changes can an
///   older app not read the backup at all.
/// - `schemaVersion` describes the *database*. An older backup is restored via migration; a newer one is
///   rejected because the old app does not recognize its tables and loses data.
public struct BackupManifest: Codable, Hashable, Sendable {
    public static let fileName = "manifest.json"
    public static let formatIdentifier = "tastenweg-backup"
    public static let currentFormatVersion = 1

    public var format: String
    public var formatVersion: Int
    /// Version of the app that created the backup (for display only).
    public var appVersion: String
    public var schemaVersion: Int
    /// Applied migrations of the backed-up database (diagnostics).
    public var migrations: [String]
    public var createdAt: Date
    /// Name of the database file in the archive.
    public var databaseFile: String
    /// Co-secured folders (relative to the data folder).
    public var directories: [String]
    /// Identifiers of the other profiles under `Profile/<Kennung>/` – only in backups of all profiles
    /// (`BackupService.createFullBackup`), otherwise nil. Older app versions do not know this field and only
    /// record the first profile; therefore `formatVersion` remains 1.
    public var profiles: [String]?
    /// Other profiles whose database could not be read during the backup and therefore are missing (nil:
    /// none).
    public var skippedProfiles: [String]?

    /// Does the backup include all profiles including profile list and UserDefaults values?
    public var isFullBackup: Bool { profiles != nil }

    public init(appVersion: String, schemaVersion: Int, migrations: [String], createdAt: Date,
                format: String = BackupManifest.formatIdentifier,
                formatVersion: Int = BackupManifest.currentFormatVersion,
                databaseFile: String = StorageLayout.databaseFileName,
                directories: [String] = StorageLayout.dataDirectoryNames, profiles: [String]? = nil) {
        self.format = format
        self.formatVersion = formatVersion
        self.appVersion = appVersion
        self.schemaVersion = schemaVersion
        self.migrations = migrations
        self.createdAt = createdAt
        self.databaseFile = databaseFile
        self.directories = directories
        self.profiles = profiles
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> BackupManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BackupManifest.self, from: data)
        } catch let error as DecodingError {
            throw BackupError.manifestInvalid(Self.describe(error))
        } catch {
            throw BackupError.manifestInvalid(error.localizedDescription)
        }
    }

    /// Test whether this app version can play back the backup.
    func validate() throws {
        guard format == Self.formatIdentifier else { throw BackupError.unknownFormat(format) }
        guard formatVersion >= 1 else { throw BackupError.manifestInvalid("Format version \(formatVersion)") }
        guard formatVersion <= Self.currentFormatVersion else {
            throw BackupError.newerFormat(backup: formatVersion, supported: Self.currentFormatVersion)
        }
        guard schemaVersion >= 1 else { throw BackupError.manifestInvalid("Schema version \(schemaVersion)") }
        guard schemaVersion <= AppDatabase.schemaVersion else {
            throw BackupError.newerSchema(backup: schemaVersion, supported: AppDatabase.schemaVersion)
        }
        guard databaseFile == StorageLayout.databaseFileName else {
            throw BackupError.manifestInvalid("unexpected database file “\(databaseFile)”")
        }
        // Identifiers will be converted to folder names: never allow anything like “..” or a path.
        if let profiles, profiles.contains(where: { !ProfileList.isValidID($0) || $0 == ProfileList.mainID })
            || Set(profiles ?? []).count != (profiles ?? []).count {
            throw BackupError.manifestInvalid("invalid profile ID")
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): return "Field “\(key.stringValue)” is missing"
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return "Field “\(path)” has a wrong type"
        case .dataCorrupted(let context):
            return context.codingPath.isEmpty
                ? "not valid JSON"
                : "Field “\(context.codingPath.map(\.stringValue).joined(separator: "."))” is invalid"
        @unknown default: return "unreadable"
        }
    }
}

/// Quick information about a backup file (for the confirmation dialog before restoring).
public struct BackupSummary: Hashable, Sendable {
    public var manifest: BackupManifest
    /// Number of files in the user folders.
    public var fileCount: Int
    /// Sum of the original sizes of the database and user files in bytes (excluding manifest and foreign
    /// entries such as `__MACOSX/`).
    public var totalBytes: Int64
}

/// Result of a restoration.
public struct RestoreReport: Hashable, Sendable {
    public var manifest: BackupManifest
    /// Number of restored files in user folders.
    public var restoredFileCount: Int
}
