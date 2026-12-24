import Foundation

/// Common thresholds for comparison with the submission.
public struct JudgeParameters: Sendable, Hashable {
    /// Minimum onset strength for an expected tone (prior knowledge ⇒ low).
    public var expectedThreshold: Float = 0.3
    /// Minimum onset strength to report an unexpected tone as an error (high so that overtones, reverb, and
    /// noise don't trigger false alarms).
    public var unexpectedThreshold: Float = 0.6
    /// Intervals (semitones) in which an unexpected tone is considered the overtone of a lower-sounding note:
    /// partials 2–8 (octave, duodecimal, double octave, third/fifth/seventh over two octaves, three octaves).
    /// Earlier versions: C3 appeared as E5 (+28).
    public var harmonicIntervals: Set<Int> = [12, 19, 24, 28, 31, 34, 36]
    /// Wait time before an unexpected tone is considered an error (for overtones that are reported a frame
    /// before the root note).
    public var wrongNoteDelay: Double = 0.08
    /// Expected notes that could themselves be an overtone/sub-octave of another chord tone (e.g. G4 above
    /// C3) need more evidence — otherwise a missing chord tone would be "replaced" by the overtone. Measured:
    /// the artifacts are often as strong (≥ 0.6) as real notes; a higher threshold rejected real bass notes
    /// without preventing the confusion. The default is therefore `expectedThreshold` (off). See
    /// docs/PROTOTYPE-RECOGNITION.md.
    public var ambiguousExpectedThreshold: Float = 0.3
    /// Small keyboard speakers hardly radiate low fundamentals; the model then often hears the octave above.
    /// Below this key, "recognized one octave higher" counts as a hit in microphone mode. Off (nil) in cable
    /// mode.
    public var bassOctaveToleranceBelow: Int? = 48
    /// Expected tones below this key (microphone mode) can also be detected through one of its higher
    /// partials (`bassHarmonicIntervals`) if their root note is not reported itself – small keyboard speakers
    /// barely emit it (earlier versions: C3 as E5 is heard). No octave: playing C3 instead of C4 should still
    /// stand out. nil = off (cable mode).
    public var bassHarmonicToleranceBelow: Int? = 60
    public var bassHarmonicIntervals: [Int] = [19, 24, 28, 31]
    /// Minimum confidence of a note that counts for a low expected key *through a partial*. Higher than
    /// `expectedThreshold`: a noise with a pitch (a squeaking chair) should not count as “C2 through G3” by
    /// accident.
    public var bassHarmonicMinimumConfidence: Float = 0.5
    /// Second approach for unexpected notes (wrong keys): moderate onset confidence (≥ this value) *and*
    /// strong own activation (`sustain` ≥ `sustainedUnexpectedMinimum`). nil = off. Round 9
    /// (`tools/diag-eval`, `diag-mistakes`, 292 real strikes played as wrong keys): Real wrong keys usually
    /// failed due to confidence (median 0.58), especially in the lowest octave. With 0.4 + sustain 0.6, 13
    /// more cases are counted, without additional false “side effects” during correct playing or due to
    /// noises – unlike a lower threshold alone (0.6: +1 false “side effect”; 0.5: noises trigger).
    public var sustainedUnexpectedConfidence: Float?
    public var sustainedUnexpectedMinimum: Float = 0.6

    public init() {}

    /// Can a tone count as unexpected (wrong keys)? Never, if uncertain; otherwise from `unexpectedThreshold`
    /// or via the second path (`sustainedUnexpectedConfidence`).
    public func acceptsUnexpected(_ e: NoteEvent) -> Bool {
        guard !e.uncertain else { return false }
        if e.confidence >= unexpectedThreshold { return true }
        if let c = sustainedUnexpectedConfidence, e.confidence >= c, e.sustain >= sustainedUnexpectedMinimum { return true }
        return false
    }

    /// Thresholds for the lesson tasks "Find keys" and Quiz by key: second way for wrong keys (see
    /// `sustainedUnexpectedConfidence`) and - for "every octave counts" - no partial representation of
    /// lower targets (`FindKeysProgress.allowsPartialMatches`).
    public func forFindKeys(partialMatches: Bool) -> JudgeParameters {
        var p = self
        p.sustainedUnexpectedConfidence = 0.4
        p.sustainedUnexpectedMinimum = 0.6
        if !partialMatches { p.bassHarmonicToleranceBelow = nil }
        return p
    }

