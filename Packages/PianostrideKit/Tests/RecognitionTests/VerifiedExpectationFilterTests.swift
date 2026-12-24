import Foundation
import Testing
@testable import Recognition

/// Rating rules with sound templates, without audio: artificial events and judgments for every rule.
@Suite("Comparison – scoring with sound templates")
struct VerifiedExpectationFilterTests {
    static func on(_ midi: Int, _ time: Double, conf: Float, activation: Float? = nil, sustain: Float = 0.5,
                   uncertain: Bool = false) -> NoteEvent {
        NoteEvent(kind: .on, midi: midi, time: time, confidence: conf, activation: activation ?? conf, sustain: sustain,
                  uncertain: uncertain)
    }

    /// Safe judgment (similarity 0.95, distance 0.2).
    static func sure(_ key: Int, _ time: Double) -> StrikeVerdict {
        StrikeVerdict(time: time, key: key, similarity: 0.95, secondKey: key + 12, margin: 0.2, toneSimilarity: 0.95)
    }

    /// Uncertain judgment: one tone, but two keys almost at the same level.
    static func unsure(_ key: Int, second: Int, _ time: Double) -> StrikeVerdict {
        StrikeVerdict(time: time, key: key, similarity: 0.87, secondKey: second, margin: 0.02, toneSimilarity: 0.9)
    }

    static func noise(_ time: Double) -> StrikeVerdict {
        StrikeVerdict(time: time, key: 50, similarity: 0.6, secondKey: 62, margin: 0.03, toneSimilarity: 0.55)
    }

    /// Stage 0 like the lessons: unexpectedly from 0.7, second way (0.4 + sustain 0.6).
    static var parameters: JudgeParameters { JudgeParameters.forLevel(0).forFindKeys(partialMatches: true) }

    static func filter() -> VerifiedExpectationFilter { VerifiedExpectationFilter(parameters: parameters, usesVerdicts: true) }

    /// Counted key and “wrong” for each decision (decisions without counted key are excluded).
    static func counted(_ decisions: [ExpectationFilter.Decision]) -> [String] {
        decisions.compactMap { d in d.counted.map { "\($0)\(d.unexpected ? "!" : "")" } }
    }

    @Test func withoutTemplatesEverythingIsDecidedAtOnce() {
        var verified = VerifiedExpectationFilter(parameters: Self.parameters, usesVerdicts: false)
        var plain = ExpectationFilter(parameters: Self.parameters)
        let blocks: [[NoteEvent]] = [
            [Self.on(48, 1.0, conf: 0.4), Self.on(66, 1.01, conf: 0.8)],
            [Self.on(36, 2.0, conf: 0.35), Self.on(55, 2.02, conf: 0.55)],
        ]
        for block in blocks {
            let a = verified.ingest(block, expected: [36], sounding: [])
            let b = plain.evaluate(block, expected: [36], sounding: [])
            #expect(a.map(\.event) == b.map(\.event))
            #expect(a.map(\.counted) == b.map(\.counted))
            #expect(a.map(\.unexpected) == b.map(\.unexpected))
            #expect(!verified.hasPending)
        }
        #expect(verified.resolve([Self.sure(38, 1.0)]).isEmpty)
        #expect(verified.flush(now: 10).isEmpty)
    }

    @Test func strongDirectHitCountsAtOnceAndBlocksLaterMistake() {
        var f = Self.filter()
        // Immediately, only a very safe hit counts (from 0.95): A squeaking chair reaches 0.90.
        let now = f.ingest([Self.on(60, 1.0, conf: 0.96)], expected: [60], sounding: [])
        #expect(Self.counted(now) == ["60"])
        // The strike is still waiting for its verdict, but a "safe D4" makes it no longer a wrong keys.
        #expect(f.hasPending)
        #expect(f.resolve([Self.sure(62, 1.0)]).isEmpty)
        #expect(!f.hasPending)
    }

    @Test func strongHitIsNotReportedTwice() {
        var f = Self.filter()
        #expect(Self.counted(f.ingest([Self.on(60, 1.0, conf: 0.96)], expected: [60], sounding: [])) == ["60"])
        #expect(f.resolve([Self.sure(60, 1.0)]).isEmpty)
        // Among them, the hit awaits its verdict and then counts once.
        #expect(f.ingest([Self.on(60, 2.0, conf: 0.85)], expected: [60], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.sure(60, 2.0)])) == ["60"])
    }

