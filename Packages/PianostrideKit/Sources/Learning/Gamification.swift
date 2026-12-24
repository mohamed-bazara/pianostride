import Foundation
import MusicCore

// MARK: - XP

/// Points for diligence (FEATURE-SPEC §14). No upper limit.
public struct XPRules: Codable, Hashable, Sendable {
    public var perActiveMinute = 10
    public var perCompletedStep = 5
    /// For each NEW star reached (repeating the same stars does not bring star XP).
    public var perNewStar = 20
    /// First passing of a lesson.
    public var lessonCompleted = 25
    public var stageCompleted = 100
    public var bronze = 50
    public var silver = 100
    public var gold = 200
    public var badge = 50
    public var dailyPlanCompleted = 30

    public init() {}
    public static let standard = XPRules()
}

/// Something that brings XP.
public enum XPEvent: Codable, Hashable, Sendable {
    /// Active practice minutes (time with played notes, not idle time).
    case activeMinutes(Double)
    case stepCompleted
    case lessonCompleted(stars: Int, previousStars: Int)
    case stageCompleted
    case medal(MasteryLevel, previous: MasteryLevel)
    case badge
    case dailyPlanCompleted
}

/// XP calculation.
///
/// Why XP mainly for minutes and not for points in the game? XP rewards diligence, and stars and medals
/// reward skill (FEATURE-SPEC §14). Those who practice slowly and thoroughly should not receive fewer XP
/// than someone who quickly clicks through easy games. Only newly earned stars/medals count, so that
/// repeating the same lesson is not “XP farming.”
public enum XP {
    public static func points(for event: XPEvent, rules: XPRules = .standard) -> Int {
        switch event {
        case .activeMinutes(let m):
            guard m.isFinite, m > 0 else { return 0 }
            return Int((m * Double(rules.perActiveMinute)).rounded(.down))
        case .stepCompleted:
            return rules.perCompletedStep
        case .lessonCompleted(let stars, let previous):
            let s = min(max(stars, 0), 3), p = min(max(previous, 0), 3)
            let first = p == 0 && s >= 1 ? rules.lessonCompleted : 0
            return first + max(0, s - p) * rules.perNewStar
        case .stageCompleted:
            return rules.stageCompleted
        case .medal(let level, let previous):
            let values = [MasteryLevel.bronze: rules.bronze, .silver: rules.silver, .gold: rules.gold]
            return MasteryLevel.allCases.filter { $0 > previous && $0 <= level }.compactMap { values[$0] }.reduce(0, +)
        case .badge:
            return rules.badge
        case .dailyPlanCompleted:
            return rules.dailyPlanCompleted
        }
    }

    public static func total(_ events: [XPEvent], rules: XPRules = .standard) -> Int {
        events.reduce(0) { $0 + points(for: $1, rules: rules) }
    }
}

/// Stood within a level.
public struct LevelProgress: Hashable, Sendable {
    public var level: Int
    public var xpIntoLevel: Int
    public var xpForNextLevel: Int
    public var fraction: Double { xpForNextLevel > 0 ? Double(xpIntoLevel) / Double(xpForNextLevel) : 0 }
}

/// Level curve: From level L to L+1 you need 200 + 50·(L−1) XP.
///
/// Gradually increasing: Level 2 after 20 active minutes, Level 10 after ≈ 6 hours, Level 50 after ≈ 115
/// hours (≈ 1–1.5 years with 4–5 training days per week). Linear-growing intervals instead of exponential:
/// exponential curves cause levels to practically plateau after a few months, which tends to discourage
/// adults more. The same formula continues beyond Level 50.
public enum LevelCurve {
    public static let tableMaxLevel = 50

    public static func xpToAdvance(from level: Int) -> Int { 200 + 50 * (max(1, level) - 1) }

    /// Total XP, from which you reach `level` (Level 1 = 0 XP).
    public static func totalXP(forLevel level: Int) -> Int {
        let n = max(1, level) - 1
        return 200 * n + 50 * n * (n - 1) / 2
    }

    /// Table Level 1–50: `table[i]` = Total XP for level i + 1.
    public static let table: [Int] = (1...tableMaxLevel).map(totalXP(forLevel:))