    /// Is an unexpected tone likely a recognition artifact?
    /// - Overtone (12/19/24 half tones above a sounding or played tone),
    /// - Below the octave of an actually played note (the model additionally reports the lower octave for
    ///   some timbres), except with very high confidence. Could the expected `midi` note be mimicked by other
    ///   notes from the `others` set? Forms a recognized note that matches the expected one (bass octave
    ///   tolerance).
    public func mapToExpected(_ midi: Int, expected: Set<Int>) -> Int? {
        if expected.contains(midi) { return midi }
        if let limit = bassOctaveToleranceBelow, expected.contains(midi - 12), midi - 12 < limit { return midi - 12 }
        if let limit = bassHarmonicToleranceBelow {
            for iv in bassHarmonicIntervals where expected.contains(midi - iv) && midi - iv < limit { return midi - iv }
        }
        return nil
    }

    /// Can an event count over the bass partial tolerance (not octave) for `mapped`?
    public func mappingIsCredible(_ e: NoteEvent, to mapped: Int) -> Bool {
        let interval = e.midi - mapped
        guard interval != 0, interval != 12 else { return true }
        return !e.uncertain && e.confidence >= bassHarmonicMinimumConfidence
    }

    /// How should a tone that is partially marked by the tracker be evaluated? `nil` = ignore (never wrong,
    /// never correct); otherwise the expected key for which it counts.
    ///
    /// If both the note *and* the fundamental are expected (chord with a doubled bass such as F2–F3–A3–C4),
    /// it counts like any expected note: real chord tones above the bass often have only a weak activation,
    /// and a partial cannot be told apart from the played note here (known limit, see
    /// docs/PROTOTYPE-RECOGNITION.md). If the fundamental is not expected (wrong bass key), it does not
    /// count.
    public func ghostCounts(_ e: NoteEvent, expected: Set<Int>) -> Int? {
        guard let base = e.ghostOf else { return nil }
        if expected.contains(e.midi), expected.contains(base), max(e.confidence, e.activation) >= expectedThreshold { return e.midi }
        return nil
    }

    /// Intervals of the partials 2–4 (octave, duodecimal, double octave), which can conceal a root note.
    public static let maskingPartials = [12, 19, 24]

    /// Low expected notes that cannot be heard on their own at the microphone: the small speaker hardly
    /// radiates their fundamental, and their partials 2–4 are themselves expected notes of the same chord.
    ///
    /// Earlier versions, “Chords with Bass”: F2 F3 C4 F4 A4 were not recognized twice (33 s and 13 s tried in
    /// vain) – F3, C4, F4 and A4 are exactly the partials 2–5 of F2, and the fingering sounds practically the
    /// same with and without F2. For C2 C3 C4 E4 G4, however, G3 (partial 3) reveals the bass. Such notes are
    /// considered played as soon as their partials 2–4 are heard – in doubt for the player; a missing, hidden
    /// bass note is therefore not noticeable (known limit). In cable mode (`bassHarmonicToleranceBelow ==
    /// nil`) off: The root note is audible there.
    public func maskedBassNotes(in expected: Set<Int>) -> Set<Int> {
        guard let limit = bassHarmonicToleranceBelow else { return [] }
        return expected.filter { m in m < limit && Self.maskingPartials.allSatisfy { expected.contains(m + $0) } }
    }

    public func isAmbiguousExpected(_ midi: Int, among others: Set<Int>) -> Bool {
        others.contains { o in o != midi && (harmonicIntervals.contains(midi - o) || o - midi == 12) }
    }

    /// Is a weakly recognized note just the overblowing of a much more strongly recognized neighboring note
    /// (1–2 half steps, same strike)? Then it does not count as played. Example: F4 played instead of E4, the
    /// model additionally reports E4 with 0.30 – without this rule that would be “correct.”
    public func isNeighborGhost(_ e: NoteEvent, among events: [NoteEvent], expected: Set<Int>) -> Bool {
        let evidence = max(e.confidence, e.activation)
        return events.contains { n in
            n.kind == .on && !expected.contains(n.midi) && (1...2).contains(abs(n.midi - e.midi))
                && abs(n.time - e.time) <= 0.05 && n.confidence >= unexpectedThreshold && evidence < 0.5 * n.confidence
        }
    }

