import Foundation
import Testing
@testable import Learning

/// "Find keys": A strike results in at most one result (earlier versions: many incorrect “wrong” because a
/// strike was reported as multiple keys).
@Suite("Finding keys – counting")
struct FindKeysProgressTests {
    static func step(_ targets: [Int], ordered: Bool = true, anyOctave: Bool = false) -> FindKeysStep {
        FindKeysStep(title: "T", instruction: "I", targets: targets, ordered: ordered, anyOctave: anyOctave)
    }

    @Test func cleanSequenceFindsAllWithoutMistakes() {
        var p = FindKeysProgress(step: Self.step([42, 44, 46]))
        #expect(p.register(42, at: 1.0) == .found(0))
        #expect(p.register(44, at: 2.0) == .found(1))
        #expect(p.register(46, at: 3.0) == .found(2))
        #expect(p.isComplete)
        #expect(p.wrongCount == 0)
    }

    /// G♯2 directly and over its octave (G♯3 → G♯2 shown) in the same block: found once, no error.
    @Test func duplicateOfSameStrikeIsIgnored() {
        var p = FindKeysProgress(step: Self.step([42, 44, 46]))
        _ = p.register(42, at: 1.0)
        #expect(p.register(44, at: 2.0) == .found(1))
        #expect(p.register(44, at: 2.01) == .ignored)
        p.flush(now: .infinity)
        #expect(p.wrongCount == 0)
        #expect(p.nextTarget == 2)
    }

    /// A fifth or neighbor key in the same strike as the found key - before or after.
    @Test func sideReportsOfFoundStrikeAreNoMistakes() {
        var p = FindKeysProgress(step: Self.step([63, 66]))
        // A side note appears on a block before the correct key.
        #expect(p.register(62, at: 0.98) == .held)
        #expect(p.register(63, at: 1.0) == .found(0))
        // Quint (A♯4 to D♯4) right after that.
        #expect(p.register(70, at: 1.01) == .ignored)
        p.flush(now: .infinity)
        #expect(p.wrongCount == 0)
    }

    /// Press the last key found again (release tail, let go) and its octave shortly after.
    @Test func repeatsAndRingingOfLastKeyAreNoMistakes() {
        var p = FindKeysProgress(step: Self.step([36, 96, 60]))
        _ = p.register(36, at: 1.0)
        #expect(p.register(36, at: 1.45) == .ignored)
        #expect(p.register(48, at: 1.6) == .ignored)
        #expect(p.register(55, at: 1.7) == .ignored)   // Twelfth (partial)
        p.flush(now: .infinity)
        #expect(p.wrongCount == 0)
        #expect(p.register(96, at: 3.0) == .found(1))
    }

    @Test func realWrongKeyCountsOnceAfterItsWindow() {
        var p = FindKeysProgress(step: Self.step([60, 62]))
        _ = p.register(60, at: 1.0)
        #expect(p.register(65, at: 2.0) == .held)
        #expect(p.flush(now: 2.05).isEmpty)          // // strike window is still running
        // The same wrong key again: You record the first error (later strike), but you don't count it as new
        // yourself.
        #expect(p.register(65, at: 2.3) == .ignored)
        #expect(p.wrongCount == 1)
        #expect(p.committedWrong.map(\.midi) == [65])
        // Two error messages of the same strike is an error.
        #expect(p.register(70, at: 4.0) == .held)
        #expect(p.register(71, at: 4.03) == .ignored)
        p.flush(now: .infinity)
        #expect(p.wrongCount == 2)
    }

    /// "Every octave counts": The octave of the just found key is not an error (Version 4 counted every
    /// octave notification as another “wrong” one). The most recently found key is not expected, but it
    /// sounds correct: Otherwise, a low target key would no longer have its octave (Review "All Cs
    /// downward" stuck at C2).
    @Test func lastFoundKeyIsRingingNotExpected() {
        var p = FindKeysProgress(step: Self.step([60, 48, 36]))
        _ = p.register(60, at: 1.0)
        _ = p.register(48, at: 2.0)
        #expect(p.expectedKeys == [36])
        #expect(p.ringingKeys == [48])
        // C2 comes out as C3 on the keyboard; the filter converts it to the expected C2.
        #expect(p.register(36, at: 3.0) == .found(2))
        #expect(p.ringingKeys.isEmpty)
    }

