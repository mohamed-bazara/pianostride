import Foundation
import Learning
import MusicCore
import Recognition
import Testing
@testable import Practice

@MainActor
@Suite("Tempo Mode")
struct TempoModeTests {
    func config(_ score: Score = Scores.twoBars(), hands: HandSelection = .right, tempo: Double = 100) -> PracticeConfiguration {
        PracticeConfiguration(score: score, mode: .tempo, hands: hands, tempoPercent: tempo, countInBars: 1, level: 0)
    }

    /// Host time, the time at which the section of the last playback plays.
    func startHost(_ rig: Rig) throws -> Double { try #require(rig.output.lastStartHost) }

    /// Plays all expected notes of the session with optional shift.
    func playAll(_ rig: Rig, start s: Double, factor: Double = 1, shift: Double = 0, skip: Set<Int> = []) {
        for (i, n) in rig.session.timeline.notes.enumerated() where !skip.contains(i) {
            rig.play(n.midi, at: s + n.onsetSeconds / factor + shift, duration: 0.3)
        }
    }

    @Test func earlyLateMissedWrong() throws {
        let rig = try Rig(config())
        rig.session.start()
        let s = try startHost(rig)
        // Count-in: 1 measure 4/4 at 120 BPM = 2 s; plus lead-in and release latency.
        #expect(abs(s - (rig.clock.time + 2.0 + 0.2 + 0.012)) < 1e-9)
        rig.play(60, at: s)               // // C in time
        rig.play(62, at: s + 0.5 - 0.2)   // // D too early
        rig.play(64, at: s + 1.0 + 0.2)   // // E too late
        // F is missing
        rig.play(69, at: s + 2.0, confidence: 0.9) // A instead of G
        rig.play(67, at: s + 3.0)          // // Second G correct
        rig.advance(to: s + 2.6)
        #expect(rig.session.phase == .playing)
        let tl = rig.session.timeline.notes
        #expect(rig.session.noteFeedback[tl[1].eventID] == .early)
        #expect(rig.session.noteFeedback[tl[2].eventID] == .late)
        #expect(rig.session.highlights[tl[3].eventID] == .missed)
        #expect(rig.session.highlights[tl[0].eventID] == .correct)
        rig.advance(to: s + 6)

        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished: \(rig.session.phase)")
            return
        }
        let byMidiResult = attempt.outcomes.map { ($0.expectedMIDI ?? -1, $0.result) }
        #expect(byMidiResult.contains { $0 == (60, .hit) })
        #expect(byMidiResult.contains { $0 == (62, .early) })
        #expect(byMidiResult.contains { $0 == (64, .late) })
        #expect(byMidiResult.contains { $0 == (65, .missed) })
        #expect(attempt.expectedCount == 6)
        #expect(attempt.hitCount == 4)
        #expect(attempt.missedCount == 2)
        let wrong = try #require(attempt.outcomes.first { $0.result == .wrong })
        #expect(wrong.playedMIDI == 69)
        #expect(wrong.expectedMIDI == 67)
        #expect(wrong.measureIndex == 1)
        #expect(wrong.hand == .right)
        let early = try #require(attempt.outcomes.first { $0.result == .early })
        #expect(abs((early.deviation ?? 0) + 0.2) < 1e-6)
        #expect(attempt.tempoPercent == 100)
        #expect(attempt.measures == nil)
        // Result → stars/hints: weak run-through, 0 stars, 1–2 concrete hints.
        let summary = try #require(rig.session.lastSummary)
        #expect(summary.stars == 0)
        #expect(!summary.hints.isEmpty && summary.hints.count <= 2)
        #expect(summary.hints.allSatisfy { !$0.isPraise })
        #expect(rig.session.liveStats.wrong == 1)
        #expect(rig.session.progress.fraction == 1)
    }

