import Foundation

/// Working with reading, copying, or deleting data folders: restoring, resetting, and deleting a profile,
/// daily backups, and “Back up …”.
///
/// Why registered app-wide? A profile switch or restart launches a new instance while this one is still
/// running. Its `DataService.open()` repairs “interrupted” restores – in the middle of a running one it would
/// have deleted work folders and swapped folders back while this instance kept moving folders (recordings and
/// calibration of the first profile would have been lost). Therefore: at most one piece of data work at a
/// time, and no switch and no restart while one is running (`DataWorkState`).
public enum DataWork: String, Sendable, CaseIterable {
    case restore, reset, delete, dailyBackup, backup

    /// Sentence for the interface: what is currently running.
    public var busyText: String {
        switch self {
        case .restore: return "A backup is being restored right now."
        case .reset: return "Progress is being reset right now."
        case .delete: return "A profile is being deleted right now."
        case .dailyBackup: return "The daily backup is running right now."
        case .backup: return "A backup is being created right now."
        }
    }
}

/// Which `DataWork` is currently running and whether the app should restart – pure rules (the app keeps a
/// value of this in `ProfileService`). Everything runs on the main thread, so a simple value is sufficient.
public struct DataWorkState: Equatable, Sendable {
    /// The ongoing work (nil: none).
    public private(set) var running: DataWork?
    /// Is the app starting up again right now? Then nothing will start: the new instance will take over, and
    /// a second restart would leave another instance open.
    public var isRelaunching = false

    public init() {}

    /// May something new start – data work, a profile switch, a restart?
    public var isIdle: Bool { running == nil && !isRelaunching }

    /// Why you are not allowed to start anything new (nil: you are allowed to).
    public var blocker: String? {
        if isRelaunching { return "Pianostride is relaunching. Please wait a moment." }
        return running.map { "\($0.busyText) Please wait until that is finished." }
    }

    /// Starts `work` when nothing else is running and the app doesn't restart.
    /// - Returns: false if not (specify the reason with `blocker`).
    public mutating func begin(_ work: DataWork) -> Bool {
        guard isIdle else { return false }
        running = work
        return true
    }

    /// Ends `work`. Other running work stays registered (a late `end` does not release it).
    public mutating func end(_ work: DataWork) {
        if running == work { running = nil }
    }
}
