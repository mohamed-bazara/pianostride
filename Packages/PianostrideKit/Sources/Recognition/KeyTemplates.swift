import Accelerate
import Foundation

/// Sound template matching: which key was struck – measured from the spectrum of the first milliseconds after
/// the strike, compared with one pattern per key.
///
/// Why? The PSR-F52 is a digital keyboard: each key sounds almost the same with every strike. Its speaker
/// barely emits deep bass notes; therefore, Basic Pitch often only recognizes low keys through octaves and
/// partials. A pattern for each key, on the other hand, contains exactly the partials that reach *this*
/// keyboard through *this* microphone—even if the root note is missing.
///
/// Status: Experimental, not yet integrated
/// into the live chain. Everything here is complete (no devices, no state other than FFT buffers).
public struct KeyTemplateSettings: Sendable, Hashable {
    public enum Compression: String, Sendable, Hashable, CaseIterable {
        /// Amount unchanged (most correct for the additive decomposition of chords).
        case none
        /// Root of the amount: weaker partials count, loud ones do not dominate alone.
        case sqrt
        /// log(1 + 100·Amount/Maximum): even stronger compression.
        case log
    }

    /// Analysis sampling rate (such as Basic Pitch).
    public var sampleRate = 22_050.0
    public var fftSize = 4_096
    public var hop = 512
    /// Analysis window relative to the strike (seconds). It starts after the noise of the strike.
    public var start = 0.03
    public var end = 0.25
    /// Analyzed band (Hz). Below 60 Hz, nothing is heard from the keyboard; above 6 kHz, only noise is heard.
    public var minHz = 60.0
    public var maxHz = 6_000.0
    public var compression = Compression.sqrt

    public init() {}

    public var binHz: Double { sampleRate / Double(fftSize) }
    public var firstBin: Int { max(1, Int((minHz / binHz).rounded(.up))) }
    public var lastBin: Int { min(fftSize / 2 - 1, Int((maxHz / binHz).rounded(.down))) }
    public var featureCount: Int { max(0, lastBin - firstBin + 1) }

    /// Fundamental frequency of a key (constant, A4 = 440 Hz).
    public static func frequency(midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }
}

