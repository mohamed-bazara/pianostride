import Foundation

/// `ExpectationFilter` with confirmation by sound template comparison (`StrikeVerdict`).
///
/// Why? The simple filter has to guess when Basic Pitch reports a strike only weakly or over an octave and
/// partials: expected keys need little evidence (tap sounds in test version 6 made an expected C3 green; a
/// wrongly played C4 counted over an uncertain G4 as the expected G4), unexpected a lot (in the lowest octave
/// only 2 of 5 wrong keys counted), and the bass representations make wrong low keys count as hits. The
/// comparison’s judgment tells for the same strike which key actually sounds.
///
/// Process (times on the clock from `NoteEvent.time`):
/// - `ingest` takes an event block like `ExpectationFilter.evaluate`. Only what is certain without a verdict
///   is decided at once; everything else waits per strike for its verdict.
/// - `resolve` takes verdicts and delivers the decisions of the affected strikes.
/// - `flush` decides on strikes whose waiting time has expired without a verdict, just like the simple
///   filter.
///
/// Rules per strike (events whose arrival times are ≤ `clusterWindow` apart). The values are aligned on the
/// benchmark (docs/BENCHMARK.md):
/// - Very confident direct hit (expected key reported by the player themselves, not uncertain, confidence ≥
///   `immediateHitConfidence`): immediately "found." For this strike, a later judgment no longer reports any
///   wrong keys. Everything below that waits—a squeaking chair reaches confidence 0.90.
/// - Verdict certain, key expected: “found” – even if Basic Pitch reported it only weakly.
/// - Verdict certain, key not expected: wrong key with the key of the verdict; whatever the simple filter
///   decided for this strike (also “found” through weak or mapped reports) is dropped.
/// - "Sound" judgment: Only very confident decisions remain. Shortly after a clear tone (`overlapWindow`), it
///   is only considered uncertain – the previous tone distorts the early window.
/// - Verdict uncertain, but very low similarity to every key (speaking, coughing; `lowSimilarityNoise`):
///   wrong keys only if very certain, no weak hits; solid direct hits stay. Not shortly after a clear note
///   and not when several keys are pressed at once.
/// - Judgment uncertain: Decisions remain; a weak expected hit counts only if the judgment calls the same key
///   the best or second-best. Two approaches make this a wrong key with the judgment key: Basic Pitch reports
///   the same unexpected key ("match"), or the early window clearly identifies a note and neither of the two
///   best keys is expected ("clear note of a foreign key"). If the simple filter itself already counts a
///   wrong key with a different key, it remains with that key.
/// - Two verdicts for a strike: the better one applies (safe before uncertain before noise). With
///   `secondVerdictGap`, an uncertain first verdict waits for the second one when the strike has messages for
///   which the comparison expects its own verdict – only then is a decision made.
/// - Precursor (`precursorWindow`): A safe wrong keys of a strike, followed shortly by another, awaits its
///   verdict. If the later strike reports the same wrong keys and is reported more strongly
///   (`precursorNeedsStrongerFollower`), the earlier one is discarded—both verdicts heard the same strike,
///   and the later one carries its time.
/// - Second verdict after note-on (`secondVerdictByNoteOn`): A verdict whose time coincides with a late
///   note-on of a waiting strike is its second verdict.
///
/// Without sound templates (`usesVerdicts == false`), the filter behaves exactly like `ExpectationFilter`:
/// `ingest` provides all decisions immediately.
public struct VerifiedExpectationFilter: Sendable {
    public struct Verification: Sendable, Hashable {
        public var thresholds = StrikeVerdict.Thresholds()
        /// For a long time (after the strike) a decision awaits the verdict.
        public var timeout = 0.45
        /// Events whose times of occurrence are so close together (s) belong to a strike.
        public var clusterWindow = 0.08
        /// Given this evidence (max from confidence and activation), an expected hit is "weak": In case of an
        /// uncertain judgment, it only counts if the judgment calls for the same key.
        public var weakExpectedEvidence: Float = 0.5
        /// From this evidence on, a direct expected hit survives the verdict “noise” (3–4% of the real, quiet
        /// strikes look like noise in the early window).
        public var strongExpectedEvidence: Float = 0.95
        /// As long as (s after the strike) a verdict still applies to subsequently reported events of the
        /// same strike (the tracker confirms Octave and partials sometimes several frames later).
        public var memory = 1.0
        /// From this confidence level, a direct expected hit counts immediately, without waiting for the
        /// verdict. nil = threshold for unexpected tones (`JudgeParameters.unexpectedThreshold`).
        public var immediateHitConfidence: Float? = 0.95
        /// Under the "Sound" judgment, a wrong key remains only from this confidence level. nil = threshold
        /// for unexpected tones.
        public var noiseUnexpectedConfidence: Float? = 0.95
        /// Consistency of two weak witnesses: If an uncertain judgment (similarity ≥ `agreeingSimilarity`)
        /// reports an unexpected key and Basic Pitch for the same strike reports the same key or its octave
        /// (not provisional, confidence ≥ this value), it is a wrong key with the key of the judgment. nil =
        /// off.
        public var agreeingEventConfidence: Float? = 0.4
        public var agreeingSimilarity: Float = 0.75
        /// Clear tone of a foreign key: The judgment is uncertain, but the early window clearly indicates a
        /// tone (≥ `foreignTone`), with a similarity of at least this value, and neither the best nor the
        /// second-best key is expected (not even over octave or partial). In that case, it is a wrong key
        /// with the key of the judgment – except for Basic Pitch, which reports a reliable expected hit for
        /// the strike. In rapid sequences, low keys otherwise remain uncertain and uncounted. nil = off.
        public var foreignToneSimilarity: Float? = 0.78
        public var foreignTone: Float = 0.87
        /// If Basic Pitch reports a wrong key for the strike itself with a different key than the uncertain
        /// judgment, its decision remains (instead of a mistake with the judgment key of "agreement" or
        /// "clear tone of a foreign key").
        public var keepsPlainMistake = true
        /// For as long (s) after a strike with a clear tone (early window ≥ `thresholds.confidentTone`) the
        /// judgment “Sound” (and a very low similarity, `lowSimilarityNoise`) is considered only uncertain:
        /// the previous tone is still audible and distorts the early window of the next strike. 0 = off.
        public var overlapWindow = 0.75
        /// If a second, better judgment is obtained for a strike (certainty instead of uncertainty, tone
        /// instead of sound), the better judgment applies. The comparison considers two judgments if the
        /// reports of a strike are more than 0.05 seconds apart; the first often has the wrong window.
        public var upgradesVerdict = true
        /// Very low similarity to every key (uncertain verdict below this value): more likely speaking or
        /// coughing than a note. Voiced sounds resemble a note in the early window (0.80–0.84) and therefore
        /// do not count as “noise”, but they match no template (0.64–0.70, distance ≤ 0.03). A wrong key then
        /// only counts as under “noise” (`noiseUnexpectedConfidence`) and a weak expected hit
        /// (`weakExpectedEvidence`, mapped or provisional) not at all; a solid direct hit of the expected key
        /// stays – in rare cases a real strike has a disturbed window too. Not applied shortly after a clear
        /// note (`overlapWindow`) and for strikes with several reported pitch classes: several keys at once
        /// match no single template as a mixture (two equally loud keys ≈ 0.7). A better second verdict
        /// releases what was held back (`rank`). nil = off. See docs/BENCHMARK.md.
        public var lowSimilarityNoise: Float? = 0.72
        /// Wait for a second verdict: if the first verdict of a strike is not certain and the strike has a
        /// note-on more than this value (s) after the time of the verdict, the matching computes a verdict of
        /// its own for it (`StrikeVerdictComputer.Parameters.mergeWindow`, 0.05 s). The better of the two
        /// then applies before anything is passed on (at most until `timeout` after this note-on). Example:
        /// G2 played, C2 expected; the first verdict (window too early, precursor C♯4) was an uncertain G2
        /// with C2 as the second-best key and let the mapped hit G3 → C2 count; the second was a certain G2 –
        /// but came too late. nil = off.
        public var secondVerdictGap: Double? = 0.05
        /// Predecessor: If a safe judgment reports a wrong key, and another strike without judgment begins no
        /// later than that much (s) later, the wrong key waits for its judgment. If the later strike reports
        /// the same wrong key, the earlier one is discarded; otherwise it is discarded (no later than the
        /// expiration of the later one's wait time). Test 7: A weak D4 0.1 s before the played D3 formed its
        /// own strike; its judgment (window up to 0.25 s after) already heard the D3 and counted the wrong
        /// keys 0.1 s too early, the actual strike was discarded as a repetition of the same key. nil = off.
        /// The rule only lost out to deep wrong keys (C2–B2, run 10–11); standard since round 12 only
        /// together with `precursorNeedsStrongerFollower` (run 12–13, docs/BENCHMARK.md).
        public var precursorWindow: Double? = 0.15
        /// Predecessor only when the later strike is reported more strongly (highest confidence in its
        /// reports above that of the previous one). Test 7: The D3 came in as D4 0.90 after a weak D4
        /// 0.33–0.38; however, with deep keys the earlier strike is often the real one and the later one is a
        /// weaker partial. false = every predecessor counts (runs 10–11). Standard now (runs
        /// 12–13).
        public var precursorNeedsStrongerFollower = true
        /// Assign the second verdict by note-on: a verdict whose time matches a late note-on of a strike that
        /// is waiting for its second verdict is that second verdict – even if a later strike without a
        /// verdict is closer (which still gets it too). Example: strike A from 19.238 (F♯4, C♯4, then
        /// G2/G3/D4 at 19.296–19.307), strike B from 19.319 (weak partials, 0.081 s > clusterWindow). The
        /// certain verdict G2 (time 19.296 = note-on in A) went to B; A waited in vain and finally applied
        /// its uncertain first verdict – G3 → C2 counted as “found”. false = off.
        public var secondVerdictByNoteOn = true
        public init() {}
    }

