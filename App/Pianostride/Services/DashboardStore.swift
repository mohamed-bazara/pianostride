import Foundation
import Learning
import MusicCore
import Observation
import Persistence

/// All numbers in the progress dashboard (value type; from the database, as an example, or blank).
struct DashboardData: Sendable {
    struct Day: Identifiable, Hashable, Sendable {
        var date: Date
        var minutes: Double
        var id: Date { date }
    }

    struct Week: Identifiable, Hashable, Sendable {
        var start: Date
        var minutes: Double
        var practiceDays: Int
        var id: Date { start }
    }

    /// Dashboard capability (Spec §12). The five learning paths are named as everywhere in the app (glossary:
    /// the name of the `Strand` is decisive); only the repertoire is a separate area.
    enum SkillArea: String, CaseIterable, Identifiable, Sendable {
        case reading, rhythm, ear, chords, technique, repertoire
        var id: String { rawValue }

        /// The learning strand behind it (nil = repertoire).
        var strand: Strand? {
            switch self {
            case .reading: return .reading
            case .rhythm: return .rhythm
            case .ear: return .ear
            case .chords: return .harmony
            case .technique: return .technique
            case .repertoire: return nil
            }
        }

        var title: String { strand?.displayName ?? "Repertoire" }

        var symbol: String { strand?.symbolName ?? "music.note.list" }

        /// Persistence skills that fall within this area (lessons without prefixes → repertoire/learning path
        /// not).
        var skills: [Skill] {
            switch self {
            case .reading: return [.reading]
            case .rhythm: return [.rhythm]
            case .ear: return [.ear]
            case .chords: return [.chords]
            case .technique: return [.technique]
            case .repertoire: return [.repertoire]
            }
        }

        /// Where you practice this specifically.
        var practiceHint: String {
            switch self {
            case .reading: return "Note Flash and sight-reading in Training"
            case .rhythm: return "reading rhythms or playing them back by ear in Training"
            case .ear: return "playing back intervals and short melodies in Ear Training"
            case .chords: return "Chord Flash and Accompaniment Builder"
            case .technique: return "Scales & Technique, slowly and evenly"
            case .repertoire: return "reviewing a piece from your repertoire"
            }
        }
    }

    struct SkillValue: Identifiable, Hashable, Sendable {
        var area: SkillArea
        /// 0...1 (weighted younger results); nil = no data yet.
        var value: Double?
        var attempts: Int
        /// Change compared with the four weeks before (percentage points / 100); nil = no comparison.
        var trend: Double?
        var id: SkillArea { area }
    }

    struct SkillPoint: Identifiable, Hashable, Sendable {
        var week: Date
        var area: SkillArea
        var accuracy: Double
        var id: String { "\(area.rawValue)-\(week.timeIntervalSince1970)" }
    }

    struct KeyStat: Hashable, Sendable {
        var midi: Int
        var total: Int
        var errorRate: Double
        var timingErrorRate: Double
    }

    struct GameRecord: Identifiable, Hashable, Sendable {
        var game: String
        var mode: String
        var score: Int
        var accuracy: Double
        var playCount: Int
        var date: Date
        var id: String { game + "/" + mode }
    }

    struct BadgeState: Identifiable, Hashable, Sendable {
        var badge: Badge
        var unlockedAt: Date?
        /// 0…1 or nil (metric cannot be evaluated yet).
        var progress: Double?
        var id: String { badge.id }
        var earned: Bool { unlockedAt != nil }
    }

    struct RecordingItem: Identifiable, Hashable, Sendable {
        var id: Int64
        var title: String
        var createdAt: Date
        var duration: Double
        var relativePath: String
        var isPerformance: Bool { DashboardData.isPerformanceTitle(title) }
    }

    static let performancePrefix = "Weekly Performance"
    /// Prefix used by the German versions of the app. Recordings saved back then keep their title.
    static let legacyPerformancePrefix = "Wochen-Vorspiel"

    static func isPerformanceTitle(_ title: String) -> Bool {
        title.hasPrefix(performancePrefix) || title.hasPrefix(legacyPerformancePrefix)
    }

