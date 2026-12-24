import Foundation
import MusicCore

/// Writes a `Score` as a standard MIDI file (SMF 1, 480 ticks per quarter note).
///
/// Structure: track 0 = conductor track (title, time signatures, key signatures, tempo map), then one track
/// per hand (“Right Hand” channel 1, “Left Hand” channel 2), so that DAWs and our own reader can separate the
/// hands again. The notes come from the `Timeline` – ties are already merged into one sounding note and
/// dynamics are translated into velocity.
///
/// `tempoFactor` scales all tempos (0.5 = half tempo), e.g., for a slow practice export. A pickup is written
/// as a separate, short time signature at the beginning (e.g., 1/4 before 4/4); the `MIDIFileReader`
/// recognizes this again.
public enum MIDIFileWriter {
    public static let ticksPerQuarter = 480

    public static func write(_ score: Score, tempoFactor: Double = 1) -> Data {
        let factor = tempoFactor.isFinite && tempoFactor > 0 ? tempoFactor : 1
        let endTick = tick(score.duration)
        var tracks: [[UInt8]] = []

        // Conductor track
        var conductor: [(Int, Int, [UInt8])] = []
        conductor.append((0, 0, meta(0x03, Array(score.title.utf8))))
        let pickup = ScoreAssembly.hasPickup(score.measures)
        for (i, m) in score.measures.enumerated() {
            let prev = i > 0 ? score.measures[i - 1] : nil
            if i == 0 && pickup, let sig = pickupSignature(m) {
                conductor.append((0, 1, timeSignatureMeta(sig.0, sig.1)))
            } else if prev == nil || prev?.time != m.time || (i == 1 && pickup) {
                conductor.append((tick(m.offset), 1, timeSignatureMeta(m.time.beats, m.time.beatType)))
            }
            if prev == nil || prev?.key != m.key {
                let sf = UInt8(bitPattern: Int8(max(-7, min(7, m.key.fifths))))
                conductor.append((tick(m.offset), 2, meta(0x59, [sf, m.key.mode == .minor ? 1 : 0])))
            }
        }
        let tempos = score.tempos.isEmpty ? [TempoChange(offset: .zero, tempo: score.initialTempo)] : score.tempos
        for t in tempos {
            let quarterBPM = t.tempo.bpm * t.tempo.beatUnit.doubleValue * 4 * factor
            let us = quarterBPM.isFinite && quarterBPM > 0 ? min(60_000_000 / quarterBPM, Double(0xFF_FFFF)) : 500_000
            let v = max(1, Int(us.rounded()))
            conductor.append((tick(t.offset), 3, meta(0x51, [UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])))
        }
        tracks.append(encode(conductor, end: endTick))

        // One track per hand.
        let timeline = Timeline(score: score)
        for (hand, channel, name) in [(Hand.right, 0, "Right Hand"), (Hand.left, 1, "Left Hand")] {
            let notes = timeline.notes.filter { $0.hand == hand }
            guard !notes.isEmpty else { continue }
            var events: [(Int, Int, [UInt8])] = [(0, 0, meta(0x03, Array(name.utf8))),
                                                 (0, 1, [UInt8(0xC0 | channel), 0])]
            for n in notes where (0...127).contains(n.midi) {
                let on = tick(n.onset)
                let off = max(on + 1, tick(n.onset + n.duration))
                let vel = UInt8(max(1, min(127, n.velocity)))
                // Note-offs before note-ons on the same tick, so that repetitions start over.
                events.append((off, 2, [UInt8(0x80 | channel), UInt8(n.midi), 64]))
                events.append((on, 3, [UInt8(0x90 | channel), UInt8(n.midi), vel]))
            }
            tracks.append(encode(events, end: endTick))
        }

        var out: [UInt8] = Array("MThd".utf8)
        out += be32(6) + be16(1) + be16(UInt16(tracks.count)) + be16(UInt16(ticksPerQuarter))
        for t in tracks { out += Array("MTrk".utf8) + be32(UInt32(t.count)) + t }
        return Data(out)
    }

    // MARK: - Intern

    static func tick(_ f: Fraction) -> Int {
        let q = f * (4 * ticksPerQuarter)
        return q.denominator == 1 ? q.numerator : Int(q.doubleValue.rounded())
    }

    /// Pickup as time signature n/d (d = power of two ≥ time signature denominator), if possible.
    static func pickupSignature(_ m: MeasureInfo) -> (Int, Int)? {
        var d = m.time.beatType
        while (m.duration * d).denominator != 1 && d < 64 { d *= 2 }
        let n = m.duration * d
        guard n.denominator == 1, n.numerator > 0, n.numerator < 256 else { return nil }
        return (n.numerator, d)
    }

    static func timeSignatureMeta(_ beats: Int, _ beatType: Int) -> [UInt8] {
        var dd = 0
        while (1 << dd) < beatType && dd < 6 { dd += 1 }
        let compound = beatType == 8 && beats % 3 == 0 && beats > 3
        return meta(0x58, [UInt8(max(1, min(255, beats))), UInt8(dd), compound ? 36 : 24, 8])
    }

    static func meta(_ type: UInt8, _ payload: [UInt8]) -> [UInt8] {
        [0xFF, type] + vlq(payload.count) + payload
    }

    /// Events (tick, sorting key, bytes) → trace data with delta times and tracing.
    static func encode(_ events: [(Int, Int, [UInt8])], end: Int) -> [UInt8] {
        let sorted = events.enumerated().sorted {
            ($0.element.0, $0.element.1, $0.offset) < ($1.element.0, $1.element.1, $1.offset)
        }.map(\.element)
        var out: [UInt8] = []
        var last = 0
        for (t, _, bytes) in sorted {
            out += vlq(max(0, t - last)) + bytes
            last = max(last, t)
        }
        out += vlq(max(0, end - last)) + [0xFF, 0x2F, 0x00]
        return out
    }

    static func vlq(_ value: Int) -> [UInt8] {
        var v = max(0, min(value, 0x0FFF_FFFF))
        var out: [UInt8] = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            out.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return out
    }

    static func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
}