    @Test func weakOrUncertainExpectedHitsAreNotImmediate() {
        var f = Self.filter()
        // Too little confidence, unsure, displayed over the octave: everything is waiting.
        let events = [Self.on(60, 1.0, conf: 0.5), Self.on(62, 2.0, conf: 0.9, uncertain: true), Self.on(48, 3.0, conf: 0.9)]
        #expect(f.ingest(events, expected: [60, 62, 36], sounding: []).isEmpty)
        #expect(f.hasPending)
    }

    @Test func confidentVerdictForExpectedKeyCountsEvenWithWeakEvents() {
        var f = Self.filter()
        // C2 expected; Basic Pitch reports only a weak G3, which the simple filter does not count.
        #expect(f.ingest([Self.on(55, 1.012, conf: 0.25)], expected: [36], sounding: []).isEmpty)
        let out = f.resolve([Self.sure(36, 1.012)])
        #expect(Self.counted(out) == ["36"])
        #expect(out[0].event.midi == 36)
        #expect(out[0].event.time == 1.012)
        #expect(out[0].event.confidence == 0.95)
        #expect(!f.hasPending)
    }

    @Test func confidentVerdictForExpectedKeyDropsArtifacts() {
        var f = Self.filter()
        // C4 expected and played with certainty; a “wrong” (F♯4) and a weak hit on another expected key (E4
        // 0.35) of the same strike are dropped, a strong one (G4 0.6) stays.
        let events = [Self.on(60, 1.0, conf: 0.5), Self.on(66, 1.01, conf: 0.8), Self.on(64, 1.02, conf: 0.35), Self.on(67, 1.02, conf: 0.6)]
        #expect(f.ingest(events, expected: [60, 64, 67], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.sure(60, 1.0)])) == ["60", "67"])
    }

    @Test func confidentVerdictForOtherKeyIsAMistakeAndDropsPlainDecisions() {
        var f = Self.filter()
        // C2 expects, D2 played: Basic Pitch reports C3 (counted over the octave as C2) and a G3.
        let events = [Self.on(48, 1.0, conf: 0.45), Self.on(55, 1.02, conf: 0.55)]
        #expect(f.ingest(events, expected: [36], sounding: []).isEmpty)
        let out = f.resolve([Self.sure(38, 1.0)])
        #expect(Self.counted(out) == ["38!"])
        #expect(out[0].event.time == 1.0)
        // Re-reported events of the same strike no longer change that.
        #expect(f.ingest([Self.on(60, 1.03, conf: 0.4)], expected: [36], sounding: []).isEmpty)
        #expect(!f.hasPending)
        #expect(f.flush(now: 5).isEmpty)
    }

    @Test func noiseVerdictKeepsOnlyStrongDecisions() {
        var f = Self.filter()
        let expected: Set<Int> = [60]
        // Weakly expected hit and wrong keys over the second path (0.5 + sustain 0.7): omitted.
        #expect(f.ingest([Self.on(60, 1.0, conf: 0.35)], expected: expected, sounding: []).isEmpty)
        #expect(f.ingest([Self.on(66, 2.0, conf: 0.5, sustain: 0.7)], expected: expected, sounding: []).isEmpty)
        // Even a strong hit (evidence 0.75) and a wrong keys with 0.9 are eliminated: Basic Pitch reports a
        // squeaking chair.
        #expect(f.ingest([Self.on(60, 3.0, conf: 0.5, activation: 0.75)], expected: expected, sounding: []).isEmpty)
        #expect(f.ingest([Self.on(66, 4.0, conf: 0.9)], expected: expected, sounding: []).isEmpty)
        // Only very certain reports (from 0.95) stay.
        #expect(f.ingest([Self.on(60, 5.0, conf: 0.5, activation: 0.96)], expected: expected, sounding: []).isEmpty)
        #expect(f.ingest([Self.on(66, 6.0, conf: 0.96)], expected: expected, sounding: []).isEmpty)
        #expect(f.resolve([Self.noise(1.0), Self.noise(2.0), Self.noise(3.0), Self.noise(4.0)]).isEmpty)
        #expect(Self.counted(f.resolve([Self.noise(5.0), Self.noise(6.0)])) == ["60", "66!"])
        #expect(!f.hasPending)
    }

