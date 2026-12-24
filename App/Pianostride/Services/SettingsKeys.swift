import AppKit
import Learning
import MusicCore
import Notation
import SoundEngine
import SwiftUI

/// Documented UserDefaults keys of settings (⌘,).
///
/// Why a central list? Several areas read the same settings (note names in the player, note size in the
/// score, break reminders everywhere). With fixed keys here and the reading helpers in `AppSettings` there is
/// exactly one source and one default per setting. Older keys of other areas stay where they are
/// (`inputProfile` in AudioService, `learning.dailyMinutes` in LearningCoordinator) and are only referenced
/// here.
enum SettingsKeys {
    // MARK: General
    // Note names are not adjustable: English is used (C D E F G A B, ♯/♭, C4 = Middle C), see
    // docs/GLOSSARY.md and `PitchLabel`.
    /// `HelpLevel.rawValue` ("A" ... "D"): Help level for free practice (Library, Workshop). Lessons provide
    /// their own help levels. Default: "A".
    static let defaultHelpLevel = "settings.defaultHelpLevel"
    /// Bool: Color notes and keys by hand (right petrol, left ochre). Standard: true.
    static let colorByHand = "settings.colorByHand"
    /// Daily plan length (Int 5/30; old 15 are considered 30) - belongs to the LearningCoordinator
    /// (`learning.dailyMinutes`), each profile has its own key (`ProfileSession.key`).
    static let dailyMinutes = "learning.dailyMinutes"
    /// Input profile (`InputProfile.rawValue`) - belongs to the AudioService.
    static let inputProfile = "inputProfile"
    /// Bool: Death Mode in the Player (wrong key ⇒ immediately back to the beginning) – belongs to the
    /// PlayerController (`player.deathMode`), each profile has its own key (`ProfileSession.key`).
    static let deathMode = "player.deathMode"

    // MARK: Audio
    /// Float 0...1: Volume of the app's piano sound. Default: 0.9.
    static let pianoVolume = "settings.volume.piano"
    /// Float 0…9 (up to 0…18): Increase in the piano sound level in dB (“brilliance”). Standard:
    /// `AudioEngine.defaultBrightnessDB` (3). Since V11 (flute sound), there is a new key: The old one
    /// (“settings.piano.brightness”, standard 14) was tuned to the dull Upright and sounded flat with the
    /// flute – it is now ignored.
    static let pianoBrightness = "settings.piano.brightness.v11"
    /// Bool: subtle room reverb of the piano (`AudioEngine.defaultReverbMix`); off = dry. Default: true.
    static let pianoRoom = "settings.piano.room"
    /// Float 0...1: Volume of the metronome. Standard: 0.8.
    static let metronomeVolume = "settings.volume.metronome"
    /// Float 0...1: Volume during monitoring of the input (useful only with headphones). Standard: 0.6.
    static let monitoringVolume = "settings.volume.monitoring"

    // MARK: Appearance
    /// `SettingsAppearance.rawValue`: "system" (Standard), "light", "dark".
    static let appearance = "settings.appearance"
    /// Bool: Reduce animations in the app - in addition to "Reduce movement" in macOS.
    static let reduceAnimations = "settings.reduceAnimations"
    /// Double 0.8...1.4: Factor on the note size (`LayoutOptions.staffSpace`). Default: 1.0.
    static let notationScale = "settings.notationScale"

    // MARK: Health
    /// Bool: discreet pause indicator after active practice time. Default: true.
    static let breakReminder = "settings.health.breakReminder"
    /// Int: Minutes of active practice time until the break signal (20/25/30/45). Standard: 25.
    static let breakMinutes = "settings.health.breakMinutes"
    /// Bool: show a notice if the weekly practice time rises sharply (> 2× the previous week). Default: true.
    static let weeklyLoadWarning = "settings.health.weeklyLoadWarning"

    /// Default values (for `UserDefaults.register`; `@AppStorage` calls it itself as well).
    static var defaults: [String: Any] {
        [
            defaultHelpLevel: HelpLevel.a.rawValue,
            colorByHand: true,
            pianoVolume: 0.9,
            metronomeVolume: 0.8,
            pianoBrightness: Double(AudioEngine.defaultBrightnessDB),
            pianoRoom: true,
            monitoringVolume: 0.6,
            appearance: SettingsAppearance.system.rawValue,
            reduceAnimations: false,
            notationScale: 1.0,
            breakReminder: true,
            breakMinutes: 25,
            weeklyLoadWarning: true,
        ]
    }
}

/// Reading helper for all areas (always with standard value, also without `register`).
@MainActor
enum AppSettings {
    private static var defaults: UserDefaults { .standard }

    static var defaultHelpLevel: HelpLevel {
        HelpLevel(rawValue: defaults.string(forKey: SettingsKeys.defaultHelpLevel) ?? "") ?? .a
    }

    static var colorByHand: Bool { bool(SettingsKeys.colorByHand, default: true) }
    static var reduceAnimations: Bool { bool(SettingsKeys.reduceAnimations, default: false) }
    static var breakReminder: Bool { bool(SettingsKeys.breakReminder, default: true) }
    static var weeklyLoadWarning: Bool { bool(SettingsKeys.weeklyLoadWarning, default: true) }

    static var breakMinutes: Int {
        let v = defaults.integer(forKey: SettingsKeys.breakMinutes)
        return v > 0 ? v : 25
    }

    static var notationScale: Double {
        let v = defaults.double(forKey: SettingsKeys.notationScale)
        return v > 0 ? min(1.4, max(0.8, v)) : 1
    }

    static var appearance: SettingsAppearance {
        SettingsAppearance(rawValue: defaults.string(forKey: SettingsKeys.appearance) ?? "") ?? .system
    }

    /// Score options with note size and hand colors from the settings (English note names).
    static func layoutOptions(_ base: LayoutOptions = .screen) -> LayoutOptions {
        var o = base
        o.staffSpace *= CGFloat(notationScale)
        o.noteNaming = .standard
        o.colorByHand = colorByHand
        return o
    }

    static func volume(_ key: String, default value: Float) -> Float {
        guard defaults.object(forKey: key) != nil else { return value }
        let v = defaults.float(forKey: key)
        return v.isFinite ? min(1, max(0, v)) : value
    }

    private static func bool(_ key: String, default value: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }

    /// Apply volume and appearance when starting (not in snapshot mode).
    static func applyStoredSettings(to engine: AudioEngine) {
        UserDefaults.standard.register(defaults: SettingsKeys.defaults)
        engine.pianoVolume = volume(SettingsKeys.pianoVolume, default: 0.9)
        engine.metronomeVolume = volume(SettingsKeys.metronomeVolume, default: 0.8)
        appearance.apply()
    }
}

/// Appearance of the app.
enum SettingsAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Same as macOS"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    @MainActor
    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