    /// Subharmonics the model invents for played notes (sub-octave, sub-twelfth, double sub-octave). Real
    /// recordings: A2 for A3, F4 for C6.
    public var subharmonicIntervals: Set<Int> = [12, 19, 24]
    /// An unexpected pitch a fifth above a much stronger pitch of the same strike is considered an artifact
    /// if its activation (`sustain`) remains below this proportion of its activation. It is the 3rd partial
    /// of the suboctave that the model is listening to. Earlier versions: D♯4 played, additionally A♯4 (0.30 to
    /// 0.75) as “wrong”. nil = off.
    public var fifthArtifactRatio: Float? = 0.6

    public func isHarmonicArtifact(_ midi: Int, confidence: Float, of sounding: Set<Int>, played: Set<Int>) -> Bool {
        if sounding.contains(where: { harmonicIntervals.contains(midi - $0) }) { return true }
        if confidence < 0.9 && played.contains(where: { subharmonicIntervals.contains($0 - midi) }) { return true }
        return false
    }

    /// Generous at the beginning, stricter with growing stage.
    public static func forLevel(_ level: Int) -> JudgeParameters {
        var p = JudgeParameters()
        p.unexpectedThreshold = level < 2 ? 0.7 : 0.6
        return p
    }
}

// MARK: - Simple tasks

/// Filters for tasks without step logic (find keys, quiz by key, listening test): Which recognized tones
/// count as "played"?
///
/// The same asymmetric rules as `StepJudge`: expected notes need little evidence (and in microphone mode the
/// bass octave tolerance applies), unexpected ones a lot; overtones and sub-octaves of notes just played or
/// still sounding do not count. Without this filter every raw report would count as a mistake – a single note
/// would often give several wrong keys.
public struct ExpectationFilter: Sendable {
    public var parameters: JudgeParameters
    /// As long as an accepted tone is valid as "played straight" (overtone test).
    public var recentWindow: Double = 0.4
    private var recent: [(midi: Int, time: Double)] = []

    public init(parameters: JudgeParameters) { self.parameters = parameters }

    /// Accepted tones (MIDI, expected, if applicable, displayed according to the expected octave), in order
    /// of performance.
    ///
    /// Two passes over the block: first the credible notes are collected, then the unexpected ones are
    /// checked against *all* of them. If an overtone or sub-octave arrived one frame before the actual note,
    /// it would otherwise count as “wrong” (real recordings: D♯6 before D♯4, A2 before A3).
    public mutating func accept(_ events: [NoteEvent], expected: Set<Int>, sounding: Set<Int>) -> [Int] {
        evaluate(events, expected: expected, sounding: sounding).compactMap(\.counted)
    }

    /// Decision per event (for evaluations): `counted` = which key it counts as (nil = not).
    public struct Decision: Sendable {
        public var event: NoteEvent
        public var counted: Int?
        /// Counted as played, but was not expected (“wrong”).
        public var unexpected: Bool
    }

