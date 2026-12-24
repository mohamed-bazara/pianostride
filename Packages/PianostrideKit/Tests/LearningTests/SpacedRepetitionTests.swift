import Foundation
import Testing
@testable import Learning
import MusicCore

private let dayLength: TimeInterval = 86_400

@Suite("Spaced Repetition")
struct SpacedRepetitionTests {
    let fsrs = FSRSScheduler()
    let t0 = day(2026, 10, 1, 9)

    @Test func ratingFromAnswer() {
        #expect(ReviewRating.from(correct: false, reactionTime: 0.5) == .again)
        #expect(ReviewRating.from(correct: true, reactionTime: 0.9) == .easy)
        #expect(ReviewRating.from(correct: true, reactionTime: 2.0) == .good)
        #expect(ReviewRating.from(correct: true, reactionTime: 4.5) == .hard)
        #expect(ReviewRating.from(correct: true, reactionTime: 0.5, attempts: 2) == .hard)
        #expect(ReviewRating.from(correct: true, reactionTime: nil) == .good)
        #expect(ReviewRating.from(correct: true, reactionTime: .nan) == .good)
    }

    @Test func retrievabilityAtStabilityIsNinetyPercent() {
        #expect(abs(FSRSScheduler.retrievability(elapsedDays: 10, stability: 10) - 0.9) < 1e-9)
        #expect(FSRSScheduler.retrievability(elapsedDays: 0, stability: 3) == 1)
        #expect(FSRSScheduler.retrievability(elapsedDays: 5, stability: 0) == 0)
        #expect(fsrs.interval(forStability: 10) == 10)
        #expect(fsrs.interval(forStability: 0.2) == 1)  // // At least 1 day
        #expect(fsrs.interval(forStability: 5000) == 365)  // // At most 365 days
    }

    @Test func newCardFirstReview() {
        let card = Card(id: "note:treble:C5", createdAt: t0)
        #expect(card.kind == .note && card.state == .new && card.isDue(at: t0))
        let again = fsrs.review(card, rating: .again, at: t0)
        #expect(again.state == .learning && again.due == t0.addingTimeInterval(60))
        let hard = fsrs.review(card, rating: .hard, at: t0)
        #expect(hard.state == .learning && hard.due == t0.addingTimeInterval(600))
        let good = fsrs.review(card, rating: .good, at: t0)
        #expect(good.state == .review && good.due == t0.addingTimeInterval(2 * dayLength))
        let easy = fsrs.review(card, rating: .easy, at: t0)
        #expect(easy.state == .review && easy.due == t0.addingTimeInterval(6 * dayLength))
        #expect(easy.difficulty < good.difficulty && good.difficulty < again.difficulty)
        #expect(good.reps == 1 && good.lastReview == t0)
    }

    @Test func intervalsMonotonicInRating() {
        var card = fsrs.review(Card(id: "chord:Am", createdAt: t0), rating: .good, at: t0)
        for _ in 0..<6 {
            let now = card.due
            let preview = fsrs.preview(card, at: now)
            let values = ReviewRating.allCases.compactMap { preview[$0] }
            #expect(values == values.sorted(), "\(preview)")
            #expect((preview[.hard] ?? 0) >= dayLength)  // // Review: at least 1 day
            card = fsrs.review(card, rating: .good, at: now)
        }
    }

    @Test func repeatedSuccessGrowsAndCaps() {
        var card = fsrs.review(Card(id: "interval:m3", createdAt: t0), rating: .good, at: t0)
        var previous = 0.0
        for _ in 0..<25 {
            let now = card.due
            card = fsrs.review(card, rating: .good, at: now)
            let interval = card.due.timeIntervalSince(now) / dayLength
            #expect(interval >= previous)
            #expect(interval <= 365)
            previous = interval
        }
        #expect(previous == 365)
        #expect(card.state == .review && card.lapses == 0)
    }

    @Test func lapseAndRelearn() {
        var card = Card(id: "note:bass:F3", createdAt: t0)
        card = fsrs.review(card, rating: .good, at: t0)
        card = fsrs.review(card, rating: .good, at: card.due)
        let before = card
        let lapsed = fsrs.review(card, rating: .again, at: card.due)
        #expect(lapsed.state == .relearning && lapsed.lapses == 1)
        #expect(lapsed.stability <= before.stability)
        #expect(lapsed.due == before.due.addingTimeInterval(600))
        let back = fsrs.review(lapsed, rating: .good, at: lapsed.due)
        #expect(back.state == .review)
        #expect(back.due.timeIntervalSince(lapsed.due) >= dayLength)
    }