    @Test func unsureVerdictKeepsWeakHitOnlyForNamedKey() {
        var f = Self.filter()
        // C2 expected, C3 reported (mapped = weak).
        #expect(f.ingest([Self.on(48, 1.0, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 36, 1.0)])) == ["36"])
        #expect(f.ingest([Self.on(48, 2.0, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(36, second: 40, 2.0)])) == ["36"])
        // If the judgment calls out two wrong keys, the hit is null; because the early window clearly
        // indicates a note (0.9), the strike counts as wrong keys with the key of the judgment.
        #expect(f.ingest([Self.on(48, 3.0, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 41, 3.0)])) == ["40!"])
        // Reported directly, but little evidence (0.35) or uncertain: also only with confirmation.
        #expect(f.ingest([Self.on(36, 4.0, conf: 0.35)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 41, 4.0)])) == ["40!"])
        #expect(f.ingest([Self.on(36, 5.0, conf: 0.9, uncertain: true)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 41, 5.0)])) == ["40!"])
        // Without a clear tone in the early window (0.82), the hit is lost.
        #expect(f.ingest([Self.on(48, 6.0, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        #expect(f.resolve([StrikeVerdict(time: 6.0, key: 40, similarity: 0.87, secondKey: 41, margin: 0.02, toneSimilarity: 0.82)]).isEmpty)
    }

    @Test func unsureVerdictKeepsSolidPlainDecisions() {
        var f = Self.filter()
        // Direct hit with evidence 0.55 (not weak, not immediate) and a safe wrong keys.
        #expect(f.ingest([Self.on(60, 1.0, conf: 0.55)], expected: [60], sounding: []).isEmpty)
        #expect(f.ingest([Self.on(66, 2.0, conf: 0.8)], expected: [60], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 41, 1.0), Self.unsure(40, second: 41, 2.0)])) == ["60", "66!"])
    }

    @Test func flushDecidesLikePlainFilterAfterTimeout() {
        var f = Self.filter()
        #expect(f.ingest([Self.on(48, 1.0, conf: 0.45), Self.on(66, 1.3, conf: 0.8)], expected: [36], sounding: []).isEmpty)
        #expect(f.flush(now: 1.44).isEmpty)
        #expect(Self.counted(f.flush(now: 1.45)) == ["36"])
        #expect(f.hasPending)
        // A judgment that comes after the deadline changes nothing anymore.
        #expect(f.resolve([Self.sure(38, 1.0)]).isEmpty)
        #expect(Self.counted(f.flush(now: 1.75)) == ["66!"])
        #expect(!f.hasPending)
    }

    @Test func eventsOfOneStrikeAreGroupedAcrossBlocks() {
        var f = Self.filter()
        // Second block 40 ms later: the same strike (time = earliest). 200 ms later: a new one.
        #expect(f.ingest([Self.on(55, 1.04, conf: 0.55)], expected: [36], sounding: []).isEmpty)
        #expect(f.ingest([Self.on(48, 1.0, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        #expect(f.ingest([Self.on(50, 1.2, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        let out = f.resolve([Self.sure(38, 1.0)])
        #expect(Self.counted(out) == ["38!"])
        #expect(out[0].event.time == 1.0)
        #expect(f.hasPending)
        #expect(Self.counted(f.resolve([Self.sure(36, 1.21)])) == ["36"])
        #expect(!f.hasPending)
    }

    @Test func outputIsOrderedByStrikeTime() {
        var f = Self.filter()
        #expect(f.ingest([Self.on(66, 2.0, conf: 0.8), Self.on(48, 1.0, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        let out = f.resolve([Self.unsure(66, second: 67, 2.0), Self.sure(36, 1.0)])
        #expect(Self.counted(out) == ["36", "66!"])
        #expect(out.map(\.event.time) == [1.0, 2.0])
    }

