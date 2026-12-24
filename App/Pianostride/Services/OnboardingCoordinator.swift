import Foundation
import Observation
import SwiftUI

/// State and flows for: setup/first launch (setup/onboarding area).
///
/// Also maintains the services for calibration and diagnosis, so that measurement values remain between first
/// start and setup (the AppModel remains unchanged for this purpose).
@MainActor
@Observable
final class OnboardingCoordinator {
    /// How the user wants to start (last step of the first launch).
    enum StartChoice: String {
        /// "I'll start from the beginning" (standard).
        case beginner
        /// "I can already do something" → Skip test depending on the stage in the way.
        case experienced
    }

    weak var app: AppModel?
    /// Show the first-launch window.
    var isPresented = false
    /// Step with which the first start begins when opening again.
    var resumeStep = 0

    let calibration = CalibrationService()
    let diagnostics = DiagnosticsService()

    private enum Keys {
        static let completed = "onboarding.completed"
        static let startChoice = "onboarding.startChoice"
        static let keyboardChecked = "onboarding.keyboardChecked"
        static let postureChecked = "onboarding.postureChecked"
    }

    init() {
        calibration.coordinator = self
        diagnostics.coordinator = self
        keyboardChecked = Set(UserDefaults.standard.array(forKey: Keys.keyboardChecked) as? [Int] ?? [])
        postureChecked = Set(UserDefaults.standard.array(forKey: Keys.postureChecked) as? [Int] ?? [])
    }

    /// Was the initial start completed or intentionally skipped?
    var hasCompleted: Bool { UserDefaults.standard.bool(forKey: Keys.completed) }

    var startChoice: StartChoice? {
        UserDefaults.standard.string(forKey: Keys.startChoice).flatMap(StartChoice.init(rawValue:))
    }

    /// Unchecked steps of the keyboard assistant (remain after restarting).
    var keyboardChecked: Set<Int> = [] {
        didSet { UserDefaults.standard.set(Array(keyboardChecked), forKey: Keys.keyboardChecked) }
    }

    /// Checked-off items on the seat positioning checklist.
    var postureChecked: Set<Int> = [] {
        didSet { UserDefaults.standard.set(Array(postureChecked), forKey: Keys.postureChecked) }
    }

    /// Shown when starting: shows the first start process when starting for the very first time.
    func checkFirstLaunch() {
        calibration.restoreDeviceSelection()
        Task {
            await calibration.loadActiveProfile()
            calibration.loadTemplateState()
        }
        if !hasCompleted {
            resumeStep = 0
            isPresented = true
        }
    }

    /// Show initial start again (from setup).
    func present(fromStep step: Int = 0) {
        resumeStep = step
        isPresented = true
    }

    /// Completion of the first start. Without selection (skipped), "from the beginning" is considered the
    /// standard.
    func finish(choice: StartChoice?) {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: Keys.completed)
        if let choice { defaults.set(choice.rawValue, forKey: Keys.startChoice) }
        calibration.releaseListening()
        isPresented = false
        if choice == .experienced { app?.selectedSection = .path }
    }
}
