import Foundation

/// A recognized note.
public struct DetectedNote: Sendable, Hashable, Codable {
    public var midi: Int
    public var onset: Double
    public var offset: Double
    /// 0...1, height of the onset/note probability.
    public var confidence: Float

    public init(midi: Int, onset: Double, offset: Double, confidence: Float) {
        self.midi = midi
        self.onset = onset
        self.offset = offset
        self.confidence = confidence
    }

    public var duration: Double { offset - onset }
}

/// Parameters of note extraction from posterior grammars.
public struct ExtractionParameters: Sendable, Hashable {
    public var onsetThreshold: Float = 0.5
    public var frameThreshold: Float = 0.3
    /// Minimum length in frames (≈ 11.6 ms per frame).
    public var minFrames: Int = 5
    /// Allowed interruption of note activation (frames) before the note ends.
    public var maxGap: Int = 2
    /// Onsets of the same key that are closer together are combined.
    public var mergeFrames: Int = 4
    /// Also derive onsets from the rising flanks of note activation.
    public var inferOnsets: Bool = true
    /// Key range (MIDI); default: PSR-F52.
    public var range: ClosedRange<Int> = 36...96
    /// Noise gate: Onsets only when the level is so many dB above the noise floor.
    public var gateDB: Float = 12
    /// Noise floor in dBFS; nil = estimate from the recording (10% percentile).
    public var noiseFloorDB: Float?
    /// Disregard the overtones (octave, twelfth, double octave) of a simultaneously recognized, lower note if
    /// they are significantly weaker. True octave fingerings are only required when the overtone is much
    /// quieter.
    public var suppressHarmonics: Bool = true
    public var harmonicRatio: Float = 0.92

    public init() {}
}

/// Converts posterior grammars into note events (based on Basic Pitchs `output_to_notes_polyphonic`, but with
/// key range filter and repetition detection for repeatedly struck keys).
public enum NoteExtractor {
    public static func extract(_ pg: Posteriorgram, parameters p: ExtractionParameters = .init()) -> [DetectedNote] {
        let frames = pg.frameCount
        guard frames > 2 else { return [] }
        let floor = p.noiseFloorDB ?? NoteExtractor.estimateNoiseFloor(pg.levelDB)
        let gate = floor + p.gateDB
        func loudEnough(_ f: Int) -> Bool {
            guard !pg.levelDB.isEmpty else { return true }
            let hi = min(pg.levelDB.count - 1, f + 3)
            return (max(0, f - 1)...hi).contains { pg.levelDB[$0] >= gate }
        }
        var notes: [DetectedNote] = []
        for midi in p.range {
            let bin = midi - Posteriorgram.lowestMIDI
            guard bin >= 0 && bin < 88 else { continue }
            var candidates: [(frame: Int, strength: Float)] = []
            for f in 1..<(frames - 1) where loudEnough(f) {
                let o = pg.onset[f][bin]
                if o >= p.onsetThreshold && o >= pg.onset[f - 1][bin] && o >= pg.onset[f + 1][bin] {
                    candidates.append((f, o))
                }
                if p.inferOnsets {
                    // Steep slope of note activation over 2 frames.
                    let rise = pg.note[f][bin] - pg.note[max(0, f - 2)][bin]
                    if rise > 0.45 && pg.note[f][bin] > max(p.onsetThreshold, 0.55) {
                        candidates.append((f, pg.note[f][bin] * 0.9))
                    }
                }
            }
            candidates.sort { $0.frame < $1.frame }
            // Summarize closely adjacent candidates (keep the strongest).
            var merged: [(frame: Int, strength: Float)] = []
            for c in candidates {
                if let last = merged.last, c.frame - last.frame <= p.mergeFrames {
                    if c.strength > last.strength { merged[merged.count - 1] = (min(last.frame, c.frame), c.strength) }
                } else {
                    merged.append(c)
                }
            }
            for (i, c) in merged.enumerated() {
                let nextOnset = i + 1 < merged.count ? merged[i + 1].frame : frames
                var end = c.frame
                var gap = 0
                var f = c.frame
                while f < nextOnset {
                    if pg.note[f][bin] >= p.frameThreshold { end = f; gap = 0 } else {
                        gap += 1
                        if gap > p.maxGap { break }
                    }
                    f += 1
                }
                if end - c.frame + 1 >= p.minFrames {
                    var sum: Float = 0
                    for g in c.frame...end { sum += pg.note[g][bin] }
                    let mean = sum / Float(end - c.frame + 1)
                    notes.append(DetectedNote(midi: midi, onset: pg.time(ofFrame: c.frame),
                                              offset: pg.time(ofFrame: end + 1), confidence: max(c.strength, mean)))
                }
            }
        }
        var sorted = notes.sorted { ($0.onset, $0.midi) < ($1.onset, $1.midi) }
        if p.suppressHarmonics { sorted = suppressHarmonics(sorted, pg: pg, ratio: p.harmonicRatio) }
        return sorted
    }

