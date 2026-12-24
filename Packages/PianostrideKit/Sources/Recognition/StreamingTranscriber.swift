import Accelerate
import Foundation

/// Real-time variant of basic pitch detection.
///
/// Principle: Ring buffer with the last 2 seconds of audio (22,050 Hz). The model (GPU) runs all `hopSamples`
/// and new samples on the latest window. Only the frames that are at least `rightMargin` frames away from the
/// right window edge are taken over — the model lacks context at the edge, where outputs are unreliable. The
/// latency is therefore ≈ rightMargin × 11.6 ms + hop/2 + inference time. Phase-1 measurement see
/// docs/PROTOTYPE-RECOGNITION.md.
public final class StreamingTranscriber {
    public struct Configuration: Sendable {
        /// New samples (22,050 Hz) between two inferences. 1024 ≈ 46 ms.
        public var hopSamples: Int = 1024
        /// Frame distance from the right window edge (context for the model).
        public var rightMargin: Int = 6
        public init() {}
    }

    public let configuration: Configuration
    private let model: BasicPitchModel
    private let salience = HarmonicSalience()
    /// Performance spectra of the last windows (Welch averaging, see `HarmonicSalience.welchCenters`).
    private var spectra: [[Float]] = []
    private var ring: [Float]
    /// Not yet processed samples; always processed in whole hops (multiples of 256), so that windows lie
    /// exactly on the frame grid.
    private var inbox: [Float] = []
    /// Total number of received samples (absolute time axis).
    private(set) public var totalSamples = 0
    /// Absolute index of the next frame that has not yet been released.
    private var nextFrame = 0

    public init(model: BasicPitchModel, configuration: Configuration = .init()) {
        self.model = model
        self.configuration = configuration
        ring = [Float](repeating: 0, count: BasicPitchModel.windowSamples)
    }

    /// Frame output latency in seconds (without system audio buffer).
    public var nominalLatency: Double {
        Double(configuration.rightMargin) / Posteriorgram.framesPerSecond
            + Double(configuration.hopSamples) / 2 / BasicPitchModel.sampleRate
    }

    public func reset() {
        spectra = []
        ring = [Float](repeating: 0, count: BasicPitchModel.windowSamples)
        inbox = []
        totalSamples = 0
        nextFrame = 0
    }

    /// Accepts new samples (22,050 Hz, mono) and delivers newly manufactured frames.
    public func process(_ samples: [Float]) throws -> Posteriorgram? {
        inbox.append(contentsOf: samples)
        let hop = max(256, configuration.hopSamples / 256 * 256)
        var result: Posteriorgram?
        while inbox.count >= hop {
            appendToRing(Array(inbox.prefix(hop)))
            inbox.removeFirst(hop)
            totalSamples += hop
            if let pg = try runModel() {
                if result == nil { result = pg } else { result!.append(pg) }
            }
        }
        return result
    }

    private func appendToRing(_ samples: [Float]) {
        let n = BasicPitchModel.windowSamples
        if samples.count >= n {
            ring = Array(samples.suffix(n))
        } else {
            ring.removeFirst(samples.count)
            ring.append(contentsOf: samples)
        }
    }

    private func runModel() throws -> Posteriorgram? {
        let hop = BasicPitchModel.hopSamplesPerFrame
        // Window start in absolute samples (can be negative at the beginning = zeros).
        let windowStart = totalSamples - BasicPitchModel.windowSamples
        let r = try ring.withUnsafeBufferPointer { try model.predictWindow($0) }
        // Frame k in the window corresponds to the absolute sample windowStart + k·256. The absolute frame
        // index F = (windowStart + k·256) / 256 — exact only for 256-bit raster; otherwise, we round to the
        // next frame.
        let lastUsable = BasicPitchModel.framesPerWindow - 1 - configuration.rightMargin
        let firstAbs = Int((Double(windowStart) / Double(hop)).rounded())
        var note: [[Float]] = [], onset: [[Float]] = []
        var startAbs = nextFrame
        if startAbs < firstAbs { startAbs = firstAbs } // // Gap (should not occur)
        let endAbs = firstAbs + lastUsable
        guard endAbs >= startAbs else { return nil }
        for f in startAbs...endAbs {
            let k = f - firstAbs
            guard k >= 0 && k < BasicPitchModel.framesPerWindow else { continue }
            note.append(r.note[k])
            onset.append(r.onset[k])
        }
        nextFrame = endAbs + 1
        // Level and partial salience of the new frames from the ring buffer. Each frame has a new spectrum
        // (window center f + welchCenters.upperBound, fits just into the buffer with rightMargin 6); the
        // salience averages the last `welchCenters.count` spectra.
        var levels: [Float] = [], sal: [[Float]] = [], partial: [[Float]] = []
        let half = HarmonicSalience.fftSize / 2
        let bins = HarmonicSalience.fftSize / 2
        let lead = HarmonicSalience.welchCenters.upperBound
        for f in startAbs...endAbs {
            let c = f * hop - windowStart
            let lo = max(0, c - 512), hi = min(ring.count, c + 512)
            levels.append(hi > lo ? 20 * log10(max(DSP.rms(ring[lo..<hi]), 1e-6)) : -120)
            let mid = c + lead * hop
            let slo = max(0, min(ring.count, mid - half)), shi = max(0, min(ring.count, mid + half))
            spectra.append(shi > slo ? salience.powerSpectrum(ring[slo..<shi]) : [Float](repeating: 0, count: bins))
            if spectra.count > HarmonicSalience.welchCenters.count { spectra.removeFirst(spectra.count - HarmonicSalience.welchCenters.count) }
            var sum = [Float](repeating: 0, count: bins)
            for sp in spectra { vDSP_vadd(sum, 1, sp, 1, &sum, 1, vDSP_Length(bins)) }
            sal.append(salience.salience(meanPower: sum, count: HarmonicSalience.welchCenters.count))
            // Partial energy at frame f from the spectrum with center f: Calculated before `lead` frames
            // (the latest is at f + lead). Same position as offline (`analyzeFrames`).
            partial.append(salience.partialEnergyDB(power: spectra[max(0, spectra.count - 1 - lead)]))
        }
        return Posteriorgram(note: note, onset: onset, levelDB: levels,
                             startTime: Double(startAbs) / Posteriorgram.framesPerSecond, salience: sal,
                             partialDB: partial)
    }
}

/// Continuous posterior grammar (for offline analysis of streaming outputs).
public extension Posteriorgram {
    mutating func append(_ other: Posteriorgram) {
        if note.isEmpty { startTime = other.startTime }
        note += other.note
        onset += other.onset
        levelDB += other.levelDB
        salience += other.salience
        partialDB += other.partialDB
    }

    static var empty: Posteriorgram { Posteriorgram(note: [], onset: [], levelDB: [], startTime: 0) }
}