    public var verification: Verification
    /// Are sound templates available (so judgments are coming)?
    public var usesVerdicts: Bool
    private var plain: ExpectationFilter

    /// A strike: all reports from the tracker about it and what the simple filter has decided.
    private struct Strike: Sendable {
        /// Earliest time of attack of the events.
        var time: Double
        var deadline: Double
        /// Expected keys when the events occurred (for multiple blocks: combined).
        var expected: Set<Int>
        /// Simple decisions that have not yet been made.
        var waiting: [ExpectationFilter.Decision] = []
        /// Keys that have already been reported as "found" for this strike.
        var reportedFound: Set<Int> = []
        /// Is a strong direct hit confirmed? Then the judgment will no longer report wrong keys.
        var hasStrongHit = false
        var reportedWrong = false
        var verdict: StrikeVerdict?
        /// What the judgment has dismissed - a better second judgment will examine it again.
        var withheld: [ExpectationFilter.Decision] = []
        /// Pitch classes of all counted reports of this strike (also from later blocks): two or more =
        /// several keys pressed at once.
        var countedClasses: Set<Int> = []
        /// Identifier (indices shift when entries are forgotten).
        var id = 0
        /// Uncertain first verdict, not yet applied: A second one (`secondVerdictGap`) will come until
        /// `secondDeadline`.
        var awaitingSecond = false
        var secondDeadline = -Double.infinity
        /// Key of a wrong press that a certain verdict reported for this strike (or held back as a
        /// precursor).
        var verdictWrongKey: Int?
        /// As a precursor to held wrong keys: waiting for the verdict of the strike `heldFor` (until
        /// `heldDeadline`).
        var heldMistake: ExpectationFilter.Decision?
        var heldFor = -1
        var heldDeadline = -Double.infinity
        /// Highest confidence of all tracker reports about this strike (`precursorNeedsStrongerFollower`).
        var strongest: Float = 0
    }

