import Foundation
import Testing
@testable import Learning
import MusicCore

/// Procedure of the hearing training (earlier versions: nothing happened after the first answer).
@Suite("Ear Training: flow")
struct EarSessionFlowTests {
    private func note(_ target: Int, kind: EarTaskKind = .echoNoteWithReference) -> EarTask {
        EarTask(kind: kind, level: 1, playback: [[60], [target]], reference: kind == .echoNoteWithReference ? 60 : nil,
                expected: [target], choices: [], correctChoice: nil, rangeHint: nil, prompt: "")
    }

    private var intervalTask: EarTask {
        EarTask(kind: .interval, level: 1, playback: [[60], [67]], reference: 60, expected: [67],
                choices: ["Major Second", "Major Third", "Perfect Fifth", "Octave"], correctChoice: 2, rangeHint: nil, prompt: "")
    }

    /// Plays before and waits for the end - like the game after `duration` seconds.
    private func listen(_ flow: inout EarSessionFlow, _ id: Int?) {
        guard let id else { Issue.record("no playback"); return }
        #expect(flow.phase == .listening)
        flow.playbackFinished(id)
        #expect(flow.phase == .answering)
    }

    @Test func wrongAnswerThenNextAcceptsAnswersAgain() {
        var flow = EarSessionFlow(tasks: [note(64), note(62), note(65)])
        listen(&flow, flow.start())
        // First task wrong (played along with Middle C).
        let r = flow.answer(played: [60])
        #expect(r?.correct == false && r?.counted == true)
        #expect(r?.mistake == .playedReference(60))
        #expect(flow.phase == .resolved)
        // Listen again after the dissolution, the solution stays in place...
        let replayID = flow.replay()
        #expect(replayID != nil && flow.phase == .resolved)
        // ... and "Continue" is waiting for an answer again afterwards (the error from earlier versions).
        let nextID = flow.next()
        #expect(flow.index == 1)
        #expect(flow.resolution == nil)
        flow.playbackFinished(replayID ?? 0)  // // late end of the old demo: no effect
        #expect(flow.phase == .listening)
        listen(&flow, nextID)
        #expect(flow.answer(played: [62])?.correct == true)
        #expect(flow.results == [false, true])
        #expect(flow.points == 100)
    }

    @Test func retryIsPracticeOnly() {
        var flow = EarSessionFlow(tasks: [note(64), note(62)])
        listen(&flow, flow.start())
        flow.answer(played: [65])
        #expect(flow.availableActions == [.replay, .retry, .next])
        listen(&flow, flow.retry())
        #expect(flow.isRetry && flow.index == 0)
        let again = flow.answer(played: [64])
        #expect(again?.correct == true && again?.counted == false && again?.points == 0)
        // The first attempt remains evaluated.
        #expect(flow.results == [false] && flow.points == 0)
        #expect(flow.availableActions == [.replay, .next])
        #expect(flow.retry() == nil)
        listen(&flow, flow.next())
        #expect(!flow.isRetry)
    }

    @Test func revealAlwaysLeadsOn() {
        var flow = EarSessionFlow(tasks: [note(64)])
        flow.start()
        // There is also a way on after listening (e.g., when the recognition doesn't hear anything).
        #expect(flow.availableActions.contains(.reveal))
        flow.reveal()
        #expect(flow.phase == .resolved && flow.resolution?.revealed == true && flow.resolution?.mistake == .noAnswer)
        #expect(flow.results == [false])
        #expect(flow.next() == nil)
        #expect(flow.phase == .finished)
        #expect(flow.availableActions == [.start])
    }

    @Test func choiceWorksWhileListeningAndKeysOnlyWhenAnswering() {
        var flow = EarSessionFlow(tasks: [intervalTask])
        flow.start()
        #expect(flow.answer(played: [67]) == nil)  // // Keys count only after previewing
        let r = flow.answer(played: [], choice: 1)
        #expect(r?.correct == false && r?.mistake == .choice(1))
        #expect(flow.phase == .resolved)
    }

