import Foundation
import Testing
@testable import Persistence

/// At most one data work at a time; nothing new starts during a work or a restart.
@Suite("Data work and lock against a second instance")
struct DataWorkTests {
    @Test("One job at a time: restoring blocks resetting, deleting, backup and relaunch")
    func oneWorkAtATime() {
        var state = DataWorkState()
        #expect(state.isIdle && state.blocker == nil)
        let started = state.begin(.restore)
        #expect(started)
        #expect(!state.isIdle)
        for other in DataWork.allCases {
            let second = state.begin(other)
            #expect(!second, "\(other) alongside restoring")
        }
        #expect(state.running == .restore)
        #expect(state.blocker?.contains("backup is being restored") == true)
        // A late end to another job does not free up the current one.
        state.end(.dailyBackup)
        #expect(state.running == .restore)
        state.end(.restore)
        #expect(state.isIdle && state.blocker == nil)
        let next = state.begin(.dailyBackup)
        #expect(next)
    }

    @Test("During a relaunch nothing else begins – not even a second relaunch")
    func nothingStartsWhileRelaunching() {
        var state = DataWorkState()
        state.isRelaunching = true
        #expect(!state.isIdle)
        for work in DataWork.allCases {
            let started = state.begin(work)
            #expect(!started, "\(work) during the relaunch")
        }
        #expect(state.running == nil)
        #expect(state.blocker?.contains("is relaunching") == true)
        // If the restart fails, it will continue normally.
        state.isRelaunching = false
        let reset = state.begin(.reset)
        #expect(reset)
    }

    @Test("Lock: the second instance only gets it when the first releases it; nothing is deleted")
    func instanceLockExcludesSecondInstance() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let root = dir.appendingPathComponent("Pianostride", isDirectory: true) // // There is not yet
            let first = InstanceLock(directory: root)
            #expect(first.tryAcquire() == .acquired)
            #expect(first.isHeld)
            #expect(first.tryAcquire() == .acquired) // // Again: does she already hold it?
            // flock applies to each opened file: A second opening (also in the same process) is rejected.
            let second = InstanceLock(directory: root)
            #expect(second.tryAcquire() == .heldByOther)
            #expect(second.tryAcquire() == .heldByOther)
            #expect(!second.isHeld)
            first.release()
            #expect(second.tryAcquire() == .acquired)
            #expect(FileManager.default.fileExists(atPath: second.url.path))
            second.release()
            // The file remains stuck; a new start immediately gets the lock.
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(InstanceLock.fileName).path))
            let third = InstanceLock(directory: root)
            #expect(third.tryAcquire() == .acquired)
        }
    }

    @Test("Lock: if the holding instance ends (object gone, file closed), it is free")
    func instanceLockFreedWhenHolderEnds() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            var holder: InstanceLock? = InstanceLock(directory: dir)
            #expect(holder?.tryAcquire() == .acquired)
            let waiting = InstanceLock(directory: dir)
            #expect(waiting.tryAcquire() == .heldByOther)
            holder = nil
            #expect(waiting.tryAcquire() == .acquired)
        }
    }

    @Test("Lock: without a folder that can be created it reports “not available” instead of waiting")
    func instanceLockUnavailable() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let file = dir.appendingPathComponent("keinOrdner")
            try Data("x".utf8).write(to: file)
            let lock = InstanceLock(directory: file.appendingPathComponent("Pianostride", isDirectory: true))
            guard case .unavailable = lock.tryAcquire() else {
                Issue.record("expected: not available")
                return
            }
            #expect(!lock.isHeld)
        }
    }
}