    /// Like `accept`, but each note-on event provides the decision.
    public mutating func evaluate(_ events: [NoteEvent], expected: Set<Int>, sounding: Set<Int>) -> [Decision] {
        let ons = events.filter { $0.kind == .on }.sorted { ($0.time, $0.midi) < ($1.time, $1.midi) }
        // Credible tones of this block: expected with enough evidence and sure unexpected.
        var batch: [Int: NoteEvent] = [:]
        for e in ons where !e.isTentative {
            let credible = parameters.mapToExpected(e.midi, expected: expected) == e.midi
                ? max(e.confidence, e.activation) >= parameters.expectedThreshold
                : parameters.acceptsUnexpected(e)
            if credible, (batch[e.midi]?.sustain ?? -1) < e.sustain { batch[e.midi] = e }
        }
        var out: [Decision] = []
        for e in ons {
            recent.removeAll { e.time - $0.time > recentWindow }
            if e.ghostOf != nil {
                // Partial of another tone: never "played," except as an expected chord tone with its own
                // power.
                let m = parameters.ghostCounts(e, expected: expected)
                if let m { recent.append((m, e.time)) }
                out.append(Decision(event: e, counted: m, unexpected: false))
                continue
            }
            let evidence = max(e.confidence, e.activation)
            if let mapped = parameters.mapToExpected(e.midi, expected: expected), evidence >= parameters.expectedThreshold,
               parameters.mappingIsCredible(e, to: mapped) {
                // Just overlapping a much more reported wrong neighbor key (played B4 instead of C5, C5
                // weakly reported)? No match – as in `StepJudge`/`TempoJudge`. In mixed real
                // strikes, such wrong neighbor keys were counted as “found”.
                if parameters.isNeighborGhost(e, among: ons, expected: expected) {
                    out.append(Decision(event: e, counted: nil, unexpected: false))
                    continue
                }
                recent.append((mapped, e.time))
                out.append(Decision(event: e, counted: mapped, unexpected: false))
                continue
            }
            guard parameters.acceptsUnexpected(e),
                  !isExplained(e, expected: expected, sounding: sounding, batch: batch) else {
                out.append(Decision(event: e, counted: nil, unexpected: false))
                continue
            }
            recent.append((e.midi, e.time))
            out.append(Decision(event: e, counted: e.midi, unexpected: true))
        }
        return out
    }

    /// Is an unexpected tone explained by other tones? The overtone of a lower, more credible tone (sounding,
    /// played straight, or in the same octave) or the lower tone of a *stronger* higher tone. The strength
    /// condition prevents two true false tones in an octave distance from "explaining each other away."
    private func isExplained(_ e: NoteEvent, expected: Set<Int>, sounding: Set<Int>, batch: [Int: NoteEvent]) -> Bool {
        let recentMidis = Set(recent.map(\.midi))
        // A deeper tone of the block, which `e` itself explains as a sub-tone artifact, does not serve as the
        // root note for `e`: Otherwise, they would cancel each other out and the strike would be completely
        // lost (Review G♯2 weak + G♯3 strong in free playing, e.g., first rhythm tap).
        let batchLower = batch.filter { m, other in
            m < e.midi && !(isSubharmonicArtifact(other, of: e) && parameters.mapToExpected(m, expected: expected) == nil)
        }.keys
        let lower = sounding.union(recentMidis).union(batchLower)
        if lower.contains(where: { parameters.harmonicIntervals.contains(e.midi - $0) }) { return true }
        guard e.confidence < 0.9 else { return false }
        // Quintal above a much stronger *expected* tone of the same block (Earlier versions: D♯4 with A♯4).
        // Only there: In free playing, a softer quintal can also be played.
        if let ratio = parameters.fifthArtifactRatio, batch.contains(where: { m, other in
            e.midi - m == 7 && e.sustain < ratio * other.sustain && parameters.mapToExpected(m, expected: expected) != nil
        }) { return true }
        if recentMidis.contains(where: { parameters.subharmonicIntervals.contains($0 - e.midi) }) { return true }
        return batch.values.contains { isSubharmonicArtifact(e, of: $0) }
    }

    /// Is `low` a sub-tone artifact of the stronger higher tone `high` (sub-octave, -duodecimal, double
    /// sub-octave; not very sure)?
    private func isSubharmonicArtifact(_ low: NoteEvent, of high: NoteEvent) -> Bool {
        high.midi > low.midi && parameters.subharmonicIntervals.contains(high.midi - low.midi)
            && high.sustain >= low.sustain && low.confidence < 0.9
    }
}

// MARK: - Wait mode

/// A step in waiting mode: simultaneously striking tones.
public struct ExpectedStep: Sendable, Hashable {
    public var id: Int
    public var midis: Set<Int>
    public init(id: Int, midis: Set<Int>) { self.id = id; self.midis = midis }
}

public enum StepVerdict: Sendable, Hashable {
    /// All notes correct. `spread` = time between the first and last note (chord simultaneity).
    case correct(stepID: Int, spread: Double, time: Double)
    /// At least one wrong note. `octaveMistakes` = wrong notes exactly one octave next to a missing one.
    case wrong(stepID: Int, wrong: Set<Int>, correctSoFar: Set<Int>, octaveMistakes: Set<Int>, time: Double)
    /// Not all notes (e.g., incomplete chord) within the time window.
    case incomplete(stepID: Int, missing: Set<Int>, played: Set<Int>, time: Double)
}