    var days: [Day] = []
    var weeks: [Week] = []
    var skills: [SkillValue] = SkillArea.allCases.map { SkillValue(area: $0, value: nil, attempts: 0, trend: nil) }
    var skillHistory: [SkillPoint] = []
    var keys: [Int: KeyStat] = [:]
    var games: [GameRecord] = []
    var xp = 0
    var streakCurrent = 0
    var streakLongest = 0
    var thisWeekDays = 0
    var goalDays = 4
    var jokerAvailable = false
    var badges: [BadgeState] = BadgeCatalog.all.map { BadgeState(badge: $0, unlockedAt: nil, progress: 0) }
    var recordings: [RecordingItem] = []
    var lessonsCompleted = 0
    var lessonStars = 0
    var repertoireCount = 0

    var level: LevelProgress { LevelCurve.progress(forXP: xp) }
    var totalMinutes28: Double { days.reduce(0) { $0 + $1.minutes } }
    var minutesThisWeek: Double { weeks.last?.minutes ?? 0 }
    var minutesLastWeek: Double { weeks.count >= 2 ? weeks[weeks.count - 2].minutes : 0 }
    var hasPractice: Bool { days.contains { $0.minutes > 0 } || weeks.contains { $0.minutes > 0 } }
    var hasSkillData: Bool { skills.contains { $0.value != nil } }
    var isEmpty: Bool { !hasPractice && !hasSkillData && keys.isEmpty && games.isEmpty && recordings.isEmpty && xp == 0 }

    var performances: [RecordingItem] { recordings.filter(\.isPerformance) }

    /// Keys with enough data, worst first.
    var weakKeys: [KeyStat] {
        keys.values.filter { $0.total >= 4 && $0.errorRate >= 0.15 }.sorted { $0.errorRate > $1.errorRate }
    }
}

/// Loads dashboard data from the database.
@MainActor
@Observable
final class DashboardStore {
    private(set) var data = DashboardData()
    private(set) var isLoading = false
    private(set) var loadedOnce = false
    private(set) var error: String?
    /// An update requested while loading (e.g. after deleting a recording): runs right afterwards, so that
    /// the new state is not lost.
    @ObservationIgnored private var reloadRequested = false

    let calendar = Calendar.pianostride()

    func load(database: AppDatabase?, learning: LearningCoordinator?) async {
        guard let database else { return }
        guard !isLoading else {
            reloadRequested = true
            return
        }
        isLoading = true
        repeat {
            reloadRequested = false
            await loadOnce(database: database, learning: learning)
        } while reloadRequested
        isLoading = false
        loadedOnce = true
    }

