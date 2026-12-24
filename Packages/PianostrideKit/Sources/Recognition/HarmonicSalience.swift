import Accelerate
import Foundation

/// Partial test: Does a tone reported by the model actually appear as a tone in the signal?
///
/// Why? Basic Pitch normalizes every 2-second window to its own level. In a quiet room, this causes every
/// faint sound (trackpad click, clothing, chair, watch) to be amplified to full volume, and the model reports
/// tones for this—in the first test on a real keyboard, 15–80 “keys” per sound. A piano tone, on the other
/// hand, has standing partials at f0, 2·f0, 3·f0, ..., which stand out significantly from their spectral
/// surroundings. Sounds are broadband (no partial stands out) or pass after a few milliseconds (the test
/// window is behind the strike).
///
/// Measure per key: the *second largest* excess (dB) of one of its partials (up to the 8th, up to 9 kHz) over
/// the 20% percentile of its surroundings (±¼ octave). So two partials must stand out at the same time – with
/// noise, at most one does by chance. The percentile instead of the median keeps the measure stable in
/// chords, where the surroundings of a partial contain further partials. Missing fundamentals (small
/// speakers) do no harm: any two count.
///
/// Cost: one FFT (2048) per frame plus ~180 small sorts – light DSP work on the CPU (no AI), significantly
/// under 1% of a core at 86 frames/s.
public final class HarmonicSalience {
    public static let fftSize = 2_048
    public static let sampleRate = BasicPitchModel.sampleRate
    public static let maxHarmonics = 8
    public static let maxFrequency = 9_000.0
    /// Keys as in the Posteriorgram: 88 starting at A0 (MIDI 21).
    public static let keyCount = 88

    private struct Partial {
        var lo: Int
        var hi: Int
        var anchor: Int
    }

    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private var input: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private var db: [Float]
    /// Surrounding bands (bin areas) of the support points in the ¹⁄₂₄-octave grid.
    private let anchorBands: [(lo: Int, hi: Int)]
    private var anchorFloor: [Float]
    private var scratch: [Float]
    private let partials: [[Partial]]
    /// Conversion of peak power of a bin → average power of a sine wave (dBFS like an RMS level): vDSP
    /// provides the double DFT; a sine wave with amplitude A has its peak power at A²·(Σw)² and its average
    /// power is A²/2.
    private let peakPowerScale: Float