    @Test func customThresholdsDecideWhatIsConfident() {
        var v = VerifiedExpectationFilter.Verification()
        v.thresholds.similarity = 0.88
        v.thresholds.margin = 0.04
        let verdict = StrikeVerdict(time: 1.0, key: 38, similarity: 0.89, secondKey: 36, margin: 0.05, toneSimilarity: 0.9)
        var strict = Self.filter()
        var loose = VerifiedExpectationFilter(parameters: Self.parameters, usesVerdicts: true, verification: v)
        _ = strict.ingest([Self.on(48, 1.0, conf: 0.45)], expected: [36], sounding: [])
        _ = loose.ingest([Self.on(48, 1.0, conf: 0.45)], expected: [36], sounding: [])
        // Standard (0.90/0.08, second stage from a distance of 0.06): uncertain, C2 is the second-best key –
        // the hit shown counts. 0.88/0.04: certain D2 – wrong keys.
        #expect(Self.counted(strict.resolve([verdict])) == ["36"])
        #expect(Self.counted(loose.resolve([verdict])) == ["38!"])
    }

    /// Filters with individual voting rules, independent of the standard values.
    static func filter(_ change: (inout VerifiedExpectationFilter.Verification) -> Void) -> VerifiedExpectationFilter {
        var v = VerifiedExpectationFilter.Verification()
        v.foreignToneSimilarity = nil
        v.overlapWindow = 0
        v.upgradesVerdict = false
        change(&v)
        return VerifiedExpectationFilter(parameters: parameters, usesVerdicts: true, verification: v)
    }

    @Test func betterSecondVerdictReplacesTheFirst() {
        var f = Self.filter { $0.upgradesVerdict = true }
        // D2 played, C2 expected. The first judgment (wrong window) says "Sound" and rejects the wrong keys
        // F♯4 0.8; the second, requested 60 ms later, is definitely D2.
        #expect(f.ingest([Self.on(66, 1.0, conf: 0.8), Self.on(48, 1.06, conf: 0.45)], expected: [36], sounding: []).isEmpty)
        #expect(f.resolve([Self.noise(1.0)]).isEmpty)
        #expect(Self.counted(f.resolve([Self.sure(38, 1.06)])) == ["38!"])
        // A worse or equally good judgment changes nothing anymore.
        #expect(f.resolve([Self.noise(1.02), Self.sure(40, 1.03)]).isEmpty)
        // Sound → uncertain: What the sound judgment has dismissed will be reviewed again.
        #expect(f.ingest([Self.on(66, 3.0, conf: 0.8)], expected: [36], sounding: []).isEmpty)
        #expect(f.resolve([Self.noise(3.0)]).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(36, second: 48, 3.06)])) == ["66!"])
        // Without the rule, the first judgment applies.
        var plain = Self.filter { _ in }
        #expect(plain.ingest([Self.on(66, 1.0, conf: 0.8)], expected: [36], sounding: []).isEmpty)
        #expect(plain.resolve([Self.noise(1.0)]).isEmpty)
        #expect(plain.resolve([Self.sure(38, 1.06)]).isEmpty)
    }

    @Test func noiseVerdictShortlyAfterAClearToneIsOnlyUnsure() {
        var f = Self.filter { $0.overlapWindow = 0.75 }
        let expected: Set<Int> = [60]
        // D4 played clearly (wrong keys), 0.3 s later F♯4: The release tail distorts the early window, the
        // judgment looks like noise – the wrong keys 0.8 remains anyway.
        #expect(f.ingest([Self.on(62, 1.0, conf: 0.8)], expected: expected, sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.sure(62, 1.0)])) == ["62!"])
        #expect(f.ingest([Self.on(66, 1.3, conf: 0.8)], expected: expected, sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.noise(1.3)])) == ["66!"])
        // Without sound before (or longer than 0.75 s after) it remains a sound.
        #expect(f.ingest([Self.on(66, 2.2, conf: 0.8)], expected: expected, sounding: []).isEmpty)
        #expect(f.resolve([Self.noise(2.2)]).isEmpty)
    }