    private func loadOnce(database: AppDatabase, learning: LearningCoordinator?) async {
        let now = Date()
        let cal = calendar
        do {
            var d = DashboardData()
            let dayStats = try await database.statistics.practiceMinutesPerDay(days: 28, now: now, calendar: cal)
            d.days = dayStats.map { .init(date: $0.day.startDate(in: cal), minutes: $0.minutes) }
            let weekStats = try await database.statistics.practiceMinutesPerWeek(weeks: 12, now: now, calendar: cal)
            d.weeks = weekStats.map { .init(start: $0.weekStart.startDate(in: cal), minutes: $0.minutes, practiceDays: $0.practiceDays) }
            let skillStats = try await database.statistics.skillStatsPerWeek(weeks: 12, now: now, calendar: cal)
            Self.fillSkills(&d, from: skillStats, calendar: cal, now: now)
            let heat = try await database.statistics.noteErrorHeatmap(days: 30, now: now, calendar: cal)
            d.keys = Dictionary(heat.map { ($0.midi, DashboardData.KeyStat(midi: $0.midi, total: $0.total, errorRate: $0.errorRate,
                                                                           timingErrorRate: $0.timingErrorRate)) },
                                uniquingKeysWith: { a, _ in a })
            d.games = try await database.games.bestPerMode().map {
                .init(game: $0.game, mode: $0.modeKey, score: $0.best.score, accuracy: $0.best.accuracy,
                      playCount: $0.playCount, date: $0.best.playedAt)
            }
            let profile = try await database.profile.fetchOrCreate(now: now)
            d.xp = profile.xp
            d.goalDays = profile.weeklyGoalDays
            if let streak = learning?.streak {
                d.streakCurrent = streak.current
                d.streakLongest = streak.longest
                d.thisWeekDays = streak.thisWeekDays
                d.jokerAvailable = streak.jokerAvailable
            } else {
                d.streakCurrent = profile.streakWeeks
            }
            let lessons = try await database.lessons.fetchAll()
            d.lessonsCompleted = lessons.filter(\.isCompleted).count
            d.lessonStars = lessons.reduce(0) { $0 + $1.stars }
            let pieces = try await database.pieces.fetchAll()
            d.repertoireCount = pieces.filter(\.inRepertoire).count
            d.recordings = try await database.recordings.fetchAll().compactMap { r in
                guard let id = r.id else { return nil }
                return .init(id: id, title: r.title ?? "Recording", createdAt: r.createdAt, duration: r.durationSeconds,
                             relativePath: r.filePath)
            }
            // Badges: saved disconnections + what can be proven from existing data.
            var unlocked = Dictionary(try await database.achievements.fetchAll().map { ($0.id, $0.unlockedAt) },
                                      uniquingKeysWith: { a, _ in a })
            var snap = StatsSnapshot()
            snap.lessonsCompleted = d.lessonsCompleted
            snap.threeStarLessons = lessons.filter { $0.stars >= 3 }.count
            snap.piecesTwoStar = pieces.filter { $0.medal >= .silver }.count
            snap.goldPieces = pieces.filter { $0.medal == .gold }.count
            snap.longestWeeklyStreak = d.streakLongest
            // Ear-catching sounds throughout the entire time (not just during the 30 days of the heatmap) –
            // otherwise, a badge would be lost again after a practice break.
            let allNotes = try await database.statistics.noteErrorHeatmap(days: 3_650, now: now, calendar: cal)
            snap.notesHeard = allNotes.reduce(0) { $0 + $1.total }
            let longWeeks = try await database.statistics.practiceMinutesPerWeek(weeks: 260, now: now, calendar: cal)
            snap.activeMinutes = longWeeks.reduce(0) { $0 + $1.minutes }
            snap.practiceDays = longWeeks.reduce(0) { $0 + $1.practiceDays }
            let stages = try await database.lessons.progressByStage()
            snap.stagesCompleted = stages.filter { $0.lessonCount > 0 && $0.completedCount == $0.lessonCount }.count
            let measurable: Set<BadgeMetric> = [.lessonsCompleted, .threeStarLessons, .piecesTwoStar, .goldPieces,
                                                .longestWeeklyStreak, .notesHeard, .activeHours, .practiceDays, .stagesCompleted]
            // Record newly earned badges: once earned, always earned (with this date).
            for b in BadgeCatalog.all where unlocked[b.id] == nil && measurable.contains(b.metric) && b.isEarned(by: snap) {
                if (try? await database.achievements.unlock(b.id, at: now)) != nil { unlocked[b.id] = now }
            }
            d.badges = BadgeCatalog.all.map { b in
                let measured = measurable.contains(b.metric)
                let date = unlocked[b.id] ?? (measured && b.isEarned(by: snap) ? now : nil)
                return .init(badge: b, unlockedAt: date, progress: measured ? b.progress(in: snap) : nil)
            }
            data = d
            error = nil
        } catch {
            self.error = "The statistics could not be loaded: \(error.localizedDescription)"
        }
    }

