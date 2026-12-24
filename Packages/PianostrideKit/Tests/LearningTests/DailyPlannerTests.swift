import Foundation
import Testing
@testable import Learning
import MusicCore

@Suite("Daily Plan")
struct DailyPlannerTests {
    let planner = DailyPlanner()
    let today = day(2026, 10, 22, 18)

    static let s14 = LessonRef(id: "s1.4", title: "F and G: C Position", strands: [.reading, .technique])

    func input(_ minutes: Int = 30, stage: Int = 1, lesson: LessonRef? = DailyPlannerTests.s14, lessons: [LessonRef]? = nil,
               cards: [Card] = [], reviews: [ReviewCandidate] = [], piece: PieceRef? = nil, repertoire: [PieceRef] = [],
               weak: [Int: Double] = [:], recent: [PlannerActivity] = [], seed: UInt64 = 1) -> PlannerInput {
        PlannerInput(targetMinutes: minutes, date: today, calendar: gregorian(), stage: stage, nextLesson: lesson,
                     nextLessons: lessons, cards: cards,
                     dueReviews: reviews, currentPiece: piece, repertoire: repertoire, weakNotes: weak, readingLevel: 2,
                     recentActivities: recent, seed: seed)
    }

    /// Minutes per area: Path (lessons and refresher courses), piece, short games/cards.
    func areas(_ plan: DailyPlan) -> (path: Int, piece: Int, games: Int) {
        var path = 0, piece = 0, games = 0
        for b in plan.blocks {
            switch b.kind {
            case .warmUp: break
            case .newLesson: path += b.minutes
            case .review:
                if case .lesson? = b.target { path += b.minutes } else { games += b.minutes }
            case .piece, .improvise: piece += b.minutes
            default: games += b.minutes
            }
        }
        return (path, piece, games)
    }

    var dueCards: [Card] {
        let past = day(2026, 10, 10)
        let fsrs = FSRSScheduler()
        return ["note:treble:F4", "note:treble:G4", "chord:C", "interval:M3", "rhythm:half"].map {
            fsrs.review(Card(id: $0, createdAt: past), rating: .good, at: past)
        }
    }

    @Test func budgetsFollowTheSpec() {
        #expect(DailyPlanner.budget(targetMinutes: 5) == .init(warmUp: 0, path: 3, piece: 2, mini: 0))
        #expect(DailyPlanner.budget(targetMinutes: 30) == .init(warmUp: 2, path: 15, piece: 8, mini: 5))
        for m in [10, 15, 20, 25, 45, 60] {
            let b = DailyPlanner.budget(targetMinutes: m)
            #expect(b.total == m && b.path >= b.piece && b.piece >= b.mini, "\(m): \(b)")
        }
        #expect(DailyPlanner.budget(targetMinutes: 0).total == 5)
    }

    @Test func fiveMinutePlan() {
        let piece = PieceRef(id: "ode", title: "Ode to Joy")
        let plan = planner.plan(input(5, cards: dueCards, reviews: [ReviewCandidate(id: "s1.2", kind: .lesson, title: "C – D – E",
                                                                                  strand: .reading, due: day(2026, 10, 20))],
                                      piece: piece, weak: [64: 0.4]))
        #expect(plan.totalMinutes == 5)
        #expect(plan.blocks.count == 2)
        #expect(plan.blocks[0].kind == .newLesson && plan.blocks[0].target == .lesson("s1.4") && plan.blocks[0].minutes == 3)
        #expect(plan.blocks[1].target == .pieceExcerpt("ode") && plan.blocks[1].minutes == 2)
        #expect(!plan.blocks.contains { [.warmUp, .rhythm, .ear, .review, .sightReading, .game].contains($0.kind) })
        #expect(Set(plan.blocks.map(\.id)).count == plan.blocks.count)

        // Even with several open lessons: really only one.
        let many = planner.plan(input(5, lessons: [DailyPlannerTests.s14, LessonRef(id: "s1.5", title: "x", strands: [.rhythm], estimatedMinutes: 1)],
                                      piece: piece))
        #expect(many.blocks.filter { $0.kind == .newLesson }.count == 1)

        // Stage 0 without piece: Lesson + short rhythm or ear building block.
        let zero = planner.plan(input(5, stage: 0, lesson: LessonRef(id: "s0.1", title: "Welcome", strands: [.technique])))
        #expect(zero.totalMinutes == 5 && zero.blocks.count == 2)
        #expect(zero.blocks[0].target == .lesson("s0.1"))
        #expect([.rhythm, .ear].contains(zero.blocks[1].kind) && zero.blocks[1].minutes == 2)

        // No lesson open: overdue lesson refresher, otherwise a second excerpt.
        let review = planner.plan(input(5, lesson: nil, reviews: [ReviewCandidate(id: "s1.2", kind: .lesson, title: "C – D – E",
                                                                              strand: .reading, due: day(2026, 10, 20))], piece: piece))
        #expect(review.blocks.map(\.target) == [.lesson("s1.2"), .pieceExcerpt("ode")])
        let twoPieces = planner.plan(input(5, lesson: nil, piece: piece, repertoire: [PieceRef(id: "hcb", title: "Hot Cross Buns")]))
        #expect(twoPieces.blocks.map(\.target) == [.pieceExcerpt("ode"), .pieceExcerpt("hcb")])
        #expect(twoPieces.totalMinutes == 5)
    }

