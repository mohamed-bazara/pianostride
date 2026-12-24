import AVFoundation
import CoreAudio
import Foundation

/// An audio device (CoreAudio HAL).
public struct AudioDevice: Sendable, Hashable, Identifiable {
    public enum Transport: String, Sendable, Hashable {
        case builtIn, usb, bluetooth, bluetoothLE, hdmi, displayPort, airPlay, thunderbolt, fireWire, pci
        case aggregate, virtual, avb, continuityCamera, unknown

        public var displayName: String {
            switch self {
            case .builtIn: return "built-in"
            case .usb: return "USB"
            case .bluetooth, .bluetoothLE: return "Bluetooth"
            case .hdmi: return "HDMI"
            case .displayPort: return "DisplayPort"
            case .airPlay: return "AirPlay"
            case .thunderbolt: return "Thunderbolt"
            case .fireWire: return "FireWire"
            case .pci: return "PCI"
            case .aggregate: return "Aggregate device"
            case .virtual: return "virtual"
            case .avb: return "AVB (network)"
            case .continuityCamera: return "iPhone (Continuity)"
            case .unknown: return "unknown"
            }
        }

        /// Radio transmission with a typical latency of 100–300 ms: unsuitable for playing along and
        /// monitoring.
        public var isHighLatencyWireless: Bool { self == .bluetooth || self == .bluetoothLE || self == .airPlay }

        init(_ code: UInt32) {
            switch code {
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case kAudioDeviceTransportTypeUSB: self = .usb
            case kAudioDeviceTransportTypeBluetooth: self = .bluetooth
            case kAudioDeviceTransportTypeBluetoothLE: self = .bluetoothLE
            case kAudioDeviceTransportTypeHDMI: self = .hdmi
            case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
            case kAudioDeviceTransportTypeAirPlay: self = .airPlay
            case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
            case kAudioDeviceTransportTypeFireWire: self = .fireWire
            case kAudioDeviceTransportTypePCI: self = .pci
            case kAudioDeviceTransportTypeAggregate: self = .aggregate
            case kAudioDeviceTransportTypeVirtual: self = .virtual
            case kAudioDeviceTransportTypeAVB: self = .avb
            case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
                self = .continuityCamera
            default: self = .unknown
            }
        }
    }

    public var id: AudioDeviceID
    public var uid: String
    public var name: String
    public var manufacturer: String?
    public var inputChannels: Int
    public var outputChannels: Int
    public var transport: Transport
    public var nominalSampleRate: Double
    public var bufferFrameSize: Int?
    public var isDefaultInput: Bool
    public var isDefaultOutput: Bool
    /// Built-in output only: true = headphones plugged in (data source 'hdpn'), false = speakers ('ispk'),
    /// nil = unknown/not applicable.
    public var headphonesConnected: Bool?
    /// Only aggregate equipment: composition (sub-equipment, private?), otherwise none.
    public var aggregate: AggregateComposition? = nil

    public var isInput: Bool { inputChannels > 0 }
    public var isOutput: Bool { outputChannels > 0 }

    /// Output through the built-in speakers (feedback risk during monitoring).
    ///
    /// On Apple Silicon Macs, the headphone jack often appears as a *separate* built-in device ("External
    /// Headphones"). Its data source is 'hdpn'; if it's missing, the name decides—better to be a little too
    /// careful (monitoring denied) than to hear a buzzing in your ears.
    public var isBuiltInSpeaker: Bool {
        guard transport == .builtIn, isOutput else { return false }
        if let h = headphonesConnected { return !h }
        let lower = name.lowercased()
        return !(lower.contains("kopfhörer") || lower.contains("headphone"))
    }
}

