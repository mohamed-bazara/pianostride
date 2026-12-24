import Foundation

/// Level rises from the RMS envelope (5 ms grid, 10 ms pieces) – independent of the model.
///
/// The sound template alignment anchors its analysis window at the level rise, not at the model's onset time
/// (which is on average 12 ms later and on an 11.6 ms grid). This way, patterns and strikes see the same
/// piece of sound.
public enum LevelOnsets {
    public struct Onset: Sendable {
        /// Seconds from the start of the recording (start of the rise, ±5 ms).
        public var time: Double
        /// Rise from the loudest 10 ms piece of the 30 ms before to the peak of the 50 ms after (dB).
        public var riseDB: Float
        public var peakDB: Float
    }

    /// `minRiseDB`: rise compared with the *loudest* piece of the 30 ms before – so the fluctuation of a
    /// sounding low note (beating partials) does not trigger it. `minAboveFloorDB`: peak above the noise
    /// floor (10% quantile of the envelope), otherwise every twitch of the noise counts.
    public static func find(_ x: [Float], sampleRate: Double, minRiseDB: Float = 6, minAboveFloorDB: Float = 12) -> [Onset] {
        find(x[...], sampleRate: sampleRate, minRiseDB: minRiseDB, minAboveFloorDB: minAboveFloorDB)
    }

    public static func find(_ x: ArraySlice<Float>, sampleRate: Double, minRiseDB: Float = 6,
                            minAboveFloorDB: Float = 12) -> [Onset] {
        let hop = max(1, Int((0.005 * sampleRate).rounded())), frame = 2 * hop
        guard x.count >= frame * 10 else { return [] }
        let n = (x.count - frame) / hop + 1
        let base = x.startIndex
        var env = [Float](repeating: -120, count: n)
        for i in 0..<n { env[i] = 20 * log10(max(DSP.rms(x[(base + i * hop)..<(base + i * hop + frame)]), 1e-6)) }
        let floor = env.sorted()[n / 10]
        var out: [Onset] = []
        var i = 6
        while i < n {
            let pre = env[(i - 6)...(i - 2)].max() ?? -120
            if env[i] - pre >= minRiseDB {
                let peak = env[i..<min(n, i + 10)].max() ?? env[i]
                if peak >= floor + minAboveFloorDB {
                    // Piece i−1 (overlapped by half) has not yet been triggered: The increase begins at about
                    // the end of it.
                    out.append(Onset(time: Double((i + 1) * hop) / sampleRate, riseDB: peak - pre, peakDB: peak))
                    i += 20
                    continue
                }
            }
            i += 1
        }
        return out
    }
}

/// Verdict of the sound template matching about a strike: which key is sounding, and is it a note at all?
///
/// Why? The keyboard is digital, and every key always sounds the same. From the user's 61 sound templates, a
/// spectrum pattern is generated for each key; comparing the strike spectrum with all patterns hits the key
/// in 251 out of 253 actual strikes from five sessions (C2–B3: 91/91, no octave or semitone errors,
/// measurement round 10). Basic Pitch often only recognizes low keys through octaves or partials with low
/// confidence because the small speaker barely radiates their root note.
public struct StrikeVerdict: Sendable, Hashable {
    /// Thresholds (selected on the actual recordings: correct hits have similarity ≥ 0.91 and distance ≥
    /// 0.096 in the 5% quantile; no noise reaches the early window 0.88).
    public struct Thresholds: Sendable, Hashable {
        /// From this similarity and this distance from the second-best key, the key is considered safe.
        public var similarity: Float = 0.90
        public var margin: Float = 0.08
        /// Under this similarity in the early window, it is more of a sound than a tone.
        public var tone: Float = 0.80
        /// A safe judgment also needs at least this similarity in the early window. 0 = no condition.
        public var confidentTone: Float = 0.85
        /// Second stage for "safe": slightly lower similarity is sufficient when the distance to the
        /// second-best key is large and the early window clearly represents a single tone. nil = off.
        public var relaxedSimilarity: Float? = 0.78
        public var relaxedMargin: Float = 0.06
        public var relaxedTone: Float = 0.85
        public init() {}
    }

    /// Time of attack for which the verdict was requested (same time as `NoteEvent.time`).
    public var time: Double
    /// Press the key with the highest similarity in the window 30–250 ms after the strike.
    public var key: Int
    /// Cosine similarity to the best template (0...1); 0 = no evaluable signal.
    public var similarity: Float
    /// Second best key and distance to it.
    public var secondKey: Int
    public var margin: Float
    /// Highest similarity across all templates in the early window (30–100 ms): Sound or noise?
    public var toneSimilarity: Float

