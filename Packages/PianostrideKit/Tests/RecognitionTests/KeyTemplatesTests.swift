import Foundation
import Testing
@testable import Recognition

/// Sound template comparison with synthetic overtones (experiment, see
///. The actual recordings are checked by `diag-templates`.
@Suite("Sound template matching")
struct KeyTemplatesTests {
    static let sampleRate = 22_050.0

    /// Tone with 12 partials (1/k), strike at 0.05 s. The root note is almost completely missing under C4 –
    /// like in the speaker of the PSR-F52.
    static func tone(_ midi: Int, gain: Float = 0.3, detuneCents: Double = 0, seed: UInt64 = 1, noise: Float = 0.002) -> [Float] {
        var rng = SystemRandomNumberGeneratorSeeded(seed: seed &+ UInt64(midi))
        let f0 = KeyTemplateSettings.frequency(midi: midi) * pow(2, detuneCents / 1200)
        let n = Int(0.4 * sampleRate), onset = Int(0.05 * sampleRate)
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var v = 0.0
            if i >= onset {
                let t = Double(i - onset) / sampleRate
                for k in 1...12 where f0 * Double(k) < 9_000 {
                    let weak = k == 1 && midi < 60 ? 0.03 : 1.0
                    v += weak / Double(k) * sin(2 * .pi * f0 * Double(k) * t) * exp(-3 * t)
                }
            }
            x[i] = gain * Float(v) + noise * Float.random(in: -1...1, using: &rng)
        }
        return x
    }

    static func bank(_ settings: KeyTemplateSettings = .init()) -> KeyTemplateBank {
        KeyTemplateBank(settings: settings, recordings: (36...96).map {
            .init(midi: $0, samples: tone($0), sampleRate: sampleRate, onset: 0.05)
        })
    }

    @Test func everyKeyMatchesItsOwnTemplate() {
        let bank = Self.bank()
        #expect(bank.keys == Array(36...96))
        for midi in 36...96 {
            // Different level, different noise, 5 cents out of tune: still the same key.
            let x = Self.tone(midi, gain: 0.05, detuneCents: 5, seed: 99, noise: 0.004)
            let m = bank.match(samples: x, sampleRate: Self.sampleRate, onset: 0.05)
            #expect(m?.best == midi, "Key \(midi) recognized as \(m?.best ?? -1)")
            #expect((m?.margin ?? 0) > 0.05)
        }
    }

    @Test func noiseIsLessSimilarThanAnyTone() {
        let bank = Self.bank()
        var rng = SystemRandomNumberGeneratorSeeded(seed: 7)
        let noise = (0..<Int(0.4 * Self.sampleRate)).map { _ in Float.random(in: -0.2...0.2, using: &rng) }
        let n = bank.match(samples: noise, sampleRate: Self.sampleRate, onset: 0.05)
        let t = bank.match(samples: Self.tone(48, seed: 5), sampleRate: Self.sampleRate, onset: 0.05)
        #expect((n?.bestScore ?? 1) < 0.6)
        #expect((t?.bestScore ?? 0) > 0.9)
    }

    @Test func combFindsKeysWithoutTemplates() {
        let settings = KeyTemplateSettings()
        let spectrum = KeySpectrum(settings: settings)
        for midi in [36, 41, 48, 55, 60, 72, 84, 96] {
            let f = spectrum.feature(Self.tone(midi), onset: 0.05)
            #expect(f != nil)
            let m = f.flatMap { HarmonicComb.match(feature: $0, settings: settings, keys: Array(36...96)) }
            #expect(m?.best == midi, "Comb: key \(midi) recognized as \(m?.best ?? -1)")
        }
    }

    @Test func decompositionFindsChordNotes() {
        var settings = KeyTemplateSettings()
        settings.compression = .none
        let bank = Self.bank(settings)
        for chord in [[48, 52, 55], [41, 53, 60, 65, 69], [36, 60, 64, 67]] {
            var x = [Float](repeating: 0, count: Int(0.4 * Self.sampleRate))
            for (i, midi) in chord.enumerated() {
                let t = Self.tone(midi, gain: 0.1, seed: UInt64(20 + i))
                for j in x.indices { x[j] += t[j] }
            }
            let f = KeySpectrum(settings: settings).feature(x, onset: 0.05)
            let d = f.flatMap { bank.decompose(feature: $0) }
            #expect(d != nil)
            guard let d else { continue }
            let top = zip(d.keys, d.scores).sorted { $0.1 > $1.1 }.prefix(chord.count).map(\.0).sorted()
            #expect(top == chord, "Chord \(chord): strongest activations \(top)")
        }
    }

    @Test func shortRecordingGivesNoFeature() {
        let spectrum = KeySpectrum()
        #expect(spectrum.feature([Float](repeating: 0.1, count: 500), onset: 0.05) == nil)
        // Silence: no feature instead of division by zero.
        #expect(spectrum.feature([Float](repeating: 0, count: 22_050), onset: 0.05) == nil)
    }
}

/// Small fixed random generator (SplitMix64), so that the tests are reproducible.
struct SystemRandomNumberGeneratorSeeded: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
