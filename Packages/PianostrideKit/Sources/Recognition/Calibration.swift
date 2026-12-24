import Accelerate
import Foundation

// Calibration when setting up (and if desired before each exercise):
// 1. Record silence → noise floor (`NoiseFloorEstimator`) → level threshold of the recognition.
// 2. Play a sample → Check the level (`LevelCheck`): too quiet / good / overdriven.
// 3. Three notes play → tuning, transposition, octave position (`TuningEstimator`).
// 4. The app plays clicks → latency of the chain output → room → microphone (`LatencyMeasurer`). All parts
//    are pure computational logic without an audio device: the app feeds them with `InputBlock` data, which
//    runs tests with synthetic signals.

/// Calibration error (German, for display).
public enum CalibrationError: Error, LocalizedError, Equatable {
    case invalidSampleRate(Double)
    case notEnoughAudio(needed: Double, got: Double)
    case noSignal
    case noPitchFound
    case invalidNote(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidSampleRate(let r):
            return "Invalid sample rate (\(r) Hz)."
        case .notEnoughAudio(let needed, let got):
            return String(format: "Recording too short: %.1f s needed, %.1f s available.", needed, got)
        case .noSignal:
            return "No sound is arriving. Is the keyboard switched on and loud enough, and is the right microphone selected?"
        case .noPitchFound:
            return "No clear note could be recognized. Please strike the key on its own and hold it for about a second."
        case .invalidNote(let m):
            return "Invalid key (MIDI \(m))."
        }
    }
}

// MARK: - Noise floor

/// Result of the noise measurement.
public struct NoiseFloorResult: Sendable, Hashable {
    public enum Verdict: String, Sendable, Hashable {
        /// Digital silence: microphone muted, wrong device or no permission.
        case silentInput
        case quiet, ok, noisy, tooNoisy
    }

    /// Background noise = median of the window levels (robust against short sounds such as a cough).
    public var floorDB: Float
    public var p10DB: Float
    public var p90DB: Float
    public var peakDB: Float
    public var verdict: Verdict
    /// Does the level fluctuate significantly (conversations, street), even though the medium is good?
    public var isFluctuating: Bool
    /// Value for `OnlineNoteTracker.noiseFloorDB` / `LiveListener.setNoiseFloor`.
    ///
    /// Median + 3 dB, up to 10 dB above the 10% percentile. Previously it was the 90% percentile: a single
    /// click during the measurement (e.g., on the “Measure” button) raised it by ~20 dB (Earlier versions:
    /// −52 instead of −71 dBFS). The tracker’s level threshold was then so high that individual, normally
    /// played notes could no longer pass through. Against noise, partial‑tone testing (E26) now protects, not
    /// the level threshold.
    public var recommendedTrackerFloorDB: Float
    public var message: String

    /// Does the measurement work for detection and calibration profile? Digital silence (silent or faulty
    /// microphone) not: Your value (−100 dBFS) made the tracker overly sensitive, and the ongoing estimation
    /// can only lower the calibrated value, never raise it (`effectiveNoiseFloorDB`).
    public var isUsable: Bool { verdict != .silentInput }
}

/// Appreciate the noise floor from a few seconds of silence.
public struct NoiseFloorEstimator: Sendable {
    public let sampleRate: Double
    public let windowSeconds: Double
    /// Minimum duration for a result.
    public var minimumSeconds: Double = 1.0

    private var levels: [Float] = []
    private var sumSquares: Double = 0
    private var count = 0
    private var window: Int
    private var peak: Float = 0
    private var total = 0

    public init(sampleRate: Double, windowSeconds: Double = 0.05) {
        self.sampleRate = sampleRate
        self.windowSeconds = windowSeconds
        window = max(1, Int(max(0, sampleRate) * max(0.005, windowSeconds)))
    }

    public var analyzedSeconds: Double { sampleRate > 0 ? Double(total) / sampleRate : 0 }

    /// Level of the windows completed so far in dBFS.
    public var windowLevelsDB: [Float] { levels }

