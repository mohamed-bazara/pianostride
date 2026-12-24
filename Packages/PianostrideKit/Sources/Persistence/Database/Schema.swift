import Foundation
import GRDB

/// Table names (in one place so that SQL statements and records match).
public enum TableName {
    public static let profile = "profile"
    public static let lessonProgress = "lesson_progress"
    public static let pieceProgress = "piece_progress"
    public static let practiceSession = "practice_session"
    public static let attempt = "attempt"
    public static let noteEvent = "note_event"
    public static let srsCard = "srs_card"
    public static let gameScore = "game_score"
    public static let libraryItem = "library_item"
    public static let recording = "recording"
    public static let calibrationProfile = "calibration_profile"
    public static let achievement = "achievement"
    public static let dailyPlan = "daily_plan"

    /// All tables of the current schema (for validation after restoration).
    public static let all = [profile, lessonProgress, pieceProgress, practiceSession, attempt, noteEvent,
                             srsCard, gameScore, libraryItem, recording, calibrationProfile, achievement, dailyPlan]

    /// Who belongs to each table – since there are profiles (`ProfileStore`). Every table from `all` appears
    /// exactly once here (a test checks this); a new table must be placed here.
    ///
    /// - Progress (per profile; “reset progress” clears exactly these tables): `profile` (XP, Level, Streak,
    ///   Weekly Goal), `lesson_progress`, `piece_progress`, `practice_session`, `attempt`, `note_event`,
    ///   `srs_card`, `game_score`, `achievement`, `daily_plan`.
    /// - User content (per profile, remains unchanged upon reset): `library_item` (imported notes),
    ///   `recording` (own recordings – their linkage to the attempt is resolved by `SET NULL`).
    /// - Device (only the database of the first profile is used, it applies to all profiles):
    ///   `calibration_profile` – The microphone and keyboard remain the same, regardless of who is practicing
    ///   (`DataService.deviceDatabase`).
    public static let roles: [String: TableRole] = [
        profile: .progress, lessonProgress: .progress, pieceProgress: .progress, practiceSession: .progress,
        attempt: .progress, noteEvent: .progress, srsCard: .progress, gameScore: .progress,
        achievement: .progress, dailyPlan: .progress,
        libraryItem: .userContent, recording: .userContent,
        calibrationProfile: .device,
    ]

    /// Progress tables in deletion order: dependent ones first (note events → attempts → sessions), then the
    /// rest in the order of `all`.
    public static var progressTablesInDeletionOrder: [String] {
        let first = [noteEvent, attempt, practiceSession]
        return first + all.filter { roles[$0] == .progress && !first.contains($0) }
    }
}

/// Assignment of a table (`TableName.roles`).
public enum TableRole: Sendable, Hashable {
    /// Learning level of a person: is deleted when resetting a profile.
    case progress
    /// Content created by the person (notes, recordings): remain when resetting.
    case userContent
    /// Applies to all profiles (used only in the database of the first profile) and is part of the device.
    case device
}

extension AppDatabase {
    /// Names of the migrations in order. `schemaVersion` == number.
    public static let migrationIdentifiers = ["v1"]

