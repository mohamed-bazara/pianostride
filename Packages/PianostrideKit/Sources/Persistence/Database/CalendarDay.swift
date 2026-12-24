import Foundation
import GRDB

/// A calendar date without a time, stored as text "YYYY-MM-DD".
///
/// Why a type of its own instead of `Date`? Daily plan, streak and “last practiced” mean the *local* calendar
/// day of the user. A `Date` at 23:30 in Berlin is already the next day in UTC; after a change of time zone
/// or daylight saving time, a stored midnight `Date` would fall on the wrong day. The text "2026-10-21", in
/// contrast, is unambiguous, sortable and readable in SQL.
public struct CalendarDay: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Check the date against the Gregorian calendar (e.g., no February 30).
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1 else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        guard let date = gregorian.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = gregorian.range(of: .day, in: .month, for: date),
              range.contains(day) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day that `date` falls on in the `calendar` (including time zone).
    public init(_ date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        // The calendar always provides valid components; the fallbacks only protect against exotic calendars
        // that do not have these components.
        self.year = c.year ?? 1970
        self.month = c.month ?? 1
        self.day = c.day ?? 1
    }

    /// Parses "YYYY-MM-DD".
    public init?(string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public var string: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var description: String { string }

    /// Local midnight on this day. On days when midnight is skipped due to the daylight saving time change,
    /// the calendar provides the first valid time.
    public func startDate(in calendar: Calendar) -> Date {
        let comps = DateComponents(year: year, month: month, day: day)
        if let date = calendar.date(from: comps) { return calendar.startOfDay(for: date) }
        return Date(timeIntervalSince1970: 0)
    }

    /// Shifts by `days` calendar days (not by 86,400 s — daylight saving time!).
    public func adding(days: Int, calendar: Calendar) -> CalendarDay {
        let noon = calendar.date(byAdding: .hour, value: 12, to: startDate(in: calendar)) ?? startDate(in: calendar)
        let shifted = calendar.date(byAdding: .day, value: days, to: noon) ?? noon
        return CalendarDay(shifted, calendar: calendar)
    }

    /// Monday (or the first weekday of the calendar) of the week of this day.
    public func weekStart(calendar: Calendar) -> CalendarDay {
        let start = startDate(in: calendar)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: start)?.start ?? start
        return CalendarDay(weekStart, calendar: calendar)
    }

    public static func < (l: CalendarDay, r: CalendarDay) -> Bool {
        (l.year, l.month, l.day) < (r.year, r.month, r.day)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let day = CalendarDay(string: s) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid day: \(s)")
        }
        self = day
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(string)
    }
}

extension CalendarDay: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue { string.databaseValue }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> CalendarDay? {
        String.fromDatabaseValue(dbValue).flatMap(CalendarDay.init(string:))
    }
}

extension Calendar {
    /// Calendar for all daily and weekly analyses: ISO 8601 (week begins on Monday, week 1 = first week with
    /// at least four days), German regional scheme, current time zone. Tests provide a fixed time zone.
    public static func pianostride(timeZone: TimeZone = .current) -> Calendar {
        var c = Calendar(identifier: .iso8601)
        c.locale = Locale(identifier: "en_GB")
        c.timeZone = timeZone
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }
}
