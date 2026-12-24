import Foundation
import Learning
import MusicCore
import Testing
@testable import Practice

@Suite("Sections and guided practice")
struct SectionPlannerTests {
    /// Build a score from measures with (MIDI or nil = pause, duration in quarters) for the RH, optionally
    /// with a whole note C3 per measure in the LH.
    func score(_ bars: [[(Int?, Int)]], pickup: [(Int?, Int)] = [], leftHand: Bool = false,
               time: TimeSignature = .common) -> Score {
        var notes: [BuilderNote] = []
        var t = Fraction.zero
        for (midi, q) in pickup {
            if let midi { notes.append(BuilderNote(midi: midi, onset: t, duration: Fraction(q, 4), staff: 0)) }
            t += Fraction(q, 4)
        }
        let pickupLength = t
        for bar in bars {
            let barStart = t
            for (midi, q) in bar {
                if let midi { notes.append(BuilderNote(midi: midi, onset: t, duration: Fraction(q, 4), staff: 0)) }
                t += Fraction(q, 4)
            }
            if leftHand { notes.append(BuilderNote(midi: 48, onset: barStart, duration: time.measureDuration, staff: 1)) }
        }
        return ScoreBuilder.build(title: "Test", notes: notes, time: time,
                                  pickup: pickupLength > .zero ? pickupLength : nil)
    }

    let running: [(Int?, Int)] = [(64, 1), (62, 1), (64, 1), (62, 1)]

    @Test func fourPlusFourAtTheLongTonic() {
        let cadence: [(Int?, Int)] = [(64, 1), (62, 1), (60, 2)]
        let s = score([running, running, running, cadence, running, running, running, [(60, 4)]])
        #expect(s.measures.count == 8)
        let sections = SectionPlanner.sections(for: s)
        #expect(sections.map(\.measures) == [0...3, 4...7])
        #expect(sections[0].boundaryStrength >= 3)
    }

    @Test func restsEveryTwoMeasures() {
        let phraseEnd: [(Int?, Int)] = [(62, 2), (nil, 2)]
        let s = score([running, phraseEnd, running, phraseEnd, running, phraseEnd, running, phraseEnd])
        let sections = SectionPlanner.sections(for: s)
        #expect(sections.map(\.measures) == [0...1, 2...3, 4...5, 6...7])
    }

    @Test func threePlusThree() {
        let s = score([running, running, [(60, 4)], running, running, [(60, 4)]])
        #expect(SectionPlanner.sections(for: s).map(\.measures) == [0...2, 3...5])
    }

    @Test func pickupBelongsToTheFirstSection() {
        let cadence: [(Int?, Int)] = [(64, 1), (62, 1), (60, 2)]
        let s = score([running, running, running, cadence, running, running, running, [(60, 4)]], pickup: [(55, 1)])
        #expect(s.measures.count == 9)
        #expect(SectionPlanner.hasPickup(s))
        #expect(SectionPlanner.sections(for: s).map(\.measures) == [0...4, 5...8])
    }

    @Test func withoutBoundariesFourMeasures() {
        let s = score(Array(repeating: running, count: 12))
        #expect(SectionPlanner.sections(for: s).map(\.measures) == [0...3, 4...7, 8...11])
    }

