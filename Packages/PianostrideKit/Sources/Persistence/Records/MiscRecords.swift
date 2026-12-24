import Foundation
import GRDB

// MARK: - Calibration

/// Type of audio input.
public enum InputKind: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    /// Microphone (built-in or external) in front of the keyboard speaker.
    case mic
    /// Connect the cable from the headphone jack of the keyboard to a line input.
    case cable

    public var displayName: String { self == .mic ? "Microphone" : "Audio cable" }
}

/// Measurement values of a calibration for a specific input device.
///
/// Multiple profiles per device are retained (history, return to an earlier measurement); at most one is
/// active per device — this forces a clear partial index in the database.
public struct CalibrationProfileRecord: Codable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = TableName.calibrationProfile

    public var id: Int64?
    /// Input device CoreAudio UID (stable across restarts, unlike device ID).
    public var inputDeviceUID: String
    public var inputKind: InputKind
    public var noiseFloorDB: Double
    public var gainDB: Double?
    /// Measured input/output latency in milliseconds.
    public var latencyMs: Double
    /// Tuning deviation of the keyboard from A4 = 440 Hz in cents.
    public var tuningCents: Double
    /// Sound templates for the 61-key calibration, relative to `StorageLayout.calibrationDirectory`.
    public var templatesPath: String?
    public var createdAt: Date
    public var isActive: Bool

    public init(id: Int64? = nil, inputDeviceUID: String, inputKind: InputKind, noiseFloorDB: Double,
                gainDB: Double? = nil, latencyMs: Double, tuningCents: Double = 0,
                templatesPath: String? = nil, createdAt: Date, isActive: Bool = false) {
        self.id = id
        self.inputDeviceUID = inputDeviceUID
        self.inputKind = inputKind
        self.noiseFloorDB = noiseFloorDB
        self.gainDB = gainDB
        self.latencyMs = latencyMs
        self.tuningCents = tuningCents
        self.templatesPath = templatesPath
        self.createdAt = createdAt
        self.isActive = isActive
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let inputDeviceUID = Column(CodingKeys.inputDeviceUID)
        public static let inputKind = Column(CodingKeys.inputKind)
        public static let createdAt = Column(CodingKeys.createdAt)
        public static let isActive = Column(CodingKeys.isActive)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(inputDeviceUID, "Device UID")
        try Check.finite(noiseFloorDB, "Background Noise")
        if let gainDB { try Check.finite(gainDB, "Gain") }
        try Check.nonNegative(latencyMs, "Latency")
        try Check.finite(tuningCents, "Tuning")
        if let templatesPath { try StorageLayout.validateRelativePath(templatesPath) }
    }
}

// MARK: - Achievements

/// An enabled success (definitions are in the Learning module).
public struct AchievementRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = TableName.achievement

    public var id: String
    public var unlockedAt: Date

    public init(id: String, unlockedAt: Date) {
        self.id = id
        self.unlockedAt = unlockedAt
    }

    public enum Columns {
        public static let unlockedAt = Column(CodingKeys.unlockedAt)
    }

    public func willSave(_ db: Database) throws {
        try Check.notEmpty(id, "Achievement ID")
    }
}

// MARK: - Daily plan

/// The daily plan ("Today's turn") of a calendar day and what has been done.
public struct DailyPlanRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = TableName.dailyPlan

    public var day: CalendarDay
    /// Planned tasks (format determined by the learning module), JSON text.
    public var planJSON: String
    /// Completed tasks, JSON text.
    public var completedJSON: String

    public var id: CalendarDay { day }

    public init(day: CalendarDay, planJSON: String, completedJSON: String = "[]") {
        self.day = day
        self.planJSON = planJSON
        self.completedJSON = completedJSON
    }

    public func plan<T: Decodable>(as type: T.Type) throws -> T { try JSONColumn.decode(type, from: planJSON) }
    public func completed<T: Decodable>(as type: T.Type) throws -> T { try JSONColumn.decode(type, from: completedJSON) }

    public enum Columns {
        public static let day = Column(CodingKeys.day)
    }

    public func willSave(_ db: Database) throws {
        try JSONColumn.validate(planJSON, field: "Daily Plan")
        try JSONColumn.validate(completedJSON, field: "Completed tasks")
    }
}
