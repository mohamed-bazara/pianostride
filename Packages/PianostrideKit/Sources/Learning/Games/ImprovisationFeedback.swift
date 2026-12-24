import Foundation
import MusicCore

/// A played tone when improvising.
public struct PlayedNote: Codable, Hashable, Sendable {
    public var midi: Int
    /// Strike in seconds from the start.
    public var onset: Double
    public var duration: Double?

    public init(midi: Int, onset: Double, duration: Double? = nil) {
        self.midi = midi
        self.onset = onset
        self.duration = duration
    }
}

/// Key performance indicators and a friendly feedback on an improvisation.
public struct ImprovisationReport: Hashable, Sendable {
    public var noteCount: Int
    /// Percentage of leading-tone tones (0...1).
    public var inScaleShare: Double
    /// Tone range in half tones.
    public var rangeSemitones: Int
    /// Different tones.
    public var distinctPitches: Int
    /// Rhythmic diversity 0...1 (normalized entropy of note lengths on the sixteenth-note grid).
    public var rhythmicVariety: Double
    /// Pauses of at least one beat.
    public var breathingPauses: Int
    public var message: String
}

/// Feedback without "true/false" (FEATURE-SPEC §8.7): What was nice, what can you try?
///
/// Why no point value? Improvisation should remain fear-free; a number invites optimization ("100%
/// in the scale"), which rewards boring music. The metrics are only used to select ONE proposal, which is
/// formulated as an invitation.
public enum ImprovisationFeedback {
    public static func evaluate(_ notes: [PlayedNote], scale: ScaleType, tonicPitchClass: Int,
                                tempo: Double = 80) -> ImprovisationReport {
        let sorted = notes.filter { $0.onset.isFinite }.sorted { $0.onset < $1.onset }
        // The root note comes only as a pitch class: notation as in C major (F♯ instead of G♭).
        let tonic = TheoryNames.spelling(midi: 60 + ((tonicPitchClass % 12) + 12) % 12, key: .cMajor)
        let scaleName = Scale(tonic: tonic, type: scale).displayName
        guard !sorted.isEmpty else {
            var empty = ImprovisationReport(noteCount: 0, inScaleShare: 0, rangeSemitones: 0, distinctPitches: 0,
                                            rhythmicVariety: 0, breathingPauses: 0, message: "")
            empty.message = message(for: empty, scaleName: scaleName)
            return empty
        }
        let pcs = Set(scale.intervals.map { ((tonicPitchClass + $0) % 12 + 12) % 12 })
        let inScale = Double(sorted.filter { pcs.contains((($0.midi % 12) + 12) % 12) }.count) / Double(sorted.count)
        let midis = sorted.map(\.midi)
        let range = (midis.max() ?? 0) - (midis.min() ?? 0)
        let distinct = Set(midis).count

        let beat = 60 / max(20, tempo)
        let iois = zip(sorted.dropFirst(), sorted).map { $0.onset - $1.onset }
        // Grid in sixteenths (quarter note / 4), long values limited to a whole.
        let quantized = iois.map { min(16, max(1, Int(($0 / beat * 4).rounded()))) }
        var counts: [Int: Int] = [:]
        quantized.forEach { counts[$0, default: 0] += 1 }
        var variety = 0.0
        if quantized.count >= 2, counts.count > 1 {
            let n = Double(quantized.count)
            let entropy = counts.values.map { Double($0) / n }.map { -$0 * log2($0) }.reduce(0, +)
            variety = min(1, entropy / log2(min(n, 6)))
        }
        // Rest = gap between the end of the note (if measured) or the strike and the next strike ≥ 1 beat.
        let pauses = zip(sorted.dropFirst(), sorted).filter { next, cur in
            let end = cur.onset + (cur.duration ?? 0)
            return next.onset - end >= beat * (cur.duration == nil ? 2 : 1)
        }.count

        var report = ImprovisationReport(noteCount: sorted.count, inScaleShare: inScale, rangeSemitones: range,
                                         distinctPitches: distinct, rhythmicVariety: variety, breathingPauses: pauses,
                                         message: "")
        report.message = message(for: report, scaleName: scaleName)
        return report
    }

    /// One suggestion for the metrics (glossary terms, the only source for this text). `scaleName` names the
    /// scale with the root note, e.g., “C major pentatonic Scale” – callers with their own spelling of the
    /// root note (B♭ instead of A♯) submit their name.
    public static func message(for r: ImprovisationReport, scaleName: String) -> String {
        if r.noteCount == 0 {
            return "No note arrived this time. Just start playing – begin with two or three notes."
        }
        if r.noteCount < 4 { return "A nice start! Dare to play a few more notes." }
        if r.inScaleShare < 0.7 {
            return "Many notes were outside the \(scaleName) – try to stick to the highlighted keys. A “foreign” note sounds good if a neighboring note from the scale follows it."
        }
        if r.rangeSemitones < 5 {
            return "You stay close together. Wander up or down for a change – the scale goes on."
        }
        if r.rhythmicVariety < 0.35 {
            return "All in the same note values – mix long and short notes, that brings the melody to life."
        }
        if r.breathingPauses == 0 && r.noteCount >= 12 {
            return "Leave some air in between: short rests turn notes into sentences, as in speaking."
        }
        return "Nicely varied! Next, try repeating a small idea and changing it slightly."
    }
}