    @Test func thirtyMinutePlanFocusesOnThePath() {
        let lessons = [LessonRef(id: "s1.4", title: "F and G", strands: [.reading], estimatedMinutes: 5),
                       LessonRef(id: "s1.5", title: "Quarters and Halves", strands: [.rhythm], estimatedMinutes: 5),
                       LessonRef(id: "s1.6", title: "First Melody", strands: [.technique], estimatedMinutes: 3),
                       LessonRef(id: "s1.7", title: "Too Much", strands: [.reading], estimatedMinutes: 4)]
        let reviews = [ReviewCandidate(id: "s1.2", kind: .lesson, title: "C – D – E", strand: .reading, due: day(2026, 10, 20)),
                       ReviewCandidate(id: "hot-cross-buns", kind: .piece, title: "Hot Cross Buns", strand: .technique, due: day(2026, 10, 21))]
        let piece = PieceRef(id: "ode", title: "Ode to Joy")
        for seed in 0..<20 {
            let plan = planner.plan(input(30, lessons: lessons, cards: dueCards, reviews: reviews, piece: piece,
                                          weak: [64: 0.4], seed: UInt64(seed)))
            #expect(plan.totalMinutes == 30)
            #expect(plan.blocks.first?.kind == .warmUp && plan.blocks.first?.minutes == 2)
            let new = plan.blocks.filter { $0.kind == .newLesson }
            #expect(new.map(\.target) == [.lesson("s1.4"), .lesson("s1.5"), .lesson("s1.6")])
            // Remaining travel minutes: refresh the due lesson.
            #expect(plan.blocks.contains { $0.kind == .review && $0.target == .lesson("s1.2") })
            let a = areas(plan)
            #expect(a.path == 15 && a.piece == 8 && a.games == 5, "\(a)")
            #expect(a.path >= a.piece && a.piece > a.games)
            // Short training: no more than two blocks of ≤ 3 minutes each, cards due first.
            let mini = plan.blocks.filter { [.review, .rhythm, .ear, .sightReading, .game].contains($0.kind) && !{
                if case .lesson? = $0.target { return true }; return false }($0) }
            #expect(mini.count <= 2 && mini.allSatisfy { $0.minutes <= 3 })
            #expect(mini.first?.kind == .review)
            // Order: Warm-up → Lessons → short training → piece; piece with due repertoire 5 + 3.
            let kinds = plan.blocks.map(\.kind)
            #expect(kinds.lastIndex(of: .newLesson)! < kinds.firstIndex(of: .piece)!)
            #expect(plan.blocks.suffix(2).map(\.target) == [.piece("ode"), .piece("hot-cross-buns")])
            #expect(plan.blocks.suffix(2).map(\.minutes) == [5, 3])
            #expect(!plan.blocks.contains { $0.kind == .sightReading })  // // Reading lesson included
        }
        // Due notes → Note Flash with exactly these notes (due only for note cards).
        let notesOnly = planner.plan(input(30, cards: Array(dueCards.prefix(2))))
        #expect(notesOnly.blocks.contains { $0.kind == .review && $0.target == .noteFlash(midis: [65, 67]) })
        #expect(notesOnly.blocks.first { $0.kind == .review }?.title == "Review: Note Flash with 2 due notes")
        // A long lesson gets the whole way.
        let single = planner.plan(input(30, lessons: [LessonRef(id: "s1.4", title: "Long", strands: [.reading], estimatedMinutes: 20)]))
        #expect(single.blocks.filter { $0.kind == .newLesson }.map(\.minutes) == [15])
    }

