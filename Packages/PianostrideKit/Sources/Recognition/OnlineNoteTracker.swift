import Foundation

/// Live detection event.
public struct NoteEvent: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case on, off }
    public var kind: Kind
    public var midi: Int
    /// Time in seconds on the audio time axis (from the start of the recording).
    public var time: Double
    /// Onset strength (0...1) or, for `off`, the last activation.
    public var confidence: Float
    /// Note activation in the onset frame (0...1).
    public var activation: Float
    /// Partial salience (dB) during confirmation (`HarmonicSalience`); 0 = not tested.
    public var salience: Float
    /// Maximum note activation from strike to confirmation (0...1); 0 = unknown.
    public var sustain: Float
    /// Probably not a separate strike, but a partial (or sub-octave) artifact of this key. Such notes do not
    /// appear in the hearing display and are never counted as incorrect.
    public var ghostOf: Int?
    /// Uncertain: own note activation under `Parameters.minSustain`. Counts as an expected tone, but never as
    /// an error, and does not appear in the Heard display.
    public var uncertain: Bool

    /// Partial or uncertain - should never be evaluated as an incorrect tone or displayed as the correct key.
    public var isTentative: Bool { ghostOf != nil || uncertain }

    public init(kind: Kind, midi: Int, time: Double, confidence: Float, activation: Float, salience: Float = 0,
                sustain: Float = 0, ghostOf: Int? = nil, uncertain: Bool = false) {
        self.kind = kind
        self.midi = midi
        self.time = time
        self.confidence = confidence
        self.activation = activation
        self.salience = salience
        self.sustain = sustain
        self.ghostOf = ghostOf
        self.uncertain = uncertain
    }
}

/// Continually converts Posteriorgram frames into note on/off events.
///
/// Deliberately "generous" with the model: Candidates are generated even from low onset thresholds. However,
/// every candidate must be confirmed by the actual signal before being reported: `confirmFrames` Frames after
/// the strike must have at least two of its partials clearly out of the spectrum (`HarmonicSalience`) and the
/// level must be above the noise gate. This filters out sounds that the level-normalizing model for tones
/// would otherwise retain (Earlier versions). Whether a confirmed tone counts is then determined by comparison
/// with the reference (`StepJudge`/`TempoJudge`) using asymmetric thresholds: expected tones need little
/// evidence, unexpected ones need a lot — the app already knows what should be played.
///
/// The reported time remains the strike time; only the report arrives `confirmFrames` frames (≈ 46 ms) later.
public final class OnlineNoteTracker {
    public struct Parameters: Sendable {
        public var candidateThreshold: Float = 0.3
        public var frameThreshold: Float = 0.3
        public var maxGap: Int = 2
        public var mergeFrames: Int = 4
        public var gateDB: Float = 12
        public var range: ClosedRange<Int> = 36...96
        /// Confirmation of so many frames after the strike: The saliency of this frame measures the windows 2
        /// … 8 frames after the strike (`HarmonicSalience.welchCenters`), ≈ 70 ms.
        public var confirmFrames: Int = 6
        /// Minimum salience (dB) of two partials; nil = no partial check. Measured (NoiseRobustnessTests,
        /// study): noises max. 15.4 dB, real strikes (also quiet ones, with speaker/room) min. 15.7 dB, 1%
        /// below 18.9 dB.
        public var minSalienceDB: Float? = 15.5
        /// Intervals (semitones) of the partials 2–8 above a lower note: octave, duodecimal, double octave,
        /// major third + 2 octaves, fifth + 2 octaves, minor seventh + 2 octaves, 3 octaves.
        public var ghostIntervals: [Int] = [12, 19, 24, 28, 31, 34, 36]
        /// A candidate is considered partial of a lower pitch L if its activation (`sustain`) remains below
        /// it: sustain < ghostRatio · L.sustain. nil = no partial detection. Earlier versions on the real
        /// PSR-F52: A note often appeared as multiple keys (e.g., C♯2 plus two high notes, C3 as E5). Real
        /// strikes have activations around 0.6–1, partials usually < 0.3.
        public var ghostRatio: Float? = 0.6
        /// Sub-octave artifact: Candidate X with X.sustain < subOctaveRatio · (X+12).sustain.
        public var subOctaveRatio: Float = 0.5
        /// Timeframes (frames) for the reference tones.
        public var ghostWindowFrames: Int = 12
        /// Candidates whose strikes are this close together (frames) are reported together – this way the
        /// matching never sees an overtone before its fundamental (real recordings: D♯6 arrived one block
        /// before D♯4 and counted as wrong). Costs at most these frames of extra delay.
        public var clusterFrames: Int = 3
        /// New strike of a key that still sounds: only with a pronounced onset peak. The model usually
        /// reports a sustained tone a second time ~80 ms later (increase in activation) – with the
        /// confirmation delay this doublet landed in the next step.
        public var retriggerThreshold: Float = 0.5
        /// Reporting a key again that was already reported at most `redetectionSeconds` ago: only if the
        /// level rises by at least this many dB. Default: off (nil).
        ///
        /// Measurement: In real recordings, repeated notes without a new strike had a level change
        /// of −8 … +0.2 dB. However, reconstructed fast, quieter repetitions (second strike 250–500 ms later,
        /// tied) often also had a level change of −7 … +2 dB – with 2 dB, 20 of 38 real repetitions were lost
        /// (`RepeatedNotesTests`). Therefore, the level does not distinguish between the two; instead, the
        /// doublets record the task progress (`FindKeysProgress`, Rhythm game). It remains a switch for
        /// evaluations (diag-eval).
        public var minRetriggerRiseDB: Float?
        public var redetectionSeconds: Double = 1.5
        /// Additionally, estimate the noise floor continuously from the frame levels (10% percentile of the
        /// last 20 seconds) and use the lower value from calibration and estimation. Protects against an
        /// incorrectly high-measured calibration (Earlier versions: −52 instead of −71 dBFS ⇒ Single tones
        /// below the threshold).
        public var adaptiveNoiseFloor = true
        /// For this long (seconds) the lowest estimate stays valid. During continuous playing (scale, piece)
        /// there is hardly any silence in 20 s; the 10% percentile then rose up to the calibration, and quiet
        /// notes fell below the level threshold.
        public var noiseFloorMemorySeconds: Double = 120
        /// Under this note activation, a confirmed tone is considered uncertain (`NoteEvent.uncertain`).
        /// Measurement (GhostNoteTests, 61 individual keys): actual strikes 5% quantile 0.40–0.58, extraneous
        /// signals 95% quantile 0.18–0.48. 0.3 removes most extraneous signals from display and error
        /// evaluation; expected tones count regardless.
        public var minSustain: Float = 0.3
        public init() {}
    }