    public static func level(forXP xp: Int) -> Int {
        guard xp > 0 else { return 1 }
        // Quadratic formula as starting value, then adjust exactly (no decimal rounding errors).
        let n = Double(xp)
        var level = max(1, Int(((-175 + (175 * 175 + 100 * n).squareRoot()) / 50).rounded(.down)) + 1)
        while totalXP(forLevel: level + 1) <= xp { level += 1 }
        while level > 1 && totalXP(forLevel: level) > xp { level -= 1 }
        return level
    }

    public static func progress(forXP xp: Int) -> LevelProgress {
        let level = level(forXP: xp)
        return LevelProgress(level: level, xpIntoLevel: max(0, xp) - totalXP(forLevel: level),
                             xpForNextLevel: xpToAdvance(from: level))
    }
}

// MARK: - Weekly streak

/// ISO calendar week.
public struct WeekID: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public var year: Int
    public var week: Int

    public static func < (l: WeekID, r: WeekID) -> Bool { (l.year, l.week) < (r.year, r.week) }
    public var description: String { "Week \(week)/\(year)" }
}

/// A week of the series.
public struct WeekRecord: Hashable, Sendable {
    public var week: WeekID
    public var start: Date
    public var practiceDays: Int
    public var goalReached: Bool
    public var jokerUsed: Bool
    /// Current week (not yet completed).
    public var isCurrent: Bool
}

public struct StreakStatus: Hashable, Sendable {
    /// Weeks in a row with the target achieved (Joker weeks maintain the series, but are not counted).
    public var current: Int
    public var longest: Int
    public var thisWeekDays: Int
    public var thisWeekGoalReached: Bool
    /// Remaining practice days this week (0, if reached).
    public var daysMissingThisWeek: Int
    /// Is a joker ready (in case the target is missed this week)?
    public var jokerAvailable: Bool
    public var weeks: [WeekRecord]
}

/// Weekly series with weekly goal in practice days (Standard 4 of 7) and automatic joker.
///
/// Why weeks instead of daily streaks? Daily streaks punish a free day and create pressure (research); a
/// weekly goal allows breaks and still rewards regularity. Joker: at most one every 4 weeks, it is
/// automatically used for a missed week and keeps the streak going (but does not count as a completed week).
/// Weeks according to ISO 8601 (Monday–Sunday, week 1 includes the first Thursday), in the time zone provided
/// – a day counts there wherever practice was done, even across the year-end and week 53.
public struct WeeklyStreakCalculator: Sendable {
    public var goalDays: Int
    public var jokerEveryWeeks: Int
    public let calendar: Calendar

    public init(goalDays: Int = 4, jokerEveryWeeks: Int = 4, timeZone: TimeZone) {
        self.goalDays = min(7, max(1, goalDays))
        self.jokerEveryWeeks = max(1, jokerEveryWeeks)
        var c = Calendar(identifier: .iso8601)
        c.timeZone = timeZone
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        self.calendar = c
    }

    public func weekID(for date: Date) -> WeekID {
        let comps = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return WeekID(year: comps.yearForWeekOfYear ?? 0, week: comps.weekOfYear ?? 0)
    }