    /// A possible error is confirmed as soon as a report of a later strike comes in - even if the reports
    /// arrive late.
    @Test func laterStrikeCommitsEarlierMistake() {
        var p = FindKeysProgress(step: Self.step([60, 62]))
        _ = p.register(60, at: 1.0)
        #expect(p.register(65, at: 2.0) == .held)
        #expect(p.wrongCount == 0)
        #expect(p.register(62, at: 2.5) == .found(1))
        #expect(p.wrongCount == 1)
        // Supplementary entry and correct key in the same (delayed) block: no error.
        var q = FindKeysProgress(step: Self.step([62, 63]))
        _ = q.register(62, at: 0.5)
        #expect(q.register(61, at: 0.98) == .held)
        #expect(q.register(63, at: 1.0) == .found(1))
        #expect(q.wrongCount == 0)
    }

    /// Partial display for lower notes only for fixed keys: If it were "every octave counts," then C♯4,
    /// A♯4, C♯5... would be hits for F♯ (partials of F♯2/F♯3).
    @Test func partialMatchesOnlyForFixedKeys() {
        #expect(FindKeysProgress(step: Self.step([36, 48])).allowsPartialMatches)
        #expect(!FindKeysProgress(step: Self.step([66, 68], anyOctave: true)).allowsPartialMatches)
    }

    /// Deep target layers only explain their partials if their tone class is reported in the block: A clearly
    /// played G4 in the quiz “Play a C” remains a wrong key.
    @Test func partialSourcesOnlyWhenTheirPitchClassIsReported() {
        let p = FindKeysProgress(step: Self.step([60], anyOctave: true))
        #expect(p.partialSources == [36, 48])
        #expect(FindKeysProgress.activeSources(p.partialSources, reported: [67]).isEmpty)
        #expect(FindKeysProgress.activeSources(p.partialSources, reported: [48, 55]) == [36, 48])
        #expect(FindKeysProgress(step: Self.step([60])).partialSources.isEmpty)
    }

    @Test func anyOctaveIgnoresOctavesOfFoundKey() {
        var p = FindKeysProgress(step: Self.step([66, 68], anyOctave: true))
        #expect(p.expectedKeys.contains(54) && p.expectedKeys.contains(78))
        #expect(p.register(66, at: 1.0) == .found(0))
        #expect(p.register(78, at: 1.02) == .ignored)
        #expect(p.register(54, at: 1.5) == .ignored)
        #expect(p.register(80, at: 2.5) == .found(1))
        #expect(p.wrongCount == 0)
    }

    /// If the same key comes up as the next target, a new strike counts – but no double.
    @Test func repeatedTargetNeedsNewStrike() {
        var p = FindKeysProgress(step: Self.step([60, 60, 62]))
        _ = p.register(60, at: 1.0)
        #expect(p.register(60, at: 1.1) == .ignored)
        #expect(p.register(60, at: 1.6) == .found(1))
        #expect(p.register(62, at: 2.4) == .found(2))
    }

    /// A strike achieves at most one goal: The octave of C2 is not already the next goal C3.
    @Test func octaveArtifactDoesNotFindNextTarget() {
        var p = FindKeysProgress(step: Self.step([36, 48, 60]))
        _ = p.register(36, at: 1.0)
        #expect(p.register(48, at: 1.03) == .ignored)
        #expect(p.register(48, at: 1.15) == .ignored)
        #expect(p.register(48, at: 1.9) == .found(1))
    }

    @Test func unorderedStepCountsAnyOpenTarget() {
        var p = FindKeysProgress(step: Self.step([60, 64, 67], ordered: false))
        #expect(p.nextTarget == nil)
        #expect(p.register(67, at: 1.0) == .found(2))
        #expect(p.register(60, at: 2.0) == .found(0))
        #expect(p.expectedKeys.contains(64))
        #expect(p.register(64, at: 3.0) == .found(1))
        #expect(p.isComplete)
    }

    @Test func completionCommitsPendingMistakesAndResetClears() {
        var p = FindKeysProgress(step: Self.step([60, 62]))
        _ = p.register(60, at: 1.0)
        #expect(p.register(69, at: 2.0) == .held)
        #expect(p.register(62, at: 3.0) == .found(1))
        #expect(p.wrongCount == 1)
        #expect(p.register(64, at: 4.0) == .complete)
        p.reset()
        #expect(p.foundCount == 0 && p.wrongCount == 0 && !p.isComplete)
    }
}
