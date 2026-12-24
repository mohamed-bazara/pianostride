import Foundation
import Learning
import MusicCore
import Recognition
import Testing
@testable import Practice

/// Death Mode: A wrong key sends the passage back to the beginning of the section immediately.
@MainActor
@Suite("Death Mode")
struct DeathModeTests {
    func waitConfig(_ score: Score, death: Bool = true) -> PracticeConfiguration {
        var c = PracticeConfiguration(score: score, mode: .wait, hands: .right, level: 0)
        c.restartOnMistake = death
        return c
    }

    func tempoConfig(_ score: Score = Scores.twoBars(), measures: ClosedRange<Int>? = nil) -> PracticeConfiguration {
        var c = PracticeConfiguration(score: score, mode: .tempo, hands: .right, measures: measures,
                                      countInBars: 1, level: 0)
        c.restartOnMistake = true
        return c
    }

    func startHost(_ rig: Rig) throws -> Double { try #require(rig.output.lastStartHost) }

    @Test func waitModeWrongKeyStartsOver() throws {
        let rig = try Rig(waitConfig(Scores.melody([60, 62, 64, 65])))
        var reported: [Int] = []
        rig.session.onMistakeRestart = { reported.append($0) }
        rig.session.start()
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.3)
        rig.play(62, at: t0 + 0.9)
        rig.advance(to: t0 + 1.4)
        #expect(rig.session.currentStepIndex == 2)
        rig.play(66, at: t0 + 1.5) // F♯ instead of E
        rig.advance(to: t0 + 1.8)
        #expect(rig.session.progress.done == 0)
        #expect(rig.session.currentStepIndex == rig.session.timeline.steps[0].id)
        #expect(rig.session.expectedKeys == [60])
        #expect(rig.session.mistakeRestarts == 1)
        #expect(reported == [1])
        #expect(rig.session.passSummaries.isEmpty)
        #expect(rig.session.wrongKeys == [66]) // stays visible in red for a moment
        #expect(rig.session.phase == .waitingForStep)
    }

