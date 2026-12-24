import Foundation
import GRDB
import MusicCore
import Testing
@testable import Persistence

/// CRUD for each table over the repositories, plus field validations.
@Suite("Records: create, read, update, delete")
struct RecordTests {
    // MARK: Profile

    @Test func profileFetchOrCreateUpdateAndSave() async throws {
        let db = try TestSupport.memoryDatabase()
        #expect(try await db.profile.fetch() == nil)
        let created = try await db.profile.fetchOrCreate(now: try TestSupport.date(2026, 10, 1))
        #expect(created.xp == 0 && created.level == 1 && created.weeklyGoalDays == 3 && created.namingStyle == .international)
        // The second call doesn't add anything new.
        let again = try await db.profile.fetchOrCreate(now: try TestSupport.date(2027, 1, 1))
        #expect(again.createdAt == created.createdAt)

        let updated = try await db.profile.update { profile in
            profile.xp += 120
            profile.displayName = "Jürgen"
            profile.namingStyle = .german  // the old setting can still be saved
            profile.lastPracticeDate = CalendarDay(year: 2026, month: 10, day: 21)
        }
        #expect(updated.xp == 120)
        let fetched = try #require(try await db.profile.fetch())
        #expect(fetched == updated)
        #expect(fetched.lastPracticeDate?.string == "2026-10-21")
        #expect(try TestSupport.count(db, TableName.profile) == 1)

        var changed = fetched
        changed.weeklyGoalDays = 5
        try await db.profile.save(changed)
        #expect(try await db.profile.fetch()?.weeklyGoalDays == 5)
    }