    /// Discards notes that are probably just overtones of a lower note.
    ///
    /// Criterion: There is a deeper note that starts at the same time (±35 ms) at a distance of 12, 19, or 24
    /// semitones, and the average note activation of the upper note over the first ~150 ms is less than
    /// `ratio` × that of the lower one.
    static func suppressHarmonics(_ notes: [DetectedNote], pg: Posteriorgram, ratio: Float) -> [DetectedNote] {
        func activation(_ n: DetectedNote) -> Float {
            let bin = n.midi - Posteriorgram.lowestMIDI
            let f0 = max(0, Int((n.onset - pg.startTime) * Posteriorgram.framesPerSecond))
            let f1 = min(pg.frameCount - 1, f0 + 13)
            guard f1 >= f0 else { return 0 }
            var s: Float = 0
            for f in f0...f1 { s += pg.note[f][bin] }
            return s / Float(f1 - f0 + 1)
        }
        var keep = [Bool](repeating: true, count: notes.count)
        for (i, upper) in notes.enumerated() {
            for (j, lower) in notes.enumerated() where i != j && keep[j] {
                let d = upper.midi - lower.midi
                guard d == 12 || d == 19 || d == 24 else { continue }
                // Overtone of an already sounding lower note (also used later).
                let simultaneous = abs(upper.onset - lower.onset) <= 0.035
                let insideLower = upper.onset > lower.onset && upper.onset < lower.offset && upper.confidence < 0.6
                guard simultaneous || insideLower else { continue }
                if activation(upper) < ratio * activation(lower) || upper.duration < 0.6 * lower.duration {
                    keep[i] = false
                    break
                }
            }
        }
        return zip(notes, keep).filter { $0.1 }.map { $0.0 }
    }

    /// Background noise as 10% percentile of frame levels.
    public static func estimateNoiseFloor(_ levels: [Float]) -> Float {
        guard !levels.isEmpty else { return -90 }
        let s = levels.sorted()
        return max(s[s.count / 10], -90)
    }
}

/// Comparison of recognized notes with the reference (Onset-F1 as in my_eval, without offsets).
public struct TranscriptionScore: Sendable, CustomStringConvertible {
    public var reference: Int
    public var detected: Int
    public var matched: Int
    public var octaveErrors: Int
    public var meanOnsetError: Double
    public var maxOnsetError: Double

    public var precision: Double { detected == 0 ? 1 : Double(matched) / Double(detected) }
    public var recall: Double { reference == 0 ? 1 : Double(matched) / Double(reference) }
    public var f1: Double { precision + recall == 0 ? 0 : 2 * precision * recall / (precision + recall) }

    public var description: String {
        String(format: "P %.2f  R %.2f  F1 %.2f  (ref %d, rec %d, octave errors %d, avg. Δt %.0f ms, max %.0f ms)",
               precision, recall, f1, reference, detected, octaveErrors, meanOnsetError * 1000, maxOnsetError * 1000)
    }

    public static func evaluate(reference: [(midi: Int, onset: Double)], detected: [DetectedNote],
                                tolerance: Double = 0.05, latency: Double = 0) -> TranscriptionScore {
        var used = Set<Int>()
        var matched = 0
        var errors: [Double] = []
        for r in reference {
            var best: (Int, Double)?
            for (i, d) in detected.enumerated() where !used.contains(i) && d.midi == r.midi {
                let dt = abs(d.onset - latency - r.onset)
                if dt <= tolerance && (best == nil || dt < best!.1) { best = (i, dt) }
            }
            if let b = best { used.insert(b.0); matched += 1; errors.append(b.1) }
        }
        var octave = 0
        for (i, d) in detected.enumerated() where !used.contains(i) {
            if reference.contains(where: { abs($0.onset - (d.onset - latency)) <= tolerance && abs($0.midi - d.midi) == 12 }) {
                octave += 1
            }
        }
        return TranscriptionScore(reference: reference.count, detected: detected.count, matched: matched,
                                  octaveErrors: octave,
                                  meanOnsetError: errors.isEmpty ? 0 : errors.reduce(0, +) / Double(errors.count),
                                  maxOnsetError: errors.max() ?? 0)
    }
}