    /// wrong keys and correct last note in the same event package - the passage must not be
    /// completed and saved, but starts over.
    @Test func wrongKeyInTheLastStepDoesNotSave() throws {
        let rig = try Rig(waitConfig(Scores.melody([60, 62, 64])))
        rig.session.start()
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.3)
        rig.play(62, at: t0 + 0.9)
        rig.advance(to: t0 + 1.4)
        #expect(rig.session.currentStepIndex == 2)
        // The recognition provides block-by-block: F♯ (wrong) and E (correct, last step) arrive in the same
        // package – so late that the comparison in the same tick also decides “correct.”
        rig.arrivalDelay = 0.35
        rig.play(66, at: t0 + 1.50, duration: 0.05)
        rig.arrivalDelay = 0.25
        rig.play(64, at: t0 + 1.60, duration: 0.6)
        rig.advance(to: t0 + 2.2)
        #expect(rig.session.mistakeRestarts == 1)
        #expect(rig.session.passSummaries.isEmpty)
        #expect(rig.session.phase == .waitingForStep)
        #expect(rig.session.expectedKeys == [60])
    }

    @Test func withoutDeathModeTheStepStays() throws {
        let rig = try Rig(waitConfig(Scores.melody([60, 62, 64, 65]), death: false))
        rig.session.start()
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.3)
        rig.play(62, at: t0 + 0.9)
        rig.advance(to: t0 + 1.4)
        rig.play(66, at: t0 + 1.5)
        rig.advance(to: t0 + 1.8)
        #expect(rig.session.currentStepIndex == 2)
        #expect(rig.session.progress.done == 2)
        #expect(rig.session.mistakeRestarts == 0)
        #expect(rig.session.wrongKeys == [66])
    }

    @Test func tempoModeWrongKeyStartsOverWithCountIn() throws {
        let rig = try Rig(tempoConfig())
        rig.session.start()
        let s = try startHost(rig)
        let notes = rig.session.timeline.notes
        for n in notes.prefix(4) { rig.play(n.midi, at: s + n.onsetSeconds) }
        rig.play(69, at: s + 2.0, confidence: 0.9) // // A instead of G in measure 2
        rig.advance(to: s + 2.4)
        #expect(rig.session.mistakeRestarts == 1)
        #expect(rig.output.playbacks.count == 2)
        #expect(rig.output.playbacks.last?.from == 0)
        guard case .countIn = rig.session.phase else {
            Issue.record("no count-in after restart: \(rig.session.phase)")
            return
        }
        #expect(rig.session.currentPosition.measureIndex == 0)
        #expect(rig.session.passSummaries.isEmpty)
        #expect(rig.session.wrongKeys == [69])
    }

    @Test func loopRestartsAtTheLoopStart() throws {
        let score = Scores.melody(Array(repeating: [60, 62, 64, 65], count: 4).flatMap { $0 })
        #expect(score.measures.count == 4)
        let rig = try Rig(tempoConfig(score, measures: 2...3))
        rig.session.start()
        let s = try startHost(rig)
        let notes = rig.session.timeline.notes
        let from = try #require(rig.output.playbacks.last?.from)
        #expect(abs(from - 4.0) < 1e-9) // // Measure 3 at 120 BPM
        for n in notes.prefix(4) { rig.play(n.midi, at: s + n.onsetSeconds - from) }
        rig.play(71, at: s + 2.0, confidence: 0.9) // // Wrong in measure 4
        rig.advance(to: s + 2.4)
        #expect(rig.session.mistakeRestarts == 1)
        #expect(rig.output.playbacks.count == 2)
        #expect(abs((rig.output.playbacks.last?.from ?? 0) - 4.0) < 1e-9)
        #expect(rig.session.currentPosition.measureIndex == 2)
    }

    @Test func duplicateReportTriggersNoSecondRestart() throws {
        let rig = try Rig(waitConfig(Scores.melody([60, 62, 64, 65])))
        rig.session.start()
        let t0 = rig.clock.time
        rig.play(60, at: t0 + 0.3)
        rig.advance(to: t0 + 0.8)
        rig.play(66, at: t0 + 1.0)
        rig.play(66, at: t0 + 1.12) // // Late/double reporting of the same strike
        rig.advance(to: t0 + 1.8)
        #expect(rig.session.mistakeRestarts == 1)
        #expect(rig.session.currentStepIndex == rig.session.timeline.steps[0].id)
        // After that, it goes on normally.
        rig.play(60, at: t0 + 2.0)
        rig.advance(to: t0 + 2.5)
        #expect(rig.session.progress.done == 1)
        #expect(rig.session.mistakeRestarts == 1)
    }

    @Test func ownSoundOfTheOtherHandTriggersNothing() throws {
        var c = tempoConfig()
        c.playOtherHand = true
        let rig = try Rig(c)
        rig.session.start()
        let pb = try #require(rig.output.playbacks.last)
        let s = pb.at + rig.output.outputLatency
        rig.echoAppNotes(of: pb)
        for n in rig.session.timeline.notes { rig.play(n.midi, at: s + n.onsetSeconds) }
        rig.advance(to: s + 6)
        #expect(rig.session.mistakeRestarts == 0)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished: \(rig.session.phase)")
            return
        }
        #expect(attempt.wrongCount == 0)
        #expect(attempt.hitCount == 6)
    }

    /// The model adds the sub-octave to the app tone (other hand). This uncertain message is
    /// not a wrong key from the user and should not trigger a restart.
    @Test func inventedSuboctaveOfTheOtherHandTriggersNothing() throws {
        var c = tempoConfig()
        c.playOtherHand = true
        let rig = try Rig(c)
        rig.session.start()
        let pb = try #require(rig.output.playbacks.last)
        let s = pb.at + rig.output.outputLatency
        let app = rig.output.noteHostTimes(of: pb)
        #expect(!app.isEmpty)
        for n in app { // // C3 → C2, G2 → G1: an octave below the app-tone, reported uncertainly
            rig.play(n.midi - 12, at: n.host + 0.02, duration: min(n.duration, 1.0), confidence: 0.8)
        }
        for n in rig.session.timeline.notes { rig.play(n.midi, at: s + n.onsetSeconds) }
        rig.advance(to: s + 6)
        #expect(rig.session.mistakeRestarts == 0)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished: \(rig.session.phase)")
            return
        }
        #expect(attempt.wrongCount == 0)
        #expect(attempt.hitCount == 6)
    }

    /// A *safe* message an octave below the app tone remains a real wrong keys.
    @Test func confidentSuboctaveIsStillAMistake() throws {
        var c = tempoConfig()
        c.playOtherHand = true
        let rig = try Rig(c)
        rig.session.start()
        let pb = try #require(rig.output.playbacks.last)
        let s = pb.at + rig.output.outputLatency
        let first = try #require(rig.output.noteHostTimes(of: pb).first)
        rig.play(first.midi - 12, at: first.host + 0.3, confidence: 0.95)
        rig.advance(to: s + 1.0)
        #expect(rig.session.mistakeRestarts == 1)
    }

    @Test func cleanRunEndsNormally() throws {
        let rig = try Rig(tempoConfig())
        rig.session.start()
        let s = try startHost(rig)
        for n in rig.session.timeline.notes { rig.play(n.midi, at: s + n.onsetSeconds) }
        rig.advance(to: s + 6)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished: \(rig.session.phase)")
            return
        }
        #expect(rig.session.mistakeRestarts == 0)
        #expect(rig.session.passSummaries.count == 1)
        #expect(attempt.onTimeCount == 6)
        #expect(rig.session.lastSummary?.stars == 3)
        #expect(rig.output.playbacks.count == 1)
    }

    @Test func wrongKeyDuringCountInTriggersNothing() throws {
        let rig = try Rig(tempoConfig())
        rig.session.start()
        let s = try startHost(rig)
        rig.play(65, at: s - 1.4, confidence: 0.95)
        rig.play(71, at: s - 0.8, confidence: 0.95)
        rig.advance(to: s - 0.2)
        #expect(rig.session.mistakeRestarts == 0)
        #expect(rig.output.playbacks.count == 1)
        guard case .countIn = rig.session.phase else {
            Issue.record("no count-in: \(rig.session.phase)")
            return
        }
        for n in rig.session.timeline.notes { rig.play(n.midi, at: s + n.onsetSeconds) }
        rig.advance(to: s + 6)
        guard case .finished = rig.session.phase else {
            Issue.record("not finished: \(rig.session.phase)")
            return
        }
        #expect(rig.session.mistakeRestarts == 0)
    }
}