    public func weekStart(for date: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    public func status(practiceDates: [Date], now: Date) -> StreakStatus {
        let days = Set(practiceDates.filter { $0 <= now }.map { calendar.startOfDay(for: $0) })
        let currentStart = weekStart(for: now)
        let thisWeek = days.filter { $0 >= currentStart }.count
        guard let first = days.min() else {
            return StreakStatus(current: 0, longest: 0, thisWeekDays: 0, thisWeekGoalReached: false,
                                daysMissingThisWeek: goalDays, jokerAvailable: false, weeks: [])
        }
        var weeks: [WeekRecord] = []
        var start = weekStart(for: first)
        var streak = 0, longest = 0
        var lastJoker: Int?
        var index = 0
        while start <= currentStart {
            guard let next = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { break }
            let count = days.filter { $0 >= start && $0 < next }.count
            let isCurrent = start == currentStart
            let reached = count >= goalDays
            var joker = false
            if reached {
                streak += 1
            } else if isCurrent {
                // This week: still open, the series remains suspended.
            } else if streak > 0, lastJoker.map({ index - $0 >= jokerEveryWeeks }) ?? true {
                joker = true
                lastJoker = index
            } else {
                streak = 0
            }
            longest = max(longest, streak)
            weeks.append(WeekRecord(week: weekID(for: start), start: start, practiceDays: count, goalReached: reached,
                                    jokerUsed: joker, isCurrent: isCurrent))
            start = next
            index += 1
        }
        let currentIndex = weeks.count - 1
        let jokerReady = streak > 0 && (lastJoker.map { currentIndex - $0 >= jokerEveryWeeks } ?? true)
        return StreakStatus(current: streak, longest: longest, thisWeekDays: thisWeek,
                            thisWeekGoalReached: thisWeek >= goalDays, daysMissingThisWeek: max(0, goalDays - thisWeek),
                            jokerAvailable: jokerReady, weeks: weeks)
    }
}

// MARK: - Badges

/// Statistics snapshot for the badges evaluation (provides persistence).
public struct StatsSnapshot: Codable, Hashable, Sendable {
    public var notesHeard = 0
    public var lessonsCompleted = 0
    public var threeStarLessons = 0
    /// Pieces with at least ★★ (in tempo).
    public var piecesTwoStar = 0
    public var bothHandsPiecesTwoStar = 0
    public var chordsPlayedCorrectly = 0
    public var noteFlashBestStreak = 0
    public var longestWeeklyStreak = 0
    public var goldPieces = 0
    public var activeMinutes: Double = 0
    public var earTasksCorrect = 0
    public var improvisations = 0
    public var accompanimentsTwoStar = 0
    public var readingLevel = 0
    public var overnightChecksPassed = 0
    /// Scales with an evenness ≥ 0.85.
    public var evenScales = 0
    /// Completed stages (0 = stage 0 completed → 1).
    public var stagesCompleted = 0
    public var practiceDays = 0

    public init() {}
}

/// The size at which a badge is measured.
public enum BadgeMetric: String, Codable, Sendable, CaseIterable {
    case notesHeard, lessonsCompleted, threeStarLessons, piecesTwoStar, bothHandsPiecesTwoStar, chordsPlayedCorrectly,
         noteFlashBestStreak, longestWeeklyStreak, goldPieces, activeHours, earTasksCorrect, improvisations,
         accompanimentsTwoStar, readingLevel, overnightChecksPassed, evenScales, stagesCompleted, practiceDays

    public func value(in s: StatsSnapshot) -> Int {
        switch self {
        case .notesHeard: return s.notesHeard
        case .lessonsCompleted: return s.lessonsCompleted
        case .threeStarLessons: return s.threeStarLessons
        case .piecesTwoStar: return s.piecesTwoStar
        case .bothHandsPiecesTwoStar: return s.bothHandsPiecesTwoStar
        case .chordsPlayedCorrectly: return s.chordsPlayedCorrectly
        case .noteFlashBestStreak: return s.noteFlashBestStreak
        case .longestWeeklyStreak: return s.longestWeeklyStreak
        case .goldPieces: return s.goldPieces
        case .activeHours: return s.activeMinutes.isFinite ? Int(s.activeMinutes / 60) : 0
        case .earTasksCorrect: return s.earTasksCorrect
        case .improvisations: return s.improvisations
        case .accompanimentsTwoStar: return s.accompanimentsTwoStar
        case .readingLevel: return s.readingLevel
        case .overnightChecksPassed: return s.overnightChecksPassed
        case .evenScales: return s.evenScales
        case .stagesCompleted: return s.stagesCompleted
        case .practiceDays: return s.practiceDays
        }
    }
}

/// A badge for a real milestone.
public struct Badge: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var description: String
    /// SF-Symbol.
    public var symbolName: String
    public var metric: BadgeMetric
    public var target: Int

    public func isEarned(by s: StatsSnapshot) -> Bool { metric.value(in: s) >= target }

    /// Progress 0…1.
    public func progress(in s: StatsSnapshot) -> Double {
        target > 0 ? min(1, Double(max(0, metric.value(in: s))) / Double(target)) : 1
    }
}

