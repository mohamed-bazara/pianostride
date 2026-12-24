import CoreML
import Foundation

/// Posterior grammars of an audio segment: per frame (86.13 fps) and key (88, A0…C8) Probabilities for "note
/// sounds" and "note starts".
public struct Posteriorgram: Sendable {
    public static let framesPerSecond = 22_050.0 / 256.0
    public static let lowestMIDI = 21

    public var note: [[Float]]
    public var onset: [[Float]]
    /// Level per frame in dBFS (RMS over ±512 samples), for the noise gate.
    public var levelDB: [Float]
    /// Time (seconds) of the first frame relative to the start of recording.
    public var startTime: Double
    /// Partial salience per frame and key in dB (`HarmonicSalience`, window centered on the frame). Empty =
    /// not computed; the tracker then does not check it.
    public var salience: [[Float]] = []
    /// Energy in the partials per frame and key in dBFS (`HarmonicSalience.partialEnergyDB`, a window of 93
    /// ms centered around the frame). Empty = not calculated.
    public var partialDB: [[Float]] = []

    public var frameCount: Int { note.count }

    public func time(ofFrame f: Int) -> Double { startTime + Double(f) / Posteriorgram.framesPerSecond }
}

/// Wrapper for Spotify's Basic Pitch (Apache-2.0, ~270 KB Core-ML model).
///
/// Measurement (Phase 1, M2): The model is rejected by the Neural Engine (the input of 43,844 samples exceeds
/// ANE tensor limits), but runs fully with `.cpuAndGPU` (113/113 operations) on the GPU in ~5–6 ms per
/// 2-second window. This satisfies the requirement "AI only on ANE/GPU". `.cpuOnly` is deliberately never
/// used.
public final class BasicPitchModel: @unchecked Sendable {
    public static let sampleRate = 22_050.0
    public static let windowSamples = 43_844
    public static let framesPerWindow = 172
    public static let hopSamplesPerFrame = 256

    private let model: MLModel
    private let input: MLMultiArray
    private let lock = NSLock()

    public init(computeUnits: MLComputeUnits = .cpuAndGPU) throws {
        guard let url = Bundle.module.url(forResource: "BasicPitch", withExtension: "mlmodelc") else {
            throw RecognitionError.modelMissing
        }
        let cfg = MLModelConfiguration()
        precondition(computeUnits != .cpuOnly, "Basic Pitch must not run permanently on the CPU")
        cfg.computeUnits = computeUnits
        model = try MLModel(contentsOf: url, configuration: cfg)
        input = try MLMultiArray(shape: [1, NSNumber(value: BasicPitchModel.windowSamples), 1], dataType: .float32)
    }

    /// One window (exactly `windowSamples` samples at 22,050 Hz) → 172 frames.
    public func predictWindow(_ samples: UnsafeBufferPointer<Float>) throws -> (note: [[Float]], onset: [[Float]]) {
        lock.lock(); defer { lock.unlock() }
        let n = BasicPitchModel.windowSamples
        let dst = input.dataPointer.bindMemory(to: Float.self, capacity: n)
        let count = min(n, samples.count)
        dst.update(from: samples.baseAddress!, count: count)
        if count < n { (dst + count).update(repeating: 0, count: n - count) }
        // Dithering (~−86 dBFS): The model normalizes each window to its own level; pure digital silence
        // results in nonsense (all keys ≈0.86). Real microphones always hiss — dithering simulates this
        // normal condition.
        var rng = SplitMix64(seed: 0x5EED)
        for i in 0..<n { dst[i] += Float(Int64(bitPattern: rng.next() >> 1) % 1000) * 5e-8 }
        // Own autorelease pool per prediction: The allocations depend on IOSurface buffers, which are only
        // freed when the pool is emptied. Without a pool (long loops, constantly busy recognition queue) they
        // grow until CoreML crashes with “Failed to allocate E5 buffer”.
        return try autoreleasepool {
            let provider = try MLDictionaryFeatureProvider(dictionary: ["input_2": MLFeatureValue(multiArray: input)])
            let out = try model.prediction(from: provider)
            // Assignment according to basic_pitch/inference.py: Identity_1 = note, Identity_2 = onset,
            // Identity = contour.
            guard let noteArr = out.featureValue(for: "Identity_1")?.multiArrayValue,
                  let onsetArr = out.featureValue(for: "Identity_2")?.multiArrayValue else {
                throw RecognitionError.unexpectedModelOutput
            }
            return (BasicPitchModel.unpack(noteArr), BasicPitchModel.unpack(onsetArr))
        }
    }