/// Rate the waiting mode: The app waits until the current step has been played correctly.
public final class StepJudge {
    public var parameters: JudgeParameters
    /// Time in which all the notes of an chord must arrive (beginners play easily arpeggiated).
    public var chordWindow: Double = 0.5
    /// After the first tone, wait for further tones/overtones for so long before deciding.
    public var settleWindow: Double = 0.09

    public private(set) var step: ExpectedStep?
    private var stepStart: Double = 0
    /// From when strikes count for the current step: shortly after the last strike of the previously
    /// completed step – not only from the moment of the judgment. The judgment is made through recognition
    /// and confirmation ~0.2 seconds after the strike; otherwise, quickly played subsequent notes would be
    /// lost.
    private var acceptFrom: Double = 0
    private var lastCompletionOnset: Double?
    private var previousStepMidis: Set<Int> = []
    private var windowStart: Double?
    private var hits: [Int: Double] = [:]
    private var candidates: [(midi: Int, time: Double, conf: Float)] = []
    /// Sounds that still sounded when changing steps (release tail is not a bug).
    private var ringingAtStart: Set<Int> = []
    /// For live display: the last tones included in this step were.
    public private(set) var heardNow: Set<Int> = []
    /// Diagnosis: discarded ambiguous candidates (pitch, evidence).
    public private(set) var ambiguousLog: [(Int, Float)] = []
    /// Strongest onset evidence per key (last seconds): only notes heard credibly may “explain” others as
    /// their overtones. Otherwise a weak ghost sub-octave (F3 while F4 was played) turns the real wrong note
    /// into an overtone – with the confirmation delay of the tracker both arrive at the same time, and
    /// exactly that happened in the simulation.
    private var recentConfidence: [Int: (conf: Float, time: Double)] = [:]

    public init(parameters: JudgeParameters = .init()) { self.parameters = parameters }

    public func setStep(_ s: ExpectedStep?, at time: Double, sounding: Set<Int> = []) {
        previousStepMidis = step?.midis ?? []
        ringingAtStart = sounding.union(previousStepMidis)
        step = s
        stepStart = time
        acceptFrom = lastCompletionOnset.map { min(time, $0 + 0.05) } ?? time
        lastCompletionOnset = nil
        clearCollection()
    }

    private func clearCollection() {
        windowStart = nil
        hits = [:]
        candidates = []
        heardNow = []
    }

    /// Processes recognition events; `sounding` = notes still sounding (for the overtone check).
    public func handle(_ events: [NoteEvent], sounding: Set<Int>) -> [StepVerdict] {
        guard let step else { return [] }
        for e in events where e.kind == .on {
            if (recentConfidence[e.midi]?.conf ?? 0) < e.confidence || e.time - (recentConfidence[e.midi]?.time ?? 0) > 1.5 {
                recentConfidence[e.midi] = (e.confidence, e.time)
            }
        }
        for var e in events where e.kind == .on {
            if e.ghostOf != nil {
                guard let m = parameters.ghostCounts(e, expected: step.midis), e.time >= acceptFrom - 0.02 else {
                    ambiguousLog.append((e.midi, max(e.confidence, e.activation)))
                    continue
                }
                if hits[m] == nil { hits[m] = e.time }
                heardNow.insert(m)
                if windowStart == nil { windowStart = e.time }
                continue
            }
            if let mapped = parameters.mapToExpected(e.midi, expected: step.midis), mapped != e.midi, hits[mapped] == nil {
                e.midi = mapped
            }
            // Ignore the lagger of the previous step.
            if e.time < acceptFrom + 0.06 && previousStepMidis.contains(e.midi) && !step.midis.contains(e.midi) { continue }
            if e.time < acceptFrom - 0.02 { continue }
            if step.midis.contains(e.midi) {
                let ambiguous = parameters.isAmbiguousExpected(e.midi, among: step.midis)
                let evidence = max(e.confidence, e.activation)
                guard evidence >= (ambiguous ? parameters.ambiguousExpectedThreshold : parameters.expectedThreshold),
                      !parameters.isNeighborGhost(e, among: events, expected: step.midis) else {
                    ambiguousLog.append((e.midi, evidence))
                    continue
                }
                if hits[e.midi] == nil { hits[e.midi] = e.time }
                heardNow.insert(e.midi)
                if windowStart == nil { windowStart = e.time }
            } else if e.confidence >= parameters.unexpectedThreshold && !e.uncertain {
                // release tail/New triggering of a sound that had already sounded before: value as an error
                // only with a very clear new strike.
                if ringingAtStart.contains(e.midi) && e.time - stepStart < 1.0 && e.confidence < 0.85 { continue }
                candidates.append((e.midi, e.time, e.confidence))
                if windowStart == nil { windowStart = e.time }
            }
        }
        return evaluate(now: events.last?.time ?? stepStart, sounding: sounding)
    }

