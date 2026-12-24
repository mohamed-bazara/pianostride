import Foundation
import GRDB
import MusicCore

// MARK: - Dashboard result types

/// Practice time of a calendar day.
public struct DailyPracticeMinutes: Hashable, Sendable {
    public var day: CalendarDay
    /// Active practice minutes (`practice_session.activeSeconds / 60`).
    public var minutes: Double
    /// Number of sessions started (including those without active time).
    public var sessionCount: Int

    public init(day: CalendarDay, minutes: Double, sessionCount: Int) {
        self.day = day
        self.minutes = minutes
        self.sessionCount = sessionCount
    }
}

/// Practice time of a calendar week (ISO: Monday–Sunday).
public struct WeeklyPracticeMinutes: Hashable, Sendable {
    /// Monday of the week.
    public var weekStart: CalendarDay
    public var minutes: Double
    /// Days with active practice time > 0 — basis for weekly goal and weekly streak.
    public var practiceDays: Int
    public var sessionCount: Int

    public init(weekStart: CalendarDay, minutes: Double, practiceDays: Int, sessionCount: Int) {
        self.weekStart = weekStart
        self.minutes = minutes
        self.practiceDays = practiceDays
        self.sessionCount = sessionCount
    }
}

/// Accuracy and timing of a skill in a week.
public struct SkillWeekStats: Hashable, Sendable {
    public var weekStart: CalendarDay
    public var skill: Skill
    public var attemptCount: Int
    /// Unweighted mean over the trials (0...1).
    public var averageAccuracy: Double
    public var averageTiming: Double
    /// Sum of the trial durations in seconds.
    public var totalSeconds: Double

    public init(weekStart: CalendarDay, skill: Skill, attemptCount: Int, averageAccuracy: Double,
                averageTiming: Double, totalSeconds: Double) {
        self.weekStart = weekStart
        self.skill = skill
        self.attemptCount = attemptCount
        self.averageAccuracy = averageAccuracy
        self.averageTiming = averageTiming
        self.totalSeconds = totalSeconds
    }
}

/// Error statistics of an expected key (a cell of the error heatmap).
public struct NoteErrorStat: Hashable, Sendable, Decodable, FetchableRecord {
    /// Expected key (MIDI number).
    public var midi: Int
    /// Number of note events where this key was expected.
    public var total: Int
    public var hits: Int
    /// Pressed too hard or wrong key.
    public var pitchErrors: Int
    /// Right key, but too early or too late.
    public var timingErrors: Int

    public init(midi: Int, total: Int, hits: Int, pitchErrors: Int, timingErrors: Int) {
        self.midi = midi
        self.total = total
        self.hits = hits
        self.pitchErrors = pitchErrors
        self.timingErrors = timingErrors
    }

    /// Percentage of pitch errors (0…1). This is the color of the heatmap: A key that was pressed but came
    /// too late is not a reading error.
    public var errorRate: Double { total == 0 ? 0 : Double(pitchErrors) / Double(total) }
    public var timingErrorRate: Double { total == 0 ? 0 : Double(timingErrors) / Double(total) }
}

// MARK: - Repository

/// Evaluations for the progress dashboard.
///
/// Time intervals are always formed in the *local* calendar (`Calendar.pianostride()`): "today" is the user's
/// calendar day, and weeks start on Monday. A session or a trial counts as the day on which it *began*—a
/// session that starts after midnight is not split up (active time is known as a sum anyway).
///
/// Why is some data grouped in Swift instead of in SQL? SQLite only knows UTC and the process's time zone
/// (`'localtime'`), not the provided calendar; however, tests and time zone changes require a fixed calendar.
/// Sessions and attempts are few (dozens per day) — the large volumes (score events), on the other hand, are
/// aggregated in SQL, with only the time period appearing as a date range.
///
/// All methods are available twice: `async` for one-off queries and as a synchronous `static func fetch…(_
/// db:)` for your own transactions and for `ValueObservation` (whose query must be synchronous).
public struct StatisticsRepository: Sendable {
    let database: AppDatabase

    public init(_ database: AppDatabase) { self.database = database }

    // MARK: Practice time

    /// Practice minutes for the last `days` days up to and including today, oldest day first. Days without
    /// practice are included with 0 (continuous axis for the graph).
    public func practiceMinutesPerDay(days: Int, now: Date = Date(),
                                      calendar: Calendar = .pianostride()) async throws -> [DailyPracticeMinutes] {
        try await database.reader.read { db in
            try Self.fetchPracticeMinutesPerDay(db, days: days, now: now, calendar: calendar)
        }
    }

