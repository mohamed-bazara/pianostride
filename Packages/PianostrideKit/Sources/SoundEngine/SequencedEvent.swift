import AVFoundation
import Foundation
import MusicCore

/// An event that is played by the sequencer.
///
/// Times are seconds **per piece at original tempo** (not real-time): The tempo factor is only applied when
/// playing. This means that once an event plan is generated, it remains valid even if the user changes the
/// tempo during playback. Negative times are allowed (count-in before the start of a piece, see
/// `Metronome.countIn`).
public struct SequencedEvent: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// Piano tone; `duration` in seconds at original tempo.
        case note(midi: Int, velocity: Int, duration: Double)
        /// Metronome click; `accent` = beat 1 (higher, louder sound).
        case click(accent: Bool)
    }

    public var time: Double
    public var kind: Kind
    /// Freely selectable identifier (e.g., `TimelineNote.id`) for highlighting and recording; −1 = none.
    public var tag: Int

    public init(time: Double, kind: Kind, tag: Int = -1) {
        self.time = time
        self.kind = kind
        self.tag = tag
    }

    public static func note(_ midi: Int, at time: Double, duration: Double, velocity: Int = 80, tag: Int = -1) -> SequencedEvent {
        SequencedEvent(time: time, kind: .note(midi: midi, velocity: velocity, duration: duration), tag: tag)
    }

    public static func click(at time: Double, accent: Bool, tag: Int = -1) -> SequencedEvent {
        SequencedEvent(time: time, kind: .click(accent: accent), tag: tag)
    }

    public func shifted(by seconds: Double) -> SequencedEvent {
        var e = self
        e.time += seconds
        return e
    }

    public var isClick: Bool { if case .click = kind { return true } else { return false } }

    public var midi: Int? { if case .note(let m, _, _) = kind { return m } else { return nil } }
}

/// An actually triggered event (replay protocol).
///
/// Serves the self-sound mask (`TempoJudge.addSelfSounds`) and latency measurement: Both need the time at
/// which the tone *really* leaves the output — not the scheduled one.
public struct PlayedEvent: Sendable, Hashable {
    /// Playback handle (`PlaybackHandle.id`); 0 = single note via `playNote`.
    public var playbackID: Int
    public var event: SequencedEvent
    /// Host time in seconds (`HostClock`), the time at which the first sample of the event is generated on
    /// the device (including the device's output latency). In offline mode (no host time), this is
    /// `sampleTime / sampleRate`.
    public var hostTime: Double
    /// Whether `hostTime` comes from a real device host time.
    public var hostTimeValid: Bool
    /// Event's engine sample time (render time axis).
    public var sampleTime: Double
    /// Sound duration in real-time seconds (note duration ÷ tempo factor); 0 for clicks.
    public var wallDuration: Double
}

/// Count-in: clicks before the start of the piece (negative times).
public struct CountIn: Sendable, Hashable {
    public var events: [SequencedEvent]
    /// Length in seconds at original tempo.
    public var duration: Double

    /// Real-time pre-run so that the count-in is completely before position 0.
    public func startDelay(tempoFactor: Double) -> Double {
        duration / max(0.05, tempoFactor)
    }

    /// Count-in before any starting position (e.g., loop start).
    public func events(before position: Double) -> [SequencedEvent] {
        events.map { $0.shifted(by: position) }
    }
}

/// Metronome: click sounds and click patterns.
///
/// Why synthetic clicks instead of samples or a second GM instrument? A short, high-pitched woodblock sound
/// is audible in every room, has a sharp attack (good for latency measurement), and lies spectrally above
/// most piano root notes, so it interferes little with pitch recognition. It doesn't require a resource file
/// or a license.
public enum Metronome {
    /// Count-in with `beats` beats at `bpm` (original tempo); the first is emphasized.
    public static func countIn(beats: Int, bpm: Double) -> CountIn {
        let n = max(0, beats)
        let beat = 60 / max(1, bpm)
        let events = (0..<n).map { i in SequencedEvent.click(at: -Double(n - i) * beat, accent: i == 0) }
        return CountIn(events: events, duration: Double(n) * beat)
    }

    /// Count-in over `measures` whole measures (each "one" emphasized), e.g., two measures for beginners.
    public static func countIn(beatsPerMeasure: Int, measures: Int, bpm: Double) -> CountIn {
        let per = max(1, beatsPerMeasure)
        let n = max(0, measures) * per
        let beat = 60 / max(1, bpm)
        let events = (0..<n).map { i in SequencedEvent.click(at: -Double(n - i) * beat, accent: i % per == 0) }
        return CountIn(events: events, duration: Double(n) * beat)
    }

    /// Even clicks over `measures` measures (emphasis on the 1).
    public static func clicks(bpm: Double, beatsPerMeasure: Int, measures: Int, startingAt start: Double = 0) -> [SequencedEvent] {
        let beat = 60 / max(1, bpm)
        let perMeasure = max(1, beatsPerMeasure)
        return (0..<(max(0, measures) * perMeasure)).map { i in
            SequencedEvent.click(at: start + Double(i) * beat, accent: i % perMeasure == 0)
        }
    }

