import Foundation
import Observation
import Recognition

/// Counts the *active* exercise time since the last break and reports subtle hints (FEATURE-SPEC §13 Health).
///
/// Why active time instead of window time? Anyone who leaves the app open and brews tea isn't exercising.
/// Only counts the time when sounds were heard in the last `activityWindow` seconds (all areas listen via the
/// AudioService; one subscription is sufficient) or when an area reports activity (`markActivity()`). Longer
/// periods of silence (`breakGap`) count as a break.
///
/// Notifications are a *state* (`notice`), not a pop-up: Every area can display it as a quiet banner
/// (`HealthNoticeBanner`). Nothing is terminated automatically.
@MainActor
@Observable
final class HealthMonitor {
    enum Notice: Equatable, Identifiable {
        /// Subtle: loosen up briefly (from `breakMinutes`, default 25).
        case breakHint(minutes: Int)
        /// Clear: a real break is recommended (from 60 min).
        case breakStrong(minutes: Int)
        /// Weekly overtime more than doubled.
        case weeklyLoad(thisWeek: Int, lastWeek: Int)
        /// "Something hurts" was pressed.
        case pain

        var id: String {
            switch self {
            case .breakHint: return "break"
            case .breakStrong: return "breakStrong"
            case .weeklyLoad: return "weekly"
            case .pain: return "pain"
            }
        }
    }

    /// Active practice time since the last break (seconds).
    private(set) var activeSeconds: Double = 0
    /// Active practice time since app launch (seconds).
    private(set) var sessionSeconds: Double = 0
    private(set) var notice: Notice?

    /// How long after the last tone it is still counted as "active".
    let activityWindow: TimeInterval = 20
    /// Silence that counts as a break.
    let breakGap: TimeInterval = 5 * 60
    static let strongMinutes = 60

    @ObservationIgnored private var lastActivity: Date?
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var snoozedUntilSeconds: Double = 0
    @ObservationIgnored private var shownHint = false
    @ObservationIgnored private var shownStrong = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var subscription: UUID?

    var activeMinutes: Int { Int(activeSeconds / 60) }

    /// Subscribe to the note recognition (does NOT start the microphone) and the timer.
    func start(audio: AudioService) {
        guard loop == nil else { return }
        // Only credible tones count as activity (without expectation: only safe tones); a sound in the room
        // should not prolong the practice time.
        let box = FilterBox(filter: ExpectationFilter(parameters: audio.judgeParameters(level: 0)))
        subscription = audio.subscribe(passive: true) { [weak self] events in
            // All reports (including note-offs) are filtered so that its condition is correct.
            let notes = box.filter.accept(events, expected: [], sounding: audio.heardKeys)
            if !notes.isEmpty { self?.markActivity() }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.tick(now: Date())
            }
        }
    }

    /// Filter state across the event blocks.
    private final class FilterBox {
        var filter: ExpectationFilter
        init(filter: ExpectationFilter) { self.filter = filter }
    }

    /// A section reports practice activity (e.g., clicking on the on-screen keyboard, playing media).
    func markActivity(at date: Date = Date()) {
        if let last = lastActivity, date.timeIntervalSince(last) >= breakGap { resetAfterBreak() }
        lastActivity = date
        if lastTick == nil { lastTick = date }
    }

    func tick(now: Date) {
        defer { lastTick = now }
        guard let last = lastActivity else { return }
        let idle = now.timeIntervalSince(last)
        if idle >= breakGap {
            if activeSeconds > 0 { resetAfterBreak() }
            return
        }
        guard idle <= activityWindow, let previous = lastTick else { return }
        let delta = min(max(0, now.timeIntervalSince(previous)), 10)
        activeSeconds += delta
        sessionSeconds += delta
        evaluate()
    }

    private func evaluate() {
        guard AppSettings.breakReminder else { return }
        let minutes = activeMinutes
        if minutes >= Self.strongMinutes, !shownStrong {
            shownStrong = true
            if notice != .pain { notice = .breakStrong(minutes: minutes) }
        } else if minutes >= AppSettings.breakMinutes, !shownHint, activeSeconds >= snoozedUntilSeconds {
            shownHint = true
            if notice == nil { notice = .breakHint(minutes: minutes) }
        }
    }

    /// "Pause made": Counter back, note removed.
    func tookBreak() {
        resetAfterBreak()
        notice = nil
    }

    /// “Remind me later”: hide the notice, show it again after 10 minutes of active time.
    func snooze() {
        notice = nil
        snoozedUntilSeconds = activeSeconds + 10 * 60
        shownHint = false
    }

    func dismiss() { notice = nil }

    /// When "Something hurts" is called up: end the ongoing recording, playback, and listening of the
    /// workshop and weekly performance (the workshop does this at the start).
    @ObservationIgnored var onPain: (() -> Void)?

    /// Report "Something hurts" for all other areas (player stops, games end, playback of recordings stops) -
    /// even if the button is in the settings window.
    static let painReported = Notification.Name("pianostride.health.painReported")

    /// “Something hurts”: end the session (recording, playback, listening) and show a calm notice.
    func reportPain() {
        notice = .pain
        onPain?()
        NotificationCenter.default.post(name: Self.painReported, object: nil)
    }

    /// Compare the weekly overtime (minutes) with the previous week; report only once a week.
    func checkWeeklyLoad(thisWeek: Double, lastWeek: Double, weekKey: String) {
        guard AppSettings.weeklyLoadWarning, lastWeek >= 30, thisWeek > 2 * lastWeek else { return }
        let key = "health.weeklyLoadShown"
        guard UserDefaults.standard.string(forKey: key) != weekKey, notice == nil else { return }
        UserDefaults.standard.set(weekKey, forKey: key)
        notice = .weeklyLoad(thisWeek: Int(thisWeek.rounded()), lastWeek: Int(lastWeek.rounded()))
    }

    private func resetAfterBreak() {
        activeSeconds = 0
        snoozedUntilSeconds = 0
        shownHint = false
        shownStrong = false
        if case .breakHint = notice { notice = nil }
        if case .breakStrong = notice { notice = nil }
    }

    // MARK: Snapshot/preview

    func showSample(_ notice: Notice, activeMinutes: Int) {
        activeSeconds = Double(activeMinutes * 60)
        self.notice = notice
    }

    /// Text of the notice (same for all areas).
    static func text(for notice: Notice) -> (title: String, body: String, symbol: String) {
        switch notice {
        case .breakHint(let m):
            return ("\(m) minutes of active practice",
                    "Time to loosen up briefly: roll your shoulders for 30–60 seconds, shake out your hands, look into the distance. After that you will continue fresher.",
                    "figure.cooldown")
        case .breakStrong(let m):
            return ("\(m) minutes in a row already",
                    "Take a proper break of a few minutes now – get up, drink something. What you practiced settles during the break, not while playing on.",
                    "cup.and.saucer")
        case .weeklyLoad(let now, let before):
            return ("Much more practice time than last week",
                    "\(now) minutes this week, \(before) last week. Increase slowly – tendons and muscles need time to get used to playing more.",
                    "chart.line.uptrend.xyaxis")
        case .pain:
            return ("Listen to what your body tells you",
                    "Take your hands off the keys and have a break. Let your shoulders and arms hang loosely. Only continue today if it feels completely normal again. If the pain comes back or stays, have it checked by a doctor – Pianostride can't assess that.",
                    "hand.raised")
        }
    }
}
