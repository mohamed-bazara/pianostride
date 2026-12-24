import Foundation
import Testing
@testable import Recognition

/// Rules of tuning without audio: hidden bass notes, neighbor's interference, second way for wrong keys.
@Suite("Matching – rules")
struct JudgeRulesTests {
    static func on(_ midi: Int, _ time: Double, conf: Float = 0.85, sustain: Float = 0.7, activation: Float? = nil) -> NoteEvent {
        NoteEvent(kind: .on, midi: midi, time: time, confidence: conf, activation: activation ?? sustain, sustain: sustain)
    }

    /// F2 F3 C4 F4 A4: F3, C4, F4 are partials 2–4 of F2 – at the microphone the chord sounds the same with
    /// and without F2. F2 counts as played as soon as they are heard.
    @Test func maskedBassCountsOnceItsPartialsAreHeard() {
        let p = JudgeParameters()
        #expect(p.maskedBassNotes(in: [41, 53, 60, 65, 69]) == [41])
        #expect(p.maskedBassNotes(in: [43, 55, 59, 62, 67]) == [43])
        // C2 C3 C4 E4 G4: G3 (partial 3) is not part of the chord and gives the bass away – not masked.
        #expect(p.maskedBassNotes(in: [36, 48, 60, 64, 67]).isEmpty)
        // Cable mode: The root note is audible, nothing is hidden.
        var cable = JudgeParameters()
        cable.bassHarmonicToleranceBelow = nil
        #expect(cable.maskedBassNotes(in: [41, 53, 60, 65, 69]).isEmpty)

        let judge = StepJudge(parameters: p)
        judge.setStep(ExpectedStep(id: 1, midis: [41, 53, 60, 65, 69]), at: 0)
        var verdicts = judge.handle([53, 60, 65, 69].map { Self.on($0, 1.0) }, sounding: [])
        verdicts += judge.tick(time: 1.2, sounding: [])
        #expect(verdicts.contains { if case .correct(stepID: 1, _, _) = $0 { return true } else { return false } })
    }

    @Test func unmaskedBassIsStillRequired() {
        let judge = StepJudge(parameters: JudgeParameters())
        judge.setStep(ExpectedStep(id: 1, midis: [36, 48, 60, 64, 67]), at: 0)
        var verdicts = judge.handle([48, 60, 64, 67].map { Self.on($0, 1.0) }, sounding: [])
        verdicts += judge.tick(time: 1.2, sounding: [])
        #expect(verdicts.isEmpty)
        verdicts += judge.tick(time: 1.7, sounding: [])
        guard case .incomplete(stepID: 1, let missing, _, _)? = verdicts.first else {
            Issue.record("expected incomplete, was \(verdicts)")
            return
        }
        #expect(missing == [36])
    }

    @Test func tempoModeCountsMaskedBassAsHit() {
        let chord = [41, 53, 60, 65, 69].enumerated().map { ExpectedNote(id: $0.offset, midi: $0.element, time: 1.0, duration: 1) }
        let judge = TempoJudge(expected: chord)
        _ = judge.handle([53, 60, 65, 69].map { Self.on($0, 1.02) }, sounding: [])
        _ = judge.tick(time: 1.6, sounding: [])
        #expect(judge.summary.hits == 5)
        #expect(judge.summary.missed == 0)
        // If one of the partials is missing, the bass is also missed.
        let partial = TempoJudge(expected: chord)
        _ = partial.handle([53, 65, 69].map { Self.on($0, 1.02) }, sounding: [])
        _ = partial.tick(time: 1.6, sounding: [])
        #expect(partial.summary.hits == 3)
        #expect(partial.summary.missed == 2)
    }

    /// Played B4 instead of C5, C5 reported weakly: no hit, B4 counts as wrong keys.
    @Test func neighborCrosstalkIsNotAHit() {
        var filter = ExpectationFilter(parameters: JudgeParameters.forLevel(0))
        let decisions = filter.evaluate([Self.on(71, 1.0, conf: 0.9, sustain: 0.8), Self.on(72, 1.01, conf: 0.35, sustain: 0.3)],
                                        expected: [72], sounding: [])
        #expect(decisions.first { $0.event.midi == 72 }?.counted == nil)
        #expect(decisions.first { $0.event.midi == 71 }?.unexpected == true)
        // Clearly played C5 next to a weak B4 still counts.
        var second = ExpectationFilter(parameters: JudgeParameters.forLevel(0))
        let ok = second.evaluate([Self.on(72, 1.0, conf: 0.9, sustain: 0.8), Self.on(71, 1.01, conf: 0.35, sustain: 0.2)],
                                 expected: [72], sounding: [])
        #expect(ok.first { $0.event.midi == 72 }?.counted == 72)
    }

    /// Second way for wrong keys only in lessons (`forFindKeys`): moderate confidence, strong activation.
    @Test func sustainedPathCountsQuietButClearMistakes() {
        let base = JudgeParameters.forLevel(0)
        let quiet = Self.on(50, 1.0, conf: 0.5, sustain: 0.7)
        var plain = ExpectationFilter(parameters: base)
        #expect(plain.evaluate([quiet], expected: [96], sounding: []).first?.counted == nil)
        var lesson = ExpectationFilter(parameters: base.forFindKeys(partialMatches: true))
        #expect(lesson.evaluate([quiet], expected: [96], sounding: []).first?.counted == 50)
        // Weak activation is not enough there either.
        var weak = ExpectationFilter(parameters: base.forFindKeys(partialMatches: true))
        #expect(weak.evaluate([Self.on(50, 1.0, conf: 0.5, sustain: 0.4)], expected: [96], sounding: []).first?.counted == nil)
    }
}