    private var strikes: [Strike] = []
    private var nextID = 0
    /// Latest seen time (event, judgment, `flush`) - to forget old strikes.
    private var latest = -Double.infinity

    public var parameters: JudgeParameters {
        get { plain.parameters }
        set { plain.parameters = newValue }
    }

    public init(parameters: JudgeParameters, usesVerdicts: Bool, verification: Verification = .init()) {
        plain = ExpectationFilter(parameters: parameters)
        self.usesVerdicts = usesVerdicts
        self.verification = verification
    }

    /// Is a strike still waiting for his verdict?
    public var hasPending: Bool { strikes.contains { $0.verdict == nil || $0.awaitingSecond || $0.heldMistake != nil } }

    /// Take in an event block. Returns the decisions that are certain right away.
    public mutating func ingest(_ events: [NoteEvent], expected: Set<Int>, sounding: Set<Int>) -> [ExpectationFilter.Decision] {
        let decisions = plain.evaluate(events, expected: expected, sounding: sounding)
        guard usesVerdicts else { return decisions }
        var out: [ExpectationFilter.Decision] = []
        for d in decisions {
            let i = strikeIndex(for: d.event.time, expected: expected)
            strikes[i].expected.formUnion(expected)
            if d.event.kind == .on { strikes[i].strongest = max(strikes[i].strongest, d.event.confidence) }
            if let m = d.counted { strikes[i].countedClasses.insert(m % 12) }
            if isStrongDirectHit(d, expected: expected) {
                strikes[i].hasStrongHit = true
                if let m = d.counted { strikes[i].reportedFound.insert(m) }
                out.append(d)
                continue
            }
            strikes[i].waiting.append(d)
            // The verdict for this strike is already there (octave or partial reported later): apply it right
            // away.
            if let v = strikes[i].verdict, !strikes[i].awaitingSecond {
                // Another key reported later turns the strike into several keys at once: what the rule for
                // very low similarity held back is checked again.
                if strikes[i].countedClasses.count >= 2, isLowSimilarity(v) {
                    strikes[i].waiting += strikes[i].withheld
                    strikes[i].withheld = []
                }
                // A later report will receive its own verdict: wait (`secondVerdictGap`).
                if awaitsSecond(v, at: i) { continue }
                out += apply(v, to: i)
                out += settlePrecursors(of: i)
            }
        }
        forget()
        return Self.ordered(out)
    }

