import Foundation
import GRDB

// MARK: - Calibration

/// Access to `calibration_profile`.
///
/// At most one profile is active per input device. The database enforces this with a unique partial index;
/// this repository ensures that when activating, the other profiles *of the same* device are deactivated in
/// the same transaction — otherwise, saving fails with an English SQLite error message.
public struct CalibrationRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    /// Stores a profile (new or changed) and provides it with an ID. If it is marked as active, other
    /// profiles on the device are deactivated.
    public func save(_ profile: CalibrationProfileRecord) async throws -> CalibrationProfileRecord {
        try await database.writer.write { db in
            var saved = profile
            if saved.isActive { try Self.deactivateOthers(db, deviceUID: saved.inputDeviceUID, except: saved.id) }
            try saved.save(db)
            return saved
        }
    }

    /// Makes an existing profile active for your device.
    @discardableResult
    public func activate(id: Int64) async throws -> CalibrationProfileRecord {
        try await database.writer.write { db in
            guard var profile = try CalibrationProfileRecord.fetchOne(db, key: id) else {
                throw StorageError.notFound("Calibration \(id)")
            }
            try Self.deactivateOthers(db, deviceUID: profile.inputDeviceUID, except: id)
            if !profile.isActive {
                profile.isActive = true
                try profile.update(db)
            }
            return profile
        }
    }

    /// Disables the calibration of a device (e.g., "calibrate new").
    public func deactivate(deviceUID: String) async throws {
        try await database.writer.write { db in try Self.deactivateOthers(db, deviceUID: deviceUID, except: nil) }
    }

    public func fetch(id: Int64) async throws -> CalibrationProfileRecord? {
        try await database.reader.read { db in try CalibrationProfileRecord.fetchOne(db, key: id) }
    }

    /// Active calibration of a device.
    public func active(forDeviceUID uid: String) async throws -> CalibrationProfileRecord? {
        try await database.reader.read { db in try Self.activeRequest(uid).fetchOne(db) }
    }

    // MARK: Profiles under per-process-Aggregate-UIDs

    /// UID prefix of the private aggregates that create CoreAudio per process for AVAudioEngine
    /// (“CADefaultDeviceAggregate-<PID>-0”). The same string appears in SoundEngine
    /// (`AudioDeviceIdentity.processAggregateUIDPrefix`); Persistence is aware that SoundEngine does not know
    /// it.
    public static let processAggregateUIDPrefix = "CADefaultDeviceAggregate"

    public static func isProcessAggregate(uid: String) -> Bool { uid.hasPrefix(processAggregateUIDPrefix) }

    /// Active calibration of a (stable) device; it takes over a newer profile that was stored under a
    /// per-process Aggregate UID.
    ///
    /// Why? In earlier versions, the app stored listening data under the aggregate's UID during playback,
    /// which changes with every startup—it never found these profiles again. They belong to the device that was the standard at the time; it is
    /// nowhere stated which one it was.
    ///
    /// - If the latest aggregate profile (with the appropriate `inputKind`, if specified) is newer than the
    ///   active profile of `uid` or if `uid` has no profile, it is adopted as a new row for `uid` (same
    ///   measurement values and same date) and activated. The previous profile remains as a history.
    /// - Copy instead of encrypt: If the app starts with a different device (e.g., headset microphone) after
    ///   the update, the correct device still receives the measurement. After the first new measurement of a
    ///   device, its profile is updated; nothing is then copied over; new aggregate profiles no longer are
    ///   created since the stable device identity.
    /// - `inputKind`: A cable input should not inherit microphone values (noise floor -66 instead of -85
    ///   dBFS).
    /// - A `templatesPath` pointing to an aggregate folder will be replaced by `templatesPath` (the app will
    ///   save the sound templates there beforehand, see `CalibrationTemplateFolders`).
    /// - Nothing is taken over for the aggregate UID itself. The aggregate rows remain unchanged.
    ///
    /// A transaction; the unique part index “at most one active profile per device” is preserved because the
    /// previous profile is disabled before insertion.
    public func activeAdoptingAggregateProfiles(forDeviceUID uid: String, inputKind: InputKind? = nil,
                                                templatesPath: String? = nil) async throws -> CalibrationProfileRecord? {
        try await database.writer.write { db in
            let current = try Self.activeRequest(uid).fetchOne(db)
            guard !Self.isProcessAggregate(uid: uid) else { return current }
            var request = CalibrationProfileRecord
                .filter(sql: "inputDeviceUID GLOB ?", arguments: [Self.processAggregateUIDPrefix + "*"])
            if let inputKind { request = request.filter(CalibrationProfileRecord.Columns.inputKind == inputKind) }
            guard let newest = try request
                .order(CalibrationProfileRecord.Columns.createdAt.desc, CalibrationProfileRecord.Columns.id.desc)
                .fetchOne(db),
                current.map({ newest.createdAt > $0.createdAt }) ?? true else { return current }
            try Self.deactivateOthers(db, deviceUID: uid, except: nil)
            var adopted = newest
            adopted.id = nil
            adopted.inputDeviceUID = uid
            adopted.isActive = true
            if let path = adopted.templatesPath, Self.isProcessAggregate(uid: path), let templatesPath {
                adopted.templatesPath = templatesPath
            }
            try adopted.insert(db)
            return adopted
        }
    }

    /// Active calibration per device UID.
    public func activeByDevice() async throws -> [String: CalibrationProfileRecord] {
        try await database.reader.read { db in
            let profiles = try CalibrationProfileRecord.filter(CalibrationProfileRecord.Columns.isActive == true)
                .fetchAll(db)
            return Dictionary(profiles.map { ($0.inputDeviceUID, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// History of all calibrations of a device, newest first.
    public func history(forDeviceUID uid: String) async throws -> [CalibrationProfileRecord] {
        try await database.reader.read { db in
            try CalibrationProfileRecord.filter(CalibrationProfileRecord.Columns.inputDeviceUID == uid)
                .order(CalibrationProfileRecord.Columns.createdAt.desc, CalibrationProfileRecord.Columns.id.desc)
                .fetchAll(db)
        }
    }

    @discardableResult
    public func delete(id: Int64) async throws -> Bool {
        try await database.writer.write { db in try CalibrationProfileRecord.deleteOne(db, key: id) }
    }

    public func observeActive(forDeviceUID uid: String) -> AsyncValueObservation<CalibrationProfileRecord?> {
        database.observe { db in try Self.activeRequest(uid).fetchOne(db) }
    }

    static func activeRequest(_ uid: String) -> QueryInterfaceRequest<CalibrationProfileRecord> {
        CalibrationProfileRecord.filter(CalibrationProfileRecord.Columns.inputDeviceUID == uid
                                        && CalibrationProfileRecord.Columns.isActive == true)
    }

    static func deactivateOthers(_ db: Database, deviceUID: String, except id: Int64?) throws {
        var request = activeRequest(deviceUID)
        if let id { request = request.filter(CalibrationProfileRecord.Columns.id != id) }
        try request.updateAll(db, CalibrationProfileRecord.Columns.isActive.set(to: false))
    }
}

// MARK: - Achievements

/// Access to `achievement`.
public struct AchievementRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    /// Enables a success. Idempotent: A success that has already been enabled retains its original date.
    /// Returns `true` if it is new (only then does the app display the congratulatory animation).
    @discardableResult
    public func unlock(_ id: String, at date: Date) async throws -> Bool {
        try await database.writer.write { db in
            guard try !AchievementRecord.exists(db, key: id) else { return false }
            try AchievementRecord(id: id, unlockedAt: date).insert(db)
            return true
        }
    }

    public func isUnlocked(_ id: String) async throws -> Bool {
        try await database.reader.read { db in try AchievementRecord.exists(db, key: id) }
    }

    /// All activated successes, most recently activated first.
    public func fetchAll() async throws -> [AchievementRecord] {
        try await database.reader.read { db in try Self.newestFirst().fetchAll(db) }
    }

    /// Removes a success (only for development/reset).
    @discardableResult
    public func delete(_ id: String) async throws -> Bool {
        try await database.writer.write { db in try AchievementRecord.deleteOne(db, key: id) }
    }

    public func observeAll() -> AsyncValueObservation<[AchievementRecord]> {
        database.observe { db in try Self.newestFirst().fetchAll(db) }
    }

    static func newestFirst() -> QueryInterfaceRequest<AchievementRecord> {
        AchievementRecord.order(AchievementRecord.Columns.unlockedAt.desc, Column("id"))
    }
}

// MARK: - Daily plan

/// Access to `daily_plan`.
public struct DailyPlanRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    public func fetch(_ day: CalendarDay) async throws -> DailyPlanRecord? {
        try await database.reader.read { db in try DailyPlanRecord.fetchOne(db, key: day) }
    }

    public func save(_ plan: DailyPlanRecord) async throws {
        try await database.writer.write { db in try plan.save(db) }
    }

    /// Saves a plan from any Codable type of the learning module. Already completed items are retained if the
    /// plan for the day already exists.
    @discardableResult
    public func savePlan<Plan: Encodable & Sendable>(_ plan: Plan, for day: CalendarDay) async throws -> DailyPlanRecord {
        let json = try JSONColumn.encode(plan)
        return try await database.writer.write { db in
            var record = try DailyPlanRecord.fetchOne(db, key: day) ?? DailyPlanRecord(day: day, planJSON: json)
            record.planJSON = json
            try record.save(db)
            return record
        }
    }

    /// Replaces the list of completed tasks in an existing plan.
    @discardableResult
    public func setCompleted<Completed: Encodable & Sendable>(_ completed: Completed,
                                                              for day: CalendarDay) async throws -> DailyPlanRecord {
        let json = try JSONColumn.encode(completed)
        return try await database.writer.write { db in
            guard var record = try DailyPlanRecord.fetchOne(db, key: day) else {
                throw StorageError.notFound("Daily plan for \(day)")
            }
            record.completedJSON = json
            try record.update(db)
            return record
        }
    }

    /// Plans in the closed period, chronologically.
    public func plans(from: CalendarDay, through: CalendarDay) async throws -> [DailyPlanRecord] {
        try await database.reader.read { db in
            try DailyPlanRecord
                .filter(DailyPlanRecord.Columns.day >= from && DailyPlanRecord.Columns.day <= through)
                .order(DailyPlanRecord.Columns.day)
                .fetchAll(db)
        }
    }

    @discardableResult
    public func delete(_ day: CalendarDay) async throws -> Bool {
        try await database.writer.write { db in try DailyPlanRecord.deleteOne(db, key: day) }
    }

    /// Clear up old plans (they are only needed for "today" and a few days of history). Provide the number of
    /// deleted plans.
    @discardableResult
    public func deletePlans(before day: CalendarDay) async throws -> Int {
        try await database.writer.write { db in
            try DailyPlanRecord.filter(DailyPlanRecord.Columns.day < day).deleteAll(db)
        }
    }

    public func observe(_ day: CalendarDay) -> AsyncValueObservation<DailyPlanRecord?> {
        database.observe { db in try DailyPlanRecord.fetchOne(db, key: day) }
    }
}
