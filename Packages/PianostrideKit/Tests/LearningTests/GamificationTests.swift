import Foundation
import Testing
@testable import Learning
import MusicCore

@Suite("XP, level, streak, badges")
struct GamificationTests {
    @Test func xpPoints() {
        #expect(XP.points(for: .activeMinutes(12.7)) == 127)
        #expect(XP.points(for: .activeMinutes(-3)) == 0)
        #expect(XP.points(for: .activeMinutes(.infinity)) == 0)
        #expect(XP.points(for: .lessonCompleted(stars: 2, previousStars: 0)) == 25 + 40)
        #expect(XP.points(for: .lessonCompleted(stars: 3, previousStars: 2)) == 20)
        #expect(XP.points(for: .lessonCompleted(stars: 2, previousStars: 3)) == 0)  // // No farming
        #expect(XP.points(for: .medal(.gold, previous: .bronze)) == 300)
        #expect(XP.points(for: .medal(.bronze, previous: .bronze)) == 0)
        #expect(XP.total([.stepCompleted, .stepCompleted, .badge, .dailyPlanCompleted]) == 5 + 5 + 50 + 30)
    }

    @Test func levelCurve() {
        #expect(LevelCurve.table.count == 50)
        #expect(LevelCurve.table[0] == 0 && LevelCurve.table[1] == 200 && LevelCurve.table[2] == 450)
        #expect(zip(LevelCurve.table.dropFirst(), LevelCurve.table).allSatisfy { $0 > $1 })
        // Distances grow gently (linearly).
        let gaps = zip(LevelCurve.table.dropFirst(), LevelCurve.table).map { $0 - $1 }
        #expect(zip(gaps.dropFirst(), gaps).allSatisfy { $0 - $1 == 50 })
        #expect(LevelCurve.table[49] == 68_600)
        for (i, xp) in LevelCurve.table.enumerated() {
            #expect(LevelCurve.level(forXP: xp) == i + 1)
            if xp > 0 { #expect(LevelCurve.level(forXP: xp - 1) == i) }
        }
        #expect(LevelCurve.level(forXP: -5) == 1)
        #expect(LevelCurve.level(forXP: 10_000_000) > 50)  // // No upper limit
        let p = LevelCurve.progress(forXP: 300)
        #expect(p.level == 2 && p.xpIntoLevel == 100 && p.xpForNextLevel == 250)
    }

    @Test func weeklyStreakBasics() {
        let calc = WeeklyStreakCalculator(timeZone: berlin)
        // Week 41/2026 (10/5–11), Week 42, Week 43: 4 days each.
        let days = [5, 6, 7, 8, 12, 13, 14, 15, 19, 20, 21, 22].map { day(2026, 10, $0) }
        let s = calc.status(practiceDates: days, now: day(2026, 10, 22, 20))
        #expect(s.current == 3 && s.longest == 3)
        #expect(s.thisWeekDays == 4 && s.thisWeekGoalReached && s.daysMissingThisWeek == 0)
        #expect(s.weeks.map(\.week.week) == [41, 42, 43])
        // The series does not break off with only 1 day this week.
        let s2 = calc.status(practiceDates: Array(days.prefix(8)) + [day(2026, 10, 19)], now: day(2026, 10, 20))
        #expect(s2.current == 2 && !s2.thisWeekGoalReached && s2.daysMissingThisWeek == 3)
        // Multiple entries on the same day count once.
        let same = calc.status(practiceDates: [day(2026, 10, 5, 8), day(2026, 10, 5, 20)], now: day(2026, 10, 6))
        #expect(same.thisWeekDays == 1)
        // Empty.
        let empty = calc.status(practiceDates: [], now: day(2026, 10, 6))
        #expect(empty.current == 0 && empty.weeks.isEmpty && !empty.jokerAvailable)
        // Future data will be ignored.
        #expect(calc.status(practiceDates: [day(2026, 12, 1)], now: day(2026, 10, 6)).weeks.isEmpty)
    }

    @Test func jokerOncePerFourWeeks() {
        let calc = WeeklyStreakCalculator(timeZone: berlin)
        func week(_ monday: Int, month: Int = 9, days: Int = 4) -> [Date] {
            (0..<days).map { day(2026, month, monday + $0) }
        }
        // Week 36 (8/31) fulfilled, week 37 missed (joker), week 38 fulfilled, week 39 missed (no joker: < 4
        // weeks).
        let dates = week(31, month: 8, days: 1) + week(1, days: 3) + week(7, days: 1) + week(14) + week(21, days: 2)
            + week(28)
        let s = calc.status(practiceDates: dates, now: day(2026, 10, 2))
        let flags = s.weeks.map { ($0.goalReached, $0.jokerUsed) }
        #expect(flags.count == 5)
        #expect(flags[0] == (true, false))
        #expect(flags[1] == (false, true))
        #expect(flags[2] == (true, false))
        #expect(flags[3] == (false, false))
        #expect(s.current == 1)  // // Restarted after the break (week 40)
        #expect(s.longest == 2)
        // Without a running series, no joker.
        let fresh = calc.status(practiceDates: week(1, days: 1), now: day(2026, 9, 9))
        #expect(fresh.current == 0 && fresh.weeks.allSatisfy { !$0.jokerUsed })
    }

    @Test func timeZoneDecidesTheDay() {
        // Sunday, October 11, 2026, 11:30 PM in Berlin = 9:30 PM UTC; already Monday in Tokyo.
        let late = day(2026, 10, 11, 23, 30)
        let berlinCalc = WeeklyStreakCalculator(timeZone: berlin)
        let tokyo = WeeklyStreakCalculator(timeZone: TimeZone(identifier: "Asia/Tokyo") ?? .gmt)
        #expect(berlinCalc.weekID(for: late) == WeekID(year: 2026, week: 41))
        #expect(tokyo.weekID(for: late) == WeekID(year: 2026, week: 42))
    }

    @Test func yearChangeWithWeek53() {
        let calc = WeeklyStreakCalculator(goalDays: 2, timeZone: berlin)
        // 2026 has 53 ISO weeks: week 53 = Dec 28, 2026 – Jan 3, 2027.
        #expect(calc.weekID(for: day(2026, 12, 31)) == WeekID(year: 2026, week: 53))
        #expect(calc.weekID(for: day(2027, 1, 3)) == WeekID(year: 2026, week: 53))
        #expect(calc.weekID(for: day(2027, 1, 4)) == WeekID(year: 2027, week: 1))
        #expect(calc.weekID(for: day(2026, 1, 1)) == WeekID(year: 2026, week: 1))
        let dates = [day(2026, 12, 21), day(2026, 12, 23),  // KW 52
                     day(2026, 12, 30), day(2027, 1, 2),    // // Week 53 (over New Year's Eve)
                     day(2027, 1, 4), day(2027, 1, 5)]      // KW 1/2027
        let s = calc.status(practiceDates: dates, now: day(2027, 1, 6))
        #expect(s.weeks.map(\.week) == [WeekID(year: 2026, week: 52), WeekID(year: 2026, week: 53), WeekID(year: 2027, week: 1)])
        #expect(s.weeks.map(\.practiceDays) == [2, 2, 2])
        #expect(s.current == 3)
    }

    @Test func badgeCatalog() {
        #expect(BadgeCatalog.all.count >= 15)
        #expect(Set(BadgeCatalog.all.map(\.id)).count == BadgeCatalog.all.count)
        #expect(BadgeCatalog.all.allSatisfy { !$0.title.isEmpty && !$0.description.isEmpty && $0.target > 0 })
        for title in ["First Note", "First Song", "Both Hands", "First Chord", "Note Fox", "Faithful Week", "Repertoire 10"] {
            #expect(BadgeCatalog.all.contains { $0.title == title }, "\(title)")
        }
        var s = StatsSnapshot()
        #expect(BadgeCatalog.earned(by: s).isEmpty)
        s.notesHeard = 1
        s.noteFlashBestStreak = 99
        s.longestWeeklyStreak = 7
        s.activeMinutes = 600
        let earned = Set(BadgeCatalog.earned(by: s).map(\.id))
        #expect(earned == ["first-note", "loyal-weeks", "ten-hours"])
        #expect(BadgeCatalog.newlyEarned(by: s, alreadyEarned: ["first-note"]).map(\.id) == ["loyal-weeks", "ten-hours"])
        let fox = BadgeCatalog.badge(id: "note-fox")
        #expect(fox.map { abs($0.progress(in: s) - 0.99) < 1e-9 } == true)
        s.noteFlashBestStreak = 100
        #expect(fox?.isEarned(by: s) == true)
    }
}