    @Test func noTwoSimilarNewContentsInARow() {
        for seed in 0..<40 {
            let plan = planner.plan(input(30, cards: dueCards, seed: UInt64(seed)))
            for (a, b) in zip(plan.blocks, plan.blocks.dropFirst()) where a.isNewMaterial && b.isNewMaterial {
                #expect(a.strand != b.strand, "Seed \(seed): \(a.title) → \(b.title)")
            }
            // Never sight-reading after a reading lesson.
            if let i = plan.blocks.firstIndex(where: { $0.kind == .newLesson }), i + 1 < plan.blocks.count {
                #expect(plan.blocks[i + 1].kind != .sightReading)
            }
            // Last repetition not in the thread of the new lesson (avoidable, as several threads are due).
            if let i = plan.blocks.firstIndex(where: { $0.kind == .newLesson }), i > 0 {
                #expect(plan.blocks[i - 1].strand != .reading)
            }
        }
    }

    @Test func deterministicPerSeedAndDay() {
        let a = planner.plan(input(30, cards: dueCards, seed: 42))
        let b = planner.plan(input(30, cards: dueCards, seed: 42))
        #expect(a == b)
        let titles = Set((0..<20).map { planner.plan(input(30, stage: 5, cards: dueCards, seed: UInt64($0))).blocks.map(\.title) })
        #expect(titles.count > 1)  // // Seed changes the plan
    }

    @Test func emptyLearningStateStageZero() {
        let fresh = input(5, stage: 0, lesson: LessonRef(id: "s0.1", title: "Welcome to the Keyboard", strands: [.technique]))
        let plan = planner.plan(fresh)
        #expect(plan.totalMinutes == 5)
        #expect(!plan.blocks.contains { $0.kind == .sightReading })  // // Stage 0 does not yet read notes.
        #expect(plan.blocks.contains { $0.target == .lesson("s0.1") })

        // Three short lessons: the path is distributed on it, games remain short.
        let three = (1...3).map { LessonRef(id: "s0.\($0)", title: "L\($0)", strands: [.technique], estimatedMinutes: 5) }
        let long = planner.plan(input(30, stage: 0, lessons: three))
        #expect(long.totalMinutes == 30)
        #expect(long.blocks.allSatisfy { $0.minutes <= 5 }, "\(long.blocks.map { ($0.title, $0.minutes) })")
        #expect(long.blocks.first?.target == .exercise("loosen"))
        #expect(long.blocks.filter { $0.kind == .newLesson }.count == 3)
        #expect(!long.blocks.contains { $0.kind == .sightReading })
        let a = areas(long)
        #expect(a.path >= a.piece && a.games <= 8, "\(a)")

        // Only one lesson left, with a piece: the path remains ahead (second pass), no long games.
        let one = planner.plan(input(30, stage: 0, lesson: LessonRef(id: "s0.8", title: "Finale", strands: [.technique]),
                                     piece: PieceRef(id: "ode", title: "Ode")))
        #expect(one.totalMinutes == 30)
        #expect(one.blocks.allSatisfy { $0.minutes <= 5 }, "\(one.blocks.map { ($0.title, $0.minutes) })")
        let b = areas(one)
        #expect(b.path >= b.piece && b.piece > b.games, "\(b)")

        // Nothing learned, nothing due, no lesson: still a sensible plan.
        let nothing = planner.plan(input(5, stage: 0, lesson: nil))
        #expect(nothing.totalMinutes == 5 && nothing.blocks.count == 2)
        let nothingLong = planner.plan(input(30, stage: 0, lesson: nil))
        #expect(nothingLong.totalMinutes == 30 && nothingLong.blocks.allSatisfy { $0.minutes <= 5 })
    }

