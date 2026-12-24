import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// Repeated tones must count, even faster and quieter than the previous strike.
///
/// May the tracker discard repetitions of the same key without a level rise (releasing a whole note appeared
/// as an extra strike in Rhythm)? Result: no – connected, quieter repetitions often have no level rise (with
/// 2 dB: 38 → 18 recognized). `minRetriggerRiseDB` therefore stays off; this test makes sure that future
/// changes to the tracker do not swallow repeated notes.
///
/// A pair is generated for each key: the first strike is strong, the second after `gap` seconds with a lower
/// volume, bound (the first sounds until just before the second).
@Suite("Repeated notes", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TW_AUDIO_TESTS"] != nil))
struct RepeatedNotesTests {
    struct Pair {
        var midi: Int
        var gap: Double
        var secondVelocity: Int
        var start: Double
    }

    static let sr = BasicPitchModel.sampleRate

    static func pairs() -> [Pair] {
        var out: [Pair] = []
        var t = 0.5
        for midi in [43, 48, 60, 67, 79] {
            for gap in [0.25, 0.35, 0.5] {
                for v in [85, 55, 40] {
                    out.append(Pair(midi: midi, gap: gap, secondVelocity: v, start: t))
                    t += gap + 1.6
                }
            }
        }
        return out
    }

    static func render(_ pairs: [Pair], profile: DegradationProfile) throws -> [Float] {
        var notes: [RenderNote] = []
        for p in pairs {
            notes.append(RenderNote(midi: p.midi, start: p.start, duration: p.gap - 0.03, velocity: 95))
            notes.append(RenderNote(midi: p.midi, start: p.start + p.gap, duration: 0.6, velocity: p.secondVelocity))
        }
        let a48 = SignalDegrader.apply(profile, to: DSP.normalized(try OfflineRenderer.render(notes: notes)), sampleRate: 48_000)
        var a = DSP.resample(DSP.normalized(a48), from: 48_000, to: sr)
        var rng = SplitMix64(seed: 11)
        for i in a.indices { a[i] += Float(rng.nextGaussian()) * 0.0003 }
        return a
    }

    static func events(_ audio: [Float], rise: Float?) throws -> [NoteEvent] {
        var tp = OnlineNoteTracker.Parameters()
        tp.minRetriggerRiseDB = rise
        let st = StreamingTranscriber(model: BasicPitchPrototypeTests.model)
        let tracker = OnlineNoteTracker(parameters: tp, noiseFloorDB: -66)
        var out: [NoteEvent] = []
        let padded = audio + [Float](repeating: 0, count: 22_050)
        var i = 0
        while i < padded.count {
            if let pg = try st.process(Array(padded[i..<min(i + 512, padded.count)])) { out += tracker.process(pg) }
            i += 512
        }
        return out.filter { $0.kind == .on }
    }

    /// Second strike detected = note on the same key (or its octave, bass) near the strike.
    static func secondDetected(_ p: Pair, in events: [NoteEvent]) -> Bool {
        let t = p.start + p.gap
        return events.contains { e in
            (e.midi == p.midi || (p.midi < 48 && e.midi == p.midi + 12)) && abs(e.time - t) <= 0.07
        }
    }

    @Test func repeatedNotesStillCount() throws {
        let pairs = Self.pairs()
        var lines: [String] = []
        // Measurement Round 8 (current tracker): clean 38/45, keyboard speakers 36/45. The others are very
        // quiet (v40) bound repetitions that the model itself does not report.
        for (profile, minimum) in [(DegradationProfile.clean, 36), (.keyboardSpeaker, 34)] {
            let audio = try Self.render(pairs, profile: profile)
            let events = try Self.events(audio, rise: OnlineNoteTracker.Parameters().minRetriggerRiseDB)
            let detected = pairs.filter { Self.secondDetected($0, in: events) }
            lines.append("| \(profile.name) | \(detected.count)/\(pairs.count) |")
            #expect(detected.count >= minimum, "\(profile.name): only \(detected.count) of \(pairs.count) repetitions recognized")
        }
        print("RECOGNITION REPETITIONS (second strike recognized)\n| Profile | recognized |\n|---|---|\n" + lines.joined(separator: "\n"))
    }
}
