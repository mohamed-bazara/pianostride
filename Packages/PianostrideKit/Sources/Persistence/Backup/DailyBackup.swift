import Foundation

/// Daily backup of all profiles as ZIP in `~/Documents/.Tastenweg.nosync/`.
///
/// Why there and not in the app container? Time Machine backs up the “Documents” folder for the user every
/// day; a backup there also survives a accidentally deleted app directory. The dot at the beginning hides the
/// folder in Finder (like `.PrivacyTimeTracker.nosync` “wrong”), `.nosync` prevents iCloud Drive from
/// uploading it—the data remains on this Mac.
///
/// Rules:
/// - One file per day: "Pianostride backup 2026-11-28.zip" (a second one on the same day replaces the
///   first).
/// - Due if the latest file is older than `interval` (20 hours) – this way the daily backup doesn't always
///   get pushed further back if the app is opened a little earlier each day.
/// - The latest `keep` (7) are kept; only files whose name exactly follows this pattern are deleted.
/// - First write it under a temporary name in the same folder, then rename it: A half-written file (crash,
///   full disk) never looks like a backup.
public struct DailyBackup: Sendable {
    public static let folderName = ".Tastenweg.nosync"
    public static let keep = 7
    public static let interval: TimeInterval = 20 * 3600
    static let filePrefix = "Pianostride Backup "
    /// Prefix used by the German versions of the app. Those files are still found, restored and cleaned up.
    static let legacyFilePrefix = "Tastenweg-Sicherung "
    static let partialPrefix = ".unfertig-"
    /// Older helper files come from a failed run and are deleted.
    static let partialMaxAge: TimeInterval = 3600

    public let folder: URL

    public init(folder: URL) {
        self.folder = folder.standardizedFileURL
    }

    /// `~/Documents/.Tastenweg.nosync` in the *real* user directory – `NSHomeDirectory()` showed in the
    /// sandbox in the app's container (exception privilege applies to the real path).
    public static func standardFolder(home: URL = realHomeDirectory) -> URL {
        home.appendingPathComponent("Documents", isDirectory: true).appendingPathComponent(folderName, isDirectory: true)
    }

    public static var realHomeDirectory: URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// "Pianostride backup 2026-11-28.zip" (Day in the app calendar).
    public static func fileName(for date: Date, calendar: Calendar = .pianostride()) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return filePrefix + String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0) + ".zip"
    }

    /// Only files that create this feature.
    static func isBackupName(_ name: String) -> Bool {
        day(ofBackupNamed: name) != nil
    }

    /// The date part of a backup file name ("2026-11-28"), for the current and the old prefix.
    static func day(ofBackupNamed name: String) -> Substring? {
        guard let prefix = [filePrefix, legacyFilePrefix].first(where: name.hasPrefix) else { return nil }
        let rest = name.dropFirst(prefix.count)
        guard rest.range(of: #"^\d{4}-\d{2}-\d{2}\.zip$"#, options: .regularExpression) != nil else { return nil }
        return rest.dropLast(4)
    }

    static func isPartialName(_ name: String) -> Bool {
        name.range(of: #"^\.unfertig-[0-9A-Fa-f-]{36}\.zip$"#, options: .regularExpression) != nil
    }

    /// Daily backups, latest first (the date in the name determines the chronological order).
    public func backups(fileManager fm: FileManager = .default) -> [URL] {
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter(Self.isBackupName)
            .sorted { (Self.day(ofBackupNamed: $0) ?? "", $0) > (Self.day(ofBackupNamed: $1) ?? "", $1) }
            .map { folder.appendingPathComponent($0) }
    }

    /// When the latest backup was written (file change date).
    public func newestBackupDate(fileManager fm: FileManager = .default) -> Date? {
        guard let newest = backups(fileManager: fm).first else { return nil }
        return (try? fm.attributesOfItem(atPath: newest.path))?[.modificationDate] as? Date
    }

    /// Due without backup, after `interval` – or if the latest one is from the future (the watch was set
    /// back): otherwise there would be no new one until that time.
    public static func isDue(lastBackup: Date?, now: Date) -> Bool {
        guard let lastBackup else { return true }
        return now.timeIntervalSince(lastBackup) >= interval || lastBackup > now
    }

    /// Where the user has granted access when macOS has denied it (privacy request declined).
    public static let permissionHint = "To allow it: System Settings → Privacy & Security → Files & Folders "
        + "→ Pianostride → Documents."

    /// Did macOS deny access (privacy for “Documents”, file permissions)? Also as the underlying error.
    public static func isPermissionDenied(_ error: any Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain:
            if [CocoaError.fileReadNoPermission.rawValue, CocoaError.fileWriteNoPermission.rawValue].contains(error.code) {
                return true
            }
        case NSPOSIXErrorDomain:
            if [Int(EPERM), Int(EACCES)].contains(error.code) { return true }
        default:
            break
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? any Error { return isPermissionDenied(underlying) }
        return false
    }

    public func isDue(now: Date = Date(), fileManager fm: FileManager = .default) -> Bool {
        Self.isDue(lastBackup: newestBackupDate(fileManager: fm), now: now)
    }

    /// Create the folder, have `write` write the backup under a temporary name, rename it (replace one from
    /// the same day), and clean up.
    /// - Returns: the finished file.
    @discardableResult
    public func write(now: Date = Date(), calendar: Calendar = .pianostride(), fileManager fm: FileManager = .default,
                      _ write: (URL) throws -> Void) throws -> URL {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        removeStalePartials(now: now, fileManager: fm)
        let partial = folder.appendingPathComponent("\(Self.partialPrefix)\(UUID().uuidString).zip")
        let target = folder.appendingPathComponent(Self.fileName(for: now, calendar: calendar))
        do {
            try write(partial)
            // rename(2) replaces an existing file atomically: there is never a moment without a backup of the
            // day.
            guard Foundation.rename(partial.path, target.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path,
                                                               NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)])
            }
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
        // Otherwise, the file will contain the change date from the letter - here the time of backup counts.
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
        prune(keeping: target, fileManager: fm)
        return target
    }

    /// Deletes the oldest files beyond `keep` – never the one just written (not even if the clock was reset
    /// and your name is therefore not the latest), never foreign files.
    func prune(keeping current: URL, fileManager fm: FileManager) {
        let currentPath = current.standardizedFileURL.path
        let others = backups(fileManager: fm).filter { $0.standardizedFileURL.path != currentPath }
        for file in others.dropFirst(Self.keep - 1) { try? fm.removeItem(at: file) }
    }

    /// Helper files from a terminated run. Stay young: A second app process (restarting when switching
    /// profiles) might be writing it itself.
    func removeStalePartials(now: Date, fileManager fm: FileManager) {
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where Self.isPartialName(name) {
            let url = folder.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? .distantPast
            if now.timeIntervalSince(modified) > Self.partialMaxAge { try? fm.removeItem(at: url) }
        }
    }
}