    @Test func fallbacksWhenNothingIsDue() {
        let rep = [PieceRef(id: "ode", title: "Ode to Joy")]
        let plan = planner.plan(input(30, stage: 2, repertoire: rep))
        #expect(plan.blocks.contains { $0.title == "Repertoire: Ode to Joy" })
        let noRep = planner.plan(input(30, stage: 2, weak: [64: 0.4, 65: 0.3, 60: 0.01]))
        #expect(noRep.blocks.contains { $0.target == .noteFlash(midis: [64, 65]) })
        // Learning path complete: piece instead of new lesson, no double use of the same piece.
        let done = planner.plan(input(30, stage: 8, lesson: nil, piece: PieceRef(id: "entertainer", title: "The Entertainer")))
        #expect(done.blocks.filter { $0.target == .piece("entertainer") }.count == 1)
        #expect(!done.blocks.contains { $0.kind == .newLesson })
        #expect(done.blocks.last?.kind == .improvise)
        #expect(done.totalMinutes == 30)
        // 5 min. without lesson: the excerpt is the main building block.
        let short = planner.plan(input(5, stage: 8, lesson: nil, piece: PieceRef(id: "entertainer", title: "The Entertainer")))
        #expect(short.blocks.map(\.target) == [.pieceExcerpt("entertainer")] && short.totalMinutes == 5)
    }

    @Test func avoidsYesterdaysSkillBlock() {
        var seen = Set<PlanBlockKind>()
        for seed in 0..<30 {
            let recent = [PlannerActivity(kind: .rhythm, date: day(2026, 10, 21, 18))]
            let plan = planner.plan(input(30, stage: 3, lesson: LessonRef(id: "s3.1", title: "LH", strands: [.technique]),
                                          recent: recent, seed: UInt64(seed)))
            if let skill = plan.blocks.dropFirst().first(where: { [.rhythm, .ear, .sightReading].contains($0.kind) }) {
                seen.insert(skill.kind)
            }
        }
        #expect(!seen.contains(.rhythm))
        #expect(seen.contains(.ear) && seen.contains(.sightReading))
    }

    @Test func overdueCardsOnlyWhenDue() {
        let future = Card(id: "note:treble:A4", createdAt: day(2026, 11, 1))
        let plan = planner.plan(input(30, cards: [future]))
        #expect(!plan.blocks.contains { if case .noteFlash(let m)? = $0.target { return m.contains(69) }; return false })
    }

    /// Saved plans from earlier versions (without `pieceExcerpt`, 15 minutes) remain readable.
    @Test func decodesStoredPlansFromEarlierVersions() throws {
        let old = """
        {"date":"2026-10-22T00:00:00Z","targetMinutes":15,"blocks":[
         {"id":0,"kind":"warmUp","title":"Warm-up: Loosen Up","minutes":2,"target":{"exercise":{"_0":"loosen"}},"strand":"technique","isNewMaterial":false},
         {"id":1,"kind":"review","title":"Review: Note Flash","minutes":4,"target":{"noteFlash":{"midis":[65,67]}},"strand":"reading","isNewMaterial":false},
         {"id":2,"kind":"newLesson","title":"New lesson: F and G","minutes":5,"target":{"lesson":{"_0":"s1.4"}},"strand":"reading","isNewMaterial":true},
         {"id":3,"kind":"ear","title":"Ear Training","minutes":2,"target":{"ear":{"kind":"higherLower","level":1}},"strand":"ear","isNewMaterial":false},
         {"id":4,"kind":"piece","title":"Piece: Ode","minutes":2,"target":{"piece":{"_0":"ode"}},"strand":"technique","isNewMaterial":false}
        ]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let plan = try decoder.decode(DailyPlan.self, from: Data(old.utf8))
        #expect(plan.targetMinutes == 15 && plan.blocks.count == 5 && plan.totalMinutes == 15)
        #expect(plan.blocks[2].target == .lesson("s1.4"))
        #expect(plan.blocks[4].target == .piece("ode"))

        // New plans with an excerpt: Round trip unchanged.
        let fresh = planner.plan(input(5, piece: PieceRef(id: "ode", title: "Ode")))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let back = try decoder.decode(DailyPlan.self, from: try encoder.encode(fresh))
        #expect(back == fresh)
        #expect(back.blocks.contains { $0.target == .pieceExcerpt("ode") })
    }
}