    public mutating func add(_ samples: [Float]) {
        for v in samples {
            sumSquares += Double(v * v)
            peak = max(peak, abs(v))
            count += 1
            if count >= window {
                levels.append(Float(10 * log10(max(sumSquares / Double(count), 1e-14))))
                sumSquares = 0
                count = 0
            }
        }
        total += samples.count
    }

    public func result() throws -> NoiseFloorResult {
        guard sampleRate > 0, sampleRate.isFinite else { throw CalibrationError.invalidSampleRate(sampleRate) }
        guard analyzedSeconds >= minimumSeconds, !levels.isEmpty else {
            throw CalibrationError.notEnoughAudio(needed: minimumSeconds, got: analyzedSeconds)
        }
        let s = levels.sorted()
        let p10 = percentile(s, 0.1), p50 = percentile(s, 0.5), p90 = percentile(s, 0.9)
        let peakDB = 20 * log10(max(peak, 1e-9))
        let fluctuating = p90 - p10 > 15
        let verdict: NoiseFloorResult.Verdict
        var message: String
        if p90 < -100 {
            verdict = .silentInput
            message = "Only digital silence is coming from the microphone. Is it muted, is the wrong device selected or was access denied?"
        } else if p50 < -60 {
            verdict = .quiet
            message = "Very quiet surroundings – ideal for note recognition."
        } else if p50 < -50 {
            verdict = .ok
            message = "Quiet surroundings – note recognition works well."
        } else if p50 < -40 {
            verdict = .noisy
            message = "A little loud in the room (fan, street, conversation?). Recognition works, but very quietly played notes can get lost."
        } else {
            verdict = .tooNoisy
            message = "Too loud for reliable note recognition. Please switch off sources of noise or move the microphone closer to the keyboard speakers."
        }
        if fluctuating && verdict != .silentInput {
            message += " The noise level fluctuates a lot – it is best to be completely quiet during the measurement."
        }
        return NoiseFloorResult(floorDB: p50, p10DB: p10, p90DB: p90, peakDB: peakDB, verdict: verdict,
                                isFluctuating: fluctuating,
                                recommendedTrackerFloorDB: max(-100, min(-40, min(p50 + 3, p10 + 10))),
                                message: message)
    }
}

func percentile(_ sorted: [Float], _ q: Double) -> Float {
    guard !sorted.isEmpty else { return -120 }
    let idx = Int((Double(sorted.count - 1) * min(1, max(0, q))).rounded())
    return sorted[idx]
}

// MARK: - Level test

public struct LevelCheckResult: Sendable, Hashable {
    public enum Verdict: String, Sendable, Hashable { case noSignal, tooQuiet, ok, tooLoud }
    /// Sound level = 95% percentile of window levels (the loud moments, not the fading).
    public var playingDB: Float
    public var peakDB: Float
    public var clippedSamples: Int
    /// Distance between playing level and noise floor.
    public var signalToNoiseDB: Float
    public var verdict: Verdict
    public var message: String

    /// Without a signal, the "game level" is just noise - do not save as a level.
    public var isUsable: Bool { verdict != .noSignal }
}

/// Monitor the input level while the user is playing.
public struct LevelCheck: Sendable {
    public let sampleRate: Double
    public let noiseFloorDB: Float
    public let clipThreshold: Float
    private var estimator: NoiseFloorEstimator
    private var clipped = 0
    private var peak: Float = 0

    public init(sampleRate: Double, noiseFloorDB: Float, clipThreshold: Float = 0.989) {
        self.sampleRate = sampleRate
        self.noiseFloorDB = noiseFloorDB
        self.clipThreshold = clipThreshold
        estimator = NoiseFloorEstimator(sampleRate: sampleRate, windowSeconds: 0.05)
        estimator.minimumSeconds = 0.5
    }

    /// - Parameter peak: Maximum amount across all channels (`InputBlock.peak`), if known.
    public mutating func add(_ samples: [Float], peak blockPeak: Float? = nil) {
        estimator.add(samples)
        for v in samples where abs(v) >= clipThreshold { clipped += 1 }
        peak = max(peak, blockPeak ?? 0, samples.reduce(0) { max($0, abs($1)) })
        if let b = blockPeak, b >= clipThreshold, !samples.contains(where: { abs($0) >= clipThreshold }) { clipped += 1 }
    }

