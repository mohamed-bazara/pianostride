import Foundation
import GRDB
import MusicCore
import Testing
@testable import Persistence

/// Dashboard queries with sample data; the expected values are manually calculated in the comments.
///
/// Reference date: Wednesday, October 28, 2026, 8:00 PM Berlin time. Current week starting Monday, October
/// 26, and previous week October 19–25 (includes the switch to daylight saving time on Sunday, October 25).
@Suite("Dashboard queries")
struct DashboardTests {
    let cal = TestSupport.calendar

    func now() throws -> Date { try TestSupport.date(2026, 10, 28, 20, 0) }

    /// Creates a completed session with `activeSeconds`.
    func session(_ db: AppDatabase, _ start: Date, active: Double) async throws {
        let s = try await db.practice.startSession(kind: .daily, at: start)
        try await db.practice.finishSession(id: try #require(s.id), endedAt: start.addingTimeInterval(active),
                                            activeSeconds: active, xpEarned: 0)
    }

    func practiceData() async throws -> AppDatabase {
        let db = try TestSupport.memoryDatabase()
        try await session(db, try TestSupport.date(2026, 10, 28, 9, 0), active: 600)    // 10 min, Mi
        try await session(db, try TestSupport.date(2026, 10, 28, 18, 0), active: 300)   // 5 min, Mi
        try await session(db, try TestSupport.date(2026, 10, 27, 23, 30), active: 1200) // 20 min, Di (UTC: 22:30)
        try await session(db, try TestSupport.date(2026, 10, 26, 0, 10), active: 0)     // // Mon, without active time
        try await session(db, try TestSupport.date(2026, 10, 25, 23, 45), active: 900)  // // 15 min, so last week
        try await session(db, try TestSupport.date(2026, 10, 19, 10, 0), active: 1800)  // // 30 min, Monday of the previous week
        try await session(db, try TestSupport.date(2026, 10, 18, 22, 0), active: 60)    // // 1 min, So two weeks ago
        try await session(db, try TestSupport.date(2026, 10, 10, 12, 0), active: 3600)  // // outside
        return db
    }

    // MARK: Practice minutes