    @Test func profileValidationRejectsBadValues() async throws {
        let db = try TestSupport.memoryDatabase()
        _ = try await db.profile.fetchOrCreate(now: Date())
        await #expect(throws: StorageError.self) {
            try await db.profile.update { $0.weeklyGoalDays = 8 }
        }
        await #expect(throws: StorageError.self) {
            try await db.profile.update { $0.xp = -1 }
        }
        #expect(try await db.profile.fetch()?.weeklyGoalDays == 3)
    }

    @Test func profileTableAllowsOnlyOneRow() throws {
        let db = try TestSupport.memoryDatabase()
        #expect(throws: DatabaseError.self) {
            try db.writer.write { db in
                try db.execute(sql: "INSERT INTO profile (id, createdAt) VALUES (2, '2026-01-01 00:00:00.000')")
            }
        }
    }

    // MARK: lesson_progress

    @Test func lessonProgressCRUD() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try TestSupport.date(2026, 10, 20)
        let record = LessonProgressRecord(lessonID: "s1.01", stars: 2, bestAccuracy: 0.9, bestTiming: 0.8,
                                          attempts: 3, firstCompletedAt: date, lastPracticedAt: date, unlocked: true)
        try await db.lessons.save(record)
        #expect(try await db.lessons.fetch("s1.01") == record)
        var changed = record
        changed.stars = 3
        try await db.lessons.save(changed)
        #expect(try await db.lessons.fetch("s1.01")?.stars == 3)
        #expect(try await db.lessons.fetchAll().count == 1)
        #expect(try await db.lessons.delete("s1.01"))
        #expect(try await db.lessons.delete("s1.01") == false)
        #expect(try await db.lessons.fetch("s1.01") == nil)
    }

    @Test func lessonProgressValidation() async throws {
        let db = try TestSupport.memoryDatabase()
        await #expect(throws: StorageError.self) {
            try await db.lessons.save(LessonProgressRecord(lessonID: "s1.01", stars: 4))
        }
        await #expect(throws: StorageError.self) {
            try await db.lessons.save(LessonProgressRecord(lessonID: "  "))
        }
        await #expect(throws: StorageError.self) {
            try await db.lessons.save(LessonProgressRecord(lessonID: "s1.01", bestAccuracy: .nan))
        }
        // The CHECK constraints also bypass the records.
        #expect(throws: DatabaseError.self) {
            try db.writer.write { db in
                try db.execute(sql: "INSERT INTO lesson_progress (lessonID, stars) VALUES ('x', 5)")
            }
        }
    }

    @Test func lessonRecordResultKeepsBestValues() async throws {
        let db = try TestSupport.memoryDatabase()
        let d1 = try TestSupport.date(2026, 10, 1)
        let d2 = try TestSupport.date(2026, 10, 2)
        let d3 = try TestSupport.date(2026, 10, 3)
        let first = try await db.lessons.recordResult(lessonID: "s1.02", stars: 0, accuracy: 0.5, timing: 0.9, at: d1)
        #expect(first.firstCompletedAt == nil && first.attempts == 1 && first.unlocked)
        let second = try await db.lessons.recordResult(lessonID: "s1.02", stars: 2, accuracy: 0.85, timing: 0.6, at: d2)
        #expect(second.stars == 2 && second.bestAccuracy == 0.85 && second.bestTiming == 0.9)
        #expect(second.firstCompletedAt == d2)
        let third = try await db.lessons.recordResult(lessonID: "s1.02", stars: 1, accuracy: 0.7, timing: 0.95, at: d3)
        #expect(third.stars == 2 && third.bestAccuracy == 0.85 && third.bestTiming == 0.95)
        #expect(third.firstCompletedAt == d2 && third.lastPracticedAt == d3 && third.attempts == 3)
        await #expect(throws: StorageError.self) {
            try await db.lessons.recordResult(lessonID: "s1.02", stars: 1, accuracy: 1.5, timing: 0, at: d3)
        }
    }

    @Test func lessonUnlockAndSkip() async throws {
        let db = try TestSupport.memoryDatabase()
        _ = try await db.lessons.recordResult(lessonID: "s1.01", stars: 3, accuracy: 1, timing: 1, at: Date())
        try await db.lessons.unlock(["s1.01", "s1.02"])
        #expect(try await db.lessons.fetch("s1.01")?.stars == 3)
        #expect(try await db.lessons.fetch("s1.02")?.unlocked == true)
        try await db.lessons.markSkippedByTest(["s1.01", "s1.03"])
        let s101 = try #require(try await db.lessons.fetch("s1.01"))
        #expect(s101.stars == 3 && s101.skippedByTest && s101.isCompleted)
        let s103 = try #require(try await db.lessons.fetch("s1.03"))
        #expect(s103.stars == 0 && s103.isCompleted && s103.unlocked)
    }

    // MARK: piece_progress

    @Test func pieceProgressCRUDWithCompositeKey() async throws {
        let db = try TestSupport.memoryDatabase()
        var original = PieceProgressRecord(pieceID: "ode-an-die-freude", medal: .silver, bestAccuracy: 0.9)
        try original.setSections([["index": 0, "best": 1]])
        try await db.pieces.save(original)
        try await db.pieces.save(PieceProgressRecord(pieceID: "ode-an-die-freude", variant: "easy", medal: .gold))
        #expect(try await db.pieces.fetchAll(pieceID: "ode-an-die-freude").map(\.variant) == ["easy", "original"])
        let fetched = try #require(try await db.pieces.fetch(pieceID: "ode-an-die-freude"))
        #expect(fetched == original)
        #expect(try fetched.sections(as: [[String: Int]].self) == [["best": 1, "index": 0]])
        #expect(try await db.pieces.delete(pieceID: "ode-an-die-freude", variant: "easy"))
        #expect(try await db.pieces.fetchAll().count == 1)
        await #expect(throws: StorageError.self) {
            try await db.pieces.save(PieceProgressRecord(pieceID: "x", sectionsJSON: "{broken"))
        }
    }

    @Test func pieceRecordResultNeverLowersMedal() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try TestSupport.date(2026, 10, 10)
        _ = try await db.pieces.recordResult(pieceID: "p", medal: .gold, accuracy: 0.95, timing: 0.9,
                                             tempoPercent: 80, at: date)
        let second = try await db.pieces.recordResult(pieceID: "p", medal: .bronze, accuracy: 0.7, timing: 0.95,
                                                      tempoPercent: 100, at: date)
        #expect(second.medal == .gold && second.bestAccuracy == 0.95 && second.bestTiming == 0.95)
        #expect(second.bestTempoPercent == 100)
        #expect(Medal.noMedal < .bronze && Medal.silver < .gold)
        let raw = try await db.reader.read { db in try String.fetchOne(db, sql: "SELECT medal FROM piece_progress") }
        #expect(raw == "gold")
    }

    // MARK: practice_session / attempt / note_event

    @Test func sessionAttemptAndNoteEventsCRUD() async throws {
        let db = try TestSupport.memoryDatabase()
        let start = try TestSupport.date(2026, 10, 21, 18, 0)
        let session = try await db.practice.startSession(kind: .daily, at: start)
        let sessionID = try #require(session.id)
        #expect(session.endedAt == nil)

        let events = [
            NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .hit, deviationMs: 12, measureIndex: 0,
                            hand: .right, time: 0.0),
            NoteEventRecord(expectedMIDI: 62, playedMIDI: 64, result: .wrong, measureIndex: 0, hand: .right, time: 0.5),
            NoteEventRecord(expectedMIDI: nil, playedMIDI: 70, result: .wrong, time: 0.7),
            NoteEventRecord(expectedMIDI: 48, playedMIDI: nil, result: .missed, measureIndex: 1, hand: .left, time: 1.0),
        ]
        var attempt = AttemptRecord(sessionID: sessionID, kind: .lesson, refID: "read.s1.01", mode: .tempo,
                                    hands: .right, tempoPercent: 80, accuracy: 0.5, timing: 0.75, stars: 1,
                                    startedAt: start.addingTimeInterval(5), durationSeconds: 30)
        try attempt.setDetails(["error": 2])
        let saved = try await db.practice.saveAttempt(attempt, noteEvents: events)
        let attemptID = try #require(saved.id)
        #expect(saved.skill == .reading)

        let fetched = try #require(try await db.practice.attempt(id: attemptID))
        #expect(fetched == saved)
        #expect(fetched.hands == .right && fetched.mode == .tempo)
        #expect(try fetched.details(as: [String: Int].self) == ["error": 2])
        let raw = try await db.reader.read { db in
            try String.fetchAll(db, sql: "SELECT hands || '/' || mode || '/' || kind FROM attempt")
        }
        #expect(raw == ["right/tempo/lesson"])

        let storedEvents = try await db.practice.noteEvents(attemptID: attemptID)
        #expect(storedEvents.count == 4)
        #expect(storedEvents.allSatisfy { $0.attemptID == attemptID && $0.id != nil })
        #expect(storedEvents.map(\.result) == [.hit, .wrong, .wrong, .missed])
        #expect(storedEvents[3].hand == .left && storedEvents[2].expectedMIDI == nil)

        #expect(try await db.practice.attempts(sessionID: sessionID).count == 1)
        #expect(try await db.practice.attempts(kind: .lesson, refID: "read.s1.01").count == 1)

        let finished = try await db.practice.finishSession(id: sessionID, endedAt: start.addingTimeInterval(600),
                                                           activeSeconds: 540, xpEarned: 25)
        #expect(finished.activeMinutes == 9)
        #expect(try await db.practice.session(id: sessionID) == finished)
        #expect(try await db.practice.sessions(from: start, to: start.addingTimeInterval(1)).count == 1)
        #expect(try await db.practice.sessions(from: start.addingTimeInterval(1), to: start.addingTimeInterval(9)).isEmpty)
        #expect(try await db.practice.recentSessions(limit: 5).map(\.id) == [sessionID])
    }

    @Test func saveAttemptIsAtomic() async throws {
        let db = try TestSupport.memoryDatabase()
        let session = try await db.practice.startSession(kind: .lesson, at: Date())
        let sessionID = try #require(session.id)
        let attempt = AttemptRecord(sessionID: sessionID, kind: .lesson, refID: "s1.01", accuracy: 1, timing: 1,
                                    startedAt: Date())
        // The third event is invalid (MIDI 200) → neither attempt nor events.
        let events = [
            NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .hit, time: 0),
            NoteEventRecord(expectedMIDI: 62, playedMIDI: 62, result: .hit, time: 0.5),
            NoteEventRecord(expectedMIDI: 200, playedMIDI: 62, result: .hit, time: 1),
        ]
        await #expect(throws: StorageError.self) {
            _ = try await db.practice.saveAttempt(attempt, noteEvents: events)
        }
        #expect(try TestSupport.count(db, TableName.attempt) == 0)
        #expect(try TestSupport.count(db, TableName.noteEvent) == 0)

        // Unknown session → understandable error instead of a foreign key message.
        var orphan = attempt
        orphan.sessionID = 9999
        await #expect(throws: StorageError.notFound("Practice session 9999 for the attempt")) {
            _ = try await db.practice.saveAttempt(orphan)
        }
    }

    @Test func noteEventValidation() async throws {
        let db = try TestSupport.memoryDatabase()
        let session = try await db.practice.startSession(kind: .lesson, at: Date())
        let attempt = AttemptRecord(sessionID: try #require(session.id), kind: .lesson, refID: "s1.01",
                                    accuracy: 1, timing: 1, startedAt: Date())
        await #expect(throws: StorageError.self) {
            _ = try await db.practice.saveAttempt(attempt, noteEvents: [
                NoteEventRecord(expectedMIDI: nil, playedMIDI: nil, result: .missed, time: 0),
            ])
        }
        await #expect(throws: StorageError.self) {
            _ = try await db.practice.saveAttempt(attempt, noteEvents: [
                NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .hit, time: .infinity),
            ])
        }
        var badAttempt = attempt
        badAttempt.accuracy = 1.2
        await #expect(throws: StorageError.self) { _ = try await db.practice.saveAttempt(badAttempt) }
        badAttempt = attempt
        badAttempt.detailsJSON = "not json"
        await #expect(throws: StorageError.self) { _ = try await db.practice.saveAttempt(badAttempt) }
    }

    @Test func sessionValidation() async throws {
        let db = try TestSupport.memoryDatabase()
        let start = Date()
        let session = try await db.practice.startSession(kind: .free, at: start)
        let id = try #require(session.id)
        await #expect(throws: StorageError.self) {
            try await db.practice.finishSession(id: id, endedAt: start.addingTimeInterval(-10), activeSeconds: 5, xpEarned: 0)
        }
        await #expect(throws: StorageError.notFound("Practice session 42")) {
            try await db.practice.finishSession(id: 42, endedAt: start, activeSeconds: 0, xpEarned: 0)
        }
        let updated = try await db.practice.updateSession(id: id) { $0.activeSeconds = 30 }
        #expect(updated.activeSeconds == 30 && updated.id == id)
    }

    // MARK: Cascades

    @Test func deletingAttemptCascadesToNoteEventsAndKeepsRecordings() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try TestSupport.date(2026, 10, 21)
        let attempt = try await TestSupport.insertAttempt(db, startedAt: date, noteEvents: [
            NoteEventRecord(expectedMIDI: 60, playedMIDI: 60, result: .hit, time: 0),
            NoteEventRecord(expectedMIDI: 62, playedMIDI: nil, result: .missed, time: 1),
        ])
        let other = try await TestSupport.insertAttempt(db, startedAt: date, noteEvents: [
            NoteEventRecord(expectedMIDI: 64, playedMIDI: 64, result: .hit, time: 0),
        ])
        let attemptID = try #require(attempt.id)
        let recording = try await db.recordings.insert(
            RecordingRecord(attemptID: attemptID, filePath: "2026/recording.m4a", durationSeconds: 12, createdAt: date))
        #expect(try TestSupport.count(db, TableName.noteEvent) == 3)

        #expect(try await db.practice.deleteAttempt(id: attemptID))
        #expect(try await db.practice.noteEvents(attemptID: attemptID).isEmpty)
        #expect(try TestSupport.count(db, TableName.noteEvent) == 1)
        let recordingID = try #require(recording.id)
        let orphaned = try #require(try await db.recordings.fetch(id: recordingID))
        #expect(orphaned.attemptID == nil)

        // Delete session → The attempts and events of the other attempt also disappear.
        #expect(try await db.practice.deleteSession(id: other.sessionID))
        #expect(try TestSupport.count(db, TableName.attempt) == 0)
        let otherID = try #require(other.id)
        #expect(try await db.practice.attempt(id: otherID) == nil)
        #expect(try TestSupport.count(db, TableName.practiceSession) == 1)
        #expect(try TestSupport.count(db, TableName.noteEvent) == 0)
    }

    @Test func autoincrementNeverReusesDeletedIDs() async throws {
        let db = try TestSupport.memoryDatabase()
        let first = try await db.practice.startSession(kind: .free, at: Date())
        let firstID = try #require(first.id)
        try await db.practice.deleteSession(id: firstID)
        let second = try await db.practice.startSession(kind: .free, at: Date())
        #expect(try #require(second.id) > firstID)
    }

    // MARK: srs_card

    @Test func srsCardCRUD() async throws {
        let db = try TestSupport.memoryDatabase()
        let due = try TestSupport.date(2026, 10, 22, 8)
        let card = SRSCardRecord(id: "note:treble:C5", due: due, stability: 2.5, difficulty: 5.1, reps: 3,
                                 lapses: 1, lastReview: due.addingTimeInterval(-86_400), state: .review)
        #expect(card.kind == "note")
        try await db.srs.save(card)
        #expect(try await db.srs.fetch("note:treble:C5") == card)
        var changed = card
        changed.reps = 4
        try await db.srs.save([changed, SRSCardRecord(id: "chord:C", due: due)])
        #expect(try await db.srs.fetchAll().map(\.id) == ["chord:C", "note:treble:C5"])
        #expect(try await db.srs.fetchAll(kind: "note").map(\.reps) == [4])
        // insertMissing does not overwrite the learning status.
        let inserted = try await db.srs.insertMissing([SRSCardRecord(id: "note:treble:C5", due: due),
                                                       SRSCardRecord(id: "note:bass:C3", due: due)])
        #expect(inserted == 1)
        #expect(try await db.srs.fetch("note:treble:C5")?.reps == 4)
        #expect(try await db.srs.delete("chord:C"))
        #expect(try await db.srs.fetchAll().count == 2)
        await #expect(throws: StorageError.self) {
            try await db.srs.save(SRSCardRecord(id: "note:x", due: due, stability: -1))
        }
    }

    // MARK: game_score

    @Test func gameScoreCRUD() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try TestSupport.date(2026, 10, 20)
        let first = try await db.games.record(GameScoreRecord(game: "noteFlash", modeKey: "treble.60s", score: 30,
                                                             accuracy: 0.9, avgReactionMs: 850, playedAt: date))
        #expect(first.previousBest == nil && first.isPersonalBest)
        let worse = try await db.games.record(GameScoreRecord(game: "noteFlash", modeKey: "treble.60s", score: 20,
                                                             accuracy: 0.7, avgReactionMs: 900,
                                                             playedAt: date.addingTimeInterval(60)))
        #expect(worse.previousBest == 30 && !worse.isPersonalBest)
        let equal = try await db.games.record(GameScoreRecord(game: "noteFlash", modeKey: "treble.60s", score: 30,
                                                             accuracy: 1, avgReactionMs: 700,
                                                             playedAt: date.addingTimeInterval(120)))
        #expect(!equal.isPersonalBest)
        let id = try #require(first.score.id)
        #expect(try await db.games.fetch(id: id) == first.score)
        #expect(try await db.games.recent(limit: 2).map(\.score) == [30, 20])
        #expect(try await db.games.delete(id: id))
        #expect(try await db.games.recent(game: "noteFlash").count == 2)
        await #expect(throws: StorageError.self) {
            try await db.games.record(GameScoreRecord(game: "", modeKey: "m", score: 1, accuracy: 0.5,
                                                      avgReactionMs: 1, playedAt: date))
        }
    }

    // MARK: library_item

    @Test func libraryItemCRUDTagsAndVariants() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try TestSupport.date(2026, 9, 1)
        let original = LibraryItemRecord(
            id: "menuett-g", title: "Minuet in G", composer: "Christian Petzold", sourceURL: "https://imslp.org/x",
            license: "Public Domain", verified: true, verifiedNote: "Measure sums checked", difficulty: 3, stage: 4,
            keyName: "G major", tempo: 112, filePath: "Bundle/menuett-g.musicxml", fileHash: "abc123",
            addedAt: date, tags: ["Baroque", "Minuet"])
        let easy = LibraryItemRecord(id: "menuett-g-easy", title: "Minuet in G (easy)", difficulty: 2, stage: 3,
                                     filePath: "menuett-g-easy.musicxml", fileHash: "def456",
                                     variantOf: "menuett-g", variantName: "easy", userImported: true,
                                     addedAt: date.addingTimeInterval(10), tags: ["Baroque"])
        let umlaut = LibraryItemRecord(id: "aerger", title: "Ärger in the Bar", filePath: "ärger.musicxml",
                                       fileHash: "ghi", userImported: true, addedAt: date.addingTimeInterval(20))
        try await db.library.save([original, easy, umlaut])

        #expect(try await db.library.fetch("menuett-g") == original)
        #expect(try await db.library.fetchAll().map(\.id) == ["aerger", "menuett-g", "menuett-g-easy"])
        #expect(try await db.library.items(stage: 3).map(\.id) == ["menuett-g-easy"])
        #expect(try await db.library.userImported().map(\.id) == ["aerger", "menuett-g-easy"])
        #expect(try await db.library.item(withFileHash: "def456")?.id == "menuett-g-easy")
        #expect(try await db.library.variants(of: "menuett-g").map(\.id) == ["menuett-g-easy"])
        #expect(try await db.library.items(taggedWith: "Baroque").map(\.id) == ["menuett-g", "menuett-g-easy"])
        #expect(try await db.library.items(taggedWith: "barock").isEmpty)
        #expect(try await db.library.search("ärger").map(\.id) == ["aerger"])
        #expect(try await db.library.search("petzold").map(\.id) == ["menuett-g"])
        #expect(try await db.library.search("  ").count == 3)
        let tagsJSON = try await db.reader.read { db in
            try String.fetchOne(db, sql: "SELECT tags FROM library_item WHERE id = 'menuett-g'")
        }
        #expect(tagsJSON == "[\"Baroque\",\"Minuet\"]")

        // Delete original → The editing remains as a separate piece.
        #expect(try await db.library.delete("menuett-g"))
        #expect(try await db.library.fetch("menuett-g-easy")?.variantOf == nil)

        await #expect(throws: StorageError.self) {
            try await db.library.save(LibraryItemRecord(id: "evil", title: "x", filePath: "../../etc/passwd",
                                                        fileHash: "h", addedAt: date))
        }
        await #expect(throws: StorageError.self) {
            try await db.library.save(LibraryItemRecord(id: "self", title: "x", filePath: "a.xml", fileHash: "h",
                                                        variantOf: "self", addedAt: date))
        }
        await #expect(throws: StorageError.self) {
            try await db.library.save(LibraryItemRecord(id: "t", title: "x", tempo: 0, filePath: "a.xml",
                                                        fileHash: "h", addedAt: date))
        }
    }

    // MARK: Recording

    @Test func recordingCRUD() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try TestSupport.date(2026, 10, 21)
        let free = try await db.recordings.insert(RecordingRecord(filePath: "free.m4a", durationSeconds: 30,
                                                                 createdAt: date, title: "First attempt"))
        let freeID = try #require(free.id)
        var renamed = free
        renamed.title = "Für Elise – Beginning"
        try await db.recordings.update(renamed)
        #expect(try await db.recordings.fetch(id: freeID)?.title == "Für Elise – Beginning")

        let attempt = try await TestSupport.insertAttempt(db, startedAt: date)
        let attemptID = try #require(attempt.id)
        _ = try await db.recordings.insert(RecordingRecord(attemptID: attemptID, filePath: "v.m4a", durationSeconds: 5,
                                                           createdAt: date.addingTimeInterval(60)))
        #expect(try await db.recordings.fetchAll().map(\.filePath) == ["v.m4a", "free.m4a"])
        #expect(try await db.recordings.recordings(attemptID: attemptID).count == 1)
        await #expect(throws: StorageError.notFound("Attempt 777 for the recording")) {
            _ = try await db.recordings.insert(RecordingRecord(attemptID: 777, filePath: "x.m4a", durationSeconds: 1,
                                                               createdAt: date))
        }
        var ghost = free
        ghost.id = 999
        await #expect(throws: StorageError.notFound("Recording 999")) { try await db.recordings.update(ghost) }
        #expect(try await db.recordings.delete(id: freeID))
        #expect(try await db.recordings.fetchAll().count == 1)
    }

    // MARK: calibration_profile

    @Test func calibrationOnlyOneActivePerDevice() async throws {
        let db = try TestSupport.memoryDatabase()
        let date = try TestSupport.date(2026, 10, 1)
        let first = try await db.calibrations.save(CalibrationProfileRecord(
            inputDeviceUID: "BuiltInMic", inputKind: .mic, noiseFloorDB: -62, latencyMs: 35, tuningCents: -4,
            templatesPath: "BuiltInMic/v1.json", createdAt: date, isActive: true))
        let usb = try await db.calibrations.save(CalibrationProfileRecord(
            inputDeviceUID: "USB-Interface", inputKind: .cable, noiseFloorDB: -80, gainDB: 6, latencyMs: 12,
            createdAt: date, isActive: true))
        let second = try await db.calibrations.save(CalibrationProfileRecord(
            inputDeviceUID: "BuiltInMic", inputKind: .mic, noiseFloorDB: -58, latencyMs: 33,
            createdAt: date.addingTimeInterval(3600), isActive: true))
        let firstID = try #require(first.id)
        let secondID = try #require(second.id)

        #expect(try await db.calibrations.active(forDeviceUID: "BuiltInMic")?.id == secondID)
        #expect(try await db.calibrations.fetch(id: firstID)?.isActive == false)
        let byDevice = try await db.calibrations.activeByDevice()
        #expect(byDevice.count == 2 && byDevice["USB-Interface"]?.id == usb.id && byDevice["BuiltInMic"]?.id == secondID)
        #expect(try await db.calibrations.history(forDeviceUID: "BuiltInMic").map(\.id) == [secondID, firstID])

        try await db.calibrations.activate(id: firstID)
        #expect(try await db.calibrations.active(forDeviceUID: "BuiltInMic")?.id == firstID)
        #expect(try await db.calibrations.active(forDeviceUID: "USB-Interface")?.id == usb.id)
        try await db.calibrations.deactivate(deviceUID: "BuiltInMic")
        #expect(try await db.calibrations.active(forDeviceUID: "BuiltInMic") == nil)
        #expect(try await db.calibrations.delete(id: secondID))
        await #expect(throws: StorageError.notFound("Calibration 4711")) {
            try await db.calibrations.activate(id: 4711)
        }
        // The database itself prohibits two active profiles per device.
        #expect(throws: DatabaseError.self) {
            try db.writer.write { db in
                try db.execute(sql: "UPDATE calibration_profile SET isActive = 1")
                try db.execute(sql: """
                    INSERT INTO calibration_profile (inputDeviceUID, inputKind, noiseFloorDB, latencyMs, createdAt, isActive)
                    VALUES ('USB-Interface', 'cable', -70, 10, '2026-10-01 00:00:00.000', 1)
                    """)
            }
        }
        await #expect(throws: StorageError.self) {
            _ = try await db.calibrations.save(CalibrationProfileRecord(
                inputDeviceUID: "x", inputKind: .mic, noiseFloorDB: -60, latencyMs: -1, createdAt: date))
        }
    }

    // MARK: Achievement

    @Test func achievementsAreIdempotent() async throws {
        let db = try TestSupport.memoryDatabase()
        let d1 = try TestSupport.date(2026, 10, 1)
        let d2 = try TestSupport.date(2026, 10, 2)
        #expect(try await db.achievements.unlock("first-lesson", at: d1))
        #expect(try await db.achievements.unlock("first-lesson", at: d2) == false)
        #expect(try await db.achievements.unlock("streak-4", at: d2))
        #expect(try await db.achievements.isUnlocked("first-lesson"))
        #expect(try await db.achievements.isUnlocked("nope") == false)
        let all = try await db.achievements.fetchAll()
        #expect(all.map(\.id) == ["streak-4", "first-lesson"])
        #expect(all.last?.unlockedAt == d1)
        #expect(try await db.achievements.delete("streak-4"))
        #expect(try await db.achievements.fetchAll().count == 1)
    }

    // MARK: daily_plan

    struct PlanItem: Codable, Equatable, Sendable {
        var kind: String
        var refID: String
        var minutes: Int
    }

    @Test func dailyPlanCRUD() async throws {
        let db = try TestSupport.memoryDatabase()
        let today = try TestSupport.day(2026, 10, 22)
        let plan = [PlanItem(kind: "lesson", refID: "s1.03", minutes: 5), PlanItem(kind: "game", refID: "read.flash", minutes: 3)]
        let saved = try await db.dailyPlans.savePlan(plan, for: today)
        #expect(saved.completedJSON == "[]")
        #expect(try saved.plan(as: [PlanItem].self) == plan)
        try await db.dailyPlans.setCompleted(["s1.03"], for: today)
        // The new plan for the same day keeps what has been done.
        let replanned = try await db.dailyPlans.savePlan(Array(plan.prefix(1)), for: today)
        #expect(try replanned.completed(as: [String].self) == ["s1.03"])
        #expect(try await db.dailyPlans.fetch(today)?.planJSON == replanned.planJSON)

        for offset in 1...5 {
            try await db.dailyPlans.save(DailyPlanRecord(day: today.adding(days: -offset, calendar: TestSupport.calendar),
                                                         planJSON: "[]"))
        }
        let range = try await db.dailyPlans.plans(from: try TestSupport.day(2026, 10, 19), through: today)
        #expect(range.map(\.day.string) == ["2026-10-19", "2026-10-20", "2026-10-21", "2026-10-22"])
        #expect(try await db.dailyPlans.deletePlans(before: try TestSupport.day(2026, 10, 20)) == 3)
        #expect(try await db.dailyPlans.delete(today))
        #expect(try await db.dailyPlans.fetch(today) == nil)
        await #expect(throws: StorageError.self) {
            try await db.dailyPlans.setCompleted(["x"], for: try TestSupport.day(2030, 1, 1))
        }
        await #expect(throws: StorageError.self) {
            try await db.dailyPlans.save(DailyPlanRecord(day: today, planJSON: "{"))
        }
    }
}