/// Access to input/output devices through the CoreAudio HAL.
///
/// Why HAL instead of `AVCaptureDevice.DiscoverySession`? Only HAL knows output devices, transport type,
/// headphone data source, and IO buffer size; furthermore, their device IDs are exactly what
/// `kAudioOutputUnitProperty_CurrentDevice` expects from the engine.
public enum AudioDevices {
    /// All devices (empty if none are available or the HAL does not respond - no error).
    ///
    /// Without the private aggregate that CoreAudio creates per process for AVAudioEngine
    /// (“CADefaultDeviceAggregate-<PID>-0”): It appears in the device list as long as it exists, but it is
    /// not a device that you could select—it says otherwise after the next launch (see
    /// `AudioDeviceIdentity`).
    public static func all() -> [AudioDevice] {
        let ids: [AudioDeviceID] = arrayProperty(AudioObjectID(kAudioObjectSystemObject),
                                                 selector: kAudioHardwarePropertyDevices)
        let defIn = defaultDeviceID(input: true)
        let defOut = defaultDeviceID(input: false)
        return ids.compactMap { describe($0, defaultInput: defIn, defaultOutput: defOut) }
            .filter { !AudioDeviceIdentity.isProcessAggregate($0) }
    }

    public static func inputs() -> [AudioDevice] { all().filter(\.isInput) }
    public static func outputs() -> [AudioDevice] { all().filter(\.isOutput) }

    public static func defaultInput() -> AudioDevice? {
        defaultDeviceID(input: true).flatMap { device(id: $0) }
    }

    public static func defaultOutput() -> AudioDevice? {
        defaultDeviceID(input: false).flatMap { device(id: $0) }
    }

    public static func device(id: AudioDeviceID) -> AudioDevice? {
        describe(id, defaultInput: defaultDeviceID(input: true), defaultOutput: defaultDeviceID(input: false))
    }

    public static func device(uid: String) -> AudioDevice? { all().first { $0.uid == uid } }

    public static func defaultDeviceID(input: Bool) -> AudioDeviceID? {
        let sel = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        let id: AudioDeviceID? = scalarProperty(AudioObjectID(kAudioObjectSystemObject), selector: sel)
        guard let id, id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// Allowed range of IO buffer size in frames.
    public static func bufferFrameSizeRange(for id: AudioDeviceID) -> ClosedRange<Int>? {
        var addr = address(kAudioDevicePropertyBufferFrameSizeRange)
        var range = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &range) == noErr,
              range.mMinimum <= range.mMaximum else { return nil }
        return Int(range.mMinimum)...Int(range.mMaximum)
    }

    /// Sets the IO buffer size (e.g., 256 frames ≈ 5 ms at 48 kHz) and returns the actually set value (the
    /// device may round or limit).
    ///
    /// Smaller buffers reduce the latency from strike → detection, but they cost CPU; 256 is not critical on
    /// Apple Silicon. The setting applies per process, and other apps remain unaffected.
    @discardableResult
    public static func setBufferFrameSize(_ frames: Int, for id: AudioDeviceID) throws -> Int {
        var value = UInt32(max(16, frames))
        if let r = bufferFrameSizeRange(for: id) {
            value = UInt32(min(max(Int(value), r.lowerBound), r.upperBound))
        }
        var addr = address(kAudioDevicePropertyBufferFrameSize)
        let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        guard status == noErr else { throw SoundEngineError.coreAudio(status: status, operation: "Set IO buffer size") }
        let actual: UInt32? = scalarProperty(id, selector: kAudioDevicePropertyBufferFrameSize)
        return Int(actual ?? value)
    }

    /// Headphones on the built-in output? (nil = device does not report any data source)
    public static func headphonesConnected(_ id: AudioDeviceID) -> Bool? {
        let source: UInt32? = scalarProperty(id, selector: kAudioDevicePropertyDataSource,
                                             scope: kAudioObjectPropertyScopeOutput)
        guard let source else { return nil }
        switch source {
        case fourCharCode("hdpn"): return true
        case fourCharCode("ispk"): return false
        default: return nil
        }
    }

    /// Is the device currently running in any process (`kAudioDevicePropertyDeviceIsRunningSomewhere`)? For
    /// an input device, this means: The microphone is turned on, and macOS displays the orange dot. Just a
    /// check—it doesn't open anything and doesn't require microphone permissions (nil = the device does not
    /// report the property). Ensure that the app only keeps the microphone open during lessons (Test Version
    /// 8).
    public static func isRunningSomewhere(_ id: AudioDeviceID) -> Bool? {
        let running: UInt32? = scalarProperty(id, selector: kAudioDevicePropertyDeviceIsRunningSomewhere)
        return running.map { $0 != 0 }
    }

    // MARK: Internals

