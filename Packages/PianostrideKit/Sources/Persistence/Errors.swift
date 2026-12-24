import Foundation

/// Data storage errors (database, paths, validation).
///
/// Why not provide your own errors instead of SQLite's `DatabaseError`s? For example, SQLite reports "CHECK
/// constraint failed: stars"—which is unusable for the user interface and in English. Therefore, the records
/// check their values themselves before saving (`willSave`) and throw understandable German messages; the
/// CHECK constraints in the schema remain as the last line of defense for data that does not pass through the
/// records (e.g., from a backup).
///
/// Name deliberately not `PersistenceError`: GRDB exports a similarly named (deprecated) alias for
/// `RecordError`; any code that imports both modules would otherwise have to qualify the name fully.
public enum StorageError: LocalizedError, Equatable, Sendable {
    /// There is no record that relates to an operation.
    case notFound(String)
    /// A field has an invalid value.
    case invalidValue(String)
    /// A saved file path would run from the data directory.
    case unsafePath(String)
    /// The data directory cannot be created or found.
    case storageUnavailable(String)
    /// The database file cannot be opened or migrated to the current state.
    case databaseUnavailable(String)
    /// The database contains migrations that this app version does not know.
    case databaseFromNewerApp

    public var errorDescription: String? {
        switch self {
        case .databaseUnavailable(let detail): return "The database could not be opened: \(detail)."
        case .databaseFromNewerApp:
            return "The data comes from a newer version of Pianostride. Please update the app – the data stays unchanged."
        case .notFound(let what): return "Not found: \(what)."
        case .invalidValue(let detail): return "Invalid value: \(detail)."
        case .unsafePath(let path): return "Illegal file path “\(path)” (must be relative and must not leave the data directory with “..”)."
        case .storageUnavailable(let detail): return "The data folder is not available: \(detail)."
        }
    }
}

/// Error reading or writing ZIP archives.
public enum ZipError: LocalizedError, Equatable, Sendable {
    case notAZipArchive
    case truncated(String)
    case unsupportedMethod(entry: String, method: UInt16)
    case encrypted(String)
    case zip64NotSupported
    case multiVolumeNotSupported
    case unsupportedEntryType(String)
    case checksumMismatch(String)
    case sizeMismatch(String)
    case unsafeEntryPath(String)
    case invalidEntryName(String)
    case duplicateEntry(String)
    case entryTooLarge(String)
    case archiveTooLarge
    case decompressionFailed(String)
    case alreadyFinished
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .notAZipArchive: return "The file is not a valid ZIP archive."
        case .truncated(let detail): return "The ZIP archive is incomplete or damaged (\(detail))."
        case .unsupportedMethod(let entry, let method):
            return "“\(entry)” is compressed with an unsupported method (\(method)). Supported are “stored” and “deflate”."
        case .encrypted(let entry): return "“\(entry)” is encrypted; encrypted archives are not supported."
        case .zip64NotSupported: return "ZIP64 archives (over 4 GB or more than 65,535 entries) are not supported."
        case .multiVolumeNotSupported: return "Multi-part ZIP archives are not supported."
        case .unsupportedEntryType(let entry): return "“\(entry)” is a symbolic link or a special file and will not be unpacked."
        case .checksumMismatch(let entry): return "Checksum error in “\(entry)” – the archive is damaged."
        case .sizeMismatch(let entry): return "The size given for “\(entry)” is wrong – the archive is damaged."
        case .unsafeEntryPath(let entry): return "Illegal path in the archive: “\(entry)”."
        case .invalidEntryName(let entry): return "Invalid file name in the archive: “\(entry)”."
        case .duplicateEntry(let entry): return "The entry “\(entry)” appears twice in the archive."
        case .entryTooLarge(let entry): return "“\(entry)” is larger than 4 GB and can't be written to the archive."
        case .archiveTooLarge: return "The archive would exceed 4 GB or contain more than 65,535 entries."
        case .decompressionFailed(let entry): return "“\(entry)” could not be unpacked."
        case .alreadyFinished: return "The ZIP archive has already been finished."
        case .io(let detail): return "File error while processing the archive: \(detail)."
        }
    }
}

/// Error during backup and restore.
public enum BackupError: LocalizedError, Equatable, Sendable {
    case manifestMissing
    case manifestInvalid(String)
    case unknownFormat(String)
    case newerFormat(backup: Int, supported: Int)
    case newerSchema(backup: Int, supported: Int)
    case databaseMissing
    case invalidDatabase(String)
    case insufficientSpace(needed: Int64, available: Int64)
    case backupFailed(String)
    case restoreFailed(String)
    case rollbackFailed(String)
    /// The current state could not be saved before restoring all profiles (nothing was replaced).
    case safetyCopyFailed(String)
    /// The backup (`archived` profiles) plus the profiles that only exist here would be more than
    /// `maxProfiles`.
    case tooManyProfiles(archived: Int, localOnly: [String])

    public var errorDescription: String? {
        switch self {
        case .manifestMissing:
            return "The file is not a Pianostride backup (manifest.json is missing)."
        case .manifestInvalid(let detail):
            return "The description of the backup (manifest.json) is faulty: \(detail)."
        case .unknownFormat(let format):
            return "Unknown backup format “\(format)”."
        case .newerFormat(let backup, let supported):
            return "The backup has format version \(backup); this app version only knows up to \(supported). Please update the app."
        case .newerSchema(let backup, let supported):
            return "The backup comes from a newer app version (database schema \(backup), supported up to \(supported)). Please update the app."
        case .databaseMissing:
            return "The backup contains no database."
        case .invalidDatabase(let detail):
            return "The database in the backup is damaged or invalid: \(detail)."
        case .insufficientSpace(let needed, let available):
            let format = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
            return "Not enough free disk space: about \(format(needed)) needed, \(format(available)) free."
        case .backupFailed(let detail):
            return "The backup could not be created: \(detail)."
        case .restoreFailed(let detail):
            return "Restoring failed; the existing data is unchanged. (\(detail))"
        case .rollbackFailed(let detail):
            return "Restoring failed and could not be undone completely: \(detail)."
        case .safetyCopyFailed(let detail):
            return "No safety copy of the existing data could be made before restoring – nothing was changed. (\(detail))"
        case .tooManyProfiles(let archived, let localOnly):
            let names = localOnly.map { "“\($0)”" }.joined(separator: ", ")
            return "The backup contains \(archived) profiles, plus \(names) – profiles that exist only on this Mac. "
                + "Together that would be more than \(ProfileList.maxProfiles); nothing was changed. If you no longer need "
                + "one of them, you can delete it first (Pianostride makes a safety copy)."
        }
    }
}
