import Foundation
import GRDB

// All Repositories: Methods are `async` and run on GRDB's queues, never on the caller thread. Why not
// synchronize? Callers are usually on the main actor (SwiftUI) — during a practice session, there are
// keyboard highlighting and sheet music cursor operations running there; a blocking database access when
// saving a passage with hundreds of note events would cause visible stuttering. For your own queries outside
// of the repositories, `AppDatabase.writer` is available.

/// Access to the user profile.
public struct ProfileRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    /// The profile, or nil, if none has been created yet (first start).
    public func fetch() async throws -> ProfileRecord? {
        try await database.reader.read { db in
            try ProfileRecord.fetchOne(db, key: ProfileRecord.singletonID)
        }
    }

    /// It provides the profile and creates it with default values on the first call.
    public func fetchOrCreate(now: Date = Date()) async throws -> ProfileRecord {
        try await database.writer.write { db in
            if let existing = try ProfileRecord.fetchOne(db, key: ProfileRecord.singletonID) { return existing }
            let profile = ProfileRecord(createdAt: now)
            try profile.insert(db)
            return profile
        }
    }

    /// Saves the entire profile (creates it if necessary).
    public func save(_ profile: ProfileRecord) async throws {
        try await database.writer.write { db in try profile.save(db) }
    }

    /// Reads, changes and saves the profile in *one* transaction.
    ///
    /// Why not `fetch` + `save`? XP credit after a try and streak update can run simultaneously; separate
    /// reading and writing would overwrite one of the two changes.
    @discardableResult
    public func update(now: Date = Date(),
                       _ change: @escaping @Sendable (inout ProfileRecord) -> Void) async throws -> ProfileRecord {
        try await database.writer.write { db in
            var profile = try ProfileRecord.fetchOne(db, key: ProfileRecord.singletonID) ?? ProfileRecord(createdAt: now)
            change(&profile)
            try profile.save(db)
            return profile
        }
    }

    /// Monitor the profile (nil, as long as none exists). First value immediately.
    public func observeProfile() -> AsyncValueObservation<ProfileRecord?> {
        database.observe { db in try ProfileRecord.fetchOne(db, key: ProfileRecord.singletonID) }
    }
}
