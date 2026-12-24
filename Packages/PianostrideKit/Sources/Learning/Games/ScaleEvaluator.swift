import Foundation
import MusicCore

/// Parameters of a scale/technique exercise in the learning path: `{"scale": "major", "tonic": "G",
/// "octaves": 1, "hands": "right", "tempo": 60}`.
public struct ScaleExerciseParameters: Codable, Hashable, Sendable {
    public var scale: ScaleType
    public var tonic: String
    public var octaves: Int
    public var hands: HandSelection
    public var tempo: Double

    public init(scale: ScaleType = .major, tonic: String = "C", octaves: Int = 1, hands: HandSelection = .right,
                tempo: Double = 60) {
        self.scale = scale
        self.tonic = tonic
        self.octaves = octaves
        self.hands = hands
        self.tempo = tempo
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case scale, tonic, octaves, hands, tempo }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(scale: try c.value(.scale, default: .major), tonic: try c.value(.tonic, default: "C"),
                  octaves: try c.value(.octaves, default: 1), hands: try c.value(.hands, default: .right),
                  tempo: try c.value(.tempo, default: 60))
        guard TheoryNames.pitchName(tonic) != nil else {
            throw CurriculumError(.invalidValue(field: "tonic", reason: "“\(tonic)” is not a note name like “C” or “F#”."))
        }
        guard (1...2).contains(octaves) else {
            throw CurriculumError(.invalidValue(field: "octaves", reason: "\(octaves) – allowed are 1 or 2 octaves."))
        }
        guard (30...200).contains(tempo) else {
            throw CurriculumError(.invalidValue(field: "tempo", reason: "\(tempo) bpm is outside 30–200."))
        }
    }
}

/// A noticeable gap between two strikes.
public struct ScaleOutlier: Hashable, Sendable {
    /// Distance index: between tone `index` and `index + 1`.
    public var index: Int
    public var interval: Double
    /// Deviation from the median in percent of the median (+ = too long/stiff).
    public var deviation: Double
    /// It is due to a thumb-over-thumb position (thumb underneath or finger over the thumb).
    public var atThumbTransition: Bool
}

/// Analysis of a played scale/exercise.
public struct ScaleEvaluation: Hashable, Sendable {
    public var noteCount: Int
    /// Median of the distances (see).
    public var medianInterval: Double?
    /// Tempo in beats per minute, relative to `notesPerBeat`.
    public var tempoBPM: Double?
    /// Variation coefficient of the distances (dispersion / mean).
    public var variation: Double?
    /// Uniformity 0...1 (1 = completely uniform; 0 from 25% scatter).
    public var evenness: Double
    public var outliers: [ScaleOutlier]
    /// The gaps accumulate at thumb transitions → practice thumb insoles.
    public var thumbTransitionProblem: Bool
    /// Friendly feedback (German).
    public var message: String
}

/// Measures evenness and tempo from strike times (FEATURE-SPEC §8).
///
/// Why the median as the reference instead of the mean? A single spike at the thumb joint raises the mean and
/// would make the uniform intervals appear “too short.”
public enum ScaleEvaluator {
    /// From this deviation from the median, a distance is considered an outlier.
    public static let outlierThreshold = 0.25

    /// Indices i, at which there is a thumb transition between tone i and i+1.
    public static func thumbTransitions(fingering: [Int?]) -> Set<Int> {
        var out = Set<Int>()
        for i in 0..<max(0, fingering.count - 1) {
            guard let a = fingering[i], let b = fingering[i + 1] else { continue }
            // Thumb under (3/4 → 1) or finger over the thumb (1 → 3/4). 2 → 1 and 1 → 2 are ordinary
            // neighboring fingers and not a transition.
            if (b == 1 && a >= 3) || (a == 1 && b >= 3) { out.insert(i) }
        }
        return out
    }

    public static func evaluate(onsets rawOnsets: [Double], fingering: [Int?] = [], notesPerBeat: Double = 2) -> ScaleEvaluation {
        let onsets = rawOnsets.filter(\.isFinite).sorted()
        let intervals = zip(onsets.dropFirst(), onsets).map { $0 - $1 }.filter { $0 > 0 }
        guard intervals.count >= 2 else {
            return ScaleEvaluation(noteCount: onsets.count, medianInterval: intervals.first, tempoBPM: nil, variation: nil,
                                   evenness: 0, outliers: [], thumbTransitionProblem: false,
                                   message: "Too few notes for an evaluation – play the whole scale.")
        }
        let sorted = intervals.sorted()
        let median = sorted.count % 2 == 1 ? sorted[sorted.count / 2]
            : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        let sd = (intervals.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(intervals.count)).squareRoot()
        let cv = mean > 0 ? sd / mean : 0
        let evenness = max(0, min(1, 1 - cv / 0.25))
        let transitions = thumbTransitions(fingering: fingering)
        var outliers: [ScaleOutlier] = []
        for (i, ioi) in intervals.enumerated() {
            let dev = median > 0 ? (ioi - median) / median : 0
            if abs(dev) > outlierThreshold {
                outliers.append(ScaleOutlier(index: i, interval: ioi, deviation: dev, atThumbTransition: transitions.contains(i)))
            }
        }
        let atThumb = outliers.filter(\.atThumbTransition).count
        // Problem with the thumb: at least 2 extrusions there and more than half of all extrusions.
        let thumbProblem = atThumb >= 2 && Double(atThumb) > Double(outliers.count) / 2
        let tempo = median > 0 ? 60 / (median * notesPerBeat) : nil
        let message: String
        if thumbProblem {
            message = "The thumb under still hesitates. Practice it slowly on its own: the hand glides, the thumb leads."
        } else if evenness >= 0.85 {
            message = "Very even! You can raise the tempo by 5%."
        } else if evenness >= 0.6 {
            message = "Fairly even already. Count along quietly or add the metronome."
        } else {
            message = "The distances still vary a lot. Better slower but completely even."
        }
        return ScaleEvaluation(noteCount: onsets.count, medianInterval: median, tempoBPM: tempo, variation: cv,
                               evenness: evenness, outliers: outliers, thumbTransitionProblem: thumbProblem, message: message)
    }
}