    @Test func clearToneOfAForeignKeyIsAMistake() {
        var f = Self.filter { $0.foreignToneSimilarity = 0.78; $0.agreeingEventConfidence = nil }
        // C2 expected. Unclear judgment E2/F2, clearer tone (0.9): wrong keys E2 – even without a Basic Pitch
        // report, which counted (low notes in rapid succession).
        #expect(f.ingest([Self.on(59, 1.0, conf: 0.35)], expected: [36], sounding: []).isEmpty)
        let out = f.resolve([Self.unsure(40, second: 41, 1.0)])
        #expect(Self.counted(out) == ["40!"])
        #expect(out[0].event.time == 1.0)
        // The expected key (or its octave) is the second best: no wrong keys.
        #expect(f.ingest([Self.on(59, 2.0, conf: 0.35)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 36, 2.0)])).isEmpty)
        #expect(f.ingest([Self.on(59, 3.0, conf: 0.35)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 48, 3.0)])).isEmpty)
        // No clear tone in the early window: no wrong keys.
        #expect(f.ingest([Self.on(59, 4.0, conf: 0.35)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([StrikeVerdict(time: 4.0, key: 40, similarity: 0.87, secondKey: 41, margin: 0.02, toneSimilarity: 0.82)])).isEmpty)
        // Basic Pitch reports the expected key as pressable (direct, evidence 0.55): The hit counts.
        #expect(f.ingest([Self.on(36, 5.0, conf: 0.55)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 41, 5.0)])) == ["36"])
        // Basic Pitch counts a wrong key with a different key (F♯4 0.8) itself: It remains.
        #expect(f.ingest([Self.on(66, 6.0, conf: 0.8)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.unsure(40, second: 41, 6.0)])) == ["66!"])
        var verdictFirst = Self.filter { $0.foreignToneSimilarity = 0.78; $0.agreeingEventConfidence = nil; $0.keepsPlainMistake = false }
        #expect(verdictFirst.ingest([Self.on(66, 6.0, conf: 0.8)], expected: [36], sounding: []).isEmpty)
        #expect(Self.counted(verdictFirst.resolve([Self.unsure(40, second: 41, 6.0)])) == ["40!"])
    }

    // MARK: - Speech and coughing

    /// Speaking in Test 7: early window like a tone (0.80), but no appropriate key (C2 0.65/0.01).
    static func speech(_ time: Double, similarity: Float = 0.65) -> StrikeVerdict {
        StrikeVerdict(time: time, key: 36, similarity: similarity, secondKey: 48, margin: 0.01, toneSimilarity: 0.8)
    }

    @Test func veryLowSimilarityDropsMistakesAndWeakHits() {
        var f = Self.filter { $0.lowSimilarityNoise = 0.72 }
        // No “wrong” for B2 0.64 via the second way (sustain 0.81) and none for 0.82 ...
        #expect(f.ingest([Self.on(47, 1.0, conf: 0.64, sustain: 0.81)], expected: [67], sounding: []).isEmpty)
        #expect(f.resolve([Self.speech(1.0)]).isEmpty)
        #expect(f.ingest([Self.on(48, 2.0, conf: 0.82)], expected: [67], sounding: []).isEmpty)
        #expect(f.resolve([Self.speech(2.0)]).isEmpty)
        // ... no weak hit (G2 0.48, provisional) ...
        #expect(f.ingest([Self.on(43, 3.0, conf: 0.48, uncertain: true)], expected: [43], sounding: []).isEmpty)
        #expect(f.resolve([StrikeVerdict(time: 3.0, key: 43, similarity: 0.64, secondKey: 77, margin: 0.01, toneSimilarity: 0.84)]).isEmpty)
        // ... but a reliable direct hit of the expected key remains (real strike with disturbed window, test
        // 4: A5 with 0.69), and a very safe wrong keys (from 0.95) as well.
        #expect(f.ingest([Self.on(81, 4.0, conf: 0.85)], expected: [81], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.speech(4.0, similarity: 0.69)])) == ["81"])
        #expect(f.ingest([Self.on(66, 5.0, conf: 0.96)], expected: [81], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.speech(5.0)])) == ["66!"])
        // From 0.72 the judgment is considered uncertain as before: the wrong keys of Basic Pitch remains.
        #expect(f.ingest([Self.on(48, 6.0, conf: 0.82)], expected: [67], sounding: []).isEmpty)
        #expect(Self.counted(f.resolve([Self.speech(6.0, similarity: 0.72)])) == ["48!"])
        // Without the rule, speaking counts as “wrong”.
        var plain = Self.filter { $0.lowSimilarityNoise = nil }
        #expect(plain.ingest([Self.on(47, 1.0, conf: 0.64, sustain: 0.81)], expected: [67], sounding: []).isEmpty)
        #expect(Self.counted(plain.resolve([Self.speech(1.0)])) == ["47!"])
        // Shortly after a clear tone, it is considered (like "noise") only uncertain.
        var overlap = Self.filter { $0.lowSimilarityNoise = 0.72; $0.overlapWindow = 0.75 }
        #expect(overlap.ingest([Self.on(62, 1.0, conf: 0.8)], expected: [48], sounding: []).isEmpty)
        #expect(Self.counted(overlap.resolve([Self.sure(62, 1.0)])) == ["62!"])
        #expect(overlap.ingest([Self.on(66, 1.3, conf: 0.8)], expected: [48], sounding: []).isEmpty)
        #expect(Self.counted(overlap.resolve([Self.speech(1.3)])) == ["66!"])
    }

