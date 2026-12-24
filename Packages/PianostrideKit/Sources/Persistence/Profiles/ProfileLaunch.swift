import Foundation

/// Start-up process with multiple profiles (as in Chrome): when "Who is practicing today?" appears.
///
/// A profile change restarts the app (`ProfileSession`). Without any indicators, the new instance immediately
/// asked again who was practicing—even though the person had just been selected. Two indicators, both for
/// this single start only:
/// - **Timestamp in the UserDefaults** (`chosenAtKey`): The old instance writes it directly before
///   restarting, the new one reads and deletes it upon startup (`consumeMarker`). Only applies if it is fresh
///   (`markerLifetime`). Necessary because macOS does not pass the startup arguments from
///   `NSWorkspace.OpenConfiguration` to apps in the sandbox (NSWorkspace.h) – the issue reappeared
///   after the switch.
/// - **Start argument** (`relaunchArguments`, argument domain): remains as a fallback path if it arrives.
public enum ProfileLaunch {
    /// License plate "Profile has already been selected" in the start arguments of the restart.
    public static let chosenFlag = "-tastenweg.profileChosen"
    /// Arguments for a restart after a reboot (key and value, as macOS expects them).
    public static let relaunchArguments = [chosenFlag, "YES"]
    /// UserDefaults key of the attribute (seconds since 1970, same for all profiles).
    public static let chosenAtKey = "tastenweg.profileChosenAt"
    /// This warning remains in effect for a while. The restart takes only a few seconds; a later, normal
    /// restart (e.g., after a failed restart) will trigger the warning again.
    public static let markerLifetime: TimeInterval = 60

    /// Show selection? Only with more than one profile when "Ask at start" is enabled and this start does not
    /// come from a choice (new identifier or start argument). Without `profiles.json` (nil), only the first
    /// profile is available.
    public static func shouldAsk(list: ProfileList?, arguments: [String], chosenAt: Double? = nil,
                                 now: Date = Date()) -> Bool {
        guard let list, list.profiles.count > 1, list.askOnLaunch else { return false }
        if arguments.contains(chosenFlag) { return false }
        return !isFresh(chosenAt: chosenAt, now: now)
    }

    /// Is the marker younger than `markerLifetime`? A timestamp from the future (clock set) is only valid
    /// with a few seconds of play-in.
    public static func isFresh(chosenAt: Double?, now: Date) -> Bool {
        guard let chosenAt else { return false }
        let age = now.timeIntervalSince1970 - chosenAt
        return age > -5 && age < markerLifetime
    }

    /// Before restarting: Set up the indicators.
    public static func setMarker(in defaults: UserDefaults, now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: chosenAtKey)
    }

    /// Restart failed: remove the marker again.
    public static func clearMarker(in defaults: UserDefaults) {
        defaults.removeObject(forKey: chosenAtKey)
    }

    /// At startup: read the warning signs and delete them immediately (valid only once, whether new or old).
    public static func consumeMarker(in defaults: UserDefaults) -> Double? {
        let value = defaults.object(forKey: chosenAtKey) as? Double
        defaults.removeObject(forKey: chosenAtKey)
        return value
    }
}