    /// Call regularly (e.g., per frame) so that time windows expire.
    public func tick(time: Double, sounding: Set<Int>) -> [StepVerdict] {
        evaluate(now: time, sounding: sounding)
    }

    private func evaluate(now: Double, sounding: Set<Int>) -> [StepVerdict] {
        guard let step, let w0 = windowStart else { return [] }
        let settled = now - w0 >= settleWindow
        guard settled else { return [] }
        // Overtones of already played/sounding notes are not errors - but only reliably heard notes count as
        // root note (see `recentConfidence`).
        let credible = sounding.filter { m in
            hits[m] != nil || ringingAtStart.contains(m)
                || (recentConfidence[m].map { $0.conf >= parameters.unexpectedThreshold && now - $0.time < 1.5 } ?? false)
        }
        let lower = Set(hits.keys).union(credible).union(candidates.map(\.midi))
        let wrong = Set(candidates.filter { c in
            !parameters.isHarmonicArtifact(c.midi, confidence: c.conf, of: lower, played: Set(hits.keys))
                && now - c.time >= parameters.wrongNoteDelay
        }.map(\.midi))
        // Hidden bass notes (`maskedBassNotes`) are considered played as soon as their partials 2–4 are
        // heard.
        for m in parameters.maskedBassNotes(in: step.midis) where hits[m] == nil {
            let times = JudgeParameters.maskingPartials.compactMap { hits[m + $0] }
            if times.count == JudgeParameters.maskingPartials.count { hits[m] = times.max() }
        }
        let played = Set(hits.keys)
        if !wrong.isEmpty {
            let missing = step.midis.subtracting(played)
            let octave = wrong.filter { w in missing.contains { abs($0 - w) == 12 } }
            clearCollection()
            return [.wrong(stepID: step.id, wrong: wrong, correctSoFar: played, octaveMistakes: octave, time: now)]
        }
        if step.midis.isSubset(of: played) {
            // Only decide when possible unsuccessful candidates have finished their waiting time.
            if candidates.contains(where: { now - $0.time < parameters.wrongNoteDelay }) { return [] }
            let times = step.midis.compactMap { hits[$0] }
            let spread = (times.max() ?? 0) - (times.min() ?? 0)
            lastCompletionOnset = times.max()
            clearCollection()
            return [.correct(stepID: step.id, spread: spread, time: now)]
        }
        if now - w0 > chordWindow {
            let missing = step.midis.subtracting(played)
            clearCollection()
            return [.incomplete(stepID: step.id, missing: missing, played: played, time: now)]
        }
        return []
    }
}

// MARK: - Tempo-Modus

/// An expected note in tempo mode (time on the audio time axis, latency compensated).
public struct ExpectedNote: Sendable, Hashable {
    public var id: Int
    public var midi: Int
    public var time: Double
    public var duration: Double
    public init(id: Int, midi: Int, time: Double, duration: Double) {
        self.id = id
        self.midi = midi
        self.time = time
        self.duration = duration
    }
}

public enum TempoFeedback: Sendable, Hashable {
    /// Hit; `deviation` < 0 = too early, > 0 = too late (seconds).
    case hit(noteID: Int, midi: Int, deviation: Double)
    case missed(noteID: Int, midi: Int)
    /// Wrong note; `octaveOf` = ID of an expected note that is one octave away.
    case wrong(midi: Int, time: Double, octaveOf: Int?)
}

