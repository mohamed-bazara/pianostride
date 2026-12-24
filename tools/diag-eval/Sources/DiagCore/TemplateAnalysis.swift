import Accelerate
import Foundation
import MusicCore
import Recognition

/// An additional tone in a sound template (not the pressed key).
public struct ExtraTone: Codable, Sendable, Hashable {
    public var midi: Int
    public var name: String
    /// Distance from the struck key in half steps.
    public var interval: Int
    public var time: Double
    public var confidence: Float
    public var sustain: Float
    public var ghostOf: Int?
    public var uncertain: Bool
    /// Rated as played by the Expectation Filter (expected: only the pressed key).
    public var acceptedAsWrong: Bool
    /// Did the filter display it on the pressed key (Octave/partial tolerance in the bass)?
    public var countsForTarget: Bool

    public var marked: Bool { ghostOf != nil || uncertain }
}

/// Partial profile of a key: Strength of partials 1–8 in the averaged spectrum (22,050 Hz).
public struct PartialProfile: Codable, Sendable, Hashable {
    /// Frequency of the root note (constant, A4 = 440 Hz).
    public var f0: Double
    /// Level per partial relative to the strongest (dB, 0 = strongest); nil = above 10 kHz.
    public var relativeDB: [Float?]
    /// Surpassed partially over its spectral environment (dB, such as `HarmonicSalience`).
    public var prominenceDB: [Float?]
    /// Measured frequency per partial (Hz) - shows tuning and inharmonicity.
    public var measuredHz: [Double?]
    /// Strongest partial (1-based).
    public var strongest: Int
    /// Analyzed window (s from the start of the file).
    public var window: [Double]

    /// Root note significantly weaker than the strongest partial (small speakers).
    public var weakFundamental: Bool { (relativeDB.first ?? nil).map { $0 < -20 } ?? true }
}

public struct TemplateKeyReport: Codable, Sendable {
    public var midi: Int
    public var name: String
    public var present: Bool
    public var duration: Double
    public var peakDB: Float
    /// ExpectationFilter (expected: this key) counts the key as played.
    public var recognized: Bool
    /// Press this key for your own, un-marked event.
    public var direct: Bool
    /// Event that the key counted over, if not directly (e.g., octave above).
    public var recognizedVia: Int?
    public var target: EventInfo?
    public var extras: [ExtraTone]
    /// Keys valued as “wrong” by the filter.
    public var wrong: [Int]
    /// Other keys in the Hearing Display (gray) - without the key that is pressed.
    public var heardExtra: [Int]
    /// Maximum note activation of the key (Posteriorgram of the live chain).
    public var targetActivation: Float
    /// Strongest other key in the posterior grammar.
    public var strongestOther: Int?
    public var strongestOtherActivation: Float
    public var partials: PartialProfile?

    public var hasProblem: Bool {
        !recognized || !wrong.isEmpty || extras.contains { !$0.marked && !$0.countsForTarget } || !heardExtra.isEmpty
    }
}

public struct IntervalCount: Codable, Sendable, Hashable {
    public var interval: Int
    public var label: String
    public var marked: Int
    public var unmarked: Int
}

public struct TemplateSummary: Codable, Sendable {
    public var present: Int
    public var missing: [Int]
    public var recognized: Int
    public var notRecognized: [Int]
    public var viaOtherKey: [Int]
    public var withWrong: [Int]
    public var withUnmarkedExtras: [Int]
    public var withHeardExtras: [Int]
    public var intervals: [IntervalCount]
    public var weakFundamental: [Int]
    /// Medium profile (relative dB, partial 1–8) per octave range, e.g., "C2–B2".
    public var regionProfiles: [String: [Float?]]
}

public struct TemplateReport: Codable, Sendable {
    public var keys: [TemplateKeyReport]
    public var summary: TemplateSummary
}

public enum TemplateAnalyzer {
    /// Strike time in file: The app cuts off 50 ms before the detected strike.
    public static let nominalOnset = 0.05