    @Test func lowSimilarityRuleIsOnAndSparesGripsAndBetterVerdicts() {
        // Standard since version 8.
        #expect(VerifiedExpectationFilter.Verification().lowSimilarityNoise == 0.72)
        var f = Self.filter { $0.lowSimilarityNoise = 0.72 }
        // Two wrong keys at once: the mixture matches no template (0.70) – both wrong keys stay (the counting
        // turns them into one mistake per strike).
        #expect(f.ingest([Self.on(62, 1.0, conf: 0.8), Self.on(66, 1.01, conf: 0.8)], expected: [60], sounding: []).isEmpty)
        let grip = StrikeVerdict(time: 1.0, key: 62, similarity: 0.7, secondKey: 66, margin: 0.02, toneSimilarity: 0.85)
        #expect(Self.counted(f.resolve([grip])) == ["62!", "66!"])
        // If the second key doesn't appear until a later block, the held wrong keys will be recovered.
        #expect(f.ingest([Self.on(62, 4.0, conf: 0.8)], expected: [60], sounding: []).isEmpty)
        let late = StrikeVerdict(time: 4.0, key: 62, similarity: 0.7, secondKey: 66, margin: 0.02, toneSimilarity: 0.85)
        #expect(f.resolve([late]).isEmpty)
        #expect(Self.counted(f.ingest([Self.on(66, 4.03, conf: 0.8)], expected: [60], sounding: [])) == ["62!", "66!"])
        // Over the octave of the (weak) hit shown: C3 0.82 for the expected C2 - Speaking in Test 7.
        #expect(f.ingest([Self.on(48, 2.0, conf: 0.82)], expected: [36], sounding: []).isEmpty)
        #expect(f.resolve([Self.speech(2.0)]).isEmpty)
        // A better second verdict (uncertain, but similarity 0.80) frees the restrained.
        var g = Self.filter { $0.lowSimilarityNoise = 0.72; $0.upgradesVerdict = true }
        #expect(g.ingest([Self.on(47, 3.0, conf: 0.64, sustain: 0.81)], expected: [67], sounding: []).isEmpty)
        #expect(g.resolve([Self.speech(3.0)]).isEmpty)
        let better = StrikeVerdict(time: 3.06, key: 47, similarity: 0.8, secondKey: 59, margin: 0.02, toneSimilarity: 0.86)
        #expect(Self.counted(g.resolve([better])) == ["47!"])
    }

    // MARK: - Early and second verdicts

