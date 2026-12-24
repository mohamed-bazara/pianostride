import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import SoundEngine

/// Stable device identity: never the private per-process aggregate of AVAudioEngine (Earlier versions).
@Suite("Device identity")
struct DeviceIdentityTests {
    static let mic = device(78, "BuiltInMicrophoneDevice", "MacBook Air Microphone", inputs: 1, outputs: 0)
    static let speaker = device(71, "BuiltInSpeakerDevice", "MacBook Air-Lautsprecher", inputs: 0, outputs: 2)
    static let usb = device(95, "AppleUSBAudioEngine:Focusrite:Scarlett:1", "Scarlett Solo", inputs: 2, outputs: 2,
                            transport: .usb)

    static func device(_ id: AudioDeviceID, _ uid: String, _ name: String, inputs: Int, outputs: Int,
                       transport: AudioDevice.Transport = .builtIn, aggregate: AggregateComposition? = nil) -> AudioDevice {
        AudioDevice(id: id, uid: uid, name: name, manufacturer: nil, inputChannels: inputs, outputChannels: outputs,
                    transport: transport, nominalSampleRate: 48_000, bufferFrameSize: 512, isDefaultInput: false,
                    isDefaultOutput: false, headphonesConnected: nil, aggregate: aggregate)
    }

    /// The aggregate, as AVAudioEngine creates it for separate standard devices (UID with PID).
    static func processAggregate(pid: Int = 38456, subDevices: [AggregateComposition.SubDevice]? = nil) -> AudioDevice {
        let uid = "CADefaultDeviceAggregate-\(pid)-0"
        let subs = subDevices ?? [.init(uid: mic.uid, inputChannels: 1, outputChannels: 0),
                                  .init(uid: speaker.uid, inputChannels: 0, outputChannels: 2)]
        return device(131, uid, uid, inputs: 1, outputs: 2, transport: .aggregate,
                      aggregate: AggregateComposition(isPrivate: true, subDevices: subs, mainSubDeviceUID: speaker.uid))
    }

    static func lookup(_ uid: String) -> AudioDevice? { [mic, speaker, usb].first { $0.uid == uid } }

    @Test func recognizesProcessAggregates() {
        // Input devices for all diagnostic exports up to earlier versions.
        for uid in ["CADefaultDeviceAggregate-17036-0", "CADefaultDeviceAggregate-26707-0",
                    "CADefaultDeviceAggregate-21169-0", "CADefaultDeviceAggregate-38456-0"] {
            #expect(AudioDeviceIdentity.isProcessAggregate(uid: uid))
        }
        #expect(!AudioDeviceIdentity.isProcessAggregate(uid: "BuiltInMicrophoneDevice"))
        #expect(!AudioDeviceIdentity.isProcessAggregate(uid: "standard"))
        #expect(AudioDeviceIdentity.isProcessAggregate(Self.processAggregate()))
        // Private aggregate with a different UID: counts over transport type + "private".
        let renamed = Self.device(140, "~:Pianostride-intern", "intern", inputs: 1, outputs: 2, transport: .aggregate,
                                  aggregate: AggregateComposition(isPrivate: true, subDevices: []))
        #expect(AudioDeviceIdentity.isProcessAggregate(renamed))
        // An aggregate created by the user in “Audio-MIDI Setup” remains a selectable device.
        let userAggregate = Self.device(150, "~:AMS2_Aggregate:0", "Studio", inputs: 4, outputs: 4, transport: .aggregate,
                                        aggregate: AggregateComposition(isPrivate: false, subDevices: []))
        #expect(!AudioDeviceIdentity.isProcessAggregate(userAggregate))
        #expect(!AudioDeviceIdentity.isProcessAggregate(Self.mic))
    }

