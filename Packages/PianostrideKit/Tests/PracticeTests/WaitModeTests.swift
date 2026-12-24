import Foundation
import Learning
import MusicCore
import Recognition
import Testing
@testable import Practice

@MainActor
@Suite("Wait Mode")
struct WaitModeTests {
    func config(_ score: Score, level: Int = 0) -> PracticeConfiguration {
        var c = PracticeConfiguration(score: score, mode: .wait, hands: .right, level: level)
        c.evaluateDuration = true
        return c
    }

    @Test func rightNotesAdvanceAndCountTheFirstAttempt() throws {
        let rig = try Rig(config(Scores.melody([60, 62, 64])))
        rig.session.start()
        #expect(rig.session.phase == .waitingForStep)
        #expect(rig.session.expectedKeys == [60])
        #expect(rig.session.currentStepIndex == 0)
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.5, duration: 0.45)
        rig.advance(to: t0 + 1.0)
        #expect(rig.session.currentStepIndex == 1)
        #expect(rig.session.expectedKeys == [62])
        rig.play(62, at: t0 + 1.2, duration: 0.45)
        rig.play(64, at: t0 + 1.9, duration: 0.45)
        rig.advance(to: t0 + 3)

        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("Session not finished: \(rig.session.phase)")
            return
        }
        #expect(attempt.mode == .wait)
        #expect(attempt.steps == 3)
        #expect(attempt.firstTryCorrect == 3)
        #expect(attempt.hitCount == 3)
        #expect(attempt.wrongCount == 0)
        #expect(rig.session.lastSummary?.stars == 3) // // Wait mode: error-free ★★★ (only tones rated)
        #expect(attempt.startTempoPercent == nil) // // nothing predetermined → no acceleration rate relief
        #expect(rig.session.liveStats.firstTryCorrect == 3)
        // Duration: held at 0.45 s while noted at 0.5 s (quarter note at 120 BPM) ⇒ ≈ 0.9.
        let ratios = attempt.outcomes.compactMap(\.durationRatio)
        #expect(ratios.count >= 2)
        for r in ratios { #expect(abs(r - 0.9) < 0.05) }
        #expect(rig.input.isStarted == false)
    }

    @Test func wrongNoteIsMarkedAndHolds() throws {
        let rig = try Rig(config(Scores.melody([60, 62, 64])))
        rig.session.start()
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.3)
        rig.advance(to: t0 + 0.8)
        rig.play(65, at: t0 + 1.0) // F instead of D
        rig.advance(to: t0 + 1.4)
        #expect(rig.session.wrongKeys == [65])
        #expect(rig.session.currentStepIndex == 1)
        let dEvent = rig.session.timeline.steps[1].notes[0].eventID
        #expect(rig.session.highlights[dEvent] == .wrong)
        rig.advance(to: t0 + 2.5)
        #expect(rig.session.wrongKeys.isEmpty) // // Only briefly visible
        rig.play(62, at: t0 + 2.6)
        rig.play(64, at: t0 + 3.2)
        rig.advance(to: t0 + 4)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.steps == 3)
        #expect(attempt.firstTryCorrect == 2)
        let wrong = attempt.outcomes.filter { $0.result == .wrong }
        #expect(wrong.count == 1)
        #expect(wrong.first?.expectedMIDI == 62)
        #expect(wrong.first?.playedMIDI == 65)
        #expect(wrong.first?.measureIndex == 0)
        // The botched step counts as "not on the first try".
        #expect(attempt.outcomes.first { $0.expectedMIDI == 62 && $0.result != .wrong }?.result == .missed)
        let firstEvent = rig.session.timeline.steps[0].notes[0].eventID
        #expect(rig.session.highlights[firstEvent] == .correct)
    }

    @Test func incompleteChordShowsMissingNotes() throws {
        let rig = try Rig(config(Scores.chordThenNotes()))
        rig.session.start()
        let t0 = rig.clock.time
        #expect(rig.session.expectedKeys == [60, 64, 67])
        rig.chord([60, 64], at: t0 + 0.3)
        rig.advance(to: t0 + 1.3)
        #expect(rig.session.missingKeys == [67])
        #expect(rig.session.currentStepIndex == 0)
        rig.chord([60, 64, 67], at: t0 + 1.5)
        rig.advance(to: t0 + 2.0)
        #expect(rig.session.currentStepIndex == 1)
        #expect(rig.session.missingKeys.isEmpty)
        rig.play(62, at: t0 + 2.2)
        rig.play(64, at: t0 + 2.8)
        rig.advance(to: t0 + 3.5)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.steps == 3)
        #expect(attempt.firstTryCorrect == 2)
        // C and E were correct on the first try, only G was missing.
        let chordOutcomes = attempt.outcomes.filter { $0.measureIndex == 0 && [60, 64, 67].contains($0.expectedMIDI ?? 0) }
        #expect(chordOutcomes.first { $0.expectedMIDI == 67 }?.result == .missed)
        #expect(chordOutcomes.first { $0.expectedMIDI == 60 }?.result == .hit)
    }

    @Test func slightlyArpeggiatedChordCounts() throws {
        let rig = try Rig(config(Scores.chordThenNotes()))
        rig.session.start()
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.4)
        rig.play(64, at: t0 + 0.55)
        rig.play(67, at: t0 + 0.7)
        rig.advance(to: t0 + 1.3)
        #expect(rig.session.currentStepIndex == 1)
        #expect(rig.session.liveStats.firstTryCorrect == 1)
        let spread = try #require(rig.session.liveStats.lastChordSpread)
        #expect(abs(spread - 0.3) < 0.01)
    }

    @Test func tooStronglyArpeggiatedIsIncomplete() throws {
        let rig = try Rig(config(Scores.chordThenNotes(), level: 6)) // // from stage 6 only 250 ms spread
        rig.session.start()
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.4)
        rig.play(64, at: t0 + 0.6)
        rig.play(67, at: t0 + 0.8)
        rig.advance(to: t0 + 1.5)
        #expect(rig.session.liveStats.firstTryCorrect == 0)
        #expect(rig.session.liveStats.missed > 0)
    }

    @Test func fastSequenceInTheSamePacket() throws {
        // Two steps are received in a recognition package: the second tone cannot be counted as an error for
        // the first step.
        let rig = try Rig(config(Scores.melody([60, 62, 64])))
        rig.session.start()
        let t0 = rig.clock.time
        rig.arrivalDelay = 0.4
        rig.play(60, at: t0 + 0.5)
        rig.play(62, at: t0 + 0.65)
        rig.play(64, at: t0 + 0.8)
        rig.advance(to: t0 + 2)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished: \(rig.session.phase)")
            return
        }
        #expect(attempt.firstTryCorrect == 3)
        #expect(attempt.wrongCount == 0)
    }

    @Test func hesitatingShowsHelpOncePerStep() throws {
        var c = config(Scores.melody([60, 62]))
        c.helpLevel = .c
        let rig = try Rig(c)
        var signals = 0
        rig.session.onHelpSuggested = { _ in signals += 1 }
        rig.session.start()
        let t0 = rig.clock.time
        rig.advance(to: t0 + 2.5)
        #expect(rig.session.helpSuggested == false)
        rig.advance(to: t0 + 3.2)
        #expect(rig.session.helpSuggested)
        #expect(rig.session.effectiveHelpLevel == .b)
        rig.advance(to: t0 + 8)
        #expect(signals == 1)
        rig.play(60, at: t0 + 8.1)
        rig.advance(to: t0 + 8.6)
        #expect(rig.session.helpSuggested == false)
        #expect(rig.session.effectiveHelpLevel == .c)
    }

    @Test func demoIgnoresInput() throws {
        let rig = try Rig(config(Scores.melody([60, 62])))
        rig.session.start()
        let t0 = rig.clock.time
        rig.session.demonstrate()
        #expect(rig.session.phase == .demonstrating)
        let demo = try #require(rig.output.playbacks.last)
        #expect(demo.events.compactMap(\.midi) == [60])
        // The microphone hears the preview - this cannot be counted as a game.
        rig.echoAppNotes(of: demo)
        rig.play(65, at: t0 + 0.2, confidence: 0.95)
        rig.advance(to: t0 + 2)
        #expect(rig.session.phase == .waitingForStep)
        #expect(rig.session.currentStepIndex == 0)
        #expect(rig.session.liveStats.wrong == 0)
        rig.play(60, at: t0 + 2.2)
        rig.advance(to: t0 + 2.8)
        #expect(rig.session.currentStepIndex == 1)
    }

    @Test func pauseUndSprungZuTakt() throws {
        let rig = try Rig(config(Scores.twoBars(leftHand: false)))
        rig.session.start()
        let t0 = rig.clock.time
        rig.session.pause()
        #expect(rig.session.phase == .paused)
        rig.play(60, at: t0 + 0.3) // // Played during the break: does not count
        rig.advance(to: t0 + 1)
        #expect(rig.session.currentStepIndex == 0)
        rig.session.resume()
        #expect(rig.session.phase == .waitingForStep)
        rig.session.jumpToMeasure(1)
        #expect(rig.session.currentPosition.measureIndex == 1)
        #expect(rig.session.expectedKeys == [67])
        rig.play(67, at: t0 + 1.2)
        rig.play(67, at: t0 + 1.8)
        rig.advance(to: t0 + 2.5)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.measures == 1...1)
        #expect(attempt.steps == 2)
        #expect(attempt.firstTryCorrect == 2)
    }

    @Test func emptySelectionIsAnError() {
        let score = Scores.twoBars(leftHand: false)
        #expect(throws: PracticeError.nothingToPlay(.left)) {
            _ = try PracticeConfiguration(score: score, mode: .wait, hands: .left).validate()
        }
        let empty = Score(title: "empty", measures: [], staves: [], tempos: [])
        #expect(throws: PracticeError.emptyScore) {
            try PracticeConfiguration(score: empty, mode: .tempo).validate()
        }
        #expect(throws: PracticeError.invalidMeasureRange(3...5, measureCount: 2)) {
            try PracticeConfiguration(score: score, mode: .tempo, measures: 3...5).validate()
        }
        #expect(throws: PracticeError.guidedNeedsPlan) {
            try PracticeConfiguration(score: score, mode: .guided).validate()
        }
        #expect(PracticeError.emptyScore.errorDescription?.contains("no measures") == true)
    }
}