/// Time windows for timing assessment.
public struct TimingWindows: Sendable, Hashable {
    /// Too early/too late to still count as a hit.
    public var early: Double
    public var late: Double
    /// Within this, the strike is considered "in time".
    public var good: Double

    public init(early: Double, late: Double, good: Double) {
        self.early = early
        self.late = late
        self.good = good
    }

    /// Generous for beginners, tighter with growing stage.
    public static func forLevel(_ level: Int) -> TimingWindows {
        switch level {
        case ..<2: return TimingWindows(early: 0.25, late: 0.30, good: 0.12)
        case 2..<4: return TimingWindows(early: 0.18, late: 0.22, good: 0.09)
        case 4..<6: return TimingWindows(early: 0.14, late: 0.16, good: 0.07)
        default: return TimingWindows(early: 0.11, late: 0.12, good: 0.05)
        }
    }
}

/// Rate the tempo mode: Music continues to play, and each note is scored for pitch and timing.
public final class TempoJudge {
    public var parameters: JudgeParameters
    public var windows: TimingWindows

    private let expected: [ExpectedNote]
    private var matched: [Int: Double] = [:]
    private var reportedMissed: Set<Int> = []
    private var pendingWrong: [(midi: Int, time: Double, conf: Float)] = []
    /// Sounds played by the app itself (accompaniment/preview) that are not allowed to be evaluated as the
    /// user's play.
    private var selfSounds: [ExpectedNote]
    public private(set) var feedback: [TempoFeedback] = []
    /// Strongest onset evidence per key (such as `StepJudge.recentConfidence`).
    private var recentConfidence: [Int: (conf: Float, time: Double)] = [:]

    public init(expected: [ExpectedNote], selfSounds: [ExpectedNote] = [],
                parameters: JudgeParameters = .init(), windows: TimingWindows = .forLevel(0)) {
        self.expected = expected.sorted { $0.time < $1.time }
        self.selfSounds = selfSounds
        self.parameters = parameters
        self.windows = windows
    }

    public func addSelfSounds(_ notes: [ExpectedNote]) { selfSounds += notes }

    private func isSelfSound(_ midi: Int, at t: Double) -> Bool {
        selfSounds.contains { s in
            let related = s.midi == midi || parameters.harmonicIntervals.contains(midi - s.midi)
            return related && t >= s.time - 0.05 && t <= s.time + max(0.25, min(s.duration, 1.5))
        }
    }

    public func handle(_ events: [NoteEvent], sounding: Set<Int>) -> [TempoFeedback] {
        var out: [TempoFeedback] = []
        for e in events where e.kind == .on {
            if (recentConfidence[e.midi]?.conf ?? 0) < e.confidence || e.time - (recentConfidence[e.midi]?.time ?? 0) > 1.5 {
                recentConfidence[e.midi] = (e.confidence, e.time)
            }
        }
        for var e in events where e.kind == .on {
            if isSelfSound(e.midi, at: e.time) { continue }
            let open = Set(expected.filter { matched[$0.id] == nil && abs($0.time - e.time) <= windows.late }.map(\.midi))
            if e.ghostOf != nil {
                // Partial of another tone: never wrong; hits only as the expected chord tone with its own
                // power.
                guard let m = parameters.ghostCounts(e, expected: open) else { continue }
                e.midi = m
            } else if !open.contains(e.midi), let mapped = parameters.mapToExpected(e.midi, expected: open) {
                e.midi = mapped
            }
            // Nearest, still open expected note of the same pitch in the window.
            let candidates = expected.filter {
                $0.midi == e.midi && matched[$0.id] == nil && !reportedMissed.contains($0.id)
                    && e.time >= $0.time - windows.early && e.time <= $0.time + windows.late
            }
            let simultaneous = Set(expected.filter { abs($0.time - e.time) <= windows.late }.map(\.midi))
            let needed = parameters.isAmbiguousExpected(e.midi, among: simultaneous)
                ? parameters.ambiguousExpectedThreshold : parameters.expectedThreshold
            let ghost = parameters.isNeighborGhost(e, among: events, expected: Set(candidates.map(\.midi)))
            if max(e.confidence, e.activation) >= needed, !ghost,
               let best = candidates.min(by: { abs($0.time - e.time) < abs($1.time - e.time) }) {
                matched[best.id] = e.time
                out.append(.hit(noteID: best.id, midi: best.midi, deviation: e.time - best.time))
            } else if e.confidence >= parameters.unexpectedThreshold && !e.uncertain {
                pendingWrong.append((e.midi, e.time, e.confidence))
            }
        }
        out += flush(now: events.last?.time ?? 0, sounding: sounding)
        feedback += out
        return out
    }

