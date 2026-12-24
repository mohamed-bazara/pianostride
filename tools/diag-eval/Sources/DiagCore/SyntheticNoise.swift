import Foundation
import Recognition

/// Everyday sounds on the keyboard, synthetic (such as `NoiseRobustnessTests`, along with a chair and a
/// bottle). Earlier versions: The chair squeaking and the backrest moving resulted in "played" keys in a
/// lesson; the user also called opening the bottle and tapping it on the table a "played" action.
///
/// It is located in DiagCore because `diag-mistakes` needs it as the second sound recording of the benchmark
/// (there is only one real one). The same code appears again in `diag-sample` (there at the program's global
/// random number generator); if anyone changes one, please change both. The random number generator comes
/// from the caller so that the recording remains the same for the same seed.
public enum SyntheticNoise {
    public enum Kind: String, CaseIterable, Sendable {
        case chairSqueak = "chair squeaking"
        case leanBack = "leaning back"
        case bottle = "bottle"
        case tableTap = "table"
        case trackpad = "Trackpad"
        case rustle = "clothing"
        case clap = "hands"
    }

    /// A sound recording: a step without sound from `shown`, "Done" at `left`.
    public struct Recording: Sendable {
        public var audio: [Float]
        public var sampleRate: Double
        public var events: [(time: Double, kind: Kind)]
        public var shown: Double
        public var left: Double
        public var duration: Double
    }

    static func uniform(_ r: ClosedRange<Double>, _ rng: inout SplitMix64) -> Double {
        r.lowerBound + (r.upperBound - r.lowerBound) * Double(rng.next() >> 11) / Double(1 << 53)
    }