    /// Take in verdicts of the sound template matching. Returns the decisions of the strikes that were
    /// waiting for them.
    public mutating func resolve(_ verdicts: [StrikeVerdict]) -> [ExpectationFilter.Decision] {
        guard usesVerdicts else { return [] }
        var out: [ExpectationFilter.Decision] = []
        for v in verdicts {
            latest = max(latest, v.time)
            // Is a strike coming for this verdict (his note-on has requested it)? Then it's his second.
            var servedSecond = false
            if verification.secondVerdictByNoteOn, let j = strikes.indices.first(where: { k in
                strikes[k].awaitingSecond && strikes[k].waiting.contains { $0.event.kind == .on && abs($0.event.time - v.time) <= 0.005 }
            }), let old = strikes[j].verdict {
                servedSecond = true
                strikes[j].awaitingSecond = false
                if rank(v) > rank(old) {
                    strikes[j].verdict = v
                    strikes[j].waiting += strikes[j].withheld
                    strikes[j].withheld = []
                }
                out += apply(strikes[j].verdict!, to: j)
                out += settlePrecursors(of: j)
            }
            let near = strikes.indices.filter { strikes[$0].verdict == nil && abs(strikes[$0].time - v.time) <= verification.clusterWindow }
            if let i = near.min(by: { abs(strikes[$0].time - v.time) < abs(strikes[$1].time - v.time) }) {
                strikes[i].verdict = v
                if awaitsSecond(v, at: i) { continue }
                out += apply(v, to: i)
                out += settlePrecursors(of: i)
                continue
            }
            // Second judgment for a strike already judged: Only a better one counts.
            guard verification.upgradesVerdict, !servedSecond else { continue }
            let judged = strikes.indices.filter { strikes[$0].verdict != nil && abs(strikes[$0].time - v.time) <= verification.clusterWindow }
            guard let j = judged.min(by: { abs(strikes[$0].time - v.time) < abs(strikes[$1].time - v.time) }),
                  let old = strikes[j].verdict else { continue }
            if strikes[j].awaitingSecond {
                // The first judgment was waiting for this: Now the better of the two decides.
                strikes[j].awaitingSecond = false
                if rank(v) > rank(old) {
                    strikes[j].verdict = v
                    strikes[j].waiting += strikes[j].withheld
                    strikes[j].withheld = []
                }
                out += apply(strikes[j].verdict!, to: j)
                out += settlePrecursors(of: j)
                continue
            }
            guard rank(v) > rank(old) else { continue }
            strikes[j].verdict = v
            strikes[j].waiting += strikes[j].withheld
            strikes[j].withheld = []
            out += apply(v, to: j)
            out += settlePrecursors(of: j)
        }
        forget()
        return Self.ordered(out)
    }

