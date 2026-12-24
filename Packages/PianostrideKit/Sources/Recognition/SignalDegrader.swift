import Foundation

/// Distorts clean, synthetic piano recordings so that they resemble a real microphone recording of a
/// beginner's keyboard in the living room.
///
/// Why? I (the development team) cannot play on the PSR-F52 myself. Therefore, the recognition system must be
/// tested against pessimistic simulations: small speakers (low bass, enclosure resonance, slight distortion),
/// room reverb, and background noise. Real recordings will be added later via the app's diagnostic tool.
public struct DegradationProfile: Sendable, Hashable, CustomStringConvertible {
    public var name: String
    /// Speaker simulation: high-pass/low-pass in Hz (nil = off).
    public var speakerHighpass: Double?
    public var speakerLowpass: Double?
    public var speakerResonanceDB: Double
    /// Saturation (0 = off, 1 = clearly).
    public var drive: Double
    /// Reverb time in seconds (0 = dry) and reverb level.
    public var reverbSeconds: Double
    public var reverbMix: Double
    /// Signal-to-noise ratio in dB (nil = no noise).
    public var snrDB: Double?
    /// 50 Hz hum (level relative to signal RMS, 0 = off).
    public var hum: Double

    public init(name: String, speakerHighpass: Double? = nil, speakerLowpass: Double? = nil,
                speakerResonanceDB: Double = 0, drive: Double = 0, reverbSeconds: Double = 0,
                reverbMix: Double = 0, snrDB: Double? = nil, hum: Double = 0) {
        self.name = name
        self.speakerHighpass = speakerHighpass
        self.speakerLowpass = speakerLowpass
        self.speakerResonanceDB = speakerResonanceDB
        self.drive = drive
        self.reverbSeconds = reverbSeconds
        self.reverbMix = reverbMix
        self.snrDB = snrDB
        self.hum = hum
    }

    public var description: String { name }

    public static let clean = DegradationProfile(name: "clean")
    /// Typical scenario: small keyboard, Mac microphone ~1 m away, living room.
    public static let livingRoom = DegradationProfile(
        name: "Living Room", speakerHighpass: 150, speakerLowpass: 7_000, speakerResonanceDB: 4,
        drive: 0.2, reverbSeconds: 0.5, reverbMix: 0.25, snrDB: 30)
    /// Pessimistic: noisy room, loud fans, small speaker at its limit.
    public static let harsh = DegradationProfile(
        name: "difficult", speakerHighpass: 220, speakerLowpass: 5_000, speakerResonanceDB: 6,
        drive: 0.5, reverbSeconds: 0.9, reverbMix: 0.4, snrDB: 18, hum: 0.02)

    /// Small keyboard speakers that barely project deep bass notes (steep bass roll-off), Mac microphone at
    /// 50 cm, quiet room. Reproduction of the setup from Earlier versions (PSR-F52): Deep keys appear there
    /// mainly through their partials.
    public static let keyboardSpeaker = DegradationProfile(
        name: "Keyboard speakers", speakerHighpass: 260, speakerLowpass: 8_000, speakerResonanceDB: 6,
        drive: 0.3, reverbSeconds: 0.4, reverbMix: 0.2, snrDB: 35)

    public static let standardSet: [DegradationProfile] = [.clean, .livingRoom, .harsh]
}