/// The feature of a strike is calculated: averaged, compressed, L2-normalized amount spectrum.
public final class KeySpectrum {
    public let settings: KeyTemplateSettings
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var windows: [Int: [Float]] = [:]
    private var input: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]

    public init(settings: KeyTemplateSettings = .init()) {
        precondition(settings.fftSize > 0 && settings.fftSize & (settings.fftSize - 1) == 0, "FFT size must be a power of two")
        self.settings = settings
        let n = settings.fftSize
        log2n = vDSP_Length(log2(Double(n)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        input = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        power = [Float](repeating: 0, count: n / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Feature for a strike at `onset` (seconds) in `samples` (at `settings.sampleRate`). nil if there is not
    /// enough audio behind the strike or the window is silent.
    public func feature(_ samples: [Float], onset: Double) -> [Float]? {
        let sr = settings.sampleRate
        let lo = max(0, Int(((onset + settings.start) * sr).rounded()))
        let hi = min(samples.count, Int(((onset + settings.end) * sr).rounded()))
        guard hi - lo >= 256 else { return nil }
        return feature(samples[lo..<hi])
    }

    /// Characteristic of a finished excerpt. If it is shorter than the FFT, a single window weighted with
    /// Hann is filled with zeros (finer grid, but no finer resolution); otherwise, the power spectra of all
    /// windows are averaged at a distance `hop` (Welch).
    public func feature(_ segment: ArraySlice<Float>) -> [Float]? {
        let n = settings.fftSize
        let length = min(n, segment.count)
        guard length >= 64 else { return nil }
        var sum = [Float](repeating: 0, count: n / 2)
        var frames = 0
        var start = segment.startIndex
        while start + length <= segment.endIndex {
            accumulatePower(segment[start..<(start + length)])
            vDSP_vadd(sum, 1, power, 1, &sum, 1, vDSP_Length(n / 2))
            frames += 1
            start += settings.hop
        }
        guard frames > 0 else { return nil }
        let first = settings.firstBin, count = settings.featureCount
        guard count > 0 else { return nil }
        var out = [Float](repeating: 0, count: count)
        // Amount = square root of the average power.
        for i in 0..<count { out[i] = (sum[first + i] / Float(frames)).squareRoot() }
        switch settings.compression {
        case .none: break
        case .sqrt: for i in 0..<count { out[i] = out[i].squareRoot() }
        case .log:
            let peak = max(out.max() ?? 0, 1e-12)
            for i in 0..<count { out[i] = log1p(100 * out[i] / peak) }
        }
        return KeySpectrum.normalized(out)
    }

    /// L2 normalization; nil for a (practically) empty vector.
    public static func normalized(_ x: [Float]) -> [Float]? {
        var energy: Float = 0
        vDSP_svesq(x, 1, &energy, vDSP_Length(x.count))
        guard energy > 1e-20 else { return nil }
        var scale = 1 / energy.squareRoot()
        var out = [Float](repeating: 0, count: x.count)
        vDSP_vsmul(x, 1, &scale, &out, 1, vDSP_Length(x.count))
        return out
    }

    private func window(_ length: Int) -> [Float] {
        if let w = windows[length] { return w }
        var w = [Float](repeating: 0, count: length)
        vDSP_hann_window(&w, vDSP_Length(length), Int32(vDSP_HANN_NORM))
        windows[length] = w
        return w
    }

    private func accumulatePower(_ x: ArraySlice<Float>) {
        let n = settings.fftSize
        let m = min(n, x.count)
        let w = window(m)
        x.withUnsafeBufferPointer { src in
            input.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                vDSP_vmul(s, 1, w, 1, d, 1, vDSP_Length(m))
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
}

/// Result of a comparison: rating per key, best key and distance to the second best.
public struct KeyMatch: Sendable {
    /// Keys (MIDI, ascending) and their ratings in the same order.
    public var keys: [Int]
    public var scores: [Float]
    public var best: Int
    public var bestScore: Float
    public var second: Int
    public var secondScore: Float
    /// Distance between the best and the second best key.
    public var margin: Float { bestScore - secondScore }

    public init?(keys: [Int], scores: [Float]) {
        guard keys.count == scores.count, keys.count >= 2 else { return nil }
        var a = 0, b = -1
        for i in 1..<scores.count {
            if scores[i] > scores[a] { b = a; a = i } else if b < 0 || scores[i] > scores[b] { b = i }
        }
        self.keys = keys
        self.scores = scores
        best = keys[a]
        bestScore = scores[a]
        second = keys[b]
        secondScore = scores[b]
    }

    public func score(of midi: Int) -> Float? {
        keys.firstIndex(of: midi).map { scores[$0] }
    }

    /// Rank of a key (1 = best).
    public func rank(of midi: Int) -> Int? {
        guard let s = score(of: midi) else { return nil }
        return 1 + scores.filter { $0 > s }.count
    }
}

/// Sample for each key from recordings of individual strikes.
public struct KeyTemplateBank: Sendable {
    /// A recording of a single key.
    public struct Recording: Sendable {
        public var midi: Int
        public var samples: [Float]
        public var sampleRate: Double
        /// Strike in seconds from the start of the recording.
        public var onset: Double
        public init(midi: Int, samples: [Float], sampleRate: Double, onset: Double = 0.05) {
            self.midi = midi
            self.samples = samples
            self.sampleRate = sampleRate
            self.onset = onset
        }
    }

    public let settings: KeyTemplateSettings
    /// Keys (MIDI, ascending) and their patterns (L2-normalized) in the same order.
    public let keys: [Int]
    public let templates: [[Float]]
    /// Scalar products of all patterns with each other (for decomposition).
    private let gram: [Float]

    /// Build patterns from recordings. Multiple recordings of the same key are averaged.
    public init(settings: KeyTemplateSettings = .init(), recordings: [Recording]) {
        let spectrum = KeySpectrum(settings: settings)
        var features: [Int: [[Float]]] = [:]
        for r in recordings {
            let x = r.sampleRate == settings.sampleRate ? r.samples : DSP.resample(r.samples, from: r.sampleRate, to: settings.sampleRate)
            if let f = spectrum.feature(x, onset: r.onset) { features[r.midi, default: []].append(f) }
        }
        self.init(settings: settings, features: features)
    }

    /// Builds the patterns from finished features (`KeySpectrum.feature`).
    public init(settings: KeyTemplateSettings, features: [Int: [[Float]]]) {
        var keys: [Int] = []
        var templates: [[Float]] = []
        for midi in features.keys.sorted() {
            guard let list = features[midi], let first = list.first else { continue }
            var mean = [Float](repeating: 0, count: first.count)
            for f in list where f.count == mean.count { vDSP_vadd(mean, 1, f, 1, &mean, 1, vDSP_Length(mean.count)) }
            guard let t = KeySpectrum.normalized(mean) else { continue }
            keys.append(midi)
            templates.append(t)
        }
        self.settings = settings
        self.keys = keys
        self.templates = templates
        var g = [Float](repeating: 0, count: keys.count * keys.count)
        for i in keys.indices {
            for j in i..<keys.count {
                let d = KeyTemplateBank.dot(templates[i], templates[j])
                g[i * keys.count + j] = d
                g[j * keys.count + i] = d
            }
        }
        gram = g
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var d: Float = 0
        vDSP_dotpr(a, 1, b, 1, &d, vDSP_Length(min(a.count, b.count)))
        return d
    }

    /// Cosine similarity of the feature with each pattern.
    public func match(feature: [Float]) -> KeyMatch? {
        KeyMatch(keys: keys, scores: templates.map { KeyTemplateBank.dot($0, feature) })
    }

    /// Comparison directly from audio (any sampling rate), strike at `onset` seconds.
    public func match(samples: [Float], sampleRate: Double, onset: Double) -> KeyMatch? {
        let x = sampleRate == settings.sampleRate ? samples : DSP.resample(samples, from: sampleRate, to: settings.sampleRate)
        guard let f = KeySpectrum(settings: settings).feature(x, onset: onset) else { return nil }
        return match(feature: f)
    }

    /// Non-negative decomposition of the feature into patterns (for chords): Activation ≥ 0 per key, so that
    /// Σ Activation·Pattern best reproduces the spectrum (smallest squares, multiplicative updates according
    /// to Lee/Seung – do not remain non-negative on their own, no matrix inversion).
    public func decompose(feature: [Float], iterations: Int = 80) -> KeyMatch? {
        let n = keys.count
        guard n >= 2 else { return nil }
        let target = templates.map { max(0, KeyTemplateBank.dot($0, feature)) }
        var h = target
        var gh = [Float](repeating: 0, count: n)
        for _ in 0..<iterations {
            vDSP_mmul(gram, 1, h, 1, &gh, 1, vDSP_Length(n), 1, vDSP_Length(n))
            for i in 0..<n { h[i] *= target[i] / (gh[i] + 1e-9) }
        }
        return KeyMatch(keys: keys, scores: h)
    }
}

/// Comb evaluation without templates (comparison and reversion): How well does a partial comb fit the
/// spectrum at k·f0?
///
/// Score per key: Σ peak at k·f0 (k = 1…12, within the band) minus Σ peak at (k+½)·f0, both weighted with
/// 1/√k. The deduction punishes the octave above (whose “gaps” are the odd partials of the true note); on a
/// tie, the weight prefers the key whose low partials are present (otherwise the octave below would win for
/// high notes with the same peaks).
public enum HarmonicComb {
    public static let harmonics = 12
    /// Search width around each partial (relative), at least ±1 bin.
    public static let tolerance = 0.015

    public static func match(feature: [Float], settings: KeyTemplateSettings, keys: [Int]) -> KeyMatch? {
        let binHz = settings.binHz
        let first = settings.firstBin
        func peak(_ hz: Double) -> Float? {
            guard hz >= settings.minHz, hz <= settings.maxHz else { return nil }
            let center = hz / binHz
            let half = max(1.0, center * tolerance)
            let lo = max(0, Int((center - half).rounded()) - first)
            let hi = min(feature.count - 1, Int((center + half).rounded()) - first)
            guard lo <= hi else { return nil }
            var m: Float = 0
            for i in lo...hi where feature[i] > m { m = feature[i] }
            return m
        }
        let scores = keys.map { midi -> Float in
            let f0 = KeyTemplateSettings.frequency(midi: midi)
            var s: Float = 0
            for k in 1...harmonics {
                let w = 1 / Float(k).squareRoot()
                if let p = peak(f0 * Double(k)) { s += w * p }
                if let p = peak(f0 * (Double(k) + 0.5)) { s -= w * p }
            }
            return s
        }
        return KeyMatch(keys: keys, scores: scores)
    }
}
