import Foundation
import Testing
@testable import Learning

/// "Are you still there?": Ask after 10 s without a strike, 10 s countdown, then leave the lesson.
@Suite("Lesson – are you still there?")
struct IdleWatchTests {
    static let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    static func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    static func running() -> IdleWatch {
        var w = IdleWatch()
        w.resume(now: at(0))
        return w
    }

    @Test func pausedUntilResumed() {
        var w = IdleWatch()
        #expect(w.tick(now: Self.at(100)) == .paused)
        w.activity(now: Self.at(100))
        #expect(w.tick(now: Self.at(200)) == .paused)
    }

    @Test func asksAfterTenQuietSecondsAndCountsDown() {
        var w = Self.running()
        #expect(w.tick(now: Self.at(9.9)) == .watching)
        #expect(w.tick(now: Self.at(10)) == .asking(secondsLeft: 10))
        #expect(w.tick(now: Self.at(10.5)) == .asking(secondsLeft: 10))
        #expect(w.tick(now: Self.at(11)) == .asking(secondsLeft: 9))
        #expect(w.tick(now: Self.at(19.5)) == .asking(secondsLeft: 1))
        #expect(w.tick(now: Self.at(20)) == .expired)
    }

    /// Every strike (correct or incorrect) starts the rest phase again.
    @Test func keyResetsQuietTime() {
        var w = Self.running()
        w.activity(now: Self.at(8))
        #expect(w.tick(now: Self.at(17)) == .watching)
        #expect(w.tick(now: Self.at(18)) == .asking(secondsLeft: 10))
    }

    /// "Continue" (or a strike) during the question: Remove the question, new quiet phase, new question only
    /// after another 10 s.
    @Test func continueDismissesQuestion() {
        var w = Self.running()
        _ = w.tick(now: Self.at(10))
        w.activity(now: Self.at(14))
        #expect(w.tick(now: Self.at(14)) == .watching)
        #expect(w.tick(now: Self.at(23.9)) == .watching)
        #expect(w.tick(now: Self.at(24)) == .asking(secondsLeft: 10))
    }

    /// Once per rest period: The ongoing question does not start its countdown from scratch.
    @Test func asksOncePerQuietPeriod() {
        var w = Self.running()
        _ = w.tick(now: Self.at(10))
        _ = w.tick(now: Self.at(15))
        #expect(w.tick(now: Self.at(16)) == .asking(secondsLeft: 4))
        #expect(w.tick(now: Self.at(20)) == .expired)
    }

    /// Delayed measure (Mac in sleep mode): ask first, don't leave immediately.
    @Test func lateTickStillShowsQuestionFirst() {
        var w = Self.running()
        #expect(w.tick(now: Self.at(300)) == .asking(secondsLeft: 10))
        #expect(w.tick(now: Self.at(309)) == .asking(secondsLeft: 1))
        #expect(w.tick(now: Self.at(310)) == .expired)
    }

    /// Sheet or dialog open, microphone off: Time doesn't wait, a question disappears.
    @Test func pausedTimeDoesNotCount() {
        var w = Self.running()
        #expect(w.tick(now: Self.at(8)) == .watching)
        w.pause()
        #expect(w.tick(now: Self.at(60)) == .paused)
        w.resume(now: Self.at(100))
        #expect(w.tick(now: Self.at(109)) == .watching)
        _ = w.tick(now: Self.at(110))
        w.pause()
        #expect(w.tick(now: Self.at(111)) == .paused)
        w.resume(now: Self.at(111))
        #expect(w.tick(now: Self.at(120)) == .watching)
    }

    /// Pianostride in the background (the app then pauses at every measure): The question disappears and does
    /// not expire, not even after minutes. It reappears at the top as usual only after 10 seconds without
    /// pressing a key.
    @Test func backgroundPausesUntilFrontAgain() {
        var w = Self.running()
        #expect(w.tick(now: Self.at(10)) == .asking(secondsLeft: 10))
        #expect(w.tick(now: Self.at(12)) == .asking(secondsLeft: 8))
        for t in stride(from: 12.25, through: 600, by: 0.25) {
            w.pause()
            #expect(w.tick(now: Self.at(t)) == .paused)
        }
        w.resume(now: Self.at(600.25))
        #expect(w.tick(now: Self.at(600.25)) == .watching)
        #expect(w.tick(now: Self.at(610)) == .watching)
        #expect(w.tick(now: Self.at(610.25)) == .asking(secondsLeft: 10))
        #expect(w.tick(now: Self.at(620)) == .asking(secondsLeft: 1))
        #expect(w.tick(now: Self.at(620.25)) == .expired)
    }

    /// `resume` does nothing when the clock is running (the app calls it for every measure).
    @Test func repeatedResumeKeepsQuietTime() {
        var w = Self.running()
        w.resume(now: Self.at(5))
        w.resume(now: Self.at(9))
        #expect(w.tick(now: Self.at(10)) == .asking(secondsLeft: 10))
    }

    /// Expired remains expired - even a later strike cannot bring back the lesson.
    @Test func expiredIsFinal() {
        var w = Self.running()
        _ = w.tick(now: Self.at(10))
        #expect(w.tick(now: Self.at(20)) == .expired)
        w.activity(now: Self.at(21))
        w.pause()
        w.resume(now: Self.at(22))
        #expect(w.tick(now: Self.at(22)) == .expired)
    }

    @Test func customDurations() {
        var w = IdleWatch(idleSeconds: 3, countdownSeconds: 2)
        w.resume(now: Self.at(0))
        #expect(w.tick(now: Self.at(3)) == .asking(secondsLeft: 2))
        #expect(w.tick(now: Self.at(4.5)) == .asking(secondsLeft: 1))
        #expect(w.tick(now: Self.at(5)) == .expired)
    }
}