    public func tick(time: Double, sounding: Set<Int>) -> [TempoFeedback] {
        var out = flush(now: time, sounding: sounding)
        for n in expected where matched[n.id] == nil && !reportedMissed.contains(n.id) && time > n.time + windows.late {
            // Hidden bass note (`maskedBassNotes`): is considered hit when its partials 2–4 – even expected
            // notes of the same chord – have been hit.
            let chord = expected.filter { abs($0.time - n.time) < 0.02 }
            if parameters.maskedBassNotes(in: Set(chord.map(\.midi))).contains(n.midi) {
                let partials = chord.filter { JudgeParameters.maskingPartials.contains($0.midi - n.midi) }
                let times = partials.compactMap { matched[$0.id] }
                if !times.isEmpty, times.count == partials.count {
                    matched[n.id] = times.max()
                    out.append(.hit(noteID: n.id, midi: n.midi, deviation: times.reduce(0, +) / Double(times.count) - n.time))
                    continue
                }
            }
            reportedMissed.insert(n.id)
            out.append(.missed(noteID: n.id, midi: n.midi))
        }
        feedback += out
        return out
    }

    private func flush(now: Double, sounding: Set<Int>) -> [TempoFeedback] {
        var out: [TempoFeedback] = []
        var remaining: [(midi: Int, time: Double, conf: Float)] = []
        for w in pendingWrong {
            guard now - w.time >= parameters.wrongNoteDelay else { remaining.append(w); continue }
            // Overtone of an expected (struck) or sounding note?
            let recentHits = expected.filter { matched[$0.id].map { abs($0 - w.time) < 0.2 } ?? false }.map(\.midi)
            let credible = sounding.filter { m in
                recentHits.contains(m)
                    || (recentConfidence[m].map { $0.conf >= parameters.unexpectedThreshold && now - $0.time < 1.5 } ?? false)
            }
            let lower = Set(recentHits).union(credible)
            if parameters.isHarmonicArtifact(w.midi, confidence: w.conf, of: lower, played: Set(recentHits)) { continue }
            let octave = expected.first {
                abs($0.midi - w.midi) == 12 && matched[$0.id] == nil && abs($0.time - w.time) <= windows.late
            }?.id
            out.append(.wrong(midi: w.midi, time: w.time, octaveOf: octave))
        }
        pendingWrong = remaining
        return out
    }

    /// Summary for stars/statistics.
    public var summary: TempoSummary {
        var hits = 0, good = 0, missed = 0, wrong = 0
        var deviations: [Double] = []
        for f in feedback {
            switch f {
            case .hit(_, _, let d):
                hits += 1
                deviations.append(d)
                if abs(d) <= windows.good { good += 1 }
            case .missed: missed += 1
            case .wrong: wrong += 1
            }
        }
        return TempoSummary(expected: expected.count, hits: hits, onTime: good, missed: missed, wrong: wrong,
                            meanDeviation: deviations.isEmpty ? 0 : deviations.reduce(0, +) / Double(deviations.count),
                            deviations: deviations)
    }
}

public struct TempoSummary: Sendable, Hashable {
    public var expected: Int
    public var hits: Int
    public var onTime: Int
    public var missed: Int
    public var wrong: Int
    public var meanDeviation: Double
    public var deviations: [Double]

    /// Percentage of correct notes, minus incorrect notes (never negative).
    public var accuracy: Double {
        guard expected > 0 else { return 1 }
        return max(0, (Double(hits) - 0.5 * Double(wrong)) / Double(expected))
    }

    /// Percentage of hits that were in time.
    public var timing: Double { hits == 0 ? 0 : Double(onTime) / Double(hits) }
}
