import AVFoundation
import Foundation
import Testing
@testable import SoundEngine

/// Real-time testing on the audio device of this Mac (only with TW_REALTIME_TESTS=1, plays very quiet tones):
/// Does the sampler continue to play like a piano after starting, restarting, and changing the graph instead
/// of its sine standard tone? (Earlier versions: "Preview still beeps.")
@Suite("Sound in real time", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TW_REALTIME_TESTS"] != nil))
struct RealtimeSoundTests {
    /// Captures the output of the main mixer while `midi` is playing.
    ///
    /// If `playNote` rebuilds the graph for a device that changed in the meantime (Bluetooth headphones
    /// return to the music profile after listening, see `AudioEngine.start`), the tap is installed again in
    /// the new format; only what arrived in the last format is evaluated (at its rate).
    func capture(_ e: AudioEngine, midi: Int = 60, seconds: Double = 0.6) async throws -> (samples: [Float], rate: Double) {
        let box = SampleBox()
        func tap() -> (AVAudioMixerNode, AVAudioFormat) {
            let mixer = e.engine.mainMixerNode
            let format = mixer.outputFormat(forBus: 0)
            mixer.installTap(onBus: 0, bufferSize: 2048, format: format) { buf, _ in
                guard let d = buf.floatChannelData else { return }
                box.append(Array(UnsafeBufferPointer(start: d[0], count: Int(buf.frameLength))), rate: buf.format.sampleRate)
            }
            return (mixer, format)
        }
        var (mixer, format) = tap()
        defer { mixer.removeTap(onBus: 0) }
        try await Task.sleep(for: .milliseconds(100))
        e.playNote(midi: midi, velocity: 100, duration: 0.5)
        if e.engine.mainMixerNode !== mixer || e.engine.mainMixerNode.outputFormat(forBus: 0) != format {
            mixer.removeTap(onBus: 0)
            (mixer, format) = tap()
        }
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
        return (box.samples, box.rate)
    }

    /// Waits for up to `seconds` until `condition` is true.
    func eventually(seconds: Double, _ condition: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    func rms(_ x: [Float]) -> Double {
        x.isEmpty ? 0 : (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count)).squareRoot()
    }

    func overtoneShare(_ x: [Float], f0: Double, sr: Double) -> Double {
        func power(_ f: Double) -> Double {
            let w = 2 * Double.pi * f / sr, c = 2 * cos(w)
            var s1 = 0.0, s2 = 0.0
            for v in x { let s0 = Double(v) + c * s1 - s2; s2 = s1; s1 = s0 }
            return s1 * s1 + s2 * s2 - c * s1 * s2
        }
        let fundamental = power(f0)
        let overtones = (2...8).map { power(f0 * Double($0)) }.reduce(0, +)
        return overtones / max(1e-12, fundamental + overtones)
    }

    @Test func pianoSurvivesRestartAndRebuild() async throws {
        let e = AudioEngine(mode: .realtime)
        e.masterVolume = 0.03
        try e.start()
        print("ECHTZEIT Instrument:", e.instrumentResult.map { "\($0.loaded)" } ?? "–", e.instrumentResult?.fallbackReason ?? "")
        var shares: [(String, Double)] = []
        func measure(_ label: String) async throws {
            let c = try await capture(e)
            let s = overtoneShare(c.samples, f0: 261.63, sr: c.rate)
            shares.append((label, s))
            print(String(format: "REALTIME %@: overtone share %.3f (%d Samples)", label, s, c.samples.count))
        }
        try await measure("after start")
        e.engine.stop()
        try e.start()
        try await measure("after stop/start")
        try e.rebuildGraph(sampleRate: e.sampleRate)
        try await measure("after graph rebuild")
        e.engine.stop()
        e.engine.reset()
        try e.start()
        try await measure("after reset()")
        e.stop()
        for (label, s) in shares { #expect(s > 0.05, "\(label): sounds like a sine (\(s))") }
    }

    /// Earlier versions: "The microphone is on the entire time as long as the app is open." Playback alone
    /// should not turn on the microphone, and after `stopInput` it must be turned off again, even though the
    /// engine for keyboard sounds continues running. Tested via CoreAudio (`isRunningSomewhere`, the orange
    /// dot).
    ///
    /// Without microphone permission for this process, only the first half is checked (no dialog:
    /// `MicrophonePermission.current` only queries). If another program keeps the microphone open, nothing
    /// can be concluded – then there is only a notice.
    @Test func microphoneClosesAfterListening() async throws {
        guard let mic = AudioDevices.defaultDeviceID(input: true) else {
            print("MICROPHONE: no input device – nothing to check"); return
        }
        guard AudioDevices.isRunningSomewhere(mic) == false else {
            print("MICROPHONE: already in use by another program – check not possible"); return
        }
        let e = AudioEngine(mode: .realtime)
        e.masterVolume = 0.03
        try e.start()
        let first = try await capture(e)
        let before = overtoneShare(first.samples, f0: 261.63, sr: first.rate)
        #expect(AudioDevices.isRunningSomewhere(mic) == false, "Playback alone opens the microphone")
        guard MicrophonePermission.current == .authorized else {
            print("MICROPHONE: no permission for this process (\(MicrophonePermission.current.rawValue)) – only playback checked")
            e.stop(); return
        }
        for round in 1...2 {
            try e.startInput()
            try await Task.sleep(for: .milliseconds(400))
            // Up to 1.5 seconds of patience: When the microphone is turned on, a Bluetooth headset switches
            // to the telephony profile, and the system briefly pauses the engine once or twice (measured,
            // round 12).
            let opened = try await eventually(seconds: 1.5) { AudioDevices.isRunningSomewhere(mic) == true }
            #expect(opened, "Round \(round): listening doesn't open the microphone")
            e.stopInput()
            #expect(e.isRunning, "Round \(round): playback doesn't continue after listening")
            e.playNote(midi: 64, velocity: 40, duration: 0.2)
            try await Task.sleep(for: .milliseconds(600))
            #expect(AudioDevices.isRunningSomewhere(mic) == false, "Round \(round): microphone stays open after listening")
        }
        // On the replaced engine, the piano sound continues (no sine wave, earlier versions) – even in
        // the first second after `stopInput`. Measured (round 12, Bluetooth headphones as input and output):
        // During this time, the headphones switch back from the telephony profile (16 kHz) to the music
        // profile (44.1 kHz), and the system stops the engine to do so. Previously, the sound would then
        // resume on the old graph; the conversion during the switching notification would load the sound bank
        // only after restarting (sine wave) or would cut off the sound (overtone component 0.00–0.04 instead
        // of 0.37). Now, `start()` converts appropriately beforehand and loads the sound bank before
        // starting; the notification afterward no longer changes anything.
        let c = try await capture(e)
        let share = overtoneShare(c.samples, f0: 261.63, sr: c.rate)
        let level = rms(c.samples)
        #expect(level > rms(first.samples) * 0.1, "After listening the sound is swallowed (level \(level))")
        #expect(share > before * 0.5, "After listening the sampler sounds like a sine (\(share) instead of \(before))")
        e.stop()
        print(String(format: "MICROPHONE: open while listening, closed again afterwards (2 rounds); overtone share before %.3f, after %.3f (level %.4f/%.4f, %.0f Hz)",
                     before, share, rms(first.samples), level, c.rate))
    }
}

final class SampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: [Float] = []
    private var sampleRate: Double = 0
    /// If the rate changes during the recording (rebuild for another device), only the new part counts.
    func append(_ x: [Float], rate: Double) {
        lock.lock(); defer { lock.unlock() }
        if rate != sampleRate { data = []; sampleRate = rate }
        data += x
    }
    var samples: [Float] { lock.lock(); defer { lock.unlock() }; return data }
    var rate: Double { lock.lock(); defer { lock.unlock() }; return sampleRate }
}
