import Foundation
import GRDB
import Testing
@testable import Persistence

/// Replaced calibration saved under the per-process UID "CADefaultDeviceAggregate-<PID>-0" (up to Test
/// Version 5, saved under Settings every time while the app was listening).
@Suite("Calibration: take over profiles and sound templates of the aggregate UIDs")
struct CalibrationMigrationTests {
    static let mic = "BuiltInMicrophoneDevice"

    static func profile(_ uid: String, kind: InputKind = .mic, noise: Double, latency: Double, at date: Date,
                        active: Bool = true, templates: String? = nil) -> CalibrationProfileRecord {
        CalibrationProfileRecord(inputDeviceUID: uid, inputKind: kind, noiseFloorDB: noise, latencyMs: latency,
                                 tuningCents: 2, templatesPath: templates, createdAt: date, isActive: active)
    }

    /// User location after earlier versions: old value below the real UID, newer measurements under changing
    /// aggregate UIDs (a different one for each start).
    @Test func newerAggregateProfileBecomesActive() async throws {
        let db = try TestSupport.memoryDatabase()
        let first = try await db.calibrations.save(Self.profile(Self.mic, noise: -52.04, latency: 52.27,
                                                                at: try TestSupport.date(2026, 10, 26, 12, 50)))
        _ = try await db.calibrations.save(Self.profile(
            "CADefaultDeviceAggregate-26707-0", noise: -60, latency: 50, at: try TestSupport.date(2026, 10, 26, 13, 50)))
        let newest = try await db.calibrations.save(Self.profile(
            "CADefaultDeviceAggregate-38456-0", noise: -66, latency: 48, at: try TestSupport.date(2026, 11, 8, 14, 52),
            templates: "CADefaultDeviceAggregate-38456-0"))

        let active = try #require(try await db.calibrations.activeAdoptingAggregateProfiles(
            forDeviceUID: Self.mic, inputKind: .mic, templatesPath: Self.mic))
        #expect(active.id != nil && active.id != newest.id)
        #expect(active.inputDeviceUID == Self.mic && active.isActive && active.inputKind == .mic)
        // Measurement values and the date of measurement remain unchanged (display "Profile from …").
        #expect(active.noiseFloorDB == -66 && active.latencyMs == 48 && active.tuningCents == 2)
        #expect(active.createdAt == newest.createdAt)
        // The sound template path points to the folder of the device instead of the one of the aggregate.
        #expect(active.templatesPath == Self.mic)
        #expect(try await db.calibrations.active(forDeviceUID: Self.mic) == active)
        // Outcome: The old profile remains (inactive); the aggregate rows remain unchanged.
        let history = try await db.calibrations.history(forDeviceUID: Self.mic)
        #expect(history.map(\.id) == [active.id, first.id])
        #expect(history.map(\.isActive) == [true, false])
        #expect(try await db.calibrations.fetch(id: try #require(newest.id)) == newest)
        #expect(try TestSupport.count(db, TableName.calibrationProfile) == 4)

        // Second call (next start): nothing to do anymore.
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic, inputKind: .mic) == active)
        #expect(try TestSupport.count(db, TableName.calibrationProfile) == 4)
    }

    @Test func olderAggregateProfileDoesNotReplaceANewerOne() async throws {
        let db = try TestSupport.memoryDatabase()
        _ = try await db.calibrations.save(Self.profile(
            "CADefaultDeviceAggregate-17036-0", noise: -60, latency: 50, at: try TestSupport.date(2026, 10, 26, 13, 0)))
        let current = try await db.calibrations.save(Self.profile(Self.mic, noise: -66, latency: 52,
                                                                  at: try TestSupport.date(2026, 11, 9, 10, 0)))
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic) == current)
        #expect(try await db.calibrations.history(forDeviceUID: Self.mic) == [current])
        // Being the same age doesn't count as new.
        let same = try await db.calibrations.save(Self.profile(
            "CADefaultDeviceAggregate-38456-0", noise: -70, latency: 40, at: current.createdAt))
        #expect(same.isActive)
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic) == current)
    }

    /// Multiple aggregate UIDs with one active profile each (one per start), device without profile.
    @Test func adoptsNewestOfSeveralActiveAggregateProfiles() async throws {
        let db = try TestSupport.memoryDatabase()
        for (i, pid) in [17036, 26707, 21169, 38456].enumerated() {
            _ = try await db.calibrations.save(Self.profile(
                "CADefaultDeviceAggregate-\(pid)-0", noise: -60 - Double(i), latency: 50,
                at: try TestSupport.date(2026, 10, 26 + i, 13, 0)))
        }
        // Same time as the latest: The higher ID (last saved) wins.
        _ = try await db.calibrations.save(Self.profile(
            "CADefaultDeviceAggregate-21169-0", noise: -69, latency: 47, at: try TestSupport.date(2026, 10, 29, 13, 0)))
        #expect(try await db.calibrations.active(forDeviceUID: Self.mic) == nil)
        let active = try #require(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic))
        #expect(active.noiseFloorDB == -69 && active.latencyMs == 47)
        #expect(try await db.calibrations.history(forDeviceUID: Self.mic).count == 1)
    }

    /// If the app starts with a different microphone (headset) after the update, the built-in microphone will
    /// still receive the measurement; a wired input will not inherit microphone values.
    @Test func otherDevicesStillGetTheMeasurementButCableDoesNot() async throws {
        let db = try TestSupport.memoryDatabase()
        _ = try await db.calibrations.save(Self.profile("CADefaultDeviceAggregate-38456-0", noise: -66, latency: 48,
                                                        at: try TestSupport.date(2026, 11, 8, 14, 52)))
        let headset = try await db.calibrations.activeAdoptingAggregateProfiles(
            forDeviceUID: "BuiltInHeadphoneInputDevice", inputKind: .mic)
        let builtIn = try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic, inputKind: .mic)
        #expect(headset?.noiseFloorDB == -66 && builtIn?.noiseFloorDB == -66)
        #expect(headset?.id != builtIn?.id)
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: "USB-Interface",
                                                                          inputKind: .cable) == nil)
        #expect(try await db.calibrations.history(forDeviceUID: "USB-Interface").isEmpty)
        // If there is a cable profile under an aggregate UID, it applies only to cables.
        _ = try await db.calibrations.save(Self.profile("CADefaultDeviceAggregate-50000-0", kind: .cable, noise: -85,
                                                        latency: 12, at: try TestSupport.date(2026, 11, 9, 9, 0)))
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: "USB-Interface",
                                                                          inputKind: .cable)?.noiseFloorDB == -85)
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic,
                                                                          inputKind: .mic)?.noiseFloorDB == -66)
    }

    @Test func aggregateUIDItselfIsNeverMigrated() async throws {
        let db = try TestSupport.memoryDatabase()
        let uid = "CADefaultDeviceAggregate-38456-0"
        let own = try await db.calibrations.save(Self.profile(uid, noise: -66, latency: 48,
                                                              at: try TestSupport.date(2026, 11, 8, 14, 52)))
        _ = try await db.calibrations.save(Self.profile("CADefaultDeviceAggregate-50000-0", noise: -70, latency: 40,
                                                        at: try TestSupport.date(2026, 11, 9, 9, 0)))
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: uid) == own)
        #expect(try await db.calibrations.history(forDeviceUID: uid).count == 1)
    }

    @Test func withoutAggregateProfilesNothingChanges() async throws {
        let db = try TestSupport.memoryDatabase()
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic) == nil)
        let current = try await db.calibrations.save(Self.profile(Self.mic, noise: -66, latency: 52,
                                                                  at: try TestSupport.date(2026, 11, 9, 10, 0)))
        #expect(try await db.calibrations.activeAdoptingAggregateProfiles(forDeviceUID: Self.mic) == current)
        #expect(try TestSupport.count(db, TableName.calibrationProfile) == 1)
    }

    // MARK: Sound template folder

    static func makeFolder(_ root: URL, _ name: String, keys: [Int], content: String = "new",
                           modified: Date? = nil) throws {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for key in keys {
            let url = dir.appendingPathComponent("\(key).caf")
            try Data("\(content)-\(key)".utf8).write(to: url)
            if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        }
    }

    @Test func copiesMostCompleteAggregateFolderWhenDeviceFolderIsMissing() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            try Self.makeFolder(root, "CADefaultDeviceAggregate-26707-0", keys: Array(36...60))
            try Self.makeFolder(root, "CADefaultDeviceAggregate-38456-0", keys: Array(36...96))
            // Foreign files are not counted as templates.
            try Data().write(to: root.appendingPathComponent("CADefaultDeviceAggregate-38456-0/.DS_Store"))
            try Data().write(to: root.appendingPathComponent("CADefaultDeviceAggregate-26707-0/20.caf"))

            let result = try CalibrationTemplateFolders.adoptAggregateFolders(in: root, into: Self.mic)
            #expect(result == .copied(from: "CADefaultDeviceAggregate-38456-0", templates: 61))
            let target = root.appendingPathComponent(Self.mic, isDirectory: true)
            #expect(CalibrationTemplateFolders.templateKeys(in: target) == Set(36...96))
            // The source remains: If it were another device that had taken over first, she would have taken
            // it with her otherwise.
            #expect(CalibrationTemplateFolders.templateKeys(
                in: root.appendingPathComponent("CADefaultDeviceAggregate-38456-0")) == Set(36...96))
            // The other aggregate folder remains untouched.
            #expect(CalibrationTemplateFolders.templateKeys(
                in: root.appendingPathComponent("CADefaultDeviceAggregate-26707-0")) == Set(36...60))
            #expect(try CalibrationTemplateFolders.adoptAggregateFolders(in: root, into: Self.mic) == nil)
        }
    }

    @Test func copiesOnlyMissingTemplatesIntoExistingFolder() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            try Self.makeFolder(root, Self.mic, keys: [36, 37], content: "own")
            try Self.makeFolder(root, "CADefaultDeviceAggregate-38456-0", keys: Array(36...45))
            let result = try CalibrationTemplateFolders.adoptAggregateFolders(in: root, into: Self.mic)
            #expect(result == .copied(from: "CADefaultDeviceAggregate-38456-0", templates: 8))
            let target = root.appendingPathComponent(Self.mic, isDirectory: true)
            #expect(CalibrationTemplateFolders.templateKeys(in: target) == Set(36...45))
            // Existing recordings are not overwritten, the source remains preserved.
            #expect(try String(contentsOf: target.appendingPathComponent("36.caf"), encoding: .utf8) == "own-36")
            #expect(try String(contentsOf: target.appendingPathComponent("40.caf"), encoding: .utf8) == "new-40")
            #expect(CalibrationTemplateFolders.templateKeys(
                in: root.appendingPathComponent("CADefaultDeviceAggregate-38456-0")).count == 10)
            #expect(try CalibrationTemplateFolders.adoptAggregateFolders(in: root, into: Self.mic) == nil)
        }
    }

    @Test func keepsDeviceFolderWithAsManyTemplates() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            try Self.makeFolder(root, Self.mic, keys: Array(36...45), content: "own")
            try Self.makeFolder(root, "CADefaultDeviceAggregate-38456-0", keys: Array(50...59))
            #expect(try CalibrationTemplateFolders.adoptAggregateFolders(in: root, into: Self.mic) == nil)
            #expect(CalibrationTemplateFolders.templateKeys(in: root.appendingPathComponent(Self.mic)) == Set(36...45))
            // No calibration folder, aggregate as target, uncertain folder name: nothing to do.
            #expect(try CalibrationTemplateFolders.adoptAggregateFolders(
                in: root.appendingPathComponent("missing"), into: Self.mic) == nil)
            #expect(try CalibrationTemplateFolders.adoptAggregateFolders(
                in: root, into: "CADefaultDeviceAggregate-1-0") == nil)
            #expect(throws: StorageError.self) {
                try CalibrationTemplateFolders.adoptAggregateFolders(in: root, into: "../elsewhere")
            }
        }
    }

    @Test func tieGoesToTheNewestRecording() async throws {
        try await TestSupport.withTemporaryDirectory { root in
            try Self.makeFolder(root, "CADefaultDeviceAggregate-38456-0", keys: Array(36...40),
                                modified: try TestSupport.date(2026, 11, 8, 15, 0))
            try Self.makeFolder(root, "CADefaultDeviceAggregate-21169-0", keys: Array(36...40),
                                modified: try TestSupport.date(2026, 11, 7, 13, 0))
            let result = try CalibrationTemplateFolders.adoptAggregateFolders(in: root, into: Self.mic)
            #expect(result == .copied(from: "CADefaultDeviceAggregate-38456-0", templates: 5))
        }
    }
}