    /// “5 wrong per octave, downwards”: G2 played, C2 expected. The first verdict (requested by the precursor
    /// C♯4) is an uncertain G2 with C2 as the second-best key and would let the mapped hit G3 → C2 count. G3
    /// and D4 arrive 58 ms later and get a certain verdict G2 of their own.
    @Test func uncertainFirstVerdictWaitsForTheSecond() {
        let blocks: [[NoteEvent]] = [
            [Self.on(61, 1.0, conf: 0.47, uncertain: true)],
            [Self.on(55, 1.058, conf: 0.63, activation: 0.16), Self.on(62, 1.058, conf: 0.72, activation: 0.21)],
        ]
        let first = StrikeVerdict(time: 1.0, key: 43, similarity: 0.84, secondKey: 36, margin: 0.09, toneSimilarity: 0.83)
        func run(_ f: inout VerifiedExpectationFilter) -> [String] {
            var out: [String] = []
            for b in blocks { out += Self.counted(f.ingest(b, expected: [36], sounding: [])) }
            return out + Self.counted(f.resolve([first]))
        }
        // So far: The first judgment decides immediately - C2 "found".
        var old = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = nil }
        #expect(run(&old).contains("36"))
        // With the rule: wait, then the safe second judgment applies – only the wrong keys G2.
        var f = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = 0.05 }
        #expect(run(&f).isEmpty)
        #expect(f.hasPending)
        #expect(Self.counted(f.resolve([Self.sure(43, 1.058)])) == ["43!"])
        #expect(!f.hasPending)
        // If no second judgment is rendered, the first judgment prevails after the waiting period - as has
        // been the case so far.
        var g = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = 0.05 }
        #expect(run(&g).isEmpty)
        #expect(g.flush(now: 1.4).isEmpty)
        let late = Self.counted(g.flush(now: 1.058 + 0.46))
        var reference = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = nil }
        #expect(late == run(&reference))
        // An equally good second judgment changes nothing compared to before.
        var h = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = 0.05 }
        #expect(run(&h).isEmpty)
        let same = StrikeVerdict(time: 1.058, key: 43, similarity: 0.85, secondKey: 36, margin: 0.05, toneSimilarity: 0.83)
        var reference2 = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = nil }
        #expect(Self.counted(h.resolve([same])) == run(&reference2))
        // Reports within 0.05 s after the judgment: no second judgment, decided immediately.
        var i = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = 0.05 }
        var j = Self.filter { $0.upgradesVerdict = true; $0.secondVerdictGap = nil }
        let near = [Self.on(55, 1.02, conf: 0.63, activation: 0.16), Self.on(62, 1.02, conf: 0.72, activation: 0.21)]
        _ = i.ingest(near, expected: [36], sounding: [])
        _ = j.ingest(near, expected: [36], sounding: [])
        let now = Self.counted(i.resolve([first]))
        #expect(!now.isEmpty)
        #expect(now == Self.counted(j.resolve([first])))
    }

    /// Test 7, “5 wrong notes per octave, upward”: D3 played, C3 expected. A weak D4 0.1 s earlier forms a
    /// separate strike; its judgment already hears the D3. The wrong key counts for the actual strike.
    @Test func precursorMistakeMovesToTheFollowingStrike() {
        func run(_ f: inout VerifiedExpectationFilter, second: StrikeVerdict?) -> [ExpectationFilter.Decision] {
            var out = f.ingest([Self.on(62, 1.0, conf: 0.35)], expected: [48], sounding: [])
            out += f.ingest([Self.on(50, 1.105, conf: 0.64, activation: 0.33), Self.on(62, 1.105, conf: 0.9, activation: 0.57)],
                            expected: [48], sounding: [])
            out += f.resolve([Self.sure(50, 1.0)])
            if let second { out += f.resolve([second]) }
            return out
        }
        // So far: twice D3 (0.1 s apart) - the counting retains the earlier, too early.
        var old = Self.filter { $0.precursorWindow = nil }
        let before = run(&old, second: Self.sure(50, 1.105))
        #expect(Self.counted(before) == ["50!", "50!"])
        #expect(before.map(\.event.time) == [1.0, 1.105])
        // With the rule: a D3 with the time of the real strike.
        var f = Self.filter { $0.precursorWindow = 0.15 }
        let after = run(&f, second: Self.sure(50, 1.105))
        #expect(Self.counted(after) == ["50!"])
        #expect(after.map(\.event.time) == [1.105])
        #expect(!f.hasPending)
        // If the later strike presses a different key, both remain wrong keys.
        var g = Self.filter { $0.precursorWindow = 0.15 }
        #expect(Self.counted(run(&g, second: Self.sure(52, 1.105))) == ["50!", "52!"])
        // If there is no judgment for the later one, the held wrong keys expire after its waiting time.
        var h = Self.filter { $0.precursorWindow = 0.15 }
        #expect(run(&h, second: nil).isEmpty)
        #expect(h.hasPending)
        let flushed = Self.counted(h.flush(now: 1.105 + 0.45))
        #expect(flushed.contains("50!"))
        #expect(!h.hasPending)
        // Further apart than 0.15 s: two strikes, as before.
        var i = Self.filter { $0.precursorWindow = 0.15 }
        _ = i.ingest([Self.on(62, 1.0, conf: 0.35)], expected: [48], sounding: [])
        _ = i.ingest([Self.on(50, 1.2, conf: 0.64)], expected: [48], sounding: [])
        #expect(Self.counted(i.resolve([Self.sure(50, 1.0)])) == ["50!"])
    }

    /// Precursor only if the later strike is reported as stronger
    /// (`precursorNeedsStrongerFollower`).
    @Test func precursorNeedsAStrongerFollower() {
        func run(_ f: inout VerifiedExpectationFilter, early: Float, late: Float) -> [ExpectationFilter.Decision] {
            var out = f.ingest([Self.on(55, 1.0, conf: early)], expected: [36], sounding: [])
            out += f.ingest([Self.on(62, 1.105, conf: late)], expected: [36], sounding: [])
            out += f.resolve([Self.sure(43, 1.0)])
            out += f.resolve([Self.sure(43, 1.105)])
            return out
        }
        // Weak predecessor, strong later strike (D3 cases): like with the predecessor rule alone.
        var plainRule = Self.filter { $0.precursorWindow = 0.15; $0.precursorNeedsStrongerFollower = false }
        #expect(run(&plainRule, early: 0.35, late: 0.9).map(\.event.time) == [1.105])
        var f = Self.filter { $0.precursorWindow = 0.15; $0.precursorNeedsStrongerFollower = true }
        let moved = run(&f, early: 0.35, late: 0.9)
        #expect(Self.counted(moved) == ["43!"])
        #expect(moved.map(\.event.time) == [1.105])
        #expect(!f.hasPending)
        // Stronger earlier strike, weaker partial afterwards (deep keys): So far, the wrong keys drifted to
        // the later ones; now it stays as if there were no predecessor rule (both, the counting retains the
        // earlier one).
        var oldRule = Self.filter { $0.precursorWindow = 0.15; $0.precursorNeedsStrongerFollower = false }
        #expect(run(&oldRule, early: 0.7, late: 0.4).map(\.event.time) == [1.105])
        var none = Self.filter { $0.precursorWindow = nil }
        let baseline = run(&none, early: 0.7, late: 0.4)
        var g = Self.filter { $0.precursorWindow = 0.15; $0.precursorNeedsStrongerFollower = true }
        let kept = run(&g, early: 0.7, late: 0.4)
        #expect(Self.counted(kept) == Self.counted(baseline))
        #expect(kept.map(\.event.time) == [1.0, 1.105])
        #expect(!g.hasPending)
    }

    /// The second verdict belongs to the waiting strike, whose note-on it requested
    /// (`secondVerdictByNoteOn`), even though a later strike without a verdict is closer (Test 7, 19.30 s).
    @Test func secondVerdictFollowsItsNoteOn() {
        func run(_ f: inout VerifiedExpectationFilter) -> [ExpectationFilter.Decision] {
            // strike A: precursor C♯4, then G3 (→ C2 shown) 0.058 s later; strike B: weak partial 0.081 s
            // after A (own strike).
            var out = f.ingest([Self.on(61, 1.0, conf: 0.35)], expected: [36], sounding: [])
            out += f.ingest([Self.on(55, 1.058, conf: 0.6, sustain: 0.7), Self.on(62, 1.058, conf: 0.77)], expected: [36], sounding: [])
            out += f.ingest([Self.on(57, 1.081, conf: 0.3, uncertain: true)], expected: [36], sounding: [])
            // First judgment (too early): uncertain G2 0.84/0.09, C2 second best key (as in test 7).
            out += f.resolve([StrikeVerdict(time: 1.0, key: 43, similarity: 0.84, secondKey: 36, margin: 0.09, toneSimilarity: 0.9)])
            // Second verdict (note-on G3): certain G2.
            out += f.resolve([Self.sure(43, 1.058)])
            out += f.flush(now: 2.0)
            return out
        }
        // Open: Without the rule, this reconstruction (unlike Test 7) already counts only "43!" right now –
        // the comparison with the old behavior is still missing; only the new path is being tested here.
        var f = Self.filter { $0.secondVerdictByNoteOn = true }
        let after = Self.counted(run(&f))
        #expect(!after.contains("36"))
        #expect(after.contains("43!"))
        #expect(!f.hasPending)
    }
}