    @Test func countInBlocksScoring() throws {
        let rig = try Rig(config())
        rig.session.start()
        let s = try startHost(rig)
        guard case .countIn = rig.session.phase else {
            Issue.record("no count-in: \(rig.session.phase)")
            return
        }
        // Nervous clicking in the count-in, clearly before the first note.
        rig.play(65, at: s - 1.4, confidence: 0.95)
        rig.play(71, at: s - 0.8, confidence: 0.95)
        rig.advance(to: s - 1.2)
        #expect(rig.session.phase == .countIn(beatsLeft: 3))
        playAll(rig, start: s)
        rig.advance(to: s + 0.1)
        #expect(rig.session.phase == .playing)
        rig.advance(to: s + 6)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.wrongCount == 0)
        #expect(attempt.onTimeCount == 6)
        // Clean at target pace: ★★★.
        #expect(rig.session.lastSummary?.stars == 3)
    }

    @Test func latencyCompensation() throws {
        // Recognition reports every sound 150 ms later than heard (e.g., Bluetooth-free, but slow interface):
        // with compensation, everything is in time, without anything being too late.
        for compensation in [0.15, 0.0] {
            var c = config()
            c.latencyCompensation = compensation
            let rig = try Rig(c)
            rig.session.start()
            let s = try startHost(rig)
            playAll(rig, start: s, shift: 0.15)
            rig.advance(to: s + 6)
            guard case .finished(let attempt) = rig.session.phase else {
                Issue.record("not finished")
                return
            }
            if compensation > 0 {
                #expect(attempt.onTimeCount == 6)
                for o in attempt.outcomes { #expect(abs(o.deviation ?? 1) < 1e-6) }
            } else {
                #expect(attempt.lateCount == 6)
            }
        }
    }

    @Test func loopMitAutoTempo() throws {
        var c = config(Scores.twoBars(leftHand: false), tempo: 80)
        c.repetitions = .count(3)
        c.autoTempo = true
        c.targetTempoPercent = 100
        let rig = try Rig(c)
        var reported: [Int] = []
        rig.session.onPassCompleted = { reported.append($0.index) }
        rig.session.start()
        for pass in 0..<3 {
            let pb = try #require(rig.output.playbacks.last)
            let s = pb.at + rig.output.outputLatency
            if pass != 1 { playAll(rig, start: s, factor: pb.factor) }
            rig.advance(until: { rig.session.passSummaries.count > pass }, limit: 30)
        }
        let summaries = rig.session.passSummaries
        #expect(summaries.count == 3)
        #expect(reported == [0, 1, 2])
        #expect(summaries.map(\.attempt.tempoPercent) == [80, 85, 80])
        #expect(summaries.map(\.nextTempoPercent) == [85, 80, 85])
        #expect(rig.output.playbacks.map(\.factor) == [0.8, 0.85, 0.8])
        #expect(summaries[1].attempt.hitCount == 0)
        #expect(summaries[1].hints.first?.rule == .nothingHeard)
        // At 80% of the target tempo: clean = ★★ (★★★ only at the target tempo).
        #expect(summaries[0].stars == 2)
        guard case .finished = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(rig.session.tempoPercent == 80)
    }

    /// ★★ “at the prescribed start pace” depends on the prescribed value, not on the session
    /// pace. Anyone who reduces the step from “75 → 100” to 30% does not receive a ★★ for this.
    @Test func loweredTempoGivesNoStartTempoStarPair() throws {
        for (tempo, expected) in [(75.0, 2), (30.0, 1)] {
            var c = config(Scores.twoBars(leftHand: false), tempo: tempo)
            c.targetTempoPercent = 100
            c.prescribedStartTempoPercent = 75
            let rig = try Rig(c)
            rig.session.start()
            let pb = try #require(rig.output.playbacks.last)
            playAll(rig, start: pb.at + rig.output.outputLatency, factor: pb.factor)
            rig.advance(until: { rig.session.passSummaries.count > 0 }, limit: 30)
            let summary = try #require(rig.session.passSummaries.first)
            #expect(summary.attempt.startTempoPercent == 75)
            #expect(summary.attempt.wrongCount == 0)
            #expect(summary.stars == expected, "Tempo \(tempo) %")
        }
    }

    @Test func autoTempoRules() {
        let rule = AutoTempoRule()
        func attempt(acc: Double, timing: Double = 1) -> AttemptResult {
            let n = 20
            let hits = Int((acc * Double(n)).rounded())
            let onTime = Int((timing * Double(hits)).rounded())
            let outcomes = (0..<n).map { i -> NoteOutcome in
                NoteOutcome(expectedMIDI: 60, playedMIDI: 60, result: i < onTime ? .hit : (i < hits ? .late : .missed))
            }
            return AttemptResult(mode: .tempo, outcomes: outcomes, startedAt: Date(), duration: 10)
        }
        #expect(rule.nextTempo(after: attempt(acc: 1), current: 60, target: 100) == 65)
        #expect(rule.nextTempo(after: attempt(acc: 1), current: 98, target: 100) == 100)
        #expect(rule.nextTempo(after: attempt(acc: 1), current: 110, target: 100) == 110) // // Do not jump back
        #expect(rule.nextTempo(after: attempt(acc: 1, timing: 0.5), current: 60, target: 100) == 60)
        #expect(rule.nextTempo(after: attempt(acc: 0.85), current: 60, target: 100) == 60)
        #expect(rule.nextTempo(after: attempt(acc: 0.5), current: 60, target: 100) == 55)
        #expect(rule.nextTempo(after: attempt(acc: 0.5), current: 27, target: 100) == 25)
        #expect(rule.nextTempo(after: attempt(acc: 1), current: 120, target: 140) == 125)
    }

    @Test func ownSoundOfTheOtherHandIsNoMistake() throws {
        var c = config()
        c.playOtherHand = true
        let rig = try Rig(c)
        rig.session.start()
        let pb = try #require(rig.output.playbacks.last)
        let s = pb.at + rig.output.outputLatency
        let leftNotes = pb.events.filter { $0.midi != nil }
        #expect(leftNotes.compactMap(\.midi).sorted() == [43, 48])
        for e in leftNotes {
            if case .note(_, let velocity, _) = e.kind { #expect(velocity < 70) } // // Quieter than mf (80 × 0.75)
        }
        rig.echoAppNotes(of: pb)
        // Overtone of the app's bass G2 (octave G3), which the player is not supposed to play right now.
        rig.play(55, at: s + 2.03, confidence: 0.95)
        playAll(rig, start: s)
        rig.advance(to: s + 6)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.wrongCount == 0)
        #expect(attempt.hitCount == 6)
        #expect(attempt.hands == .right)
    }

    @Test func withoutMaskTheNotesWouldBeMistakes() throws {
        // Counterexample: the same bass notes, but not played by the app ⇒ wrong notes.
        let rig = try Rig(config())
        rig.session.start()
        let s = try startHost(rig)
        rig.play(48, at: s + 0.01, confidence: 0.95)
        rig.play(43, at: s + 2.01, confidence: 0.95)
        playAll(rig, start: s)
        rig.advance(to: s + 6)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.wrongCount == 2)
    }

    @Test func tempoChangeWhilePlaying() throws {
        let rig = try Rig(config(Scores.twoBars(leftHand: false)))
        rig.session.start()
        let s = try startHost(rig)
        rig.play(60, at: s)
        rig.play(62, at: s + 0.5)
        rig.play(64, at: s + 1.0)
        rig.advance(to: s + 1.1)
        let change = rig.clock.time
        rig.session.setTempoPercent(50)
        #expect(rig.output.tempoChanges == [0.5])
        // From the current position (1.1 s per piece), the time runs half as fast.
        for (piece, midi) in [(1.5, 65), (2.0, 67), (3.0, 67)] {
            rig.play(midi, at: change + (piece - 1.1) / 0.5)
        }
        rig.advance(to: change + 7)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.onTimeCount == 6)
        #expect(attempt.tempoPercent == 50) // // For stars, the slowest speed counts
    }

    @Test func pauseAndResumeKeepsEarlierMeasures() throws {
        let rig = try Rig(config(Scores.twoBars(leftHand: false)))
        rig.session.start()
        let s = try startHost(rig)
        playAll(rig, start: s, skip: [4, 5])
        rig.advance(to: s + 2.3)
        rig.session.pause()
        #expect(rig.session.phase == .paused)
        let stops = rig.output.stopCount
        #expect(stops >= 1)
        rig.advance(by: 1)
        rig.session.resume()
        let pb = try #require(rig.output.playbacks.last)
        #expect(pb.from == 2.0) // // Measure 2 (Index 1) starts at 2 s
        let s2 = pb.at + rig.output.outputLatency
        rig.play(67, at: s2)
        rig.play(67, at: s2 + 1.0)
        rig.advance(to: s2 + 4)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished: \(rig.session.phase)")
            return
        }
        #expect(attempt.expectedCount == 6)
        #expect(attempt.onTimeCount == 6)
    }

    @Test func runThroughAlwaysPlaysTheWholePiece() throws {
        var c = PracticeConfiguration(score: Scores.twoBars(), mode: .runThrough, hands: .both, measures: 1...1,
                                      repetitions: .endless, autoTempo: true)
        c.countInBars = 0
        let rig = try Rig(c)
        #expect(rig.session.sectionMeasures == 0...1)
        #expect(c.effectiveRepetitions == .count(1))
        #expect(c.effectiveAutoTempo == false)
        rig.session.start()
        #expect(rig.session.phase == .playing)
        rig.advance(to: rig.clock.time + 7)
        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("not finished")
            return
        }
        #expect(attempt.mode == .runThrough)
        #expect(attempt.missedCount == 8)
        #expect(rig.session.passSummaries.count == 1)
    }

    @Test func stopDiscardsTheRun() throws {
        let rig = try Rig(config())
        rig.session.start()
        rig.advance(by: 3)
        rig.session.stop()
        #expect(rig.session.phase == .ready)
        #expect(rig.session.passSummaries.isEmpty)
        #expect(rig.input.isStarted == false)
        rig.session.start()
        #expect(rig.input.isStarted)
    }
}