    public func result() throws -> LevelCheckResult {
        // Throws if the recording is too short; the noise rating itself is not needed here.
        _ = try estimator.result()
        // Game level = 95% percentile of the 50-ms levels (same windowing as the noise floor).
        let playing = percentile(estimator.windowLevelsDB.sorted(), 0.95)
        let peakDB = 20 * log10(max(peak, 1e-9))
        let snr = playing - noiseFloorDB
        let verdict: LevelCheckResult.Verdict
        let message: String
        if clipped > 0 || peakDB >= -0.5 {
            verdict = .tooLoud
            message = "Clipped! Please turn the keyboard down, move the microphone further away or lower the input level in System Settings (Sound → Input)."
        } else if snr < 10 {
            verdict = .noSignal
            message = "Hardly anything is arriving. Is the keyboard switched on, the volume turned up and the right microphone selected?"
        } else if snr < 20 || playing < -45 {
            verdict = .tooQuiet
            message = "A little too quiet. Please turn the keyboard up or move the microphone closer to the speakers."
        } else {
            verdict = .ok
            message = "The level is right."
        }
        return LevelCheckResult(playingDB: playing, peakDB: peakDB, clippedSamples: clipped, signalToNoiseDB: snr,
                                verdict: verdict, message: message)
    }
}

// MARK: - Tuning

/// Result of the pitch test of a struck tone.
public struct TuningResult: Sendable, Hashable {
    public enum Hint: Sendable, Hashable {
        case inTune
        /// Lightly off-key (5–15 cents): audible only to trained listeners, recognition unaffected.
        case slightlyOff(cents: Double)
        /// Clearly out of tune (> 15 cents): check the tuning of the keyboard.
        case detuned(cents: Double)
        /// Off by whole half steps: check the transposition of the keyboard.
        case transposed(semitones: Int)
        /// Entire octaves “wrong”: Duo mode or other sound.
        case octaveShifted(octaves: Int)
    }

    public var expectedMIDI: Int
    public var expectedFrequency: Double
    /// Estimated fundamental frequency (even if it is not present in the spectrum itself).
    public var detectedFrequency: Double
    /// Next key for the recognized frequency.
    public var detectedMIDI: Int
    /// Total deviation in cents (e.g., +1210 = octave + 10 cents too high).
    public var totalCents: Double
    public var semitoneOffset: Int
    /// Fine deviation in cents (-50 ... +50) after subtracting whole half tones.
    public var cents: Double
    /// Resulting tuning of the keyboard (concert pitch A4 in Hz).
    public var estimatedA4: Double
    /// The root note is (almost) not present in the spectrum - typical for small speakers.
    public var fundamentalMissing: Bool
    /// The proportion of spectral energy that the overtone series explains (0 … 1).
    public var confidence: Double
    public var hint: Hint
    public var message: String
}

/// Fundamental frequency estimation of a single tone using FFT.
///
/// Method: Hann window, zero padding, spectral peaks with parabolic interpolation (on dB values), then an
/// overtone search: for every candidate fundamental (peak ÷ 1…8) it counts how much peak amplitude lies on
/// the multiples 1…10; missing low multiples cost points. The fundamental is finally averaged from the
/// partials 1…6 that were found (weighted in favor of low partials, because piano strings are increasingly
/// stretched upwards).
///
/// Why not simply the strongest peak? The speakers of the PSR-F52 hardly radiate below ~150 Hz; for low notes
/// the second or third partial is the strongest. The strongest peak would then report an octave (or twelfth)
/// too high and wrongly ask “Duo mode on?”. Why not YIN/autocorrelation? With a missing fundamental it does
/// find the period, but much less precisely than 1 cent; the calibration should reliably see tuning
/// deviations from ~5 cents.
public enum TuningEstimator {
    struct Peak {
        var frequency: Double
        var amplitude: Double // // linear, normalized to the strongest peak
    }