    @Test func dueOrderingMostEndangeredFirst() {
        let fresh = Card(id: "note:treble:D5", createdAt: t0)
        var old = fsrs.review(Card(id: "note:treble:E5", createdAt: t0), rating: .good, at: t0)
        var recent = fsrs.review(Card(id: "note:treble:F5", createdAt: t0), rating: .good, at: t0.addingTimeInterval(dayLength))
        old.due = t0; recent.due = t0
        let now = t0.addingTimeInterval(10 * dayLength)
        let due = fsrs.dueCards([fresh, recent, old], at: now)
        #expect(due.map(\.id) == ["note:treble:E5", "note:treble:F5", "note:treble:D5"])
        #expect(fsrs.dueCards([fresh, recent, old], at: now, limit: 1).count == 1)
        #expect(fsrs.dueCards([], at: now).isEmpty)
    }

    @Test func refreshLadder() {
        let cal = gregorian()
        let r = RefreshScheduler(calendar: cal)
        var item = r.introduce(id: "s1.3", kind: .lesson, at: day(2026, 10, 1, 20))
        #expect(item.due == day(2026, 10, 2, 0))
        var days: [Int] = []
        var now = item.due
        for _ in 0..<7 {
            item = r.record(item, outcome: .good, at: now)
            days.append(r.interval(for: item))
            now = item.due
        }
        #expect(days == [3, 7, 14, 30, 60, 60, 60])
        item = r.record(item, outcome: .weak, at: now)
        #expect(r.interval(for: item) == 30)
        item = r.record(item, outcome: .ok, at: item.due)
        #expect(r.interval(for: item) == 30)
        // Time change (10/25/2026): Due date remains the beginning of the day.
        let dst = r.record(r.introduce(id: "x", kind: .piece, at: day(2026, 10, 24, 12)), outcome: .ok, at: day(2026, 10, 24, 12))
        #expect(dst.due == day(2026, 10, 25, 0))
        #expect(RefreshOutcome.from(stars: 3) == .good && RefreshOutcome.from(stars: 2) == .ok && RefreshOutcome.from(stars: 0) == .weak)
        #expect(RefreshOutcome.from(accuracy: 0.9) == .good && RefreshOutcome.from(accuracy: 0.8) == .ok)
    }

    @Test func repertoireRhythm() {
        let r = RefreshScheduler(calendar: gregorian())
        var item = r.promoteToRepertoire(r.introduce(id: "ode", kind: .piece, at: t0), at: t0)
        #expect(item.isRepertoire && r.interval(for: item) == 14)
        var intervals: [Int] = []
        for _ in 0..<4 {
            item = r.record(item, outcome: .good, at: item.due)
            intervals.append(r.interval(for: item))
        }
        #expect(intervals == [21, 32, 42, 42])
        item = r.record(item, outcome: .weak, at: item.due)
        #expect(r.interval(for: item) == 14)
        let due = r.dueItems([item], at: item.due)
        #expect(due.count == 1)
        #expect(r.dueItems([item], at: item.due.addingTimeInterval(-1)).isEmpty)
    }

    @Test func weaknessWeights() {
        let cards = [
            Card(id: "note:treble:C4", createdAt: t0),
            fsrs.review(fsrs.review(Card(id: "note:treble:D4", createdAt: t0), rating: .good, at: t0), rating: .good, at: t0.addingTimeInterval(2 * dayLength)),
            {
                var c = fsrs.review(Card(id: "note:treble:E4", createdAt: t0), rating: .good, at: t0)
                c = fsrs.review(c, rating: .again, at: c.due)
                return c
            }(),
            Card(id: "note:bass:F3", createdAt: t0),
            Card(id: "chord:Am", createdAt: t0),
        ]
        let now = t0.addingTimeInterval(3 * dayLength)
        let w = WeaknessWeights.noteFlashWeights(cards: cards, at: now, clef: .treble, heatmap: [67: 0.5])
        #expect(w[53] == nil)  // // Bass keys filtered out
        #expect((w[64] ?? 0) > (w[62] ?? 0))  // // Forgotten note is harder than a sure one.
        #expect((w[60] ?? 0) > 1)
        #expect(w[67] == 3)  // // Only heatmap: 1 + 4·0.5
        #expect(w.values.allSatisfy { $0 >= 1 })
        // Generator uses the weights: a heavy note comes more often.
        var gen = NoteFlashGenerator(config: NoteFlashConfig(preset: .cPosition, weakSpots: true), weights: [64: 6], seed: 7)
        var counts: [Int: Int] = [:]
        for _ in 0..<400 { if let t = gen.next() { counts[t.midis[0], default: 0] += 1 } }
        #expect((counts[64] ?? 0) > 3 * (counts[62] ?? 0))
    }
}