    @Test func answeringReplayMutesUntilPlaybackEnds() {
        var flow = EarSessionFlow(tasks: [note(64)])
        listen(&flow, flow.start())
        let id = flow.replay()
        #expect(flow.phase == .listening)
        #expect(flow.answer(played: [64]) == nil)
        listen(&flow, id)
    }

    /// No state without an exit: Random consequences of actions never end up in a phase without a possible
    /// action, and every round can be completed.
    @Test func noDeadEnds() {
        var rng = SeededRandom(seed: 42)
        for round in 0..<200 {
            var flow = EarSessionFlow(tasks: [note(64), intervalTask, note(67), note(62, kind: .noteWithoutReference)])
            var pendingID = flow.start()
            for _ in 0..<60 {
                #expect(!flow.availableActions.isEmpty, "Round \(round)")
                if flow.phase == .finished { break }
                switch rng.nextInt(in: 0...6) {
                case 0: if let id = pendingID { flow.playbackFinished(id) }
                case 1: pendingID = flow.replay() ?? pendingID
                case 2: flow.answer(played: [rng.nextInt(in: 60...67)])
                case 3: flow.answer(played: [], choice: rng.nextInt(in: 0...3))
                case 4: pendingID = flow.retry() ?? pendingID
                case 5: flow.reveal()
                default: pendingID = flow.next() ?? pendingID
                }
            }
            // You can get to the end with "show solution" + "Next" from any reached state.
            var guardSteps = 0
            while flow.phase != .finished && guardSteps < 20 {
                if flow.phase == .listening || flow.phase == .answering { flow.reveal() }
                flow.next()
                guardSteps += 1
            }
            #expect(flow.phase == .finished)
            #expect(flow.results.count == flow.tasks.count)
        }
    }

    @Test func mistakesExplainWhatWentWrong() {
        let e = EarTrainingEvaluator()
        #expect(e.mistake(note(64), played: [64]) == nil)
        #expect(e.mistake(note(64), played: [60]) == .playedReference(60))
        #expect(e.mistake(note(64), played: [52]) == .wrongOctave(played: 52, octaves: -1))
        #expect(e.mistake(note(64), played: [62]) == .missed(played: 62, halfSteps: 2))
        #expect(e.mistake(note(64), played: [67]) == .missed(played: 67, halfSteps: -3))
        #expect(e.mistake(note(64), played: []) == .noAnswer)
        let hl = EarTask(kind: .higherLower, level: 1, playback: [[65], [58]], reference: nil, expected: [65],
                         choices: [], correctChoice: nil, rangeHint: nil, prompt: "")
        #expect(e.mistake(hl, played: [58]) == .playedLowerTone(58))
        #expect(e.mistake(intervalTask, played: [60]) == .playedReference(60))
        #expect(e.mistake(intervalTask, played: [], choice: 2) == nil)
        let melody = EarTask(kind: .echoMelody, level: 2, playback: [[60], [62], [64]], reference: nil, expected: [60, 62, 64],
                             choices: [], correctChoice: nil, rangeHint: nil, prompt: "")
        #expect(e.mistake(melody, played: [60, 62, 65]) == .melodyNote(position: 2, played: 65, expected: 64))
        #expect(e.mistake(melody, played: [60, 62]) == .melodyLength(played: 2))
        let chord = EarTask(kind: .majorMinor, level: 1, playback: [[57, 60, 64]], reference: nil, expected: [57, 60, 64],
                            choices: ["major", "minor"], correctChoice: 1, rangeHint: nil, prompt: "")
        #expect(e.mistake(chord, played: [57, 61, 64]) == .chord(played: [57, 61, 64]))
    }

    @Test func promptsSayWhichToneToPlay() {
        for kind in EarTaskKind.allCases {
            var gen = EarTrainingGenerator(kind: kind, level: 1, seed: 9)
            let t = gen.next()
            #expect(t.prompt.hasPrefix("The app"), "\(kind)")
            #expect(kind.instruction.hasPrefix("The app"))
            #expect(!kind.answerCue.isEmpty)
        }
        var ref = EarTrainingGenerator(kind: .echoNoteWithReference, level: 1, seed: 1)
        let prompt = ref.next().prompt
        #expect(prompt.contains("middle C") && prompt.contains("only the second note"))
    }
}