    /// Strikes decisions whose waiting time has expired at `now`.
    public mutating func flush(now: Double) -> [ExpectationFilter.Decision] {
        guard usesVerdicts else { return [] }
        var out: [ExpectationFilter.Decision] = []
        // The second judgment did not come in time: the first one is valid.
        for i in strikes.indices where strikes[i].awaitingSecond && strikes[i].secondDeadline <= now {
            strikes[i].awaitingSecond = false
            if let v = strikes[i].verdict { out += apply(v, to: i) }
            out += settlePrecursors(of: i)
        }
        for s in strikes where s.verdict == nil && s.deadline <= now { out += s.waiting }
        strikes.removeAll { $0.verdict == nil && $0.deadline <= now }
        // Held wrong keys from predecessors: The later strike did not reach a verdict in time.
        for i in strikes.indices where strikes[i].heldMistake != nil
            && (strikes[i].heldDeadline <= now || !strikes.contains(where: { $0.id == strikes[i].heldFor })) {
            out.append(strikes[i].heldMistake!)
            strikes[i].heldMistake = nil
        }
        if now.isFinite { latest = max(latest, now) }
        forget()
        return Self.ordered(out)
    }

    /// After the time of the attack; at the same time, the order of decisions remains the same.
    private static func ordered(_ decisions: [ExpectationFilter.Decision]) -> [ExpectationFilter.Decision] {
        decisions.enumerated().sorted { ($0.element.event.time, $0.offset) < ($1.element.event.time, $1.offset) }.map(\.element)
    }

    // MARK: - Rules

    /// Expected key reported by user themselves (no image), not uncertain, confidence as for a wrong keys.
    private func isStrongDirectHit(_ d: ExpectationFilter.Decision, expected: Set<Int>) -> Bool {
        guard let m = d.counted, !d.unexpected, m == d.event.midi, expected.contains(m), !d.event.isTentative else { return false }
        return d.event.confidence >= (verification.immediateHitConfidence ?? parameters.unexpectedThreshold)
    }

    /// Weakly expected hit: reported as uncertain, depicted over Octave/partial or little evidence.
    private func isWeakExpectedHit(_ d: ExpectationFilter.Decision) -> Bool {
        guard let m = d.counted, !d.unexpected else { return false }
        return d.event.isTentative || m != d.event.midi
            || max(d.event.confidence, d.event.activation) < verification.weakExpectedEvidence
    }

    /// Quality of a judgment: sure (2) before uncertain (1) before noise or very low similarity (0).
    private func rank(_ v: StrikeVerdict) -> Int {
        v.isConfident(verification.thresholds) ? 2 : (v.isNoise(verification.thresholds) || isLowSimilarity(v)) ? 0 : 1
    }

    /// Uncertain judgment with very low similarity to any key (`lowSimilarityNoise`)?
    private func isLowSimilarity(_ v: StrikeVerdict) -> Bool {
        guard let floor = verification.lowSimilarityNoise else { return false }
        return v.similarity < floor && !v.isConfident(verification.thresholds)
    }


    /// Does the strike follow shortly after a clear sound? Then his early window does not serve as evidence
    /// of a sound.
    private func followsTone(_ i: Int) -> Bool {
        guard verification.overlapWindow > 0 else { return false }
        let time = strikes[i].time
        return strikes.contains { s in
            guard let v = s.verdict, s.time < time, time - s.time <= verification.overlapWindow else { return false }
            return v.toneSimilarity >= verification.thresholds.confidentTone
        }
    }