    public static func analyze(midi: Int, audio: MonoAudio, run: ChainRun, judge: JudgeParameters) -> TemplateKeyReport {
        var filter = ExpectationFilter(parameters: judge)
        let expected: Set<Int> = [midi]
        var target: EventInfo?
        var via: Int?
        var extras: [ExtraTone] = []
        var wrong = Set<Int>()
        for d in run.deliveries {
            // Entire block at once, as in the app (the filter evaluates the tones of a block together).
            for decision in filter.evaluate(d.events, expected: expected, sounding: d.sounding) {
                let e = decision.event
                let acc = decision.counted
                if acc == midi, target == nil {
                    target = EventInfo(e, arrival: d.arrival, verdict: .played, countedAs: e.midi == midi ? nil : midi)
                    if e.midi != midi { via = e.midi }
                }
                if let a = acc, a != midi { wrong.insert(a) }
                guard e.midi != midi else { continue }
                extras.append(ExtraTone(midi: e.midi, name: PitchLabel.name(e.midi), interval: e.midi - midi, time: e.time,
                                        confidence: e.confidence, sustain: e.sustain, ghostOf: e.ghostOf, uncertain: e.uncertain,
                                        acceptedAsWrong: acc != nil && acc != midi, countsForTarget: acc == midi))
            }
        }
        let direct = run.onEvents.contains { $0.event.midi == midi && !$0.event.isTentative }
        let heardExtra = run.heard.reduce(into: Set<Int>()) { $0.formUnion($1.keys) }.subtracting([midi]).sorted()

        let onset = target?.time ?? nominalOnset
        let act = run.maxActivation(midi, from: onset - 0.05, to: onset + 0.8)
        var other: (Int, Float)?
        for m in KeyboardRange.range where m != midi {
            let a = run.maxActivation(m, from: onset - 0.05, to: onset + 0.8)
            if a > (other?.1 ?? 0) { other = (m, a) }
        }
        let peak = audio.samples.isEmpty ? 0 : DSP.peak(audio.samples)
        return TemplateKeyReport(
            midi: midi, name: PitchLabel.name(midi), present: true, duration: audio.duration,
            peakDB: 20 * log10(max(peak, 1e-9)), recognized: target != nil, direct: direct, recognizedVia: via,
            target: target, extras: extras, wrong: wrong.sorted(), heardExtra: heardExtra,
            targetActivation: act, strongestOther: other?.0, strongestOtherActivation: other?.1 ?? 0,
            partials: PartialAnalyzer.profile(midi: midi, audio: audio, onset: onset))
    }

    public static func missing(_ midi: Int) -> TemplateKeyReport {
        TemplateKeyReport(midi: midi, name: PitchLabel.name(midi), present: false, duration: 0, peakDB: -180, recognized: false,
                          direct: false, recognizedVia: nil, target: nil, extras: [], wrong: [], heardExtra: [],
                          targetActivation: 0, strongestOther: nil, strongestOtherActivation: 0, partials: nil)
    }

    public static func summarize(_ keys: [TemplateKeyReport]) -> TemplateSummary {
        let present = keys.filter(\.present)
        var counts: [Int: (Int, Int)] = [:]
        for k in present {
            for e in k.extras where !e.countsForTarget {
                var c = counts[e.interval] ?? (0, 0)
                if e.marked { c.0 += 1 } else { c.1 += 1 }
                counts[e.interval] = c
            }
        }
        let intervals = counts.map { iv, c in
            IntervalCount(interval: iv, label: PitchLabel.interval(iv), marked: c.0, unmarked: c.1)
        }.sorted { ($0.marked + $0.unmarked, -$0.interval) > ($1.marked + $1.unmarked, -$1.interval) }

        var regions: [String: [Float?]] = [:]
        for octave in stride(from: KeyboardRange.lowest, through: KeyboardRange.highest, by: 12) {
            let group = present.filter { $0.midi >= octave && $0.midi < octave + 12 }.compactMap(\.partials)
            guard !group.isEmpty else { continue }
            let label = octave + 11 <= KeyboardRange.highest
                ? "\(PitchLabel.name(octave))–\(PitchLabel.name(octave + 11))" : PitchLabel.name(octave)
            regions[label] = (0..<8).map { h in
                let v = group.compactMap { $0.relativeDB[h] }
                return v.isEmpty ? nil : v.reduce(0, +) / Float(v.count)
            }
        }
        return TemplateSummary(
            present: present.count,
            missing: keys.filter { !$0.present }.map(\.midi),
            recognized: present.filter(\.recognized).count,
            notRecognized: present.filter { !$0.recognized }.map(\.midi),
            viaOtherKey: present.filter { $0.recognized && $0.recognizedVia != nil }.map(\.midi),
            withWrong: present.filter { !$0.wrong.isEmpty }.map(\.midi),
            withUnmarkedExtras: present.filter { $0.extras.contains { !$0.marked && !$0.countsForTarget } }.map(\.midi),
            withHeardExtras: present.filter { !$0.heardExtra.isEmpty }.map(\.midi),
            intervals: intervals,
            weakFundamental: present.filter { $0.partials?.weakFundamental ?? false }.map(\.midi),
            regionProfiles: regions)
    }
}

