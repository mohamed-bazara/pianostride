import AVFoundation
import Foundation

/// Result of a listening request.
public enum MonitoringStatus: Sendable, Equatable {
    case off
    case on
    /// On but with a note (e.g., Bluetooth latency).
    case onWithWarning(String)
    /// Not turned on; reason for the notification.
    case refused(String)

    public var isOn: Bool {
        switch self {
        case .on, .onWithWarning: return true
        case .off, .refused: return false
        }
    }
}

/// Monitoring: Input → Mixer → Output.
///
/// Why? With the cable profile, you can no longer hear the keyboard (the headphone jack of the PSR-F52 is
/// built into the interface). With the microphone profile, monitoring is usually unnecessary.
///
/// Why deny instead of just warn about built-in speakers? A microphone and speaker in the same enclosure
/// immediately create a feedback loop (loud whistling); a beginner won't recognize the cause. If you still
/// want it, set `allowBuiltInSpeakers`.
extension AudioEngine {
    /// Evaluates a monitoring device (pure function, testable without hardware).
    public static func monitoringAdvice(for output: AudioDevice?) -> MonitoringStatus {
        guard let output else {
            return .refused("No output device found.")
        }
        if output.isBuiltInSpeaker {
            return .refused("Monitoring through the built-in speakers would cause feedback. Please connect headphones.")
        }
        if output.transport.isHighLatencyWireless {
            return .onWithWarning("“\(output.name)” is wireless (\(output.transport.displayName)): the sound arrives with a noticeable delay. Wired headphones are better for monitoring.")
        }
        return .on
    }

    public var monitoringVolume: Float {
        get { monitorBus.outputVolume }
        set {
            lock.lock(); defer { lock.unlock() }
            monitorBus.outputVolume = monitorConnected ? clampVolume(newValue) : 0
        }
    }

    public var isMonitoring: Bool {
        lock.lock(); defer { lock.unlock() }
        return monitorConnected && monitorBus.outputVolume > 0
    }

    /// Turn the monitoring on or off.
    ///
    /// - Returns: the actual condition; `.refused` with a reason if not enabled.
    @discardableResult
    public func setMonitoring(_ enabled: Bool, volume: Float = 0.8, allowBuiltInSpeakers: Bool = false) -> MonitoringStatus {
        lock.lock(); defer { lock.unlock() }
        guard enabled else {
            monitorBus.outputVolume = 0
            return .off
        }
        if mode.isOffline { return .refused("There is no monitoring in offline mode.") }
        var advice = AudioEngine.monitoringAdvice(for: currentOutputDevice)
        if case .refused = advice, allowBuiltInSpeakers, currentOutputDevice != nil { advice = .on }
        if case .refused = advice { return advice }
        if !monitorConnected {
            let was = engine.isRunning
            if was { engine.stop() }
            monitorConnected = true
            do {
                if inputConnected { try connectInput() } else { try startInput() }
            } catch {
                monitorConnected = false
                if was { try? start() }
                return .refused((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            do { try start() } catch {
                return .refused((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        monitorBus.outputVolume = clampVolume(volume)
        return advice
    }
}