    /// Weighted ability values (earlier weeks count more) and course per week.
    ///
    /// The age of one week counts in calendar weeks up to the current week—not as a gap in the list of weeks
    /// with data. Otherwise, after a practice break, one week from ten weeks ago would be considered the
    /// "last week," and weighting and trend ("one month ago") would not match.
    static func fillSkills(_ d: inout DashboardData, from stats: [SkillWeekStats], calendar: Calendar, now: Date) {
        let currentWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        func weeksAgo(_ week: CalendarDay) -> Double {
            let days = calendar.dateComponents([.day], from: week.startDate(in: calendar), to: currentWeek).day ?? 0
            return max(0, (Double(days) / 7).rounded())
        }
        var history: [DashboardData.SkillPoint] = []
        var values: [DashboardData.SkillValue] = []
        for area in DashboardData.SkillArea.allCases {
            let rows = stats.filter { area.skills.contains($0.skill) && $0.attemptCount > 0 }
            var byWeek: [CalendarDay: (acc: Double, n: Int)] = [:]
            for r in rows {
                let cur = byWeek[r.weekStart] ?? (0, 0)
                byWeek[r.weekStart] = (cur.acc + r.averageAccuracy * Double(r.attemptCount), cur.n + r.attemptCount)
            }
            for (w, v) in byWeek where v.n > 0 {
                history.append(.init(week: w.startDate(in: calendar), area: area, accuracy: v.acc / Double(v.n)))
            }
            // Weight halves every four weeks.
            var sum = 0.0, weightSum = 0.0, attempts = 0
            var recent = (0.0, 0), older = (0.0, 0)
            for (w, v) in byWeek where v.n > 0 {
                let age = weeksAgo(w)
                let weight = pow(0.5, age / 4) * Double(v.n)
                sum += (v.acc / Double(v.n)) * weight
                weightSum += weight
                attempts += v.n
                if age < 4 { recent = (recent.0 + v.acc, recent.1 + v.n) } else if age < 8 { older = (older.0 + v.acc, older.1 + v.n) }
            }
            let value = weightSum > 0 ? sum / weightSum : nil
            let trend: Double? = (recent.1 > 0 && older.1 > 0) ? recent.0 / Double(recent.1) - older.0 / Double(older.1) : nil
            values.append(.init(area: area, value: value, attempts: attempts, trend: trend))
        }
        d.skills = values
        d.skillHistory = history.sorted { $0.week < $1.week }
    }

    // MARK: Snapshot

    func showSample(_ data: DashboardData) {
        self.data = data
        loadedOnce = true
    }
}

