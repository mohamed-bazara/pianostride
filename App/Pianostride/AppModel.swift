import Observation
import os
import Persistence
import SwiftUI

/// Lock against a second instance on the same data (`InstanceLock`), once per process.
@MainActor
enum AppInstance {
    /// nil in snapshot mode (no data) or without a data folder.
    static let lock: InstanceLock? = {
        guard !SnapshotRunner.isActive, let root = try? StorageLayout.standard() else { return nil }
        return InstanceLock(directory: root.rootDirectory)
    }()
}

/// Areas of the sidebar.
enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case today, path, library, training, workshop, dashboard, setup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "Today"
        case .path: return "Path"
        case .library: return "Library"
        case .training: return "Training"
        case .workshop: return "Workshop"
        case .dashboard: return "Progress"
        case .setup: return "Setup"
        }
    }

    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .path: return "point.topleft.down.to.point.bottomright.curvepath"
        case .library: return "music.note.list"
        case .training: return "gamecontroller"
        case .workshop: return "pencil.and.scribble"
        case .dashboard: return "chart.line.uptrend.xyaxis"
        case .setup: return "pianokeys"
        }
    }

    var shortcut: KeyEquivalent {
        KeyEquivalent(Character(String(AppSection.allCases.firstIndex(of: self)! + 1)))
    }
}

/// Central app state (MainActor).
///
/// Why one single model instead of many singletons? The areas share the audio engine, recognition, database,
/// and learning state. A root object in the environment makes these dependencies visible and replaceable in
/// previews/tests.
@MainActor
@Observable
final class AppModel {
    var selectedSection: AppSection = .today
    var showHeardKeys = false
    /// Lesson, player, or game in the entire window, top to bottom (`ActivityHost`). Only change via
    /// `startPractice`, `startGame`, `showLesson`, `closeActivity` (ActivityStack.swift).
    var activities: [PresentedActivity] = []
    /// Does the start wait for “Who is practicing today?” (multiple profiles, `ProfileLaunch.shouldAsk`)?
    /// `launch()` does not run until then: no database, no microphone, no introduction behind the selection.
    /// After a profile change, it does not: the old instance sets a flag (`ProfileService.relaunch`), which
    /// is read and cleared here once (the start arguments do not reach the sandbox).
    private(set) var awaitingProfileChoice = !SnapshotRunner.isActive
        && ProfileLaunch.shouldAsk(list: ProfileSession.launch.list, arguments: ProcessInfo.processInfo.arguments,
                                   chosenAt: ProfileLaunch.consumeMarker(in: .standard))
    /// Does the start wait until another instance releases the data (`InstanceLock`)? This is how it works
    /// for a moment after a restart (profile change, restore): The old instance only terminates when the new
    /// one is running. As long as `launch()` is running, nothing opens—no database, no repair, no backup.
    private(set) var waitingForOtherInstance = false
    /// Is the start waiting longer than `otherInstanceNotice`? Then the view explains what's going on.
    private(set) var otherInstanceStillRunning = false
    static let otherInstanceNotice: Duration = .seconds(8)

    let audio = AudioService()
    let data = DataService()
    let profiles = ProfileService()
    let dailyBackup = DailyBackupService()
    let onboarding = OnboardingCoordinator()
    let practice = PracticeCoordinator()
    let learning = LearningCoordinator()
    let training = TrainingCoordinator()
    let library = LibraryCoordinator()
    let workshop = WorkshopCoordinator()

    init() {
        profiles.app = self
        dailyBackup.app = self
        onboarding.app = self
        practice.app = self
        learning.app = self
        training.app = self
        library.app = self
        workshop.app = self
        // Take the lock as early as possible: this instance already holds it during “Who is practicing
        // today?”, so a restart from there waits for it to end. Without a second instance this works at once
        // (no waiting).
        AppInstance.lock?.tryAcquire()
    }

    /// Measured latency from output → room → input, which the devices do not report themselves (seconds, from
    /// calibration; 0 without measurement). These amounts were recognized strikes later as having occurred
    /// later than played, so that Rhythm reported correct playing as late.
    var latencyCompensation: Double {
        min(0.3, max(0, (onboarding.calibration.activeProfile?.latencyMs ?? 0) / 1000))
    }

    /// One-time at startup (not in snapshot mode: there is neither a microphone nor a database). Has
    /// `launch()` already run? Each new window calls `launch()` via `onAppear`; however, the database,
    /// restoration, and backup before the update may only run once per program start (otherwise, there would
    /// be a second database pool, and a restoration could be rolled back in the middle of the swap).
    private var launched = false

    func launch() {
        guard !SnapshotRunner.isActive, !launched, !awaitingProfileChoice else { return }
        launched = true
        // First the lock: If another instance is still holding the data, the start waits for it to end (never
        // have two instances on the same folders: otherwise `DataService.open()` will repair a restoration
        // that is still running there). The normal start has been holding it since `init` and continues
        // without pause.
        guard let lock = AppInstance.lock else { return startUp() }
        switch lock.tryAcquire() {
        case .acquired:
            startUp()
        case .unavailable(let reason):
            Logger(subsystem: "de.tastenweg.app", category: "Data")
                .error("Instance lock not available, starting without a lock: \(reason, privacy: .public)")
            startUp()
        case .heldByOther:
            waitForOtherInstance(lock)
        }
    }

    /// Checks every 100 ms to see if the other instance has finished (the lock is then released), and then
    /// starts. Waits indefinitely – opening without a lock means two instances on the same data – and does
    /// nothing; after `otherInstanceNotice` the view explains what to do.
    private func waitForOtherInstance(_ lock: InstanceLock) {
        waitingForOtherInstance = true
        Logger(subsystem: "de.tastenweg.app", category: "Data").notice("Another instance holds the data, startup is waiting")
        Task { @MainActor [self] in
            let start = ContinuousClock.now
            while lock.tryAcquire() == .heldByOther {
                if !otherInstanceStillRunning, ContinuousClock.now - start >= Self.otherInstanceNotice {
                    otherInstanceStillRunning = true
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            waitingForOtherInstance = false
            otherInstanceStillRunning = false
            startUp()
        }
    }

    private func startUp() {
        data.open()
        Task { await profiles.loadMainName() }
        dailyBackup.start()
        audio.applySavedSoundSettings()
        audio.refreshPermission()
        learning.load()
        onboarding.checkFirstLaunch()
    }

    /// The already opened profile was selected in “Who is practicing today?”: start normally now. (Another
    /// profile restarts the app, see `ProfileService.switchTo`.)
    func finishProfileChoice() {
        guard awaitingProfileChoice else { return }
        awaitingProfileChoice = false
        launch()
    }
}
