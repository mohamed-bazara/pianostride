import Accelerate
import AVFoundation
import Foundation

/// Small DSP helpers (Accelerate/vDSP, lightweight on the CPU).
public enum DSP {
    /// Sampling rate conversion mono via AVAudioConverter (high-quality polyphase filter).
    public static func resample(_ x: [Float], from inRate: Double, to outRate: Double) -> [Float] {
        if inRate == outRate || x.isEmpty { return x }
        let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inRate, channels: 1, interleaved: false)!
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outRate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { return [] }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(x.count))!
        inBuf.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { src in
            inBuf.floatChannelData![0].update(from: src.baseAddress!, count: x.count)
        }
        let outCap = AVAudioFrameCount(Double(x.count) * outRate / inRate) + 1024
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCap)!
        var consumed = false
        var error: NSError?
        converter.convert(to: outBuf, error: &error) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return inBuf
        }
        let n = Int(outBuf.frameLength)
        return Array(UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: n))
    }

    public static func rms(_ x: ArraySlice<Float>) -> Float {
        guard !x.isEmpty else { return 0 }
        var r: Float = 0
        x.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress!, 1, &r, vDSP_Length($0.count)) }
        return r
    }

    public static func peak(_ x: [Float]) -> Float {
        var m: Float = 0
        vDSP_maxmgv(x, 1, &m, vDSP_Length(x.count))
        return m
    }

    /// Normalized to a peak level.
    public static func normalized(_ x: [Float], peak target: Float = 0.5) -> [Float] {
        let p = peak(x)
        guard p > 0 else { return x }
        var g = target / p
        var out = [Float](repeating: 0, count: x.count)
        vDSP_vsmul(x, 1, &g, &out, 1, vDSP_Length(x.count))
        return out
    }
}

/// Biquad filter (RBJ cookbook), for speaker simulation and pre-processing.
public struct Biquad {
    var b0, b1, b2, a1, a2: Float
    var z1: Float = 0, z2: Float = 0

    public static func highpass(cutoff: Double, sampleRate: Double, q: Double = 0.707) -> Biquad {
        let w0 = 2 * Double.pi * cutoff / sampleRate
        let alpha = sin(w0) / (2 * q)
        let c = cos(w0)
        let a0 = 1 + alpha
        return Biquad(b0: Float((1 + c) / 2 / a0), b1: Float(-(1 + c) / a0), b2: Float((1 + c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }

    public static func lowpass(cutoff: Double, sampleRate: Double, q: Double = 0.707) -> Biquad {
        let w0 = 2 * Double.pi * cutoff / sampleRate
        let alpha = sin(w0) / (2 * q)
        let c = cos(w0)
        let a0 = 1 + alpha
        return Biquad(b0: Float((1 - c) / 2 / a0), b1: Float((1 - c) / a0), b2: Float((1 - c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }

    /// Bell EQ (resonance of smaller enclosures).
    public static func peaking(freq: Double, sampleRate: Double, q: Double, gainDB: Double) -> Biquad {
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * freq / sampleRate
        let alpha = sin(w0) / (2 * q)
        let c = cos(w0)
        let a0 = 1 + alpha / a
        return Biquad(b0: Float((1 + alpha * a) / a0), b1: Float(-2 * c / a0), b2: Float((1 - alpha * a) / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha / a) / a0))
    }

    public mutating func process(_ x: inout [Float]) {
        for i in x.indices {
            let y = b0 * x[i] + z1
            z1 = b1 * x[i] - a1 * y + z2
            z2 = b2 * x[i] - a2 * y
            x[i] = y
        }
    }
}