    public init(time: Double, key: Int, similarity: Float, secondKey: Int, margin: Float, toneSimilarity: Float) {
        self.time = time
        self.key = key
        self.similarity = similarity
        self.secondKey = secondKey
        self.margin = margin
        self.toneSimilarity = toneSimilarity
    }

    /// Sure, exactly this key?
    public func isConfident(_ t: Thresholds = .init()) -> Bool {
        guard toneSimilarity >= t.confidentTone else { return false }
        if similarity >= t.similarity && margin >= t.margin { return true }
        if let relaxed = t.relaxedSimilarity { return similarity >= relaxed && margin >= t.relaxedMargin && toneSimilarity >= t.relaxedTone }
        return false
    }

    /// More likely a noise than a note? (Reliable in one direction only: 3–4% of the real, quiet strikes are
    /// also below it – discard weak reports, not strong ones.)
    public func isNoise(_ t: Thresholds = .init()) -> Bool { toneSimilarity < t.tone && similarity < t.similarity }
}

/// Computes verdicts for reported strikes from the running audio (22,050 Hz).
///
/// Process: `append` attaches each audio block, `request` reports a strike time (e.g., every note-on of the
/// tracker), `poll` provides the verdicts as soon as the audio is available up to the end of the analysis
/// window (≈ 0.3 s after the strike). Multiple messages of the same strike (key, octave, partials) result in
/// a single verdict.
///
/// Not thread-safe: always call from the same queue (in the `LiveListener` its work queue).
public final class StrikeVerdictComputer {
    public struct Parameters: Sendable {
        /// Windows for the key (s after the level rise), as with the construction of the patterns.
        public var keyWindow: ClosedRange<Double> = 0.03...0.25
        /// Early window for "tone or sound".
        public var toneWindow: ClosedRange<Double> = 0.03...0.10
        /// Requirements that are so close together (s) belong to a strike.
        public var mergeWindow = 0.05
        /// The rise in the water level is sought so far before or after the reported time (see).
        public var searchBefore = 0.08
        public var searchAfter = 0.03
        /// Without a found level increase: reported time minus this value (Median Tracker - Level).
        public var fallbackLead = 0.012
        /// So much audio remains in the buffer (s).
        public var historySeconds = 3.0
        public init() {}
    }

    /// Audio sampling rate in `append` (the one for recognition).
    public static let sampleRate = 22_050.0

    public let parameters: Parameters
    private let keyBank: KeyTemplateBank
    private let toneBank: KeyTemplateBank
    private let keySpectrum: KeySpectrum
    private let toneSpectrum: KeySpectrum
    private var ring: [Float] = []
    /// Time of the first sample in `ring`.
    private var ringStart = 0.0
    private var pending: [Double] = []
    /// Strikes were last answered (against double verdicts).
    private var answered: [Double] = []

    /// Build the patterns from recordings of individual keys. Nil if no two patterns are generated from it.
    public init?(recordings: [KeyTemplateBank.Recording], parameters: Parameters = .init()) {
        self.parameters = parameters
        var keySettings = KeyTemplateSettings()
        keySettings.sampleRate = Self.sampleRate
        keySettings.start = parameters.keyWindow.lowerBound
        keySettings.end = parameters.keyWindow.upperBound
        var toneSettings = keySettings
        toneSettings.start = parameters.toneWindow.lowerBound
        toneSettings.end = parameters.toneWindow.upperBound
        // Walk once, build patterns twice (long and early window).
        let converted = recordings.map { r in
            r.sampleRate == Self.sampleRate ? r
                : KeyTemplateBank.Recording(midi: r.midi, samples: DSP.resample(r.samples, from: r.sampleRate, to: Self.sampleRate),
                                            sampleRate: Self.sampleRate, onset: r.onset)
        }
        keyBank = KeyTemplateBank(settings: keySettings, recordings: converted)
        toneBank = KeyTemplateBank(settings: toneSettings, recordings: converted)
        guard keyBank.keys.count >= 2, toneBank.keys.count >= 2 else { return nil }
        keySpectrum = KeySpectrum(settings: keySettings)
        toneSpectrum = KeySpectrum(settings: toneSettings)
    }

    /// Keys for which there is a pattern.
    public var keys: [Int] { keyBank.keys }

    /// Recording a sound template with the strike at the level rise (as measured in the test recordings);
    /// without a noticeable rise, the calibration value of 0.05 s applies.
    public static func recording(midi: Int, samples: [Float], sampleRate: Double) -> KeyTemplateBank.Recording {
        let onset = LevelOnsets.find(samples, sampleRate: sampleRate).filter { $0.time < 0.3 }.max { $0.riseDB < $1.riseDB }
        return KeyTemplateBank.Recording(midi: midi, samples: samples, sampleRate: sampleRate, onset: onset?.time ?? 0.05)
    }