    public static func estimate(samples: [Float], sampleRate: Double, expectedMIDI: Int,
                                referenceA4: Double = 440) throws -> TuningResult {
        guard sampleRate.isFinite, sampleRate >= 8_000 else { throw CalibrationError.invalidSampleRate(sampleRate) }
        guard (0...127).contains(expectedMIDI) else { throw CalibrationError.invalidNote(expectedMIDI) }
        let minimum = 0.1
        guard Double(samples.count) / sampleRate >= minimum else {
            throw CalibrationError.notEnoughAudio(needed: minimum, got: Double(samples.count) / sampleRate)
        }
        guard samples.contains(where: { abs($0) > 1e-4 }) else { throw CalibrationError.noSignal }

        let segment = analysisSegment(samples, sampleRate: sampleRate)
        let peaks = spectralPeaks(segment, sampleRate: sampleRate)
        guard !peaks.isEmpty else { throw CalibrationError.noPitchFound }

        let expected = referenceA4 * pow(2, Double(expectedMIDI - 69) / 12)
        guard let best = bestFundamental(peaks, around: expected) else { throw CalibrationError.noPitchFound }

        let f0 = best.frequency
        let total = 1200 * log2(f0 / expected)
        let semis = Int((total / 100).rounded())
        let cents = total - Double(semis) * 100
        let detectedMIDI = expectedMIDI + semis
        let a4 = 440 * pow(2, cents / 1200) * referenceA4 / 440
        let hint: TuningResult.Hint
        if semis != 0 && semis % 12 == 0 {
            hint = .octaveShifted(octaves: semis / 12)
        } else if semis != 0 {
            hint = .transposed(semitones: semis)
        } else if abs(cents) > 15 {
            hint = .detuned(cents: cents)
        } else if abs(cents) > 5 {
            hint = .slightlyOff(cents: cents)
        } else {
            hint = .inTune
        }
        return TuningResult(expectedMIDI: expectedMIDI, expectedFrequency: expected, detectedFrequency: f0,
                            detectedMIDI: detectedMIDI, totalCents: total, semitoneOffset: semis, cents: cents,
                            estimatedA4: a4, fundamentalMissing: best.fundamentalMissing, confidence: best.confidence,
                            hint: hint, message: message(for: hint, a4: a4))
    }

    static func message(for hint: TuningResult.Hint, a4: Double) -> String {
        switch hint {
        case .inTune:
            return "The tuning is right."
        case .slightlyOff(let c):
            return String(format: "The keyboard is minimally out of tune (%+.0f cents). That is no problem for recognition.", c)
        case .detuned(let c):
            return String(format: "The keyboard is out of tune by %+.0f cents (concert pitch ≈ %.1f Hz). Reset the tuning to 440 Hz: [SHIFT] + key A♯3 (Yamaha: A♯2).", c, a4)
        case .transposed(let s):
            return "The note sounds \(abs(s)) half step\(abs(s) == 1 ? "" : "s") \(s > 0 ? "higher" : "lower") than the pressed key. Transpose on the keyboard is not at 0: [SHIFT] + key F♯3 (Yamaha: F♯2)."
        case .octaveShifted(let o):
            return "The note sounds \(abs(o)) octave\(abs(o) == 1 ? "" : "s") \(o > 0 ? "higher" : "lower") than expected. Is duo mode on or voice 001 not selected? Duo off: [SHIFT] + middle C."
        }
    }

    /// Excerpt after the strike: the noise of the strike (hammer) is broadband and smears the spectrum; up to
    /// ~1.4 s from 30 ms after the level maximum are analyzed.
    static func analysisSegment(_ x: [Float], sampleRate: Double) -> [Float] {
        let hop = max(1, Int(sampleRate * 0.01))
        var bestFrame = 0
        var bestEnergy: Float = -1
        var f = 0
        while f * hop < x.count {
            let lo = f * hop, hi = min(x.count, lo + hop)
            var e: Float = 0
            for i in lo..<hi { e += x[i] * x[i] }
            if e > bestEnergy { bestEnergy = e; bestFrame = f }
            f += 1
        }
        let maxLength = min(65_536, Int(sampleRate * 1.4))
        var start = bestFrame * hop + Int(0.03 * sampleRate)
        if x.count - start < 4_096 { start = max(0, x.count - max(4_096, min(maxLength, x.count))) }
        let end = min(x.count, start + maxLength)
        return start < end ? Array(x[start..<end]) : x
    }