    /// Apply the judgment to the pending decisions of the strike (and clear them).
    private mutating func apply(_ v: StrikeVerdict, to i: Int) -> [ExpectationFilter.Decision] {
        let waiting = strikes[i].waiting
        strikes[i].waiting = []
        let t = verification.thresholds
        var out: [ExpectationFilter.Decision] = []
        /// Shares the pending decisions: What remains goes out; the rest waits for a better judgment.
        func keep(_ accepts: (ExpectationFilter.Decision) -> Bool) -> [ExpectationFilter.Decision] {
            strikes[i].withheld += waiting.filter { !accepts($0) }
            return waiting.filter(accepts)
        }
        if v.isConfident(t) {
            let event = NoteEvent(kind: .on, midi: v.key, time: strikes[i].time, confidence: v.similarity,
                                  activation: v.similarity, sustain: v.similarity)
            if strikes[i].expected.contains(v.key) {
                if !strikes[i].reportedFound.contains(v.key) {
                    strikes[i].reportedFound.insert(v.key)
                    out.append(.init(event: event, counted: v.key, unexpected: false))
                }
                // Other expected keys of the same strike (chord) remain if they are not weak; “wrong” and
                // weak hits of other keys are partials of the safe key.
                for d in waiting {
                    guard let m = d.counted, !d.unexpected, m != v.key, !isWeakExpectedHit(d),
                          !strikes[i].reportedFound.contains(m) else { continue }
                    strikes[i].reportedFound.insert(m)
                    out.append(d)
                }
            } else if !strikes[i].hasStrongHit, !strikes[i].reportedWrong {
                strikes[i].reportedWrong = true
                strikes[i].verdictWrongKey = v.key
                let mistake = ExpectationFilter.Decision(event: event, counted: v.key, unexpected: true)
                // Predecessor: Shortly after, another strike begins without a verdict – waiting for its
                // verdict.
                if let window = verification.precursorWindow, let j = strikes.indices.filter({ j in
                    strikes[j].verdict == nil && strikes[j].time > strikes[i].time && strikes[j].time - strikes[i].time <= window
                }).min(by: { strikes[$0].time < strikes[$1].time }) {
                    strikes[i].heldMistake = mistake
                    strikes[i].heldFor = strikes[j].id
                    strikes[i].heldDeadline = strikes[j].deadline
                } else {
                    out.append(mistake)
                }
            }
            return out
        }
        if v.isNoise(t), !followsTone(i) {
            return keep { d in
                guard let m = d.counted else { return false }
                if d.unexpected { return d.event.confidence >= (verification.noiseUnexpectedConfidence ?? parameters.unexpectedThreshold) }
                return m == d.event.midi && !d.event.isTentative
                    && max(d.event.confidence, d.event.activation) >= verification.strongExpectedEvidence
            }
        }
        // Very low similarity (speaking, coughing): no wrong keys (except very sure), no weak hit; a reliable
        // direct hit of the expected key remains. Handles with multiple keys remain as before.
        if isLowSimilarity(v), !followsTone(i), strikes[i].countedClasses.count < 2 {
            return keep { d in
                guard d.counted != nil else { return false }
                if d.unexpected { return d.event.confidence >= (verification.noiseUnexpectedConfidence ?? parameters.unexpectedThreshold) }
                return !isWeakExpectedHit(d)
            }
        }
        // Uncertain. If the simple filter already counts a wrong key with a different key (not the one of the
        // verdict or its octave), it stays that way: B2 played and reported with 0.83, verdict “D6”
        // 0.82/0.00.
        let plainMistake = verification.keepsPlainMistake && waiting.contains { d in
            d.counted != nil && d.unexpected && d.event.midi != v.key && abs(d.event.midi - v.key) != 12
        }
        // If the verdict and Basic Pitch agree on a key that is not expected: wrong key.
        if !plainMistake, let floor = verification.agreeingEventConfidence, v.similarity >= verification.agreeingSimilarity,
           !strikes[i].expected.contains(v.key), parameters.mapToExpected(v.key, expected: strikes[i].expected) == nil,
           !strikes[i].hasStrongHit, !strikes[i].reportedWrong,
           waiting.contains(where: { d in
               !d.event.isTentative && d.event.confidence >= floor && (d.event.midi == v.key || abs(d.event.midi - v.key) == 12)
           }) {
            strikes[i].reportedWrong = true
            let event = NoteEvent(kind: .on, midi: v.key, time: strikes[i].time, confidence: v.similarity,
                                  activation: v.similarity, sustain: v.similarity)
            return [.init(event: event, counted: v.key, unexpected: true)]
        }
        // Clear tone, but neither of the two best keys is expected, and Basic Pitch has no reliable expected
        // hit: wrong keys (which key exactly remains open – the best one is reported).
        if !plainMistake, let floor = verification.foreignToneSimilarity, v.similarity >= floor, v.toneSimilarity >= verification.foreignTone,
           !strikes[i].hasStrongHit, !strikes[i].reportedWrong, strikes[i].reportedFound.isEmpty,
           [v.key, v.secondKey].allSatisfy({ parameters.mapToExpected($0, expected: strikes[i].expected) == nil }),
           !waiting.contains(where: { $0.counted != nil && !$0.unexpected && !isWeakExpectedHit($0) }) {
            strikes[i].reportedWrong = true
            let event = NoteEvent(kind: .on, midi: v.key, time: strikes[i].time, confidence: v.similarity,
                                  activation: v.similarity, sustain: v.similarity)
            return [.init(event: event, counted: v.key, unexpected: true)]
        }
        return keep { d in
            guard let m = d.counted else { return true }
            return !isWeakExpectedHit(d) || m == v.key || m == v.secondKey
        }
    }