extension DashboardData {
    /// More plausible example learning state (about 10 weeks in) for snapshots.
    static func sample(now: Date = Date(), calendar: Calendar = .pianostride()) -> DashboardData {
        var d = DashboardData()
        let today = calendar.startOfDay(for: now)
        let pattern: [Double] = [22, 0, 31, 18, 0, 26, 35, 15, 0, 28, 24, 0, 30, 41, 20, 0, 25, 33, 0, 19, 27,
                                 0, 32, 28, 17, 0, 36, 24]
        d.days = pattern.enumerated().map { i, m in
            .init(date: calendar.date(byAdding: .day, value: i - (pattern.count - 1), to: today) ?? today, minutes: m)
        }
        let weekMinutes: [Double] = [45, 70, 95, 80, 120, 110, 135, 150, 140, 165, 158, 132]
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        d.weeks = weekMinutes.enumerated().map { i, m in
            .init(start: calendar.date(byAdding: .weekOfYear, value: i - (weekMinutes.count - 1), to: weekStart) ?? weekStart,
                  minutes: m, practiceDays: min(6, Int(m / 25) + 1))
        }
        let base: [DashboardData.SkillArea: [Double]] = [
            .reading: [0.58, 0.61, 0.63, 0.66, 0.70, 0.72, 0.74, 0.77],
            .rhythm: [0.62, 0.60, 0.64, 0.63, 0.66, 0.65, 0.69, 0.68],
            .ear: [0.48, 0.50, 0.55, 0.53, 0.58, 0.61, 0.60, 0.64],
            .chords: [0.40, 0.44, 0.47, 0.52, 0.55, 0.57, 0.62, 0.66],
            .technique: [0.66, 0.68, 0.70, 0.71, 0.73, 0.76, 0.78, 0.81],
            .repertoire: [0.55, 0.58, 0.62, 0.66, 0.69, 0.72, 0.75, 0.79],
        ]
        for area in DashboardData.SkillArea.allCases {
            let series = base[area] ?? []
            for (i, v) in series.enumerated() {
                let w = calendar.date(byAdding: .weekOfYear, value: i - (series.count - 1), to: weekStart) ?? weekStart
                d.skillHistory.append(.init(week: w, area: area, accuracy: v))
            }
        }
        d.skills = DashboardData.SkillArea.allCases.map { a in
            let s = base[a] ?? []
            let trend = s.count >= 8 ? (s.suffix(4).reduce(0, +) - s.prefix(4).reduce(0, +)) / 4 : nil
            return .init(area: a, value: s.last, attempts: 12 + s.count * 3, trend: trend)
        }
        let rates: [Int: Double] = [60: 0.03, 62: 0.05, 64: 0.04, 65: 0.12, 66: 0.42, 67: 0.06, 69: 0.09, 70: 0.31, 71: 0.22,
                                    72: 0.08, 74: 0.14, 76: 0.19, 77: 0.26, 79: 0.11, 48: 0.18, 50: 0.24, 52: 0.15, 53: 0.33,
                                    55: 0.12, 57: 0.20, 59: 0.28, 61: 0.36, 63: 0.29, 43: 0.38, 45: 0.27, 47: 0.31]
        d.keys = Dictionary(uniqueKeysWithValues: rates.map { ($0.key, KeyStat(midi: $0.key, total: 24, errorRate: $0.value, timingErrorRate: $0.value / 2)) })
        d.games = [
            // Real game IDs (`TrainingGame.rawValue` or “readingCheck”), as the training stores them.
            .init(game: "noteFlash", mode: "60s-treble", score: 34, accuracy: 0.94, playCount: 18, date: now.addingTimeInterval(-86_400 * 2)),
            .init(game: "ear", mode: "level2", score: 9, accuracy: 0.9, playCount: 7, date: now.addingTimeInterval(-86_400 * 5)),
            .init(game: "rhythm", mode: "level1", score: 870, accuracy: 0.87, playCount: 11, date: now.addingTimeInterval(-86_400)),
            .init(game: "chordFlash", mode: "level1", score: 21, accuracy: 0.84, playCount: 5, date: now.addingTimeInterval(-86_400 * 9)),
            .init(game: "readingCheck", mode: "readingCheck", score: 3, accuracy: 0.86, playCount: 2, date: now.addingTimeInterval(-86_400 * 4)),
        ]
        d.xp = 3_420
        d.streakCurrent = 6
        d.streakLongest = 6
        d.thisWeekDays = 3
        d.goalDays = 4
        d.jokerAvailable = true
        let earned: Set<String> = ["first-note", "first-song", "first-chord", "three-stars", "arrived", "ten-hours"]
        let partial: [Double] = [0.85, 0.4, 0.3, 0.12, 0.6]
        d.badges = BadgeCatalog.all.enumerated().map { i, b in
            .init(badge: b, unlockedAt: earned.contains(b.id) ? now.addingTimeInterval(-86_400 * 12) : nil,
                  progress: earned.contains(b.id) ? 1 : partial[i % partial.count])
        }
        // Weekly performance "this week": always within the current calendar week (also early on Mondays), which is
        // exactly one week before the previous week - otherwise, depending on the day of the week, it ends up
        // in the wrong field.
        let thisWeek = weekStart.addingTimeInterval(max(60, now.timeIntervalSince(weekStart) / 2))
        let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: thisWeek) ?? thisWeek
        func performance(_ id: Int64, _ date: Date, seconds: Double, file: String) -> RecordingItem {
            .init(id: id, title: "\(DashboardData.performancePrefix) · Week \(calendar.component(.weekOfYear, from: date)) · Ode to Joy",
                  createdAt: date, duration: seconds, relativePath: file)
        }
        d.recordings = [
            performance(1, thisWeek, seconds: 48, file: "Vorspiel/a.m4a"),
            performance(2, lastWeek, seconds: 55, file: "Vorspiel/b.m4a"),
            .init(id: 3, title: "Workshop · Melody in G", createdAt: now.addingTimeInterval(-86_400 * 3), duration: 72,
                  relativePath: "Werkstatt/c.m4a"),
        ]
        d.lessonsCompleted = 17
        d.lessonStars = 41
        d.repertoireCount = 4
        return d
    }
}
