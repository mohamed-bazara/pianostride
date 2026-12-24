import AVFoundation
import Darwin
import Foundation

// SoundEngine: playback (keyboard sampler, metronome, sequencer), input (InputTap), devices (CoreAudio HAL),
// monitoring and recording on a single AVAudioEngine.
//
// Principle decisions (details in the respective files):
// - An engine for playback and input: This is how sequencer clocks and microphone timestamps run on the same
//   host time axis that TempoJudge and latency measurement require.
// - Sample-accurate planning in the render thread instead of `AVAudioSequencer` or timer: A timer on the main
//   thread jitters by 5–20 ms, `AVAudioSequencer` does not know about wait mode or loop switching without
//   reloading and does not provide host time per triggered note.
// - All times at the public interface are in seconds (`Double`): tick time for positions, host clock seconds
//   (`HostClock`) for actual events.

/// SoundEngine error (German, intended for display in the app).
public enum SoundEngineError: Error, LocalizedError, Equatable {
    case soundBankMissing(String)
    case unsupportedSoundBank(String)
    case instrumentLoadFailed(String)
    case engineStartFailed(String)
    case graphConfigurationFailed(String)
    case notInOfflineMode
    case offlineRenderFailed(String)
    case microphoneDenied
    case microphonePermissionNotDetermined
    case inputUnavailable(String)
    case deviceNotFound(String)
    case coreAudio(status: Int32, operation: String)
    case recorderFailed(String)
    case unsupportedSampleRate(Double)

    public var errorDescription: String? {
        switch self {
        case .soundBankMissing(let name):
            return "The sound file “\(name)” is missing from the app bundle."
        case .unsupportedSoundBank(let reason):
            return "The sound file can't be used: \(reason)"
        case .instrumentLoadFailed(let reason):
            return "The piano sound could not be loaded: \(reason)"
        case .engineStartFailed(let reason):
            return "The audio output could not be started: \(reason)"
        case .graphConfigurationFailed(let reason):
            return "Audio routing failed: \(reason)"
        case .notInOfflineMode:
            return "Offline rendering is only possible in the offline mode of the audio engine."
        case .offlineRenderFailed(let reason):
            return "Offline rendering failed: \(reason)"
        case .microphoneDenied:
            return "No access to the microphone. Please allow it in System Settings under Privacy & Security → Microphone."
        case .microphonePermissionNotDetermined:
            return "The app hasn't asked for the microphone yet. Please allow access first."
        case .inputUnavailable(let reason):
            return "No audio input available: \(reason)"
        case .deviceNotFound(let name):
            return "The audio device “\(name)” was not found (unplugged?)."
        case .coreAudio(let status, let operation):
            return "Audio system error in “\(operation)” (code \(status) \(fourCC(status)))."
        case .recorderFailed(let reason):
            return "Recording failed: \(reason)"
        case .unsupportedSampleRate(let rate):
            return "The sample rate \(Int(rate)) Hz is not supported for this recording format (please choose CAF)."
        }
    }
}

/// OSStatus as a four-character code, if printable (e.g., '!dev'), for error messages.
func fourCC(_ status: Int32) -> String {
    let v = UInt32(bitPattern: status)
    let bytes = [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return "" }
    return "'" + String(decoding: bytes, as: UTF8.self) + "'"
}

/// Common time for all modules: Host time (make_absolute_time) in seconds.
///
/// Why not `Date` or `CACurrentMediaTime`? The timestamps of the audio hardware (`AudioTimeStamp.mHostTime`,
/// `AVAudioTime.hostTime`) are micro-ticks. Anyone who wants to compare events from playback and the
/// microphone must use exactly these clocks. The conversion corresponds to
/// `AVAudioTime.seconds(forHostTime:)`, but it is precomputed so that it works in the render thread without
/// calling Objective-C.
public enum HostClock {
    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        guard info.denom != 0 else { return 1e-9 }
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    /// Current host time in seconds.
    public static func now() -> Double { Double(mach_absolute_time()) * secondsPerTick }

    public static func seconds(fromTicks ticks: UInt64) -> Double { Double(ticks) * secondsPerTick }

    public static func ticks(fromSeconds seconds: Double) -> UInt64 {
        guard seconds > 0 else { return 0 }
        return UInt64(seconds / secondsPerTick)
    }
}

/// Thinner wrapper around `os_unfair_lock` (also usable in the render thread, because the critical sections
/// consist only of assignments and short loops and never allocate). `NSLock` would be harder to use at this
/// point and would not be priority-inheritable.
final class UnfairLock: @unchecked Sendable {
    private let pointer: UnsafeMutablePointer<os_unfair_lock>

    init() {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    @inline(__always) func lock() { os_unfair_lock_lock(pointer) }
    @inline(__always) func unlock() { os_unfair_lock_unlock(pointer) }

    @inline(__always) func withLock<T>(_ body: () throws -> T) rethrows -> T {
        os_unfair_lock_lock(pointer)
        defer { os_unfair_lock_unlock(pointer) }
        return try body()
    }
}

extension AVAudioEngine {
    /// Connects two nodes. Starting with macOS 27, use the throwing `connectNode`, because the old
    /// `connect(_:to:format:)` is outdated there and format errors otherwise occur as an exception (crash)
    /// instead of as a Swift error.
    func tw_connect(_ source: AVAudioNode, to destination: AVAudioNode, format: AVAudioFormat?) throws {
        if #available(macOS 27, *) {
            try connectNode(source, to: destination, format: format)
        } else {
            connect(source, to: destination, format: format)
        }
    }

    func tw_connect(_ source: AVAudioNode, to points: [AVAudioConnectionPoint], fromBus bus: AVAudioNodeBus,
                    format: AVAudioFormat?) throws {
        if #available(macOS 27, *) {
            try connectNode(source, to: points, fromBus: bus, format: format)
        } else {
            connect(source, to: points, fromBus: bus, format: format)
        }
    }
}

extension Float {
    /// Linear level → dBFS (with a lower limit, so that silence does not become −∞).
    var decibels: Float { 20 * log10(Swift.max(self, 1e-9)) }
}
