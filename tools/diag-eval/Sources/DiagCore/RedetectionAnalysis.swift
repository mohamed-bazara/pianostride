import Foundation
import Recognition

/// Investigate repeat reports of the same key: If the same key is pressed again after a strike, is that a
/// genuine new strike—or an artifact, e.g., when releasing the key (Earlier versions: in the rhythm game, an
/// “additional strike” just before the next note, exactly where the previous Whole Note was released)?
///
/// Per event: level curve and note activation before and after the strike. A real strike makes the level
/// rise; a release makes it fall.
public enum RedetectionAnalysis {
    public struct Row: Codable, Sendable {
        public var time: Double
        public var midi: Int
        public var name: String
        public var confidence: Float
        public var sustain: Float
        public var tentative: Bool
        /// Distance to the previous report of the same key (nil = first report).
        public var sincePrevious: Double?
        /// The key was considered to be sounding upon arrival.
        public var wasSounding: Bool
        /// Level (dBFS): Average of frames -6...-2 before the strike, maximum of frames 0...+6 afterwards.
        public var levelBefore: Float
        public var levelAfter: Float
        /// Note activation of this key: Maximum −6…−2 before the strike, maximum 0…+6 afterwards.
        public var activationBefore: Float
        public var activationAfter: Float
        /// Was there a note-out of the same key for a short time (±0.25 s) around this message?
        public var nearOff: Double?
    }

    public static func analyze(_ run: ChainRun) -> [Row] {
        let pg = run.posteriorgram
        guard pg.frameCount > 0 else { return [] }
        func frame(_ t: Double) -> Int { Int(((t - pg.startTime) * Posteriorgram.framesPerSecond).rounded()) }
        func level(_ f0: Int, _ f1: Int, mean: Bool) -> Float {
            let a = max(0, f0), b = min(pg.frameCount - 1, f1)
            guard b >= a, !pg.levelDB.isEmpty else { return -120 }
            let xs = (a...b).map { $0 < pg.levelDB.count ? pg.levelDB[$0] : -120 }
            return mean ? xs.reduce(0, +) / Float(xs.count) : (xs.max() ?? -120)
        }
        func activation(_ midi: Int, _ f0: Int, _ f1: Int) -> Float {
            let k = midi - Posteriorgram.lowestMIDI
            let a = max(0, f0), b = min(pg.frameCount - 1, f1)
            guard b >= a, k >= 0, k < 88 else { return 0 }
            return (a...b).map { pg.note[$0][k] }.max() ?? 0
        }
        var offs: [Int: [Double]] = [:]
        for d in run.deliveries { for e in d.events where e.kind == .off { offs[e.midi, default: []].append(e.time) } }
        var last: [Int: Double] = [:]
        var rows: [Row] = []
        for d in run.deliveries {
            for e in d.events where e.kind == .on {
                let f = frame(e.time)
                let off = offs[e.midi]?.filter { abs($0 - e.time) <= 0.25 }.min { abs($0 - e.time) < abs($1 - e.time) }
                rows.append(Row(time: e.time, midi: e.midi, name: PitchLabel.name(e.midi), confidence: e.confidence, sustain: e.sustain,
                                tentative: e.isTentative, sincePrevious: last[e.midi].map { e.time - $0 },
                                wasSounding: d.sounding.contains(e.midi),
                                levelBefore: level(f - 6, f - 2, mean: true), levelAfter: level(f, f + 6, mean: false),
                                activationBefore: activation(e.midi, f - 6, f - 2), activationAfter: activation(e.midi, f, f + 6),
                                nearOff: off.map { $0 - e.time }))
                last[e.midi] = e.time
            }
        }
        return rows
    }
}