    /// Clicks corresponding to the score: beats according to time signature (6/8 in dotted quarters), tempo
    /// changes over the timeline, pickup counted from the beat start (the first click of a pickup is
    /// therefore not emphasized, just as you count it: "... 3, 4 | 1").
    public static func clicks(for timeline: Timeline) -> [SequencedEvent] {
        var out: [SequencedEvent] = []
        for m in timeline.measures {
            let pulse = m.time.pulse
            guard pulse > .zero, m.duration > .zero else { continue }
            let full = m.time.measureDuration
            // Missing portion at the front (pickup): Clicks are on the grid of the full measure.
            let missing = m.duration < full ? full - m.duration : .zero
            var k = 0
            if missing > .zero {
                let q = missing / pulse
                k = (q.numerator + q.denominator - 1) / q.denominator // round up
            }
            while true {
                let offset = m.offset + pulse * k - missing
                if offset >= m.end { break }
                if offset >= m.offset {
                    out.append(.click(at: timeline.seconds(at: offset), accent: k % max(1, m.time.pulsesPerMeasure) == 0))
                }
                k += 1
                if k > 256 { break } // // Protection against absurd time signatures
            }
        }
        return out
    }

    // MARK: Click sound

    /// Base frequency of the click in Hz (emphasis higher).
    public static func clickFrequency(accent: Bool) -> Double { accent ? 2_100 : 1_500 }

    /// Key that is closest to the fundamental frequency of the click (1.5 kHz ≈ MIDI 90, 2.1 kHz ≈ 96). For a
    /// self-sound mask: If the detection reports each click as a tone, then on this key (± 1 half step). The
    /// dissonant second partial is above C7 (MIDI 96).
    public static func clickMIDI(accent: Bool) -> Int {
        Int((69 + 12 * log2(clickFrequency(accent: accent) / 440)).rounded())
    }

    /// Produces a short wood block sound (mono).
    ///
    /// Model: two strongly damped sinus oscillations (fundamental and inharmonic partials, like those of a
    /// struck wooden block) plus a 1-ms noise impulse for the "click" attack. Emphasis: higher (≈ 2.1 instead
    /// of 1.5 kHz) and louder.
    public static func clickSamples(accent: Bool, sampleRate: Double) -> [Float] {
        let sr = max(8_000, sampleRate)
        let length = Int(0.06 * sr)
        let f1 = clickFrequency(accent: accent)
        let f2 = f1 * 2.76
        let decay1 = accent ? 0.012 : 0.010
        let decay2 = 0.004
        let gain: Double = accent ? 0.9 : 0.6
        let ramp = max(1, Int(0.0002 * sr)) // // 0.2 ms settling time against crack noise
        var rng: UInt64 = accent ? 0xC11C_0001 : 0xC11C_0002
        var out = [Float](repeating: 0, count: length)
        var peak = 0.0
        var raw = [Double](repeating: 0, count: length)
        for i in 0..<length {
            let t = Double(i) / sr
            var v = sin(2 * .pi * f1 * t) * exp(-t / decay1) + 0.5 * sin(2 * .pi * f2 * t) * exp(-t / decay2)
            if t < 0.001 {
                rng = rng &* 6364136223846793005 &+ 1442695040888963407
                let noise = Double(Int64(bitPattern: rng >> 11) % 2048) / 1024.0 - 1 // −1 … +1
                v += 0.4 * noise * (1 - t / 0.001)
            }
            if i < ramp { v *= Double(i + 1) / Double(ramp) }
            raw[i] = v
            peak = max(peak, abs(v))
        }
        let scale = peak > 0 ? gain / peak : 0
        for i in 0..<length { out[i] = Float(raw[i] * scale) }
        return out
    }

    /// Click sound as `AVAudioPCMBuffer` (mono, Float32), e.g., for your own player nodes.
    public static func clickBuffer(accent: Bool, sampleRate: Double) -> AVAudioPCMBuffer? {
        let samples = clickSamples(accent: accent, sampleRate: sampleRate)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress { data.update(from: base, count: samples.count) }
        }
        return buffer
    }
}

public extension SequencedEvent {
    /// Event plan from a timeline: notes (ties are already summarized there) and optionally metronome clicks.
    /// `tag` of the notes = `TimelineNote.id`. strikes musically designed (beat emphasis, melody, slight
    /// deviation, see `PianoVoicing`).
    static func events(from timeline: Timeline, notes includeNotes: Bool = true, metronome: Bool = false) -> [SequencedEvent] {
        var out: [SequencedEvent] = []
        if includeNotes {
            let voiced = PianoVoicing.velocities(for: timeline)
            out += timeline.notes.map {
                .note($0.midi, at: $0.onsetSeconds, duration: max(0.01, $0.durationSeconds),
                      velocity: voiced[$0.id] ?? $0.velocity, tag: $0.id)
            }
        }
        if metronome { out += Metronome.clicks(for: timeline) }
        return out.sorted { $0.time < $1.time }
    }
}