    static func describe(_ id: AudioDeviceID, defaultInput: AudioDeviceID?, defaultOutput: AudioDeviceID?) -> AudioDevice? {
        guard let uid = stringProperty(id, selector: kAudioDevicePropertyDeviceUID) else { return nil }
        let name = stringProperty(id, selector: kAudioObjectPropertyName) ?? uid
        let transportCode: UInt32 = scalarProperty(id, selector: kAudioDevicePropertyTransportType) ?? 0
        let rate: Float64 = scalarProperty(id, selector: kAudioDevicePropertyNominalSampleRate) ?? 0
        let buffer: UInt32? = scalarProperty(id, selector: kAudioDevicePropertyBufferFrameSize)
        let transport = AudioDevice.Transport(transportCode)
        let outputs = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        return AudioDevice(
            id: id, uid: uid, name: name,
            manufacturer: stringProperty(id, selector: kAudioObjectPropertyManufacturer),
            inputChannels: channelCount(id, scope: kAudioObjectPropertyScopeInput),
            outputChannels: outputs, transport: transport, nominalSampleRate: rate,
            bufferFrameSize: buffer.map(Int.init),
            isDefaultInput: id == defaultInput, isDefaultOutput: id == defaultOutput,
            headphonesConnected: transport == .builtIn && outputs > 0 ? headphonesConnected(id) : nil,
            aggregate: transport == .aggregate
                ? dictionaryProperty(id, selector: kAudioAggregateDevicePropertyComposition).flatMap(AggregateComposition.init(composition:))
                : nil)
    }

    static func channelCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func scalarProperty<T>(_ id: AudioObjectID, selector: AudioObjectPropertySelector,
                                  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var addr = address(selector, scope: scope)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr,
              size == UInt32(MemoryLayout<T>.size) else { return nil }
        return raw.load(as: T.self)
    }

    static func arrayProperty<T>(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> [T] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return [] }
        let typed = raw.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: min(count, Int(size) / MemoryLayout<T>.stride)))
    }

    static func stringProperty(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cf = value?.takeRetainedValue() else { return nil }
        return cf as String
    }

    /// CFDictionary property (e.g., the composition of an aggregate); the caller owns the object.
    static func dictionaryProperty(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> [String: Any]? {
        var addr = address(selector)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cf = value?.takeRetainedValue() else { return nil }
        return (cf as NSDictionary) as? [String: Any]
    }

    static func fourCharCode(_ s: String) -> UInt32 {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

/// Reports device change: Device turned on/off, standard device changed, headphones turned on/off.
///
/// The callback comes on a background queue and can occur in a queue (one insertion triggers multiple HAL
/// messages); therefore, it is delayed by 150 ms.
public final class AudioDeviceObserver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "de.tastenweg.devices")
    private let onChange: @Sendable () -> Void
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var pending: DispatchWorkItem?

    public init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        let system = AudioObjectID(kAudioObjectSystemObject)
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                    kAudioHardwarePropertyDefaultOutputDevice] {
            add(system, AudioDevices.address(sel))
        }
        // Headphones on the built-in output: Monitor the data source of all built-in output devices.
        for d in AudioDevices.all() where d.transport == .builtIn && d.isOutput {
            add(d.id, AudioDevices.address(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput))
        }
    }

    deinit {
        for (id, addr, block) in listeners {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(id, &a, queue, block)
        }
    }

    private func add(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) {
        var a = addr
        guard AudioObjectHasProperty(id, &a) else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.schedule() }
        if AudioObjectAddPropertyListenerBlock(id, &a, queue, block) == noErr {
            listeners.append((id, addr, block))
        }
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [onChange] in onChange() }
        pending = item
        queue.asyncAfter(deadline: .now() + 0.15, execute: item)
    }
}

/// Microphone permission (TCC).
public enum MicrophonePermission: String, Sendable {
    case notDetermined, denied, restricted, authorized

    public static var current: MicrophonePermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    /// Ask (shows the system dialog only the first time) and provide the new status.
    public static func request() async -> MicrophonePermission {
        if current != .notDetermined { return current }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        return current
    }

    /// Throws a German error if there is no access.
    public static func requireAuthorized() throws {
        switch current {
        case .authorized: return
        case .notDetermined: throw SoundEngineError.microphonePermissionNotDetermined
        case .denied, .restricted: throw SoundEngineError.microphoneDenied
        }
    }
}