    public var parameters: Parameters
    /// Background noise in dBFS (from calibration); will be provided if required.
    public var noiseFloorDB: Float

    private struct PitchState {
        var active = false
        var lastOnsetFrame = -1000
        var lastAboveFrame = -1000
        var lastActivation: Float = 0
    }

    /// Candidate waiting for the partial test.
    private struct Pending {
        var midi: Int
        var frame: Int
        var time: Double
        var confidence: Float
        var activation: Float
        /// Highest note activation since the strike.
        var peak: Float
    }

    /// Finally, tones were confirmed per key (for partial detection).
    private var recentNotes: [Int: (frame: Int, sustain: Float, ghost: Bool)] = [:]

    /// Frame level of the last ~20 s for the running noise estimation.
    private var levelRing: [Float] = []
    private var levelRingNext = 0
    private var adaptiveFloorDB: Float?
    /// Estimates of the last `noiseFloorMemorySeconds` (frame, dBFS); the lowest one applies.
    private var floorHistory: [(frame: Int, db: Float)] = []
    private static let levelRingCapacity = Int(20 * Posteriorgram.framesPerSecond)

    /// Background noise, with which the level threshold is just calculated (calibration or lower estimate).
    public var effectiveNoiseFloorDB: Float {
        guard parameters.adaptiveNoiseFloor, let a = adaptiveFloorDB else { return noiseFloorDB }
        return min(noiseFloorDB, a + 3)
    }

    private func trackLevel(_ level: Float) {
        guard parameters.adaptiveNoiseFloor, level > -119 else { return }
        if levelRing.count < Self.levelRingCapacity {
            levelRing.append(level)
        } else {
            levelRing[levelRingNext] = level
            levelRingNext = (levelRingNext + 1) % Self.levelRingCapacity
        }
        // Estimate everything again every ~0.5 s, first after 0.5 s: A recording usually begins with silence,
        // and the calibration can be too high – the first sound after 0.5 s should already count.
        if levelRing.count >= 43, frameIndex % 43 == 0 {
            let sorted = levelRing.sorted()
            floorHistory.append((frameIndex, sorted[sorted.count / 10]))
            let keep = Int(parameters.noiseFloorMemorySeconds * Posteriorgram.framesPerSecond)
            floorHistory.removeAll { frameIndex - $0.frame > keep }
            adaptiveFloorDB = floorHistory.map(\.db).min()
        }
    }

    private var states: [PitchState]
    private var history: [(onset: [Float], note: [Float], level: Float)] = []
    /// The last frames (absolute index, saliency, level) for confirmation.
    private var recent: [(frame: Int, salience: [Float]?, level: Float)] = []
    private var pending: [Pending] = []
    private var frameIndex = 0
    private var startTime: Double?