    /// Composition as provided by HAL for the engine unit.
    @Test func parsesHALComposition() throws {
        let composition: [String: Any] = [
            "master": "BuiltInHeadphoneOutputDevice",
            "name": "CADefaultDeviceAggregate-48812-0",
            "private": NSNumber(value: 1),
            "uid": "CADefaultDeviceAggregate-48812-0",
            "subdevices": [
                ["channels-in": NSNumber(value: 1), "channels-out": NSNumber(value: 0), "drift": NSNumber(value: 1),
                 "name": "Externes Mikrofon", "uid": "BuiltInHeadphoneInputDevice"],
                ["channels-in": NSNumber(value: 0), "channels-out": NSNumber(value: 2), "drift": NSNumber(value: 1),
                 "name": "Externe Kopfhörer", "uid": "BuiltInHeadphoneOutputDevice"],
            ] as [[String: Any]],
        ]
        let parsed = try #require(AggregateComposition(composition: composition))
        #expect(parsed.isPrivate)
        #expect(parsed.mainSubDeviceUID == "BuiltInHeadphoneOutputDevice")
        #expect(parsed.subDevices == [
            .init(uid: "BuiltInHeadphoneInputDevice", inputChannels: 1, outputChannels: 0),
            .init(uid: "BuiltInHeadphoneOutputDevice", inputChannels: 0, outputChannels: 2),
        ])
        #expect(AggregateComposition(composition: ["uid": "x"]) == nil)
        // Without "private", an aggregate is considered public.
        #expect(AggregateComposition(composition: ["subdevices": [[String: Any]]()])?.isPrivate == false)
    }

    @Test func aggregateResolvesToSubDeviceOfThatDirection() {
        let aggregate = Self.processAggregate()
        // Input: requested (standard) is the microphone - that is, the sub-device with input channels.
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: Self.mic, input: true, lookup: Self.lookup) == Self.mic)
        // Output: the same unit is used for the speakers.
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: Self.speaker, input: false, lookup: Self.lookup) == Self.speaker)
        // Without request: the sub-device of the direction.
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: nil, input: true, lookup: Self.lookup) == Self.mic)
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: nil, input: false, lookup: Self.lookup) == Self.speaker)
        // Standard has been switched over in the meantime, the unit is still old: What is really recorded
        // matters.
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: Self.usb, input: true, lookup: Self.lookup) == Self.mic)
    }

    @Test func requestedDeviceWinsAmongSeveralSubDevices() {
        let aggregate = Self.processAggregate(subDevices: [
            .init(uid: Self.mic.uid, inputChannels: 1, outputChannels: 0),
            .init(uid: Self.usb.uid, inputChannels: 2, outputChannels: 2),
        ])
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: Self.usb, input: true, lookup: Self.lookup) == Self.usb)
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: Self.mic, input: true, lookup: Self.lookup) == Self.mic)
        // Output: The microphone does not have any output channels.
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: nil, input: false, lookup: Self.lookup) == Self.usb)
    }

    @Test func neverReturnsTheAggregate() {
        let aggregate = Self.processAggregate()
        // Composition not readable: the requested device.
        var unknown = aggregate
        unknown.aggregate = nil
        #expect(AudioDeviceIdentity.stable(reported: unknown, requested: Self.mic, input: true, lookup: Self.lookup) == Self.mic)
        // Sub-devices not (anymore) found and nothing requested: better nothing than the unit.
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: nil, input: true, lookup: { _ in nil }) == nil)
        #expect(AudioDeviceIdentity.stable(reported: aggregate, requested: aggregate, input: true, lookup: { _ in nil }) == nil)
        #expect(AudioDeviceIdentity.stable(reported: nil, requested: aggregate, input: true, lookup: Self.lookup) == nil)
    }

    @Test func realDevicesStayAsReported() {
        // Without a connected input, the engine reports nothing: the requested device.
        #expect(AudioDeviceIdentity.stable(reported: nil, requested: Self.mic, input: true, lookup: Self.lookup) == Self.mic)
        #expect(AudioDeviceIdentity.stable(reported: nil, requested: nil, input: true, lookup: Self.lookup) == nil)
        // Explicitly selected device directly at the audio unit.
        #expect(AudioDeviceIdentity.stable(reported: Self.usb, requested: Self.usb, input: true, lookup: Self.lookup) == Self.usb)
        #expect(AudioDeviceIdentity.stable(reported: Self.usb, requested: Self.mic, input: true, lookup: Self.lookup) == Self.usb)
        // Shared audio unit is currently showing to a pure output device: the requested one for the input.
        #expect(AudioDeviceIdentity.stable(reported: Self.speaker, requested: Self.mic, input: true, lookup: Self.lookup) == Self.mic)
    }

    /// The device list does not include the engine aggregate (it would otherwise appear in the device
    /// selection). Query the actual device list – only with TW_REALTIME_TESTS=1: Parallel to the audio tests
    /// that the engines run and shut down, the test process would otherwise crash (round 9, signal 11,
    /// parallel only).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TW_REALTIME_TESTS"] != nil))
    func deviceListHidesProcessAggregates() {
        #expect(AudioDevices.all().allSatisfy { !AudioDeviceIdentity.isProcessAggregate($0) })
    }

    /// On the actual device (only with TW_REALTIME_TESTS=1): Even access to `inputNode` establishes the
    /// aggregate on separate standard devices—without startup, without microphone. It must disappear from the
    /// list and resolve onto actual devices.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TW_REALTIME_TESTS"] != nil))
    func engineAggregateOnThisMac() {
        OfflineRenderer.lock.lock()
        let engine = AVAudioEngine()
        _ = engine.inputNode
        OfflineRenderer.lock.unlock()
        defer { withExtendedLifetime(engine) {} }
        let ids: [AudioDeviceID] = AudioDevices.arrayProperty(AudioObjectID(kAudioObjectSystemObject),
                                                              selector: kAudioHardwarePropertyDevices)
        let aggregates = ids.compactMap { AudioDevices.describe($0, defaultInput: nil, defaultOutput: nil) }
            .filter { AudioDeviceIdentity.isProcessAggregate($0) }
        #expect(AudioDevices.all().allSatisfy { !AudioDeviceIdentity.isProcessAggregate($0) })
        for aggregate in aggregates {
            let input = AudioDeviceIdentity.stable(reported: aggregate, requested: AudioDevices.defaultInput(), input: true,
                                                   lookup: { AudioDevices.device(uid: $0) })
            let output = AudioDeviceIdentity.stable(reported: aggregate, requested: AudioDevices.defaultOutput(), input: false,
                                                    lookup: { AudioDevices.device(uid: $0) })
            print("AGGREGATE: \(aggregate.uid) private=\(aggregate.aggregate?.isPrivate == true) → input \(input?.uid ?? "–"), output \(output?.uid ?? "–")")
            #expect(aggregate.aggregate?.isPrivate == true)
            #expect(input?.uid == AudioDevices.defaultInput()?.uid)
            #expect(output?.uid == AudioDevices.defaultOutput()?.uid)
        }
        if aggregates.isEmpty { print("AGGREGATE: none (default input and output on the same device)") }
    }
}