    /// Practice minutes of the last `weeks` calendar weeks including the current ones, oldest first,
    /// continuously.
    public func practiceMinutesPerWeek(weeks: Int, now: Date = Date(),
                                       calendar: Calendar = .pianostride()) async throws -> [WeeklyPracticeMinutes] {
        try await database.reader.read { db in
            try Self.fetchPracticeMinutesPerWeek(db, weeks: weeks, now: now, calendar: calendar)
        }
    }

    /// Observes the weekly minutes. `now` is fixed at the start: across midnight or a new week the view must
    /// restart the observation (e.g. on `NSCalendarDayChanged`), because the database does not change then.
    public func observePracticeMinutesPerWeek(weeks: Int, now: Date = Date(),
                                              calendar: Calendar = .pianostride())
        -> AsyncValueObservation<[WeeklyPracticeMinutes]> {
        database.observe { db in try Self.fetchPracticeMinutesPerWeek(db, weeks: weeks, now: now, calendar: calendar) }
    }

    public static func fetchPracticeMinutesPerDay(_ db: Database, days: Int, now: Date,
                                                  calendar: Calendar) throws -> [DailyPracticeMinutes] {
        guard days > 0 else { return [] }
        let today = CalendarDay(now, calendar: calendar)
        let first = today.adding(days: -(days - 1), calendar: calendar)
        let rows = try sessionRows(db, from: first, toExclusive: today.adding(days: 1, calendar: calendar),
                                   calendar: calendar)
        var byDay: [CalendarDay: (seconds: Double, count: Int)] = [:]
        for row in rows {
            let day = CalendarDay(row.startedAt, calendar: calendar)
            byDay[day, default: (0, 0)].seconds += row.activeSeconds
            byDay[day, default: (0, 0)].count += 1
        }
        return (0..<days).map { offset in
            let day = first.adding(days: offset, calendar: calendar)
            let value = byDay[day] ?? (0, 0)
            return DailyPracticeMinutes(day: day, minutes: value.seconds / 60, sessionCount: value.count)
        }
    }

    public static func fetchPracticeMinutesPerWeek(_ db: Database, weeks: Int, now: Date,
                                                   calendar: Calendar) throws -> [WeeklyPracticeMinutes] {
        guard weeks > 0 else { return [] }
        let currentWeek = CalendarDay(now, calendar: calendar).weekStart(calendar: calendar)
        let firstWeek = currentWeek.adding(days: -7 * (weeks - 1), calendar: calendar)
        let rows = try sessionRows(db, from: firstWeek, toExclusive: currentWeek.adding(days: 7, calendar: calendar),
                                   calendar: calendar)
        struct Accumulator { var seconds = 0.0; var count = 0; var days = Set<CalendarDay>() }
        var byWeek: [CalendarDay: Accumulator] = [:]
        for row in rows {
            let day = CalendarDay(row.startedAt, calendar: calendar)
            let week = day.weekStart(calendar: calendar)
            byWeek[week, default: Accumulator()].seconds += row.activeSeconds
            byWeek[week, default: Accumulator()].count += 1
            if row.activeSeconds > 0 { byWeek[week, default: Accumulator()].days.insert(day) }
        }
        return (0..<weeks).map { index in
            let week = firstWeek.adding(days: 7 * index, calendar: calendar)
            let acc = byWeek[week] ?? Accumulator()
            return WeeklyPracticeMinutes(weekStart: week, minutes: acc.seconds / 60,
                                         practiceDays: acc.days.count, sessionCount: acc.count)
        }
    }

    private struct SessionRow: Decodable, FetchableRecord {
        var startedAt: Date
        var activeSeconds: Double
    }

    private static func sessionRows(_ db: Database, from: CalendarDay, toExclusive end: CalendarDay,
                                    calendar: Calendar) throws -> [SessionRow] {
        let started = PracticeSessionRecord.Columns.startedAt
        return try PracticeSessionRecord
            .select(started, Column("activeSeconds"))
            .filter(started >= from.startDate(in: calendar) && started < end.startDate(in: calendar))
            .asRequest(of: SessionRow.self)
            .fetchAll(db)
    }

    // MARK: Skills

    /// Accuracy and timing by ability and week for the last `weeks` weeks (including the current one). Only
    /// combinations with at least one attempt; sorted by week, then ability.
    ///
    /// Game rounds without a skill prefix (`Skill.other`) are included; the view decides whether to show
    /// them.
    public func skillStatsPerWeek(weeks: Int, now: Date = Date(),
                                  calendar: Calendar = .pianostride()) async throws -> [SkillWeekStats] {
        try await database.reader.read { db in
            try Self.fetchSkillStatsPerWeek(db, weeks: weeks, now: now, calendar: calendar)
        }
    }