    public init() {
        let n = HarmonicSalience.fftSize
        log2n = vDSP_Length(log2(Double(n)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        window = w
        let windowSum = w.reduce(0, +)
        peakPowerScale = 1 / max(1e-12, 2 * windowSum * windowSum)
        input = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        power = [Float](repeating: 0, count: n / 2)
        db = [Float](repeating: -200, count: n / 2)

        let binHz = HarmonicSalience.sampleRate / Double(n)
        let maxBin = min(n / 2 - 2, Int(HarmonicSalience.maxFrequency / binHz) + 2)
        var bands: [(Int, Int)] = []
        var centers: [Double] = []
        var c = 3.0
        while c <= Double(maxBin) {
            let half = max(8.0, c * (pow(2, 0.25) - 1))
            bands.append((max(1, Int(c - half)), min(n / 2 - 1, Int(c + half))))
            centers.append(c)
            c *= pow(2, 1.0 / 24)
        }
        anchorBands = bands
        anchorFloor = [Float](repeating: -200, count: bands.count)
        scratch = []
        scratch.reserveCapacity(512)

        var table: [[Partial]] = []
        for key in 0..<HarmonicSalience.keyCount {
            let f0 = 440 * pow(2, Double(key + Posteriorgram.lowestMIDI - 69) / 12)
            var list: [Partial] = []
            for h in 1...HarmonicSalience.maxHarmonics {
                let f = f0 * Double(h)
                guard f <= HarmonicSalience.maxFrequency else { break }
                let center = f / binHz
                // ±2% (good ⅓ semitone): Dissonance and inharmonicity of the string samples.
                let half = max(1.0, center * 0.02)
                let lo = max(1, Int((center - half).rounded(.down)))
                let hi = min(maxBin, Int((center + half).rounded(.up)))
                guard lo <= hi else { continue }
                var best = 0, dist = Double.infinity
                for (i, a) in centers.enumerated() where abs(a - center) < dist { dist = abs(a - center); best = i }
                list.append(Partial(lo: lo, hi: hi, anchor: best))
            }
            table.append(list)
        }
        partials = table
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Position of the averaged windows relative to frame f (in frames): The saliency “at f” averages the
    /// windows with centers f−4 … f+2. Reason for the position: In streaming, only audio for windows up to
    /// f+2 (rightMargin 6 frames, windows ±4 frames) is available behind the last output frame. The tracker
    /// checks 6 frames after the strike, thereby seeing the windows f+2 … f+8 – i.e., 23–93 ms after the
    /// strike, without the strike itself (measurement: NoiseRobustnessTests).
    public static let welchCenters = -4...2

    /// Salience (dB) per key for a window of at most `fftSize` samples at 22,050 Hz (shorter windows are
    /// zero-padded).
    public func analyze(_ x: ArraySlice<Float>) -> [Float] {
        analyze(windows: [x])
    }

    /// Salience from the averaged performance spectrum of multiple windows (Welch). Averaging smooths out the
    /// random peaks of noise while preserving stationary partials.
    public func analyze(windows: [ArraySlice<Float>]) -> [Float] {
        var sum = [Float](repeating: 0, count: HarmonicSalience.fftSize / 2)
        for w in windows {
            accumulatePower(w)
            vDSP_vadd(sum, 1, power, 1, &sum, 1, vDSP_Length(sum.count))
        }
        return salience(meanPower: sum, count: windows.count)
    }

    /// Performance spectrum (fftSize/2 bins) of a window.
    public func powerSpectrum(_ x: ArraySlice<Float>) -> [Float] {
        accumulatePower(x)
        return power
    }

    /// Energy in the partials per key (dBFS, 88 keys from A0 = MIDI 21) from a power spectrum
    /// (`powerSpectrum`, a window): for each partial (1st–8th, up to 9 kHz, ±2 %) the strongest bin, summed.
    /// A sine wave of amplitude A on the root note gives ≈ 20·log10(A/√2), i.e., the same value as an RMS
    /// level (up to −1.4 dB, when it lies between two bins).
    ///
    /// What for? Whether a key is still held (Rhythm: half and whole notes) shows in how fast *its* note gets
    /// quieter: a release dampens it by 5–16 dB in ≈ 50 ms, natural decay takes seconds for that. The
    /// broadband level also contains metronome clicks, breathing and chair noises; little of that arrives in
    /// the narrow partial bands of one key, and room noise spreads over all frequencies – the note stands
    /// much further above the noise here than in the broadband level.
    public func partialEnergyDB(power: [Float]) -> [Float] {
        var out = [Float](repeating: -120, count: HarmonicSalience.keyCount)
        guard power.count >= HarmonicSalience.fftSize / 2 else { return out }
        power.withUnsafeBufferPointer { p in
            for key in 0..<HarmonicSalience.keyCount {
                var sum: Float = 0
                for partial in partials[key] {
                    var peak: Float = 0
                    for k in partial.lo...partial.hi where p[k] > peak { peak = p[k] }
                    sum += peak
                }
                out[key] = max(-120, 10 * log10(max(sum * peakPowerScale, 1e-12)))
            }
        }
        return out
    }

    /// Salience from the sum of `count` performance spectra.
    public func salience(meanPower sum: [Float], count: Int) -> [Float] {
        let scale = 1 / Float(max(1, count))
        for k in db.indices { db[k] = 10 * log10(sum[k] * scale + 1e-14) }
        return salienceFromDB()
    }

    private func accumulatePower(_ x: ArraySlice<Float>) {
        let n = HarmonicSalience.fftSize
        let m = min(n, x.count)
        x.withUnsafeBufferPointer { src in
            input.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                vDSP_vmul(s, 1, window, 1, d, 1, vDSP_Length(m))
                if m < n { (d + m).update(repeating: 0, count: n - m) }
            }
        }
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                guard let rb = rp.baseAddress, let ib = ip.baseAddress else { return }
                var split = DSPSplitComplex(realp: rb, imagp: ib)
                input.withUnsafeBufferPointer { inp in
                    inp.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                ib[0] = 0
                power.withUnsafeMutableBufferPointer { pp in
                    if let pb = pp.baseAddress { vDSP_zvmags(&split, 1, pb, 1, vDSP_Length(n / 2)) }
                }
            }
        }
    }

    private func salienceFromDB() -> [Float] {
        for (i, band) in anchorBands.enumerated() {
            scratch.removeAll(keepingCapacity: true)
            scratch.append(contentsOf: db[band.lo...band.hi])
            scratch.sort()
            anchorFloor[i] = scratch[scratch.count / 5]
        }
        var out = [Float](repeating: 0, count: HarmonicSalience.keyCount)
        for key in 0..<HarmonicSalience.keyCount {
            var first: Float = 0, second: Float = 0
            for p in partials[key] {
                var peak: Float = -200
                for k in p.lo...p.hi where db[k] > peak { peak = db[k] }
                let s = peak - anchorFloor[p.anchor]
                if s > first { second = first; first = s } else if s > second { second = s }
            }
            out[key] = second
        }
        return out
    }

    /// Salience frames for a whole recording (22,050 Hz), matching the `Posteriorgram` frames and defined
    /// exactly as in streaming (`welchCenters`).
    public func frames(for audio: [Float], count: Int) -> [[Float]] {
        analyzeFrames(for: audio, count: count).salience
    }

    /// Saliency and partial energy (`partialEnergyDB`, centered in the window around the frame) for an
    /// entire recording (22,050 Hz) - the same values as in streaming (`StreamingTranscriber`).
    public func analyzeFrames(for audio: [Float], count: Int) -> (salience: [[Float]], partialDB: [[Float]]) {
        let half = HarmonicSalience.fftSize / 2
        let bins = HarmonicSalience.fftSize / 2
        var spectra: [Int: [Float]] = [:]
        func spectrum(center c: Int) -> [Float] {
            if let s = spectra[c] { return s }
            let mid = c * BasicPitchModel.hopSamplesPerFrame
            let lo = max(0, min(audio.count, mid - half)), hi = max(0, min(audio.count, mid + half))
            let s = hi > lo ? powerSpectrum(audio[lo..<hi]) : [Float](repeating: 0, count: bins)
            spectra[c] = s
            return s
        }
        var salienceFrames: [[Float]] = []
        var partialFrames: [[Float]] = []
        salienceFrames.reserveCapacity(count)
        partialFrames.reserveCapacity(count)
        for f in 0..<count {
            var sum = [Float](repeating: 0, count: bins)
            for d in HarmonicSalience.welchCenters { vDSP_vadd(sum, 1, spectrum(center: f + d), 1, &sum, 1, vDSP_Length(bins)) }
            partialFrames.append(partialEnergyDB(power: spectrum(center: f)))
            spectra[f + HarmonicSalience.welchCenters.lowerBound - 1] = nil
            salienceFrames.append(salience(meanPower: sum, count: HarmonicSalience.welchCenters.count))
        }
        return (salienceFrames, partialFrames)
    }
}
