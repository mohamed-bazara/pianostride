#!/usr/bin/env swift
// Shows whether the standard microphone is currently on and which programs are keeping it on.
//
// Usage: swift tools/mic-status.swift
//
// Why? Earlier versions: “The microphone is on the whole time as long as the app is running.” This allows you
// to verify that Pianostride keeps the microphone open only during lessons, playing, calibration, diagnosis,
// workshop recording, and the listening panel: open the app, leave a lesson, and call the script. Only one
// CoreAudio query (`kAudioDevicePropertyDeviceIsRunningSomewhere`): It doesn’t open anything and doesn’t
// require microphone permissions.
import CoreAudio
import Foundation

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

func scalar<T: FixedWidthInteger>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ zero: T) -> T? {
    var addr = address(selector)
    guard AudioObjectHasProperty(id, &addr) else { return nil }
    var value = zero
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0.baseAddress!) }
    return status == noErr ? value : nil
}

func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var addr = address(selector)
    guard AudioObjectHasProperty(id, &addr) else { return nil }
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
    return v.takeRetainedValue() as String
}

func objects(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var addr = address(selector)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

let system = AudioObjectID(kAudioObjectSystemObject)
guard let mic = scalar(system, kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0)), mic != kAudioObjectUnknown else {
    print("No default input device found.")
    exit(0)
}
let name = string(mic, kAudioObjectPropertyName) ?? "Device \(mic)"
let running = scalar(mic, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)).map { $0 != 0 }
switch running {
case true?: print("Microphone “\(name)”: OPEN (macOS shows the orange dot)")
case false?: print("Microphone “\(name)”: closed")
case nil: print("Microphone “\(name)”: state unknown (the device doesn't report it)")
}

// Which programs keep the port open (CoreAudio process objects, starting with macOS 14.2).
if #available(macOS 14.2, *) {
    var users: [String] = []
    for process in objects(system, kAudioHardwarePropertyProcessObjectList) {
        guard scalar(process, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0 != 0 else { continue }
        let pid = scalar(process, kAudioProcessPropertyPID, pid_t(0)) ?? 0
        let bundle = string(process, kAudioProcessPropertyBundleID) ?? ""
        users.append(bundle.isEmpty ? "PID \(pid)" : "\(bundle) (PID \(pid))")
    }
    if !users.isEmpty { print("Input open by: " + users.joined(separator: ", ")) }
    // The bundle ID still has the old name of the app.
    let pianostride = users.contains { $0.contains("de.tastenweg.app") }
    print(pianostride ? "→ Pianostride is holding the microphone open." : "→ Pianostride isn't holding the microphone open.")
}