/// Partial profile from a proprietary, finely resolved spectrum (FFT 8192 at 22,050 Hz ⇒ 2.7 Hz per bin,
/// Welch averaging, Hann). Same sampling rate as the detection, so that a later sound template stage can use
/// the values directly.
public enum PartialAnalyzer {
    public static let fftSize = 8_192
    public static let sampleRate = BasicPitchModel.sampleRate
    public static let maxFrequency = 10_000.0

    /// - Onset parameter: strike in seconds from the start of the file. Analyzed 30–600 ms afterward (without
    ///   the attack transient, with damped partials).
    public static func profile(midi: Int, audio: MonoAudio, onset: Double) -> PartialProfile? {
        let x = DSP.resample(audio.samples, from: audio.sampleRate, to: sampleRate)
        let t0 = max(0, onset + 0.03), t1 = min(Double(x.count) / sampleRate, onset + 0.6)
        let lo = Int(t0 * sampleRate), hi = Int(t1 * sampleRate)
        guard hi - lo >= 2_048 else { return nil }
        let power = welch(Array(x[lo..<hi]))
        let binHz = sampleRate / Double(fftSize)
        let db = power.map { 10 * log10($0 + 1e-20) }
        let f0 = KeyboardRange.frequency(midi: Double(midi))
        var peaks: [Float?] = [], prom: [Float?] = [], freqs: [Double?] = []
        for h in 1...8 {
            let f = f0 * Double(h)
            guard f <= maxFrequency else { peaks.append(nil); prom.append(nil); freqs.append(nil); continue }
            let c = f / binHz
            let half = max(2.0, c * 0.03)
            let a = max(1, Int((c - half).rounded(.down))), b = min(db.count - 2, Int((c + half).rounded(.up)))
            var best = a
            for k in a...b where db[k] > db[best] { best = k }
            // Surroundings ±¼ octave, 20% percentile (like HarmonicSalience).
            let wlo = max(1, Int(c / pow(2, 0.25))), whi = min(db.count - 1, Int(c * pow(2, 0.25)))
            let band = db[wlo...whi].sorted()
            let floor = band[band.count / 5]
            peaks.append(db[best])
            prom.append(db[best] - floor)
            freqs.append(interpolatedPeak(db, best) * binHz)
        }
        let maxPeak = peaks.compactMap { $0 }.max() ?? 0
        let rel = peaks.map { $0.map { $0 - maxPeak } }
        let strongest = (rel.firstIndex { $0 == 0 } ?? 0) + 1
        return PartialProfile(f0: f0, relativeDB: rel, prominenceDB: prom, measuredHz: freqs, strongest: strongest,
                              window: [t0, t1])
    }

    /// Parabolic interpolation of the maximum (binary fraction).
    static func interpolatedPeak(_ db: [Float], _ k: Int) -> Double {
        guard k > 0, k + 1 < db.count else { return Double(k) }
        let a = Double(db[k - 1]), b = Double(db[k]), c = Double(db[k + 1])
        let d = a - 2 * b + c
        return d == 0 ? Double(k) : Double(k) + 0.5 * (a - c) / d
    }

    /// Average performance spectrum (fftSize/2 bins), window hop fftSize/4, short signals with zeros.
    static func welch(_ x: [Float]) -> [Float] {
        let n = fftSize
        let log2n = vDSP_Length(log2(Double(n)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        var sum = [Float](repeating: 0, count: n / 2)
        var starts: [Int] = []
        if x.count <= n { starts = [0] } else { starts = Array(stride(from: 0, through: x.count - n, by: n / 4)) }
        var frame = [Float](repeating: 0, count: n)
        var real = [Float](repeating: 0, count: n / 2), imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        for s in starts {
            let m = min(n, x.count - s)
            for i in 0..<n { frame[i] = i < m ? x[s + i] * window[i] : 0 }
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    guard let rb = rp.baseAddress, let ib = ip.baseAddress else { return }
                    var split = DSPSplitComplex(realp: rb, imagp: ib)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    ib[0] = 0
                    mags.withUnsafeMutableBufferPointer { mp in
                        if let mb = mp.baseAddress { vDSP_zvmags(&split, 1, mb, 1, vDSP_Length(n / 2)) }
                    }
                }
            }
            vDSP_vadd(sum, 1, mags, 1, &sum, 1, vDSP_Length(n / 2))
        }
        var scale = 1 / Float(starts.count)
        vDSP_vsmul(sum, 1, &scale, &sum, 1, vDSP_Length(n / 2))
        return sum
    }
}