/// Badge catalog (FEATURE-SPEC §14): only milestones, no collection compulsion.
public enum BadgeCatalog {
    public static let all: [Badge] = [
        Badge(id: "first-note", title: "First Note", description: "The app heard your first note.",
              symbolName: "music.note", metric: .notesHeard, target: 1),
        Badge(id: "first-song", title: "First Song", description: "Played your first piece in tempo with ★★.",
              symbolName: "music.quarternote.3", metric: .piecesTwoStar, target: 1),
        Badge(id: "both-hands", title: "Both Hands", description: "Played a piece with both hands with ★★.",
              symbolName: "hands.clap", metric: .bothHandsPiecesTwoStar, target: 1),
        Badge(id: "first-chord", title: "First Chord", description: "Played your first chord cleanly.",
              symbolName: "pianokeys", metric: .chordsPlayedCorrectly, target: 1),
        Badge(id: "note-fox", title: "Note Fox", description: "100 hits in a row in Note Flash – without a mistake.",
              symbolName: "bolt", metric: .noteFlashBestStreak, target: 100),
        Badge(id: "loyal-weeks", title: "Faithful Week", description: "Reached your weekly goal 7 weeks in a row.",
              symbolName: "calendar", metric: .longestWeeklyStreak, target: 7),
        Badge(id: "quarter-year", title: "A Quarter of a Year", description: "Reached your weekly goal 13 weeks in a row.",
              symbolName: "calendar.badge.checkmark", metric: .longestWeeklyStreak, target: 13),
        Badge(id: "first-gold", title: "First Gold", description: "A piece so secure that it earns gold.",
              symbolName: "medal", metric: .goldPieces, target: 1),
        Badge(id: "repertoire-10", title: "Repertoire 10", description: "10 gold pieces in your repertoire.",
              symbolName: "books.vertical", metric: .goldPieces, target: 10),
        Badge(id: "three-stars", title: "Straight Threes", description: "★★★ in a lesson for the first time.",
              symbolName: "star.fill", metric: .threeStarLessons, target: 1),
        Badge(id: "ten-hours", title: "Ten Hours", description: "10 hours of active practice.",
              symbolName: "clock", metric: .activeHours, target: 10),
        Badge(id: "fifty-hours", title: "Endurance", description: "50 hours of active practice.",
              symbolName: "clock.badge.checkmark", metric: .activeHours, target: 50),
        Badge(id: "good-ear", title: "Good Ear", description: "Solved 100 Ear Training tasks correctly.",
              symbolName: "ear", metric: .earTasksCorrect, target: 100),
        Badge(id: "own-music", title: "My Own Music", description: "Played your first improvisation.",
              symbolName: "sparkles", metric: .improvisations, target: 1),
        Badge(id: "accompanist", title: "Accompanist", description: "Accompanied a chord progression in tempo with ★★.",
              symbolName: "guitars", metric: .accompanimentsTwoStar, target: 1),
        Badge(id: "sight-reader", title: "Sight-Reader", description: "Reached reading level 3 in the weekly check.",
              symbolName: "eye", metric: .readingLevel, target: 3),
        Badge(id: "overnight", title: "Overnight", description: "Passed the first overnight check – you've really got it.",
              symbolName: "moon.stars", metric: .overnightChecksPassed, target: 1),
        Badge(id: "even-scale", title: "Scale Runner", description: "Played a scale completely evenly.",
              symbolName: "stairs", metric: .evenScales, target: 1),
        Badge(id: "arrived", title: "Arrived", description: "Completed stage 0.",
              symbolName: "flag", metric: .stagesCompleted, target: 1),
        Badge(id: "halfway", title: "Halftime", description: "Completed stage 4 – chords and accompaniment are secure.",
              symbolName: "flag.checkered", metric: .stagesCompleted, target: 5),
    ]

    public static func badge(id: String) -> Badge? { all.first { $0.id == id } }

    /// All achieved badges.
    public static func earned(by s: StatsSnapshot) -> [Badge] { all.filter { $0.isEarned(by: s) } }

    /// Newly received badges (for the discreet hint), in catalog order.
    public static func newlyEarned(by s: StatsSnapshot, alreadyEarned: Set<String>) -> [Badge] {
        earned(by: s).filter { !alreadyEarned.contains($0.id) }
    }
}