    /// A sound with peak level (or with a whisper effective level) `db` dBFS.
    public static func event(_ kind: Kind, db: Double, rate: Double = 48_000, rng: inout SplitMix64) -> [Float] {
        let a = Float(pow(10, db / 20))
        func noise(_ n: Int, _ rng: inout SplitMix64) -> [Float] {
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n { out[i] = Float(rng.nextGaussian()) }
            return out
        }
        func toPeak(_ x: [Float]) -> [Float] { let p = DSP.peak(x); return p > 0 ? x.map { $0 / p * a } : x }
        func toRMS(_ x: [Float]) -> [Float] { let r = DSP.rms(x[...]); return r > 0 ? x.map { $0 / r * a } : x }
        /// Squeaking/Knocking: Stick-slip with a sliding fundamental frequency, partials 1–6, roughness.
        func squeak(from f0: Double, to f1: Double, seconds: Double, pulses: Double, roughness: Float,
                    _ rng: inout SplitMix64) -> [Float] {
            let n = Int(seconds * rate)
            var phase = 0.0
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let t = Double(i) / rate, u = t / seconds
                let f = f0 + (f1 - f0) * u + 6 * sin(2 * .pi * 5.5 * t)
                phase += 2 * .pi * f / rate
                var v = 0.0
                for (k, g) in [1.0, 0.7, 0.45, 0.3, 0.2, 0.12].enumerated() { v += g * sin(Double(k + 1) * phase) }
                let env = sin(.pi * u) * (0.55 + 0.45 * abs(sin(.pi * pulses * u)))
                out[i] = Float(v * env) + roughness * Float(rng.nextGaussian()) * Float(env)
            }
            return out
        }
        switch kind {
        case .chairSqueak:
            let f0 = uniform(480...560, &rng), f1 = uniform(700...820, &rng), s = uniform(0.35...0.6, &rng)
            return toPeak(squeak(from: f0, to: f1, seconds: s, pulses: 7, roughness: 0.15, &rng))
        case .leanBack:
            let f0 = uniform(170...200, &rng), f1 = uniform(130...150, &rng), s = uniform(0.5...0.8, &rng)
            return toPeak(squeak(from: f0, to: f1, seconds: s, pulses: 11, roughness: 0.5, &rng))
        case .bottle:
            // Crack of the lid (clicks), then hiss.
            var x = [Float](repeating: 0, count: Int(0.8 * rate))
            for _ in 0..<12 {
                let start = Int(uniform(0...0.4, &rng) * rate)
                for (j, v) in noise(Int(0.003 * rate), &rng).enumerated() where start + j < x.count {
                    x[start + j] += v * Float(exp(-Double(j) / (0.0005 * rate))) * Float(uniform(0.4...1, &rng))
                }
            }
            var hiss = noise(Int(0.35 * rate), &rng)
            var hp = Biquad.highpass(cutoff: 2_000, sampleRate: rate), lp = Biquad.lowpass(cutoff: 6_000, sampleRate: rate)
            hp.process(&hiss)
            lp.process(&hiss)
            let hissStart = Int(0.42 * rate)
            for (j, v) in hiss.enumerated() where hissStart + j < x.count {
                x[hissStart + j] += 0.3 * v * Float(exp(-Double(j) / (0.12 * rate)))
            }
            return toPeak(x)
        case .tableTap:
            let n = Int(0.15 * rate)
            var x = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let t = Double(i) / rate
                x[i] = Float(sin(2 * .pi * 70 * t) * exp(-t / 0.025)) + (i < 60 ? Float(rng.nextGaussian()) * 0.5 : 0)
            }
            return toPeak(x)
        case .trackpad:
            let n = Int(0.03 * rate)
            var x = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let t = Double(i) / rate
                x[i] = Float(sin(2 * .pi * 230 * t) * exp(-t / 0.005)) + (i < 80 ? Float(rng.nextGaussian()) * 0.6 : 0)
            }
            return toPeak(x)
        case .rustle:
            var x = noise(Int(0.6 * rate), &rng)
            var lp = Biquad.lowpass(cutoff: 2_000, sampleRate: rate)
            lp.process(&x)
            for i in x.indices {
                x[i] *= Float(sin(Double.pi * Double(i) / Double(x.count))) * Float(0.5 + 0.5 * sin(Double(i) / rate * 2 * .pi * 7))
            }
            return toRMS(x)
        case .clap:
            var x = noise(Int(0.02 * rate), &rng)
            var hp = Biquad.highpass(cutoff: 800, sampleRate: rate), lp = Biquad.lowpass(cutoff: 2_500, sampleRate: rate)
            hp.process(&x)
            lp.process(&x)
            return toPeak(x.enumerated().map { $0.element * Float(exp(-Double($0.offset) / (0.005 * rate))) })
        }
    }

    /// Sound recording like "Sounds" in the app: a step without sound from 0.3 s, "Done" after ~25 s. Each
    /// type twice, once quieter, once louder; 1.2–2.2 s of rest in between; microphone noise
    /// (`backgroundSeed`) underneath.
    public static func recording(rng: inout SplitMix64, backgroundSeed: UInt64, rate: Double = 48_000) -> Recording {
        var t = 1.0
        var events: [(time: Double, kind: Kind)] = []
        var audio = [Float](repeating: 0, count: Int(45 * rate))
        for kind in Kind.allCases + Kind.allCases.reversed() {
            let loud = events.contains { $0.kind == kind }
            let db = kind == .rustle ? (loud ? -32.0 : -40) : (loud ? -10.0 : -20)
            let x = event(kind, db: db, rate: rate, rng: &rng)
            let start = Int(t * rate)
            for (j, v) in x.enumerated() where start + j < audio.count { audio[start + j] += v }
            events.append((t, kind))
            t += Double(x.count) / rate + uniform(1.2...2.2, &rng)
        }
        let left = t + 0.4
        let duration = left + 1.2 // // "Done," then the app takes another 1.2 seconds to record.
        var background = SplitMix64(seed: backgroundSeed)
        audio = Array(audio.prefix(Int(duration * rate)))
        audio += [Float](repeating: 0, count: max(0, Int(duration * rate) - audio.count))
        for i in audio.indices { audio[i] += Float(background.nextGaussian()) * 0.0003 }
        return Recording(audio: audio, sampleRate: rate, events: events, shown: 0.3, left: left, duration: duration)
    }
}