    static func spectralPeaks(_ x: [Float], sampleRate: Double) -> [Peak] {
        var n = 1
        while n < x.count { n <<= 1 }
        n = min(1 << 19, max(16_384, n * 2)) // ≥ 2× Zero-Padding
        let log2n = vDSP_Length(log2(Double(n)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        var input = [Float](repeating: 0, count: n)
        let m = min(x.count, n)
        var window = [Float](repeating: 0, count: m)
        vDSP_hann_window(&window, vDSP_Length(m), Int32(vDSP_HANN_NORM))
        for i in 0..<m { input[i] = x[i] * window[i] }

        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var power = [Float](repeating: 0, count: n / 2)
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
                ib[0] = 0 // // Nyquist component is here, unused
                power.withUnsafeMutableBufferPointer { pp in
                    if let pb = pp.baseAddress { vDSP_zvmags(&split, 1, pb, 1, vDSP_Length(n / 2)) }
                }
            }
        }
        let db = power.map { 10 * log10(max($0, 1e-20)) }
        guard let maxDB = db.dropFirst().max() else { return [] }
        let binHz = sampleRate / Double(n)
        let lowBin = max(2, Int(25 / binHz))
        let highBin = min(n / 2 - 2, Int(min(sampleRate * 0.45, 12_000) / binHz))
        guard lowBin < highBin else { return [] }
        var peaks: [Peak] = []
        for k in lowBin...highBin where db[k] > db[k - 1] && db[k] >= db[k + 1] && db[k] > maxDB - 60 {
            let a = Double(db[k - 1]), b = Double(db[k]), c = Double(db[k + 1])
            let denom = a - 2 * b + c
            let delta = denom != 0 ? 0.5 * (a - c) / denom : 0
            let peakDB = b - 0.25 * (a - c) * delta
            peaks.append(Peak(frequency: (Double(k) + max(-0.5, min(0.5, delta))) * binHz,
                              amplitude: pow(10, (peakDB - Double(maxDB)) / 20)))
        }
        return Array(peaks.sorted { $0.amplitude > $1.amplitude }.prefix(40))
    }

    struct Fundamental {
        var frequency: Double
        var score: Double
        var fundamentalMissing: Bool
        var confidence: Double
    }

    static func bestFundamental(_ peaks: [Peak], around expected: Double) -> Fundamental? {
        let lowest = max(20, expected / 5.5), highest = expected * 5.5
        var candidates: [Double] = []
        for p in peaks.prefix(10) {
            for h in 1...8 {
                let f = p.frequency / Double(h)
                guard f >= lowest, f <= highest else { continue }
                if !candidates.contains(where: { abs(1200 * log2($0 / f)) < 15 }) { candidates.append(f) }
            }
        }
        let totalPower = peaks.reduce(0) { $0 + $1.amplitude * $1.amplitude }
        var best: Fundamental?
        for f0 in candidates {
            var score = 0.0
            var matchedPower = 0.0
            var used = Set<Int>()
            var matched: [(k: Int, peak: Peak)] = []
            var highestMatched = 0
            for k in 1...10 {
                let target = f0 * Double(k)
                let tolerance = min(70, 30 + 2 * Double(k * k)) // // String inharmonicity: stretched upwards
                var bestIndex = -1
                var bestAmp = 0.0
                for (i, p) in peaks.enumerated() where !used.contains(i) && p.amplitude > bestAmp {
                    if abs(1200 * log2(p.frequency / target)) <= tolerance {
                        bestIndex = i
                        bestAmp = p.amplitude
                    }
                }
                if bestIndex >= 0 {
                    used.insert(bestIndex)
                    score += bestAmp
                    matchedPower += bestAmp * bestAmp
                    matched.append((k, peaks[bestIndex]))
                    highestMatched = k
                }
            }
            guard !matched.isEmpty else { continue }
            let missing = (1...highestMatched).filter { k in !matched.contains { $0.k == k } }.count
            score -= 0.1 * Double(missing)
            if score > (best?.score ?? -Double.infinity) + 1e-9 {
                // Appreciation from the partials 1...6, deep partials weighted more heavily.
                var num = 0.0, den = 0.0
                for (k, p) in matched where k <= 6 {
                    let w = p.amplitude / Double(k)
                    num += w * p.frequency / Double(k)
                    den += w
                }
                let refined = den > 0 ? num / den : f0
                let maxAmp = matched.map(\.peak.amplitude).max() ?? 1
                let fundamentalAmp = matched.first { $0.k == 1 }?.peak.amplitude ?? 0
                best = Fundamental(frequency: refined, score: score, fundamentalMissing: fundamentalAmp < 0.1 * maxAmp,
                                   confidence: totalPower > 0 ? min(1, matchedPower / totalPower) : 0)
            }
        }
        return best
    }
}