    public init(parameters: Parameters = .init(), noiseFloorDB: Float = -70) {
        self.parameters = parameters
        self.noiseFloorDB = noiseFloorDB
        states = Array(repeating: PitchState(), count: 88)
    }

    public func reset() {
        states = Array(repeating: PitchState(), count: 88)
        history = []
        recent = []
        pending = []
        recentNotes = [:]
        levelRing = []
        levelRingNext = 0
        adaptiveFloorDB = nil
        floorHistory = []
        frameIndex = 0
        startTime = nil
    }

    /// Currently sounding (held down) keys.
    public var soundingNotes: Set<Int> {
        Set(states.indices.filter { states[$0].active }.map { $0 + Posteriorgram.lowestMIDI })
    }

    public func process(_ pg: Posteriorgram) -> [NoteEvent] {
        if startTime == nil { startTime = pg.startTime }
        var events: [NoteEvent] = []
        for i in 0..<pg.frameCount {
            let level = i < pg.levelDB.count ? pg.levelDB[i] : 0
            if i < pg.levelDB.count { trackLevel(level) }
            history.append((pg.onset[i], pg.note[i], level))
            if history.count > 4 { history.removeFirst() }
            recent.append((frameIndex, i < pg.salience.count ? pg.salience[i] : nil, level))
            if recent.count > 24 { recent.removeFirst() }
            for k in pending.indices {
                let b = pending[k].midi - Posteriorgram.lowestMIDI
                pending[k].peak = max(pending[k].peak, pg.note[i][b])
            }
            events += step(time: pg.time(ofFrame: i))
            events += confirm(upTo: frameIndex)
            frameIndex += 1
        }
        return events
    }

    /// Decide on candidates whose examination frame has been reached.
    private func confirm(upTo latest: Int) -> [NoteEvent] {
        guard !pending.isEmpty else { return [] }
        let p = parameters
        var events: [NoteEvent] = []
        var waiting: [Pending] = []
        // A candidate waits until all candidates of the same strike (± clusterFrames) have reached their test
        // frame.
        let blocked = Set(pending.filter { $0.frame + p.confirmFrames > latest }.map(\.frame))
        for c in pending {
            let check = c.frame + p.confirmFrames
            let clusterOpen = blocked.contains { abs($0 - c.frame) <= p.clusterFrames }
            guard check <= latest, !clusterOpen || latest - check >= p.clusterFrames else { waiting.append(c); continue }
            let b = c.midi - Posteriorgram.lowestMIDI
            // Level: highest frame from 2 frames after the strike until the test. Quiet tones often reach
            // their peak 3 frames after the strike; only the last two frames to be tested discarded a quiet
            // B5 by 0.1 dB in earlier versions. The first two frames (click transients) do not count.
            let first = min(c.frame + 2, check - 1)
            let level = recent.filter { $0.frame >= first && $0.frame <= check }.map(\.level).max() ?? -120
            let salience = recent.first { $0.frame == check }?.salience?[b]
            var accepted = level >= effectiveNoiseFloorDB + p.gateDB
            if let need = p.minSalienceDB, let salience { accepted = accepted && salience >= need }
            if accepted, let rise = p.minRetriggerRiseDB, let prev = recentNotes[c.midi], !prev.ghost,
               Double(c.frame - prev.frame) <= p.redetectionSeconds * Posteriorgram.framesPerSecond,
               let a = attackRise(onset: c.frame, check: check), a < rise {
                // Press the same key again, but without a new strike: Release or let go.
                accepted = false
            }
            guard accepted else { continue }
            let ghostOf = ghostReference(for: c)
            recentNotes[c.midi] = (c.frame, c.peak, ghostOf != nil)
            if let ghostOf {
                // Partial/Artifact: report (diagnosis, reference for expected low tones), but do not report
                // as a sounding key.
                events.append(NoteEvent(kind: .on, midi: c.midi, time: c.time, confidence: c.confidence, activation: c.activation,
                                        salience: salience ?? 0, sustain: c.peak, ghostOf: ghostOf))
                continue
            }
            if c.peak < p.minSustain {
                events.append(NoteEvent(kind: .on, midi: c.midi, time: c.time, confidence: c.confidence, activation: c.activation,
                                        salience: salience ?? 0, sustain: c.peak, uncertain: true))
                continue
            }
            var s = states[b]
            if s.active {
                events.append(NoteEvent(kind: .off, midi: c.midi, time: c.time, confidence: s.lastActivation, activation: s.lastActivation))
            }
            events.append(NoteEvent(kind: .on, midi: c.midi, time: c.time, confidence: c.confidence, activation: c.activation,
                                    salience: salience ?? 0, sustain: c.peak))
            s.active = true
            s.lastAboveFrame = latest
            states[b] = s
        }
        pending = waiting
        return events
    }