    public func reset() {
        ring = []
        ringStart = 0
        pending = []
        answered = []
    }

    /// Attach audio (22,050 Hz). `startTime` = Time of the first sample on the clock of the strike times.
    public func append(_ samples: [Float], startTime: Double) {
        guard !samples.isEmpty else { return }
        let expected = ringStart + Double(ring.count) / Self.sampleRate
        if ring.isEmpty || abs(startTime - expected) > 0.05 {
            // New timeline or gap: Pending strikes can no longer be evaluated.
            ring = []
            pending = []
            ringStart = startTime
        }
        ring += samples
        let keep = Int(parameters.historySeconds * Self.sampleRate)
        if ring.count > keep + keep / 4 {
            let drop = ring.count - keep
            ring.removeFirst(drop)
            ringStart += Double(drop) / Self.sampleRate
        }
    }

    /// Request a verdict for a strike. If it is no longer available in the buffer or if one has already been
    /// requested or delivered for the same strike, nothing happens.
    public func request(onset: Double) {
        guard onset >= ringStart + parameters.searchBefore else { return }
        if pending.contains(where: { abs($0 - onset) <= parameters.mergeWindow }) { return }
        if answered.contains(where: { abs($0 - onset) <= parameters.mergeWindow }) { return }
        pending.append(onset)
        pending.sort()
    }

    /// Is a strike still waiting for his verdict?
    public var hasPending: Bool { !pending.isEmpty }

    /// Finished verdicts in strike order: all whose analysis window lies completely in the buffer.
    public func poll() -> [StrikeVerdict] {
        guard !pending.isEmpty else { return [] }
        let ringEnd = ringStart + Double(ring.count) / Self.sampleRate
        var out: [StrikeVerdict] = []
        var waiting: [Double] = []
        for t in pending {
            if t < ringStart + parameters.searchBefore { continue }
            guard ringEnd >= t + parameters.searchAfter + parameters.keyWindow.upperBound + 0.005 else {
                waiting.append(t)
                continue
            }
            out.append(verdict(for: t))
            answered.append(t)
        }
        pending = waiting
        answered.removeAll { $0 < ringStart }
        return out
    }

    /// Judgment for a strike in an entire recording (evaluations, tests).
    public func verdict(in samples: [Float], sampleRate: Double, onset: Double) -> StrikeVerdict {
        let x = sampleRate == Self.sampleRate ? samples : DSP.resample(samples, from: sampleRate, to: Self.sampleRate)
        let saved = (ring, ringStart)
        ring = x
        ringStart = 0
        defer { (ring, ringStart) = saved }
        return verdict(for: onset)
    }

    private func verdict(for time: Double) -> StrikeVerdict {
        let anchor = levelOnset(near: time) - ringStart
        guard let keyFeature = keySpectrum.feature(ring, onset: anchor), let match = keyBank.match(feature: keyFeature) else {
            return StrikeVerdict(time: time, key: keyBank.keys[0], similarity: 0, secondKey: keyBank.keys[0], margin: 0, toneSimilarity: 0)
        }
        let tone = toneSpectrum.feature(ring, onset: anchor).flatMap { toneBank.match(feature: $0) }?.bestScore ?? 0
        return StrikeVerdict(time: time, key: match.best, similarity: match.bestScore, secondKey: match.second,
                             margin: match.margin, toneSimilarity: tone)
    }

    /// Level increase near the reported time (time on the clock of `append`).
    private func levelOnset(near time: Double) -> Double {
        let sr = Self.sampleRate
        // Some lead-in for the envelope curve (30 ms reference) and trailing for the peak (50 ms).
        let from = max(0, Int(((time - parameters.searchBefore - 0.04 - ringStart) * sr).rounded()))
        let to = min(ring.count, Int(((time + parameters.searchAfter + 0.06 - ringStart) * sr).rounded()))
        guard to - from > Int(0.1 * sr) else { return time - parameters.fallbackLead }
        let offset = ringStart + Double(from) / sr
        let rises = LevelOnsets.find(ring[from..<to], sampleRate: sr, minAboveFloorDB: 0)
            .map { (time: offset + $0.time, rise: $0.riseDB) }
            .filter { $0.time >= time - parameters.searchBefore && $0.time <= time + parameters.searchAfter }
        return rises.max { $0.rise < $1.rise }?.time ?? time - parameters.fallbackLead
    }
}