public enum SignalDegrader {
    public static func apply(_ profile: DegradationProfile, to input: [Float], sampleRate: Double, seed: UInt64 = 1) -> [Float] {
        var x = input
        if let hp = profile.speakerHighpass {
            var f1 = Biquad.highpass(cutoff: hp, sampleRate: sampleRate)
            var f2 = Biquad.highpass(cutoff: hp, sampleRate: sampleRate)
            f1.process(&x); f2.process(&x)
        }
        if profile.speakerResonanceDB != 0 {
            var p = Biquad.peaking(freq: 1_100, sampleRate: sampleRate, q: 1.2, gainDB: profile.speakerResonanceDB)
            p.process(&x)
        }
        if let lp = profile.speakerLowpass {
            var f = Biquad.lowpass(cutoff: lp, sampleRate: sampleRate)
            f.process(&x)
        }
        if profile.drive > 0 {
            let peak = max(DSP.peak(x), 1e-6)
            let k = Float(1 + profile.drive * 4)
            for i in x.indices { x[i] = tanh(k * x[i] / peak) / tanh(k) * peak }
        }
        if profile.reverbSeconds > 0 && profile.reverbMix > 0 {
            var reverb = Freeverb(sampleRate: sampleRate, rt60: profile.reverbSeconds)
            let wet = reverb.process(x)
            let m = Float(profile.reverbMix)
            for i in x.indices { x[i] = (1 - m) * x[i] + m * wet[i] }
        }
        var rng = SplitMix64(seed: seed)
        let signalRMS = activeRMS(x)
        if profile.hum > 0 {
            let a = Float(profile.hum) * signalRMS * 1.414
            for i in x.indices {
                let t = Double(i) / sampleRate
                x[i] += a * Float(sin(2 * .pi * 50 * t) + 0.3 * sin(2 * .pi * 150 * t))
            }
        }
        if let snr = profile.snrDB {
            // Pinkish noise (Paul Kellet, shortened) — room/fan character.
            let noiseRMS = signalRMS / Float(pow(10, snr / 20))
            var b0: Float = 0, b1: Float = 0, b2: Float = 0
            var noise = [Float](repeating: 0, count: x.count)
            for i in noise.indices {
                let w = Float(rng.nextGaussian())
                b0 = 0.99765 * b0 + w * 0.0990460
                b1 = 0.96300 * b1 + w * 0.2965164
                b2 = 0.57000 * b2 + w * 1.0526913
                noise[i] = b0 + b1 + b2 + w * 0.1848
            }
            let nr = max(DSP.rms(noise[...]), 1e-9)
            let g = noiseRMS / nr
            for i in x.indices { x[i] += g * noise[i] }
        }
        return x
    }

    /// RMS over the louder sections (silence would distort the SNR).
    static func activeRMS(_ x: [Float]) -> Float {
        let block = 1024
        var values: [Float] = []
        var i = 0
        while i + block <= x.count {
            values.append(DSP.rms(x[i..<(i + block)]))
            i += block
        }
        guard !values.isEmpty else { return DSP.rms(x[...]) }
        let sorted = values.sorted()
        let top = sorted[(sorted.count / 2)...]
        return top.reduce(0, +) / Float(top.count)
    }
}

/// Freeverb-like reverb (Schroeder/Moorer): 8 comb filters + 4 all-pass filters. Cheap (O(n)) and realistic
/// enough for testing purposes.
struct Freeverb {
    var combs: [(buffer: [Float], index: Int, filter: Float)]
    var allpasses: [(buffer: [Float], index: Int)]
    let feedback: Float
    let damp: Float = 0.3

    init(sampleRate: Double, rt60: Double) {
        let scale = sampleRate / 44_100
        let combTunings = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        let allpassTunings = [556, 441, 341, 225]
        combs = combTunings.map { (Array(repeating: 0, count: Int(Double($0) * scale)), 0, 0) }
        allpasses = allpassTunings.map { (Array(repeating: 0, count: Int(Double($0) * scale)), 0) }
        // Choose feedback so that the mid-band roll-off after rt60 is 60 dB.
        let meanDelay = Double(combTunings.reduce(0, +)) / Double(combTunings.count) / 44_100
        feedback = Float(pow(10, -3 * meanDelay / max(rt60, 0.05)))
    }

    mutating func process(_ x: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: x.count)
        for n in x.indices {
            let input = x[n] * 0.015
            var acc: Float = 0
            for c in combs.indices {
                let y = combs[c].buffer[combs[c].index]
                combs[c].filter = y * (1 - damp) + combs[c].filter * damp
                combs[c].buffer[combs[c].index] = input + combs[c].filter * feedback
                combs[c].index = (combs[c].index + 1) % combs[c].buffer.count
                acc += y
            }
            for a in allpasses.indices {
                let b = allpasses[a].buffer[allpasses[a].index]
                let y = -acc + b
                allpasses[a].buffer[allpasses[a].index] = acc + b * 0.5
                allpasses[a].index = (allpasses[a].index + 1) % allpasses[a].buffer.count
                acc = y
            }
            out[n] = acc
        }
        // Bring to a similar level to the input signal.
        let gx = max(DSP.rms(x[...]), 1e-9), go = max(DSP.rms(out[...]), 1e-9)
        let g = gx / go
        for i in out.indices { out[i] *= g }
        return out
    }
}

/// Deterministic random generator for reproducible tests.
public struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    public mutating func nextGaussian() -> Double {
        let u1 = max(Double(next() >> 11) / Double(1 << 53), 1e-12)
        let u2 = Double(next() >> 11) / Double(1 << 53)
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}