    public static func fetchSkillStatsPerWeek(_ db: Database, weeks: Int, now: Date,
                                              calendar: Calendar) throws -> [SkillWeekStats] {
        guard weeks > 0 else { return [] }
        let currentWeek = CalendarDay(now, calendar: calendar).weekStart(calendar: calendar)
        let firstWeek = currentWeek.adding(days: -7 * (weeks - 1), calendar: calendar)
        let end = currentWeek.adding(days: 7, calendar: calendar)
        let started = AttemptRecord.Columns.startedAt
        let rows = try AttemptRecord
            .select(AttemptRecord.Columns.kind, AttemptRecord.Columns.refID, Column("accuracy"),
                    Column("timing"), Column("durationSeconds"), started)
            .filter(started >= firstWeek.startDate(in: calendar) && started < end.startDate(in: calendar))
            .asRequest(of: AttemptRow.self)
            .fetchAll(db)

        struct Key: Hashable { var week: CalendarDay; var skill: Skill }
        struct Accumulator { var count = 0; var accuracy = 0.0; var timing = 0.0; var seconds = 0.0 }
        var groups: [Key: Accumulator] = [:]
        for row in rows {
            let key = Key(week: CalendarDay(row.startedAt, calendar: calendar).weekStart(calendar: calendar),
                          skill: Skill.classify(kind: row.kind, refID: row.refID))
            groups[key, default: Accumulator()].count += 1
            groups[key, default: Accumulator()].accuracy += row.accuracy
            groups[key, default: Accumulator()].timing += row.timing
            groups[key, default: Accumulator()].seconds += row.durationSeconds
        }
        return groups
            .map { key, acc in
                SkillWeekStats(weekStart: key.week, skill: key.skill, attemptCount: acc.count,
                               averageAccuracy: acc.accuracy / Double(acc.count),
                               averageTiming: acc.timing / Double(acc.count), totalSeconds: acc.seconds)
            }
            .sorted { ($0.weekStart, $0.skill) < ($1.weekStart, $1.skill) }
    }

    private struct AttemptRow: Decodable, FetchableRecord {
        var kind: AttemptKind
        var refID: String
        var accuracy: Double
        var timing: Double
        var durationSeconds: Double
        var startedAt: Date
    }

    // MARK: Error heatmap

    /// Error statistics per expected key over the attempts of the last `days` days (including today), sorted
    /// by MIDI number. Only keys that were expected at least once; unexpected additional notes
    /// (`expectedMIDI` nil) are not counted. Optionally only one hand.
    public func noteErrorHeatmap(days: Int, hand: Hand? = nil, now: Date = Date(),
                                 calendar: Calendar = .pianostride()) async throws -> [NoteErrorStat] {
        try await database.reader.read { db in
            try Self.fetchNoteErrorHeatmap(db, days: days, hand: hand, now: now, calendar: calendar)
        }
    }

    public static func fetchNoteErrorHeatmap(_ db: Database, days: Int, hand: Hand? = nil, now: Date,
                                             calendar: Calendar) throws -> [NoteErrorStat] {
        guard days > 0 else { return [] }
        let today = CalendarDay(now, calendar: calendar)
        let from = today.adding(days: -(days - 1), calendar: calendar).startDate(in: calendar)
        let to = today.adding(days: 1, calendar: calendar).startDate(in: calendar)
        var arguments: StatementArguments = [from, to]
        var handClause = ""
        if let hand {
            handClause = "AND n.hand = ?"
            arguments += [hand.rawValue]
        }
        // The time period is filtered over attempt.startedAt (index), the grouping runs over the index
        // (expectedMIDI, result) of the note events.
        return try NoteErrorStat.fetchAll(db, sql: """
            SELECT n.expectedMIDI AS midi,
                   COUNT(*) AS total,
                   SUM(n.result = 'hit') AS hits,
                   SUM(n.result IN ('missed', 'wrong')) AS pitchErrors,
                   SUM(n.result IN ('early', 'late')) AS timingErrors
            FROM \(TableName.noteEvent) n
            JOIN \(TableName.attempt) a ON a.id = n.attemptID
            WHERE n.expectedMIDI IS NOT NULL
              AND a.startedAt >= ? AND a.startedAt < ?
              \(handClause)
            GROUP BY n.expectedMIDI
            ORDER BY n.expectedMIDI
            """, arguments: arguments)
    }
}
