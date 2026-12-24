import Foundation
import GRDB

/// Access to the app's local SQLite database.
///
/// Why SQLite/GRDB instead of JSON files or SwiftData?
/// - Dashboard queries (error rate per key over tens of thousands of score events, best performances per game
///   mode) are a few lines and fast in SQL; with JSON you would have to load everything.
/// - Transactions: A try with note events will not be saved at all, even if the app is ended in the middle of
///   practicing.
/// - SwiftData/Core Data binds the model to the app target and the main actor context; GRDB runs in `swift
///   test` without Xcode and provides a consistent snapshot for the ZIP backup with `backup(to:)`.
///
/// `AppDatabase` is a lightweight value (`Sendable`) to a `DatabaseWriter`: file-based a `DatabasePool` (WAL,
/// parallel reading while writing — important because the dashboard should read while a practice session is
/// storing attempts), in tests a `DatabaseQueue` in memory.
public struct AppDatabase: Sendable {
    /// Current schema version (number of registered migrations). It is in the backup manifest and prevents an
    /// older app from backing up a newer app.
    public static var schemaVersion: Int { migrationIdentifiers.count }

    public let writer: any DatabaseWriter
    public var reader: any DatabaseReader { writer }

    /// Takes over any writer and migrates him to the current state.
    ///
    /// A database with unknown (newer) migrations is rejected instead of being opened: GRDB would silently
    /// accept them, and an older app (e.g., after playing back an old version) could write data into tables
    /// whose meaning has since changed.
    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        let superseded: Bool
        do {
            superseded = try writer.read { db in try Self.migrator.hasBeenSuperseded(db) }
        } catch {
            throw StorageError.databaseUnavailable(String(describing: error))
        }
        if superseded { throw StorageError.databaseFromNewerApp }
        do {
            try Self.migrator.migrate(writer)
        } catch {
            throw StorageError.databaseUnavailable(String(describing: error))
        }
    }

    /// Opens (or creates) the database at `url` as a `DatabasePool` in WAL mode.
    public static func open(at url: URL) throws -> AppDatabase {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            throw StorageError.storageUnavailable(error.localizedDescription)
        }
        let pool: DatabasePool
        do {
            pool = try DatabasePool(path: url.path, configuration: makeConfiguration())
        } catch {
            throw StorageError.databaseUnavailable(String(describing: error))
        }
        return try AppDatabase(pool)
    }

    /// Open the database in the data folder (create the folder if necessary).
    public static func open(layout: StorageLayout) throws -> AppDatabase {
        try layout.createDirectories()
        return try open(at: layout.databaseURL)
    }

    /// App's standard database at `Application Support/Tastenweg/tastenweg.sqlite`.
    public static func openStandard() throws -> AppDatabase {
        try open(layout: .standard())
    }

    /// Private in-memory database (for testing and previewing).
    public static func inMemory() throws -> AppDatabase {
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(configuration: makeConfiguration())
        } catch {
            throw StorageError.databaseUnavailable(String(describing: error))
        }
        return try AppDatabase(queue)
    }

    /// Configuration of all connections.
    ///
    /// - Foreign keys on: Cascades (attempt → error events) and `SET NULL` (record → attempt) only work with
    ///   that.
    /// - The WAL mode comes from the `DatabasePool` itself; a `DatabaseQueue` in memory cannot have WAL and
    ///   remains in standard mode.
    /// - Deliberately *no* `eraseDatabaseOnSchemaChange`, not even in DEBUG: The developer practices with
    ///   debug builds themselves — a changed schema would delete real practice history. Schema changes are
    ///   only made through new, named migrations.
    public static func makeConfiguration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.label = "Pianostride"
        // Wait briefly instead of immediately returning SQLITE_BUSY, for example, if a diagnostic tool is
        // currently reading the file.
        config.busyMode = .timeout(5)
        return config
    }

    /// Close all connections. After that, this value can no longer be used.
    public func close() throws {
        try writer.close()
    }

    /// Observes the result of `fetch` and returns a new value for each relevant change (same values are
    /// suppressed).
    ///
    /// For SwiftUI: `for try await value in db.observe { … } { … }` in a `.task` modifier. The values arrive
    /// in the cooperative thread pool; the view handles them on the main actor. The first value arrives
    /// immediately.
    public func observe<Value: Sendable & Equatable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncValueObservation<Value> {
        ValueObservation.tracking(fetch).removeDuplicates().values(in: reader)
    }
}

// MARK: - Repositories

extension AppDatabase {
    public var profile: ProfileRepository { ProfileRepository(self) }
    public var lessons: LessonProgressRepository { LessonProgressRepository(self) }
    public var pieces: PieceProgressRepository { PieceProgressRepository(self) }
    public var practice: PracticeRepository { PracticeRepository(self) }
    public var statistics: StatisticsRepository { StatisticsRepository(self) }
    public var srs: SRSCardRepository { SRSCardRepository(self) }
    public var games: GameScoreRepository { GameScoreRepository(self) }
    public var library: LibraryRepository { LibraryRepository(self) }
    public var recordings: RecordingRepository { RecordingRepository(self) }
    public var calibrations: CalibrationRepository { CalibrationRepository(self) }
    public var achievements: AchievementRepository { AchievementRepository(self) }
    public var dailyPlans: DailyPlanRepository { DailyPlanRepository(self) }
}
