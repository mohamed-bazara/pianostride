import CoreAudio
import Foundation

/// Composition of an aggregate device (`kAudioAggregateDevicePropertyComposition`).
public struct AggregateComposition: Sendable, Hashable {
    public struct SubDevice: Sendable, Hashable {
        public var uid: String
        /// Channels that contribute the sub-device to the aggregate (nil = not specified).
        public var inputChannels: Int?
        public var outputChannels: Int?

        public init(uid: String, inputChannels: Int? = nil, outputChannels: Int? = nil) {
            self.uid = uid
            self.inputChannels = inputChannels
            self.outputChannels = outputChannels
        }
    }

    /// Visible only to the process that created the aggregate (key "private").
    public var isPrivate: Bool
    public var subDevices: [SubDevice]
    /// Controller of the unit (key "master").
    public var mainSubDeviceUID: String?

    public init(isPrivate: Bool, subDevices: [SubDevice], mainSubDeviceUID: String? = nil) {
        self.isPrivate = isPrivate
        self.subDevices = subDevices
        self.mainSubDeviceUID = mainSubDeviceUID
    }

    /// Read the HAL dictionary (key from `AudioHardware.h`). Nil if it doesn't list any sub-devices.
    public init?(composition: [String: Any]) {
        guard let list = composition[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]] else { return nil }
        isPrivate = (composition[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue ?? false
        subDevices = list.compactMap { entry in
            guard let uid = entry[kAudioSubDeviceUIDKey] as? String, !uid.isEmpty else { return nil }
            return SubDevice(uid: uid, inputChannels: (entry[kAudioSubDeviceInputChannelsKey] as? NSNumber)?.intValue,
                             outputChannels: (entry[kAudioSubDeviceOutputChannelsKey] as? NSNumber)?.intValue)
        }
        mainSubDeviceUID = composition[kAudioAggregateDeviceMainSubDeviceKey] as? String
    }
}

/// Stable device identity for calibration profiles, sound templates, display and diagnostic export.
///
/// Why is this necessary? As soon as the app starts listening, AVAudioEngine accesses the `inputNode`. If the
/// standard input and output are on different devices (MacBook: the microphone and speakers are two separate
/// devices), CoreAudio creates a *private* aggregate called "CADefaultDeviceAggregate-<PID>-0", and
/// `kAudioOutputUnitProperty_CurrentDevice` reports both the input and output of this aggregate
/// (both IO nodes share the audio unit). The PID changes with each restart. Earlier versions:
/// Profiles saved under Settings ended up under a UID that never appeared again after restarting, so
/// new measurements were lost.
/// Additionally, the co-listening lock did not recognize the aggregate as built-in speakers.
///
/// The engine itself may continue to work internally with the AUHAL device (buffer size); everything that
/// needs an identity, however, gets it from the device that the app requested, or the appropriate sub-device
/// of the unit.
public enum AudioDeviceIdentity {
    /// UID prefix of the per-process aggregates from AVAudioEngine (same string is in
    /// `CalibrationRepository.processAggregateUIDPrefix`; Persistence is deliberately unaware of
    /// SoundEngine).
    public static let processAggregateUIDPrefix = "CADefaultDeviceAggregate"

    /// Does this UID belong to a per-process aggregate?
    public static func isProcessAggregate(uid: String) -> Bool {
        uid.hasPrefix(processAggregateUIDPrefix)
    }

    /// per-process aggregate: a known UID prefix or an aggregate created as private. User-created (public)
    /// aggregates in the "Audio-MIDI Setup" remain real devices.
    public static func isProcessAggregate(_ device: AudioDevice) -> Bool {
        isProcessAggregate(uid: device.uid) || (device.transport == .aggregate && device.aggregate?.isPrivate == true)
    }

    /// The device that is considered the identity of the input (or output) side – never a per-process
    /// aggregate.
    ///
    /// - Parameters:
    ///   - reported: what the engine reports (AUHAL device; nil without a connected input or offline).
    ///   - requested: what the app asked for (selection, otherwise the system default).
    ///   - lookup: Device UID → Device (for the sub-devices of an aggregate).
    /// - Returns: `reported` if there is a real device with channels in this direction. For an aggregate, the
    ///   requested device if it is a sub-device in this direction (or if the aggregate does not list any
    ///   sub-devices), otherwise the first sub-device in this direction, and finally the requested one.
    public static func stable(reported: AudioDevice?, requested: AudioDevice?, input: Bool,
                              lookup: (String) -> AudioDevice?) -> AudioDevice? {
        let wanted = requested.flatMap { isProcessAggregate($0) ? nil : $0 }
        guard let reported else { return wanted }
        guard isProcessAggregate(reported) else {
            // A real device without channels in this direction (shared audio unit pointing directly at the
            // other device) is not the device on this side.
            return (input ? reported.isInput : reported.isOutput) ? reported : (wanted ?? reported)
        }
        let subDevices = reported.aggregate?.subDevices ?? []
        var candidates: [AudioDevice] = []
        for sub in subDevices {
            let channels = input ? sub.inputChannels : sub.outputChannels
            if let channels, channels <= 0 { continue }
            if let wanted, wanted.uid == sub.uid {
                if input ? wanted.isInput : wanted.isOutput { return wanted }
                continue
            }
            guard let device = lookup(sub.uid), !isProcessAggregate(device),
                  input ? device.isInput : device.isOutput else { continue }
            candidates.append(device)
        }
        return candidates.first ?? wanted
    }
}