    /// Level rise (dB) of a strike: highest level from the strike to the check minus the mean level of the
    /// frames 6 … 2 before it. nil if these frames are no longer available.
    private func attackRise(onset: Int, check: Int) -> Float? {
        let before = recent.filter { $0.frame >= onset - 6 && $0.frame <= onset - 2 }.map(\.level)
        let after = recent.filter { $0.frame >= onset && $0.frame <= check }.map(\.level)
        guard before.count >= 3, let peak = after.max() else { return nil }
        // Average in performance, not in dB: A single quiet frame should not inflate the increase.
        let power = before.map { pow(10, $0 / 10) }.reduce(0, +) / Float(before.count)
        return peak - 10 * log10(max(power, 1e-12))
    }

    /// Is the candidate only a partial of a lower note or a sub-octave artifact of a higher note in the same
    /// strike? The reference are currently confirmed (no partials) and still pending candidates nearby—the
    /// root note can come one frame after its overtone.
    private func ghostReference(for c: Pending) -> Int? {
        guard let ratio = parameters.ghostRatio else { return nil }
        func strength(_ midi: Int) -> Float? {
            var best: Float?
            if let r = recentNotes[midi], !r.ghost, abs(r.frame - c.frame) <= parameters.ghostWindowFrames { best = r.sustain }
            for q in pending where q.midi == midi && abs(q.frame - c.frame) <= 3 { best = max(best ?? 0, q.peak) }
            // An older, still sounding tone (with a clear strike beforehand) is only considered a reference
            // if the candidate themselves does not have a clear strike – otherwise, a melody jump such as C4
            // → C5 would be lost as an "overtone."
            if c.confidence < parameters.retriggerThreshold, states[midi - Posteriorgram.lowestMIDI].active,
               let r = recentNotes[midi], !r.ghost, c.frame - r.frame <= parameters.ghostWindowFrames * 4 {
                best = max(best ?? 0, r.sustain)
            }
            return best
        }
        for iv in parameters.ghostIntervals {
            let lower = c.midi - iv
            guard lower >= Posteriorgram.lowestMIDI, let s = strength(lower) else { continue }
            if c.peak < ratio * s { return lower }
        }
        let upper = c.midi + 12
        if upper < Posteriorgram.lowestMIDI + 88, let s = strength(upper), c.peak < parameters.subOctaveRatio * s { return upper }
        return nil
    }

    /// Evaluate frame f−1 (needs f for peak detection).
    private func step(time: Double) -> [NoteEvent] {
        guard history.count >= 3 else { return [] }
        let prev = history[history.count - 3], cur = history[history.count - 2], next = history[history.count - 1]
        let f = frameIndex - 1
        let t = time - 1 / Posteriorgram.framesPerSecond
        let p = parameters
        let loud = max(prev.level, cur.level, next.level) >= effectiveNoiseFloorDB + p.gateDB
        var events: [NoteEvent] = []
        for midi in p.range {
            let b = midi - Posteriorgram.lowestMIDI
            var s = states[b]
            let o = cur.onset[b], n = cur.note[b]
            let isPeak = o >= p.candidateThreshold && o >= prev.onset[b] && o >= next.onset[b]
            let rise = n - prev.note[b]
            let inferred = rise > 0.4 && n > 0.5
            // At most one open candidate per key: A strike often produces two candidates (onset peak and
            // increase in note activation, about 5 frames apart). The immediately reported one didn't stand
            // out; with the confirmation delay, the double appeared only after a step change and was counted
            // as a new strike there.
            let retrigger = !s.active || (isPeak && o >= p.retriggerThreshold)
            if loud && (isPeak || inferred) && retrigger && f - s.lastOnsetFrame > p.mergeFrames && !pending.contains(where: { $0.midi == midi }) {
                pending.append(Pending(midi: midi, frame: f, time: t, confidence: max(o, inferred ? n * 0.9 : 0), activation: n,
                                       peak: max(n, next.note[b])))
                s.lastOnsetFrame = f
            }
            if s.active {
                if n >= p.frameThreshold {
                    s.lastAboveFrame = f
                    s.lastActivation = n
                } else if f - s.lastAboveFrame > p.maxGap {
                    s.active = false
                    events.append(NoteEvent(kind: .off, midi: midi, time: t, confidence: s.lastActivation, activation: n))
                }
            }
            states[b] = s
        }
        return events
    }
}