    @Test func minutesPerDayAreGaplessAndUseLocalDays() async throws {
        let db = try await practiceData()
        let days = try await db.statistics.practiceMinutesPerDay(days: 7, now: try now(), calendar: cal)
        #expect(days.map(\.day.string) == ["2026-10-22", "2026-10-23", "2026-10-24", "2026-10-25",
                                           "2026-10-26", "2026-10-27", "2026-10-28"])
        #expect(days.map(\.minutes) == [0, 0, 0, 15, 0, 20, 15])
        #expect(days.map(\.sessionCount) == [0, 0, 0, 1, 1, 1, 2])
        #expect(try await db.statistics.practiceMinutesPerDay(days: 0, now: try now(), calendar: cal).isEmpty)
        let single = try await db.statistics.practiceMinutesPerDay(days: 1, now: try now(), calendar: cal)
        #expect(single == [DailyPracticeMinutes(day: try TestSupport.day(2026, 10, 28), minutes: 15, sessionCount: 2)])
    }

    @Test func minutesPerWeek() async throws {
        let db = try await practiceData()
        let weeks = try await db.statistics.practiceMinutesPerWeek(weeks: 3, now: try now(), calendar: cal)
        // Week 42 (12–18.10.): 1 min in 1 day. Week 43: 30 + 15 = 45 min in 2 days. Week 44: 0 + 20 + 10 + 5
        // = 35 min; Monday without active time does not count as an exercise day.
        #expect(weeks == [
            WeeklyPracticeMinutes(weekStart: try TestSupport.day(2026, 10, 12), minutes: 1, practiceDays: 1, sessionCount: 1),
            WeeklyPracticeMinutes(weekStart: try TestSupport.day(2026, 10, 19), minutes: 45, practiceDays: 2, sessionCount: 2),
            WeeklyPracticeMinutes(weekStart: try TestSupport.day(2026, 10, 26), minutes: 35, practiceDays: 2, sessionCount: 4),
        ])
        // Empty database: continuous zeros.
        let empty = try await TestSupport.memoryDatabase().statistics
            .practiceMinutesPerWeek(weeks: 2, now: try now(), calendar: cal)
        #expect(empty.map(\.minutes) == [0, 0] && empty.map(\.weekStart.string) == ["2026-10-19", "2026-10-26"])
    }

    @Test func minutesPerWeekObservationUpdates() async throws {
        let db = try await practiceData()
        var iterator = db.statistics.observePracticeMinutesPerWeek(weeks: 1, now: try now(), calendar: cal)
            .makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first?.first?.minutes == 35)
        // Two writing processes (start, end): GRDB may summarize intermediate values, so read up to the final
        // value (at most two values).
        try await session(db, try TestSupport.date(2026, 10, 28, 19, 0), active: 120)
        var latest = try await iterator.next()
        if latest?.first?.minutes != 37 { latest = try await iterator.next() }
        #expect(latest?.first?.minutes == 37 && latest?.first?.sessionCount == 5 && latest?.first?.practiceDays == 2)
    }

    // MARK: Skills

    @Test func skillStatsPerWeekGroupByPrefix() async throws {
        let db = try TestSupport.memoryDatabase()
        func attempt(_ kind: AttemptKind, _ refID: String, _ acc: Double, _ timing: Double, _ dur: Double,
                     _ date: Date) async throws {
            try await TestSupport.insertAttempt(db, kind: kind, refID: refID, accuracy: acc, timing: timing,
                                                startedAt: date, durationSeconds: dur)
        }
        let thisWeek = try TestSupport.date(2026, 10, 27, 17, 0)
        let lastWeek = try TestSupport.date(2026, 10, 21, 17, 0)
        try await attempt(.lesson, "read.s1.01", 0.8, 0.6, 60, thisWeek)
        try await attempt(.game, "read.noteflash", 0.9, 0.7, 30, thisWeek)
        try await attempt(.lesson, "rhythm.s1.02", 0.5, 0.4, 45, thisWeek)
        try await attempt(.piece, "ode-an-die-freude", 0.7, 0.9, 120, thisWeek)
        try await attempt(.lesson, "s1.03", 1.0, 1.0, 50, lastWeek)
        try await attempt(.exercise, "tech.scale.c", 0.6, 0.5, 40, lastWeek)
        try await attempt(.game, "chord.flash", 0.75, 0.25, 20, lastWeek)
        try await attempt(.game, "ear.intervals", 0.4, 0.8, 10, lastWeek)
        try await attempt(.game, "memory", 0.3, 0.3, 5, lastWeek)
        try await attempt(.game, "readiness", 0.2, 0.2, 5, lastWeek)                     // // No "read" prefix
        try await attempt(.lesson, "read.s1.01", 0.1, 0.1, 5, try TestSupport.date(2026, 10, 14)) // // outside

        let stats = try await db.statistics.skillStatsPerWeek(weeks: 2, now: try now(), calendar: cal)
        let summary = stats.map { "\($0.weekStart) \($0.skill.rawValue) \($0.attemptCount)" }
        #expect(summary == [
            "2026-10-19 ear 1", "2026-10-19 chord 1", "2026-10-19 tech 1", "2026-10-19 lessons 1",
            "2026-10-19 other 2",
            "2026-10-26 read 2", "2026-10-26 rhythm 1", "2026-10-26 repertoire 1",
        ])
        let reading = try #require(stats.first { $0.skill == .reading })
        // (0.8 + 0.9) / 2 and (0.6 + 0.7) / 2, duration 60 + 30.
        #expect(abs(reading.averageAccuracy - 0.85) < 1e-9)
        #expect(abs(reading.averageTiming - 0.65) < 1e-9)
        #expect(reading.totalSeconds == 90)
        let other = try #require(stats.first { $0.skill == .other })
        #expect(abs(other.averageAccuracy - 0.25) < 1e-9 && other.totalSeconds == 10)
        #expect(try await TestSupport.memoryDatabase().statistics
            .skillStatsPerWeek(weeks: 4, now: try now(), calendar: cal).isEmpty)
    }

    @Test func skillClassification() {
        #expect(Skill.classify(kind: .lesson, refID: "rhythm.s2.01") == .rhythm)
        #expect(Skill.classify(kind: .game, refID: "chord.flash.triads") == .chords)
        #expect(Skill.classify(kind: .exercise, refID: "tech.fivefinger") == .technique)
        #expect(Skill.classify(kind: .piece, refID: "ear.song") == .ear)
        #expect(Skill.classify(kind: .piece, refID: "fuer-elise") == .repertoire)
        #expect(Skill.classify(kind: .lesson, refID: "s1.01") == .lessons)
        #expect(Skill.classify(kind: .game, refID: "read") == .other)
        #expect(Skill.classify(kind: .exercise, refID: "") == .other)
        #expect(Skill.reading < Skill.other)
    }

    // MARK: Heatmap

    @Test func noteErrorHeatmap() async throws {
        let db = try TestSupport.memoryDatabase()
        try await TestSupport.insertAttempt(db, startedAt: try TestSupport.date(2026, 10, 27, 18, 0), noteEvents: [
            NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .hit, hand: .right, time: 0),
            NoteEventRecord(expectedMIDI: 60, playedMIDI: nil, result: .missed, hand: .right, time: 1),
            NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .late, deviationMs: 180, hand: .right, time: 2),
            NoteEventRecord(expectedMIDI: 62, playedMIDI: 63, result: .wrong, hand: .right, time: 3),
            NoteEventRecord(expectedMIDI: 62, playedMIDI: 62, result: .hit, hand: .right, time: 3.2),
            NoteEventRecord(expectedMIDI: nil, playedMIDI: 70, result: .wrong, time: 3.5),
            NoteEventRecord(expectedMIDI: 64, playedMIDI: 64, result: .early, deviationMs: -150, hand: .right, time: 4),
            NoteEventRecord(expectedMIDI: 48, playedMIDI: nil, result: .missed, hand: .left, time: 5),
        ])
        // Before the period (7 days = 10/22-10/28): does not count.
        try await TestSupport.insertAttempt(db, startedAt: try TestSupport.date(2026, 10, 21, 23, 59), noteEvents: [
            NoteEventRecord(expectedMIDI: 60, playedMIDI: nil, result: .missed, hand: .right, time: 0),
            NoteEventRecord(expectedMIDI: 60, playedMIDI: nil, result: .missed, hand: .right, time: 1),
        ])
        // Exactly at the beginning of the time period: counts.
        try await TestSupport.insertAttempt(db, startedAt: try TestSupport.date(2026, 10, 22, 0, 0), noteEvents: [
            NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .hit, hand: .right, time: 0),
        ])

        let heatmap = try await db.statistics.noteErrorHeatmap(days: 7, now: try now(), calendar: cal)
        #expect(heatmap == [
            NoteErrorStat(midi: 48, total: 1, hits: 0, pitchErrors: 1, timingErrors: 0),
            NoteErrorStat(midi: 60, total: 4, hits: 2, pitchErrors: 1, timingErrors: 1),
            NoteErrorStat(midi: 62, total: 2, hits: 1, pitchErrors: 1, timingErrors: 0),
            NoteErrorStat(midi: 64, total: 1, hits: 0, pitchErrors: 0, timingErrors: 1),
        ])
        #expect(heatmap.map(\.errorRate) == [1, 0.25, 0.5, 0])
        #expect(heatmap.map(\.timingErrorRate) == [0, 0.25, 0, 1])

        let left = try await db.statistics.noteErrorHeatmap(days: 7, hand: .left, now: try now(), calendar: cal)
        #expect(left.map(\.midi) == [48])
        let right = try await db.statistics.noteErrorHeatmap(days: 7, hand: .right, now: try now(), calendar: cal)
        #expect(right.map(\.midi) == [60, 62, 64])
        // Eight days close the attempt of 10/21: 60 then has 6 events, 3 pitch errors.
        let eight = try await db.statistics.noteErrorHeatmap(days: 8, now: try now(), calendar: cal)
        #expect(eight.first { $0.midi == 60 } == NoteErrorStat(midi: 60, total: 6, hits: 2, pitchErrors: 3, timingErrors: 1))
        #expect(try await db.statistics.noteErrorHeatmap(days: 0, now: try now(), calendar: cal).isEmpty)
        #expect(NoteErrorStat(midi: 1, total: 0, hits: 0, pitchErrors: 0, timingErrors: 0).errorRate == 0)
    }

    // MARK: Games

    @Test func bestPerModeTieGoesToEarliest() async throws {
        let db = try TestSupport.memoryDatabase()
        let t0 = try TestSupport.date(2026, 10, 20)
        func score(_ game: String, _ mode: String, _ points: Int, _ minutes: Double) async throws {
            try await db.games.record(GameScoreRecord(game: game, modeKey: mode, score: points, accuracy: 0.5,
                                                      avgReactionMs: 900, playedAt: t0.addingTimeInterval(minutes * 60)))
        }
        try await score("noteFlash", "treble", 30, 0)
        try await score("noteFlash", "treble", 45, 10)
        try await score("noteFlash", "treble", 45, 20)
        try await score("noteFlash", "bass", 10, 5)
        try await score("earTraining", "intervals", 5, 1)
        try await score("earTraining", "intervals", 7, 2)

        let best = try await db.games.bestPerMode()
        #expect(best.map { "\($0.game)/\($0.modeKey)=\($0.best.score)x\($0.playCount)" } == [
            "earTraining/intervals=7x2", "noteFlash/bass=10x1", "noteFlash/treble=45x3",
        ])
        let treble = try #require(best.last)
        #expect(treble.best.playedAt == t0.addingTimeInterval(600))
        #expect(try await db.games.best(game: "noteFlash", modeKey: "treble")?.playedAt == t0.addingTimeInterval(600))
        #expect(try await db.games.bestPerMode(game: "noteFlash").count == 2)
        #expect(try await db.games.best(game: "doesnotexist", modeKey: "x") == nil)

        var iterator = db.games.observeBestPerMode(game: "earTraining").makeAsyncIterator()
        #expect(try await iterator.next()?.first?.best.score == 7)
        try await score("earTraining", "intervals", 9, 3)
        #expect(try await iterator.next()?.first?.best.score == 9)
    }

    // MARK: Review cards

    @Test func dueSRSCards() async throws {
        let db = try TestSupport.memoryDatabase()
        let now = try now()
        try await db.srs.save([
            SRSCardRecord(id: "note:treble:C5", due: now.addingTimeInterval(-3 * 86_400), state: .review),
            SRSCardRecord(id: "note:treble:D5", due: now.addingTimeInterval(-60), state: .learning),
            SRSCardRecord(id: "note:bass:C3", due: now, state: .relearning),
            SRSCardRecord(id: "chord:G", due: now.addingTimeInterval(-7200)),
            SRSCardRecord(id: "note:treble:E5", due: now.addingTimeInterval(3600), state: .review),
            SRSCardRecord(id: "chord:F", due: now.addingTimeInterval(600)),
        ])
        #expect(try await db.srs.due(asOf: now).map(\.id) == ["note:treble:C5", "chord:G", "note:treble:D5", "note:bass:C3"])
        #expect(try await db.srs.due(asOf: now, kind: "note", limit: 2).map(\.id) == ["note:treble:C5", "note:treble:D5"])
        #expect(try await db.srs.dueCount(asOf: now) == 4)
        #expect(try await db.srs.dueCount(asOf: now, kind: "chord") == 1)
        #expect(try await db.srs.nextDueDate(after: now) == now.addingTimeInterval(600))
        #expect(try await db.srs.nextDueDate(after: now, kind: "note") == now.addingTimeInterval(3600))
        #expect(try await db.srs.nextDueDate(after: now.addingTimeInterval(86_400)) == nil)
        #expect(try await db.srs.countsByState() == [.new: 2, .learning: 1, .review: 2, .relearning: 1])
        #expect(try await db.srs.countsByState(kind: "chord") == [.new: 2])

        var iterator = db.srs.observeDueCount(asOf: now).makeAsyncIterator()
        #expect(try await iterator.next() == 4)
        try await db.srs.delete("note:treble:C5")
        #expect(try await iterator.next() == 3)
    }

    // MARK: Repertoire

    @Test func repertoireDueForReview() async throws {
        let db = try TestSupport.memoryDatabase()
        let now = try now()
        try await db.pieces.setRepertoire(pieceID: "a-due", inRepertoire: true, nextReviewAt: now.addingTimeInterval(-86_400))
        try await db.pieces.setRepertoire(pieceID: "b-new", inRepertoire: true, nextReviewAt: nil)
        try await db.pieces.setRepertoire(pieceID: "c-spaeter", inRepertoire: true, nextReviewAt: now.addingTimeInterval(86_400))
        try await db.pieces.setRepertoire(pieceID: "d-now", inRepertoire: true, nextReviewAt: now)
        try await db.pieces.save(PieceProgressRecord(pieceID: "e-not-repertoire", nextReviewAt: now.addingTimeInterval(-10)))

        #expect(try await db.pieces.repertoireDue(asOf: now).map(\.pieceID) == ["b-new", "a-due", "d-now"])
        #expect(try await db.pieces.repertoire().map(\.pieceID) == ["b-new", "a-due", "d-now", "c-spaeter"])
        try await db.pieces.scheduleReview(pieceID: "a-due", at: now.addingTimeInterval(7 * 86_400))
        #expect(try await db.pieces.repertoireDue(asOf: now).map(\.pieceID) == ["b-new", "d-now"])
        await #expect(throws: StorageError.self) {
            try await db.pieces.scheduleReview(pieceID: "unknown", at: now)
        }
    }

    // MARK: Learning path

    @Test func lessonProgressByStage() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try now()
        try await db.lessons.recordResult(lessonID: "s1.01", stars: 2, accuracy: 0.9, timing: 0.8, at: date)
        try await db.lessons.recordResult(lessonID: "s1.01", stars: 3, accuracy: 0.85, timing: 0.9, at: date)
        try await db.lessons.recordResult(lessonID: "s1.02", stars: 1, accuracy: 0.7, timing: 0.6, at: date)
        try await db.lessons.unlock(["s1.03"])
        try await db.lessons.markSkippedByTest(["s2.01"])
        try await db.lessons.recordResult(lessonID: "s10.01", stars: 2, accuracy: 0.8, timing: 0.8, at: date)
        try await db.lessons.recordResult(lessonID: "intro", stars: 1, accuracy: 0.6, timing: 0.5, at: date)
        try await db.lessons.save(LessonProgressRecord(lessonID: "s2.02"))

        let stages = try await db.lessons.progressByStage()
        #expect(stages.map(\.stage) == ["intro", "s1", "s2", "s10"])
        let s1 = stages[1]
        // s1.01: 3 stars, accuracy 0.9; s1.02: 1 star, 0.7; s1.03 only unlocked.
        #expect(s1.lessonCount == 3 && s1.unlockedCount == 3 && s1.completedCount == 2 && s1.skippedCount == 0)
        #expect(s1.totalStars == 4 && s1.maxStars == 9)
        #expect(abs((s1.averageBestAccuracy ?? -1) - 0.8) < 1e-9)
        #expect(abs(s1.completionRatio - 2.0 / 3.0) < 1e-9)
        let s2 = stages[2]
        #expect(s2.lessonCount == 2 && s2.unlockedCount == 1 && s2.completedCount == 1 && s2.skippedCount == 1)
        #expect(s2.totalStars == 0 && s2.averageBestAccuracy == nil)
        #expect(stages[3].totalStars == 2 && stages[0].completedCount == 1)

        #expect(try await db.lessons.fetchAll(stage: "s1").map(\.lessonID) == ["s1.01", "s1.02", "s1.03"])
        #expect(try await db.lessons.fetchAll(stage: "intro").map(\.lessonID) == ["intro"])
        #expect(LessonProgressRepository.stage(ofLessonID: "s3.07.b") == "s3")
        #expect(LessonProgressRepository.stage(ofLessonID: "intro") == "intro")
        #expect(try await TestSupport.memoryDatabase().lessons.progressByStage().isEmpty)
    }

    // MARK: Observation

    @Test func observeProfileEmitsInitialAndChangedValues() async throws {
        let db = try TestSupport.memoryDatabase()
        var iterator = db.profile.observeProfile().makeAsyncIterator()
        let initial = try await iterator.next()
        #expect(initial == .some(nil))
        _ = try await db.profile.fetchOrCreate(now: try now())
        let created = try await iterator.next()
        #expect(created??.xp == 0)
        try await db.profile.update { $0.xp = 50 }
        let updated = try await iterator.next()
        #expect(updated??.xp == 50)
    }

    @Test func lessonAndLibraryObservations() async throws {
        let db = try TestSupport.memoryDatabase()
        var lessons = db.lessons.observeAll().makeAsyncIterator()
        #expect(try await lessons.next()?.isEmpty == true)
        try await db.lessons.unlock(["s1.01"])
        #expect(try await lessons.next()?.map(\.lessonID) == ["s1.01"])

        var library = db.library.observeAll().makeAsyncIterator()
        #expect(try await library.next()?.isEmpty == true)
        try await db.library.save(LibraryItemRecord(id: "x", title: "X", filePath: "x.xml", fileHash: "h",
                                                    addedAt: try now()))
        #expect(try await library.next()?.count == 1)

        var plan = db.dailyPlans.observe(try TestSupport.day(2026, 10, 28)).makeAsyncIterator()
        #expect(try await plan.next() == .some(nil))
        try await db.dailyPlans.savePlan(["s1.01"], for: try TestSupport.day(2026, 10, 28))
        #expect(try await plan.next()??.planJSON == "[\"s1.01\"]")
    }
}