// MARK: - Latency

public struct LatencyResult: Sendable, Hashable {
    /// Individual measurements in milliseconds (only found applications).
    public var measurementsMs: [Double]
    /// Sent tones without found use (too quiet, interfered with).
    public var failed: Int
    public var medianMs: Double?
    /// Spread (average absolute deviation from the median) in ms.
    public var spreadMs: Double?
    /// At least three measurements with less than 5 ms of noise.
    public var isReliable: Bool
    public var message: String

    /// Value to save (ms): the median when the measurement is reliable or approximate values are allowed
    /// (Participatory test in cable mode: includes the user's own accuracy, so it is never accurate to 5 ms).
    /// A fluctuating click measurement does not replace a saved value – since the app automatically saves
    /// every measurement, the user no longer decides this by button.
    public func storableMs(allowApproximate: Bool) -> Double? {
        guard let medianMs, isReliable || allowApproximate else { return nil }
        return medianMs
    }
}

/// Measures the latency output → room → microphone.
///
/// Process in the app: The engine plays several clicks; their host times are recorded in the playback log
/// (`PlayedEvent.hostTime`, already including reported output latency). The input provides blocks with
/// `captureHostTime` (reported input latency subtracted). Thus, the remaining portion that the devices *do
/// not* report is measured (Bluetooth buffer, drivers, sound path) – exactly the amount by which the
/// evaluation in tempo mode must shift the expected times. If uncorrected times are passed through, the
/// result is the entire round-trip latency.
///
/// Why the median over repetitions? Individual clicks can be obscured by noise or distorted by the echo of
/// the previous one; the median ignores such outliers.
public struct LatencyMeasurer: Sendable {
    public struct Configuration: Sendable, Hashable {
        /// Maximum expected latency (Bluetooth up to ~300 ms).
        public var maximumLatency: Double = 0.5
        /// Also allow slightly negative values (reported latencies can be too high).
        public var earliest: Double = -0.03
        /// Minimum increase over the noise before use.
        public var minimumRiseDB: Float = 15
        public init() {}
    }

    public let sampleRate: Double
    public var configuration: Configuration
    private var samples: [Float] = []
    private var anchors: [(index: Int, host: Double)] = []
    private var emissions: [Double] = []

    public init(sampleRate: Double, configuration: Configuration = .init()) {
        self.sampleRate = sampleRate
        self.configuration = configuration
    }

    /// Appends a recorded block. `hostTime` = host time of the first sample.
    public mutating func addRecording(_ block: [Float], hostTime: Double) {
        guard !block.isEmpty, hostTime.isFinite else { return }
        anchors.append((samples.count, hostTime))
        samples += block
    }

    /// Records when a click/sound was generated (host time).
    public mutating func addEmission(hostTime: Double) {
        if hostTime.isFinite { emissions.append(hostTime) }
    }