    /// All migrations of the app.
    ///
    /// Rules (the migrations are "frozen"):
    /// - A published migration will never be changed again, only new ones will be added.
    /// - Migrations do not use Swift types of the Records (no Enum `allCases`, no `Columns`): If an Enum case
    ///   is added later, "v1" must still generate exactly the old schema, otherwise the fresh and migrated
    ///   databases will differ.
    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1", migrate: createSchemaV1)
        return migrator
    }

    /// Schema v1.
    ///
    /// Column names in camelCase = Swift property names (Codable without CodingKeys), table names in
    /// snake_case. GRDB stores date fields as UTC text "YYYY-MM-DD HH:MM:SS.SSS" — lexicographically sortable
    /// and comparable.
    ///
    /// CHECK constraints are only for closed value ranges (medal, result, mode, hands, etc.) and numerical
    /// ranges. Open ranges (session type, game name, card type) remain open: In SQLite, a CHECK can only be
    /// changed later by rebuilding the table.
    static func createSchemaV1(_ db: Database) throws {
        try db.create(table: TableName.profile) { t in
            // Exactly one line: The app has a local profile (no multi-user operation).
            t.primaryKey("id", .integer).check { $0 == 1 }
            t.column("displayName", .text)
            t.column("createdAt", .datetime).notNull()
            t.column("namingStyle", .text).notNull().defaults(to: "german")
            t.column("xp", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("level", .integer).notNull().defaults(to: 1).check { $0 >= 0 }
            t.column("weeklyGoalDays", .integer).notNull().defaults(to: 3).check { $0 >= 1 && $0 <= 7 }
            t.column("streakWeeks", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("streakFreezes", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("lastPracticeDate", .text)
        }

        try db.create(table: TableName.lessonProgress) { t in
            t.primaryKey("lessonID", .text)
            t.column("stars", .integer).notNull().defaults(to: 0).check { $0 >= 0 && $0 <= 3 }
            t.column("bestAccuracy", .double).notNull().defaults(to: 0).check { $0 >= 0 && $0 <= 1 }
            t.column("bestTiming", .double).notNull().defaults(to: 0).check { $0 >= 0 && $0 <= 1 }
            t.column("attempts", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("firstCompletedAt", .datetime)
            t.column("lastPracticedAt", .datetime)
            t.column("unlocked", .boolean).notNull().defaults(to: false)
            t.column("skippedByTest", .boolean).notNull().defaults(to: false)
        }

        // No foreign key on library_item: Included pieces come from the app bundle, and the library index can
        // be rebuilt without losing progress (medals, repertoire) in a cascade.
        try db.create(table: TableName.pieceProgress) { t in
            t.primaryKey {
                t.column("pieceID", .text)
                t.column("variant", .text)
            }
            t.column("medal", .text).notNull().defaults(to: "none")
                .check { ["none", "bronze", "silver", "gold"].contains($0) }
            t.column("bestAccuracy", .double).notNull().defaults(to: 0).check { $0 >= 0 && $0 <= 1 }
            t.column("bestTiming", .double).notNull().defaults(to: 0).check { $0 >= 0 && $0 <= 1 }
            t.column("bestTempoPercent", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("sectionsJSON", .text).notNull().defaults(to: "[]").check(sql: "json_valid(sectionsJSON)")
            t.column("inRepertoire", .boolean).notNull().defaults(to: false)
            t.column("lastPracticedAt", .datetime)
            t.column("nextReviewAt", .datetime)
        }
        try db.create(index: "piece_progress_on_review", on: TableName.pieceProgress,
                      columns: ["inRepertoire", "nextReviewAt"])

        // AUTOINCREMENT: IDs of deleted sessions/attempts are never reused, so, for example, a recording with
        // an outdated attemptID is never linked to a different attempt.
        try db.create(table: TableName.practiceSession) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("startedAt", .datetime).notNull().indexed()
            t.column("endedAt", .datetime)
            t.column("kind", .text).notNull()
            t.column("refID", .text)
            t.column("activeSeconds", .double).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("xpEarned", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
        }

        try db.create(table: TableName.attempt) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("sessionID", .integer).notNull().indexed()
                .references(TableName.practiceSession, onDelete: .cascade)
            t.column("kind", .text).notNull().check { ["lesson", "piece", "game", "exercise"].contains($0) }
            t.column("refID", .text).notNull()
            t.column("mode", .text).notNull().check { ["wait", "tempo", "free"].contains($0) }
            t.column("hands", .text).notNull().check { ["right", "left", "both"].contains($0) }
            t.column("tempoPercent", .integer).notNull().defaults(to: 100).check { $0 > 0 }
            t.column("accuracy", .double).notNull().check { $0 >= 0 && $0 <= 1 }
            t.column("timing", .double).notNull().check { $0 >= 0 && $0 <= 1 }
            t.column("stars", .integer).notNull().defaults(to: 0).check { $0 >= 0 && $0 <= 3 }
            t.column("startedAt", .datetime).notNull().indexed()
            t.column("durationSeconds", .double).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("detailsJSON", .text).notNull().defaults(to: "{}").check(sql: "json_valid(detailsJSON)")
        }
        try db.create(index: "attempt_on_kind_refID", on: TableName.attempt, columns: ["kind", "refID"])

        // The largest table (one entry per expected/played note). `time` is relative to the start of the
        // attempt in seconds; the day assignment is done via attempt.startedAt so that not every row has to
        // contain an absolute date.
        try db.create(table: TableName.noteEvent) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("attemptID", .integer).notNull().indexed()
                .references(TableName.attempt, onDelete: .cascade)
            // NULL passes a CHECK (SQL logic), so BETWEEN is sufficient for optional columns.
            t.column("expectedMIDI", .integer).check(sql: "expectedMIDI BETWEEN 0 AND 127")
            t.column("playedMIDI", .integer).check(sql: "playedMIDI BETWEEN 0 AND 127")
            t.column("result", .text).notNull()
                .check { ["hit", "missed", "wrong", "early", "late"].contains($0) }
            t.column("deviationMs", .double)
            t.column("measureIndex", .integer)
            t.column("hand", .text).check(sql: "hand IN ('right', 'left')")
            t.column("time", .double).notNull()
            t.check(sql: "expectedMIDI IS NOT NULL OR playedMIDI IS NOT NULL")
        }
        try db.create(index: "note_event_on_expectedMIDI_result", on: TableName.noteEvent,
                      columns: ["expectedMIDI", "result"])

        try db.create(table: TableName.srsCard) { t in
            t.primaryKey("id", .text)
            t.column("kind", .text).notNull().indexed()
            t.column("due", .datetime).notNull().indexed()
            t.column("stability", .double).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("difficulty", .double).notNull().defaults(to: 0)
            t.column("reps", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("lapses", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("lastReview", .datetime)
            t.column("state", .text).notNull().defaults(to: "new")
                .check { ["new", "learning", "review", "relearning"].contains($0) }
        }

        try db.create(table: TableName.gameScore) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("game", .text).notNull()
            t.column("modeKey", .text).notNull()
            t.column("score", .integer).notNull()
            t.column("accuracy", .double).notNull().check { $0 >= 0 && $0 <= 1 }
            t.column("avgReactionMs", .double).notNull().check { $0 >= 0 }
            t.column("playedAt", .datetime).notNull().indexed()
            t.column("detailsJSON", .text).notNull().defaults(to: "{}").check(sql: "json_valid(detailsJSON)")
        }
        try db.create(index: "game_score_on_game_mode_score", on: TableName.gameScore,
                      columns: ["game", "modeKey", "score"])

        try db.create(table: TableName.libraryItem) { t in
            t.primaryKey("id", .text)
            t.column("title", .text).notNull()
            t.column("composer", .text)
            t.column("arranger", .text)
            t.column("sourceURL", .text)
            t.column("license", .text)
            t.column("verified", .boolean).notNull().defaults(to: false)
            t.column("verifiedNote", .text)
            t.column("difficulty", .integer).notNull().defaults(to: 1).check { $0 >= 0 }
            t.column("stage", .integer)
            t.column("keyName", .text)
            t.column("tempo", .double).check(sql: "tempo > 0")
            // Relative to Library/or bundle content, see StorageLayout.
            t.column("filePath", .text).notNull()
            // SHA-256 (hex) of file content: detects duplicate imports.
            t.column("fileHash", .text).notNull().indexed()
            // SET ZERO: If the original is removed, the (often self-created) simplified version remains as a
            // standalone piece.
            t.column("variantOf", .text).indexed().references(TableName.libraryItem, onDelete: .setNull)
            t.column("variantName", .text)
            t.column("userImported", .boolean).notNull().defaults(to: false)
            t.column("addedAt", .datetime).notNull()
            t.column("tags", .text).notNull().defaults(to: "[]")
                .check(sql: "json_valid(tags) AND json_type(tags) = 'array'")
        }

        // SET NULL instead of CASCADE: A capture is independent user work and should survive the cleanup of
        // the trial history.
        try db.create(table: TableName.recording) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("attemptID", .integer).indexed().references(TableName.attempt, onDelete: .setNull)
            t.column("filePath", .text).notNull()
            t.column("durationSeconds", .double).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("createdAt", .datetime).notNull().indexed()
            t.column("title", .text)
        }

        try db.create(table: TableName.calibrationProfile) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("inputDeviceUID", .text).notNull().indexed()
            t.column("inputKind", .text).notNull().check { ["mic", "cable"].contains($0) }
            t.column("noiseFloorDB", .double).notNull()
            t.column("gainDB", .double)
            t.column("latencyMs", .double).notNull().check { $0 >= 0 }
            t.column("tuningCents", .double).notNull().defaults(to: 0)
            t.column("templatesPath", .text)
            t.column("createdAt", .datetime).notNull()
            t.column("isActive", .boolean).notNull().defaults(to: false)
        }
        // At most one active calibration per input device - forced by the database, not just by the
        // repository logic (partial index).
        try db.execute(sql: """
            CREATE UNIQUE INDEX calibration_profile_one_active_per_device
            ON \(TableName.calibrationProfile)(inputDeviceUID) WHERE isActive
            """)

        try db.create(table: TableName.achievement) { t in
            t.primaryKey("id", .text)
            t.column("unlockedAt", .datetime).notNull()
        }

        try db.create(table: TableName.dailyPlan) { t in
            t.primaryKey("day", .text).check(sql: "day GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'")
            t.column("planJSON", .text).notNull().check(sql: "json_valid(planJSON)")
            t.column("completedJSON", .text).notNull().defaults(to: "[]").check(sql: "json_valid(completedJSON)")
        }
    }
}