    /// RMS level in dBFS per output frame (window 1024 samples around the frame center).
    public static func frameLevels(_ x: [Float], frames: Int) -> [Float] {
        (0..<frames).map { f in
            let c = f * hopSamplesPerFrame
            let lo = max(0, c - 512), hi = min(x.count, c + 512)
            guard hi > lo else { return -120 }
            return 20 * log10(max(DSP.rms(x[lo..<hi]), 1e-6))
        }
    }

    static func unpack(_ a: MLMultiArray) -> [[Float]] {
        let frames = a.shape[1].intValue, bins = a.shape[2].intValue
        let s1 = a.strides[1].intValue, s2 = a.strides[2].intValue
        var out = [[Float]](repeating: [Float](repeating: 0, count: bins), count: frames)
        switch a.dataType {
        case .float32:
            let p = a.dataPointer.bindMemory(to: Float.self, capacity: a.count)
            for f in 0..<frames { for b in 0..<bins { out[f][b] = p[f * s1 + b * s2] } }
        case .float16:
            let p = a.dataPointer.bindMemory(to: Float16.self, capacity: a.count)
            for f in 0..<frames { for b in 0..<bins { out[f][b] = Float(p[f * s1 + b * s2]) } }
        default:
            for f in 0..<frames { for b in 0..<bins { out[f][b] = a[[0, NSNumber(value: f), NSNumber(value: b)]].floatValue } }
        }
        return out
    }

    /// Entire recording offline (e.g., diagnosis, composition workshop post-processing).
    ///
    /// Deviation from the Python reference: We shift the window by exactly 141 frames (36,096 samples) and
    /// keep frames 15…155 for each window. The reference shifts by 36,164 samples but keeps 142 frames — as a
    /// result, the time axis drifts by ~8.5 ms per window (≈1 s after 3 minutes).
    public func transcribeOffline(_ audio22k: [Float]) throws -> Posteriorgram {
        let margin = 15
        let keep = BasicPitchModel.framesPerWindow - 2 * margin - 1 // 141
        let hop = keep * BasicPitchModel.hopSamplesPerFrame
        let pad = margin * BasicPitchModel.hopSamplesPerFrame
        var padded = [Float](repeating: 0, count: pad) + audio22k
        padded += [Float](repeating: 0, count: BasicPitchModel.windowSamples)
        let totalFrames = Int(ceil(Double(audio22k.count) / Double(BasicPitchModel.hopSamplesPerFrame)))
        var note: [[Float]] = [], onset: [[Float]] = []
        note.reserveCapacity(totalFrames + keep)
        onset.reserveCapacity(totalFrames + keep)
        var start = 0
        while note.count < totalFrames {
            let r = try padded.withUnsafeBufferPointer { buf in
                try predictWindow(UnsafeBufferPointer(rebasing: buf[start..<min(start + BasicPitchModel.windowSamples, buf.count)]))
            }
            note += r.note[margin..<(margin + keep)]
            onset += r.onset[margin..<(margin + keep)]
            start += hop
        }
        let analysis = HarmonicSalience().analyzeFrames(for: audio22k, count: totalFrames)
        return Posteriorgram(note: Array(note.prefix(totalFrames)), onset: Array(onset.prefix(totalFrames)),
                             levelDB: BasicPitchModel.frameLevels(audio22k, frames: totalFrames), startTime: 0,
                             salience: analysis.salience, partialDB: analysis.partialDB)
    }
}

public enum RecognitionError: Error, LocalizedError {
    case modelMissing
    case unexpectedModelOutput
    case microphoneDenied
    case audioEngine(String)

    public var errorDescription: String? {
        switch self {
        case .modelMissing: return "The note recognition model is missing from the app bundle."
        case .unexpectedModelOutput: return "The note recognition model returned unexpected data."
        case .microphoneDenied: return "No access to the microphone. Please allow it in System Settings under Privacy & Security → Microphone."
        case .audioEngine(let s): return "Audio error: \(s)"
        }
    }
}