    public func measure() -> LatencyResult {
        guard sampleRate > 0, !samples.isEmpty, !emissions.isEmpty else {
            return LatencyResult(measurementsMs: [], failed: emissions.count, medianMs: nil, spreadMs: nil,
                                 isReliable: false, message: "No measurement data.")
        }
        var values: [Double] = []
        var failed = 0
        for e in emissions.sorted() {
            guard let base = index(forHost: e) else { failed += 1; continue }
            let from = base + Int(configuration.earliest * sampleRate)
            let to = base + Int(configuration.maximumLatency * sampleRate)
            if let onset = LatencyMeasurer.onset(in: samples, sampleRate: sampleRate, searchFrom: from, searchTo: to,
                                                 minimumRiseDB: configuration.minimumRiseDB) {
                values.append((host(forIndex: onset) - e) * 1000)
            } else {
                failed += 1
            }
        }
        guard !values.isEmpty else {
            return LatencyResult(measurementsMs: [], failed: failed, medianMs: nil, spreadMs: nil, isReliable: false,
                                 message: "No click found in the microphone signal. Please turn it up and stay quiet.")
        }
        let median = LatencyMeasurer.median(values)
        let spread = LatencyMeasurer.median(values.map { abs($0 - median) })
        let reliable = values.count >= 3 && spread < 5
        let message = reliable
            ? String(format: "Latency: %.0f ms.", median)
            : String(format: "Latency about %.0f ms, but the measurement fluctuates. Please repeat (quiet room, higher volume).", median)
        return LatencyResult(measurementsMs: values, failed: failed, medianMs: median, spreadMs: spread,
                             isReliable: reliable, message: message)
    }

    func index(forHost t: Double) -> Int? {
        guard let first = anchors.first else { return nil }
        var a = first
        for anchor in anchors where anchor.host <= t { a = anchor }
        return a.index + Int(((t - a.host) * sampleRate).rounded())
    }

    func host(forIndex i: Double) -> Double {
        guard var a = anchors.first else { return i / sampleRate }
        for anchor in anchors where Double(anchor.index) <= i { a = anchor }
        return a.host + (i - Double(a.index)) / sampleRate
    }

    /// Usage (sample index, broken) per energy increase between `searchFrom` and `searchTo`.
    ///
    /// 1-ms windows spaced 0.25 ms apart; baseline = median of the windows in the 50 ms preceding
    /// `searchFrom`. The application is the first window that is above `minimumRiseDB`; thereafter, it is
    /// refined backward to the first sample with at least 20% of the following peak.
    public static func onset(in x: [Float], sampleRate: Double, searchFrom: Int, searchTo: Int,
                             minimumRiseDB: Float = 15) -> Double? {
        let win = max(4, Int(sampleRate * 0.001))
        let hop = max(1, win / 4)
        let lo = max(0, searchFrom), hi = min(x.count - win, searchTo)
        guard hi > lo else { return nil }
        func rms(_ start: Int) -> Float {
            var s: Float = 0
            for i in start..<(start + win) { s += x[i] * x[i] }
            return (s / Float(win)).squareRoot()
        }
        let baseStart = max(0, lo - Int(0.05 * sampleRate))
        var base: [Float] = []
        var b = baseStart
        while b + win <= lo { base.append(rms(b)); b += hop }
        let baseline = base.isEmpty ? Float(1e-5) : max(1e-6, base.sorted()[base.count / 2])
        let threshold = max(baseline * pow(10, minimumRiseDB / 20), 1e-4)
        var j = lo
        while j <= hi {
            if rms(j) > threshold {
                let peakEnd = min(x.count, j + Int(0.005 * sampleRate))
                var peak: Float = 0
                for i in j..<peakEnd { peak = max(peak, abs(x[i])) }
                let level = max(0.2 * peak, baseline * 3)
                var i = max(lo, j - win)
                while i < peakEnd && abs(x[i]) < level { i += 1 }
                return Double(i)
            }
            j += hop
        }
        return nil
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : 0.5 * (s[s.count / 2 - 1] + s[s.count / 2])
    }
}
