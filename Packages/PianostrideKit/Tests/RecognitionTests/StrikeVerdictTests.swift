import Foundation
import Testing
@testable import Recognition

/// Verdicts of the sound template matching from the running audio (`StrikeVerdictComputer`).
@Suite("Strike verdicts")
struct StrikeVerdictTests {
    static let sr = StrikeVerdictComputer.sampleRate

    static func computer() -> StrikeVerdictComputer {
        StrikeVerdictComputer(recordings: (36...96).map {
            StrikeVerdictComputer.recording(midi: $0, samples: KeyTemplatesTests.tone($0), sampleRate: sr)
        })!
    }

    /// Silence, then a tone (strike at `lead` + 0.05 s), in blocks as in the listener.
    static func feed(_ c: StrikeVerdictComputer, _ audio: [Float], block: Int = 512, startTime: Double = 0,
                     onRequest: (Double) -> Void = { _ in }) -> [StrikeVerdict] {
        var out: [StrikeVerdict] = []
        var i = 0
        while i < audio.count {
            let end = min(audio.count, i + block)
            c.append(Array(audio[i..<end]), startTime: startTime + Double(i) / sr)
            onRequest(startTime + Double(end) / sr)
            out += c.poll()
            i = end
        }
        return out
    }

    /// Different level and different noise than the reference (like another session). Not out of tune: A
    /// digital keyboard sounds the same volume in every session; just shifting 4 cents at high notes shifts
    /// the spectral peaks by almost one FFT grid and pushes the similarity below the threshold.
    static func stream(_ midi: Int, lead: Double = 0.3, tail: Double = 0.4, gain: Float = 0.2) -> [Float] {
        [Float](repeating: 0, count: Int(lead * sr))
            + KeyTemplatesTests.tone(midi, gain: gain, seed: 7, noise: 0.0005)
            + [Float](repeating: 0, count: Int(tail * sr))
    }

    @Test func identifiesTheStruckKeyFromTheStream() {
        for midi in [36, 41, 47, 48, 59, 60, 72, 84, 96] {
            let c = Self.computer()
            var requested = false
            // The tracker reports the strike a little later than the level increase (here +15 ms) and only
            // when there is already ≈ 0.1 s of audio afterwards.
            let onset = 0.3 + 0.05 + 0.015
            let verdicts = Self.feed(c, Self.stream(midi), startTime: 100) { now in
                if !requested, now >= 100 + onset + 0.1 {
                    requested = true
                    c.request(onset: 100 + onset)
                    c.request(onset: 100 + onset + 0.02)   // // Octave/partial of the same strike: a judgment
                }
            }
            #expect(verdicts.count == 1)
            guard let v = verdicts.first else { continue }
            #expect(v.key == midi, "Key \(midi) recognized as \(v.key)")
            #expect(v.isConfident(), "Key \(midi): similarity \(v.similarity), margin \(v.margin)")
            #expect(!v.isNoise())
            #expect(abs(v.time - (100 + onset)) < 1e-9)
        }
    }

    /// A judgment will only come when the analysis window is fully available; the lost timeline confuses
    /// those waiting.
    @Test func waitsForTheWindowAndDropsAfterAGap() {
        let c = Self.computer()
        let audio = Self.stream(60)
        let cut = Int((0.3 + 0.05 + 0.15) * Self.sr)
        c.append(Array(audio[..<cut]), startTime: 0)
        c.request(onset: 0.36)
        #expect(c.poll().isEmpty)
        #expect(c.hasPending)
        c.append(Array(audio[cut...]), startTime: Double(cut) / Self.sr)
        #expect(c.poll().count == 1)
        c.request(onset: 0.37)
        #expect(c.poll().isEmpty)
        // Time axis jump (e.g., restart of the entry): Buffers and pending entries expire.
        c.request(onset: 1.0)
        c.append([Float](repeating: 0, count: 2_048), startTime: 50)
        #expect(!c.hasPending)
    }

    /// A sound (noise burst) is not necessarily similar to any key.
    @Test func noiseBurstIsNotAConfidentKey() {
        let c = Self.computer()
        var rng = SystemRandomNumberGeneratorSeeded(seed: 5)
        let burst = (0..<Int(0.3 * Self.sr)).map { i in
            Float.random(in: -1...1, using: &rng) * 0.2 * exp(-Float(i) / Float(0.05 * Self.sr))
        }
        let audio = [Float](repeating: 0, count: Int(0.3 * Self.sr)) + burst + [Float](repeating: 0, count: Int(0.3 * Self.sr))
        let v = c.verdict(in: audio, sampleRate: Self.sr, onset: 0.31)
        #expect(!v.isConfident())
        #expect(v.isNoise())
    }
}