    /// Will there be a second verdict (`secondVerdictGap`) for the strike? Then the uncertain first one will
    /// not be applied to us.
    private mutating func awaitsSecond(_ v: StrikeVerdict, at i: Int) -> Bool {
        guard let gap = verification.secondVerdictGap, verification.upgradesVerdict, rank(v) < 2 else { return false }
        let late = strikes[i].waiting.filter { $0.event.kind == .on && $0.event.time > v.time + gap }.map(\.event.time)
        guard let last = late.max() else { return false }
        strikes[i].awaitingSecond = true
        strikes[i].secondDeadline = max(strikes[i].secondDeadline, last + verification.timeout)
        return true
    }

    /// The strike `j` is evaluated: Held wrong keys of its predecessors are discarded if it reports the same
    /// wrong keys, otherwise they are discarded.
    private mutating func settlePrecursors(of j: Int) -> [ExpectationFilter.Decision] {
        guard strikes[j].verdict != nil, !strikes[j].awaitingSecond else { return [] }
        var out: [ExpectationFilter.Decision] = []
        for k in strikes.indices where k != j && strikes[k].heldFor == strikes[j].id {
            guard let held = strikes[k].heldMistake else { continue }
            strikes[k].heldMistake = nil
            let moves = held.counted == strikes[j].verdictWrongKey
                && (!verification.precursorNeedsStrongerFollower || strikes[j].strongest > strikes[k].strongest)
            if !moves { out.append(held) }
        }
        return out
    }

    // MARK: - Strikes

    /// Strike, which includes an event with this attack time (sets it if there is none).
    private mutating func strikeIndex(for time: Double, expected: Set<Int>) -> Int {
        latest = max(latest, time)
        let near = strikes.indices.filter { abs(strikes[$0].time - time) <= verification.clusterWindow }
        if let i = near.min(by: { abs(strikes[$0].time - time) < abs(strikes[$1].time - time) }) {
            if time < strikes[i].time, strikes[i].verdict == nil {
                strikes[i].time = time
                strikes[i].deadline = time + verification.timeout
            }
            return i
        }
        var strike = Strike(time: time, deadline: time + verification.timeout, expected: expected)
        strike.id = nextID
        nextID += 1
        strikes.append(strike)
        return strikes.count - 1
    }

    /// Forgets evaluated strikes that no longer have events associated with them.
    private mutating func forget() {
        strikes.removeAll { $0.verdict != nil && !$0.awaitingSecond && $0.heldMistake == nil && $0.time + verification.memory < latest }
    }
}