    @Test func edgeCases() {
        let empty = Score(title: "empty", measures: [], staves: [], tempos: [])
        #expect(SectionPlanner.sections(for: empty).isEmpty)
        #expect(SectionPlanner.sections(for: score([running])).map(\.measures) == [0...0])
        #expect(SectionPlanner.sections(for: score([running, running, running])).map(\.measures) == [0...2])
        let five = SectionPlanner.sections(for: score(Array(repeating: running, count: 5)))
        #expect(five.count == 2)
        #expect(five.first?.measures.lowerBound == 0 && five.last?.measures.upperBound == 4)
        for (a, b) in zip(five, five.dropFirst()) { #expect(a.measures.upperBound + 1 == b.measures.lowerBound) }
        for s in five { #expect((2...4).contains(s.measures.count)) }
        // Empty measures (only breaks) must not disrupt the planning.
        let rests = score([running, [(nil, 4)], running, [(nil, 4)], running, running])
        let r = SectionPlanner.sections(for: rests)
        #expect(r.first?.measures.lowerBound == 0 && r.last?.measures.upperBound == 5)
        // Three-quarter note: dotted half as a long closing note.
        let waltz = score([[(64, 1), (62, 1), (64, 1)], [(60, 3)], [(64, 1), (62, 1), (64, 1)], [(60, 3)]],
                          time: TimeSignature(3, 4))
        #expect(SectionPlanner.boundaryStrengths(for: waltz)[1] >= 3)
    }

    @Test func guidedPlanBothHands() throws {
        let cadence: [(Int?, Int)] = [(64, 1), (62, 1), (60, 2)]
        let s = score([running, running, running, cadence, running, running, running, [(60, 4)]], leftHand: true)
        let plan = SectionPlanner.guidedPlan(for: s)
        #expect(plan.sections.count == 2)
        #expect(plan.stages.count == 11)
        let first = plan.stages.prefix(5)
        #expect(first.map(\.hands) == [.right, .left, .both, .both, .both])
        #expect(first.map(\.tempoPercent) == [60, 60, 60, 80, 100])
        #expect(first.allSatisfy { $0.measures == 0...3 })
        #expect(plan.stages[0].title.contains("right hand"))
        let last = try #require(plan.stages.last)
        #expect(last.kind == .wholePiece)
        #expect(last.mode == .runThrough)
        #expect(last.measures == 0...7)
        #expect(last.tempoPercent == 100)

        let base = PracticeConfiguration(score: s, mode: .tempo, playOtherHand: true)
        let c0 = try #require(plan.configuration(for: 0, base: base))
        #expect(c0.hands == .right && c0.tempoPercent == 60 && c0.measures == 0...3 && c0.playOtherHand)
        try c0.validate()
        let cLast = try #require(plan.configuration(for: plan.stages.count - 1, base: base))
        #expect(cLast.mode == .runThrough && cLast.measures == nil)
        #expect(plan.configuration(for: 99, base: base) == nil)
    }

    @Test func chainingAndProgress() throws {
        let s = score(Array(repeating: running, count: 16))
        let plan = SectionPlanner.guidedPlan(for: s, targetTempoPercent: 90)
        #expect(plan.sections.count == 4)
        // RH piece: only three speed settings per section, then 0–1, 2–3, entire piece.
        #expect(plan.stages.count == 4 * 3 + 3)
        #expect(plan.stages.prefix(3).map(\.tempoPercent) == [54, 72, 90])
        let chains = plan.stages.suffix(3)
        #expect(chains.map(\.measures) == [0...7, 8...15, 0...15])
        #expect(chains.map(\.kind) == [.chain(0...7), .chain(8...15), .wholePiece])

        var progress = GuidedProgress(plan: plan)
        func attempt(accuracy: Double, tempo: Double, hands: HandSelection = .right, measures: ClosedRange<Int>? = 0...3) -> AttemptResult {
            let outcomes = (0..<10).map { i in
                NoteOutcome(expectedMIDI: 60, playedMIDI: 60, result: Double(i) < accuracy * 10 ? .hit : .missed)
            }
            return AttemptResult(mode: .tempo, hands: hands, tempoPercent: tempo, targetTempoPercent: 90,
                                 outcomes: outcomes, measures: measures, startedAt: Date(), duration: 8)
        }
        let weak = progress.record(attempt(accuracy: 0.5, tempo: 54))
        let slow = progress.record(attempt(accuracy: 1, tempo: 40)) // // Too slow
        let partial = progress.record(attempt(accuracy: 1, tempo: 54, measures: 1...3)) // // Section not covered
        #expect(!weak && !slow && !partial)
        let passed = progress.record(attempt(accuracy: 1, tempo: 54))
        #expect(passed)
        #expect(progress.stageIndex == 1)
        #expect(progress.currentStage?.tempoPercent == 72)
        #expect(progress.isComplete == false)
    }

    @Test func dailyExcerptProgressesThroughThePiece() {
        let sections = [PracticeSection(id: 0, measures: 0...3, boundaryStrength: 2),
                        PracticeSection(id: 1, measures: 4...7, boundaryStrength: 2),
                        PracticeSection(id: 2, measures: 8...9, boundaryStrength: 0)]
        #expect(SectionPlanner.dailyExcerpt(sections: sections, passed: [], dayIndex: 5)?.id == 0)
        // First section played with ★★ (also as part of a longer run) → the next.
        #expect(SectionPlanner.dailyExcerpt(sections: sections, passed: [0...3], dayIndex: 5)?.id == 1)
        #expect(SectionPlanner.dailyExcerpt(sections: sections, passed: [0...7], dayIndex: 5)?.id == 2)
        // Playing only partially does not count.
        #expect(SectionPlanner.dailyExcerpt(sections: sections, passed: [0...3, 4...5], dayIndex: 5)?.id == 1)
        // Everything done (whole piece) → in order by day.
        #expect(SectionPlanner.dailyExcerpt(sections: sections, passed: [nil], dayIndex: 4)?.id == 1)
        #expect(SectionPlanner.dailyExcerpt(sections: [], passed: [], dayIndex: 0) == nil)
    }
}
