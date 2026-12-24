import AVFoundation
import Foundation

/// A note for offline playback (times in seconds).
public struct RenderNote: Sendable, Hashable {
    public var midi: Int
    public var start: Double
    public var duration: Double
    public var velocity: Int

    public init(midi: Int, start: Double, duration: Double, velocity: Int = 90) {
        self.midi = midi
        self.start = start
        self.duration = duration
        self.velocity = velocity
    }
}

/// Sampler's sound source.
public enum PianoInstrument: Sendable, Hashable {
    /// Apple's built-in General MIDI bank (gs_instruments.dls), program 0 = concert piano. Always available,
    /// sounds simple — serves mainly as a second, independent sound color for recognition tests and as an
    /// emergency fallback.
    case systemGeneralMIDI(program: UInt8)
    /// A SoundFont/DLS file (e.g., a sound selected by the user).
    case soundBank(url: URL, program: UInt8, bankMSB: UInt8, bankLSB: UInt8)
    /// The included piano sound "Pianostride Grand" (Salamander Grand Piano, Yamaha C5, CC BY 3.0, SF2 2.01,
    /// see Resources/KeymapGrand-LICENSE.txt).
    ///
    /// Why a separate case instead of `.soundBank(url:)` with a `Bundle.module` URL? The case handles the
    /// fallback: if the file is missing from the bundle (e.g., from a stripped build) or is unusable, the
    /// sampler loads the system DLS instead of the app staying silent. The caller receives the fallback
    /// reason via `InstrumentLoadResult.fallbackReason`.
    case bundledPiano

    public static let systemPiano = PianoInstrument.systemGeneralMIDI(program: 0)

    static let systemBankURL = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    /// The name of the sound included (without the extension) in the SoundEngine resources folder.
    static let bundledPianoName = "PianostrideGrand"

    /// URL of the included SF2 file, if included in the bundle.
    ///
    /// The package copies the `Resources` folder as a whole (`.copy`), so the file is located in the
    /// subfolder "Resources"; without a subfolder, it will only be searched as a fallback (e.g., if an app
    /// target embeds the resources flatly).
    public static var bundledPianoURL: URL? {
        Bundle.module.url(forResource: bundledPianoName, withExtension: "sf2", subdirectory: "Resources")
            ?? Bundle.module.url(forResource: bundledPianoName, withExtension: "sf2")
    }

    /// Loads the instrument into the sampler. Do not call in real-time thread (loads samples into memory).
    @discardableResult
    func load(into sampler: AVAudioUnitSampler) throws -> InstrumentLoadResult {
        // CoreAudio otherwise occasionally crashes when initializing the audio unit in parallel with other
        // engines (see OfflineRenderer.lock).
        OfflineRenderer.lock.lock(); defer { OfflineRenderer.lock.unlock() }
        switch self {
        case .systemGeneralMIDI(let program):
            do {
                try sampler.loadSoundBankInstrument(
                    at: PianoInstrument.systemBankURL, program: program,
                    bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: UInt8(kAUSampler_DefaultBankLSB))
            } catch {
                throw SoundEngineError.instrumentLoadFailed("System sound bank: \(error.localizedDescription)")
            }
            return InstrumentLoadResult(requested: self, loaded: self, fallbackReason: nil)
        case .soundBank(let url, let program, let msb, let lsb):
            // Check beforehand: An SF3 file would crash the sampler process (see SoundBank.swift).
            try SoundBankInspector.validateForSampler(url: url)
            do {
                try sampler.loadSoundBankInstrument(at: url, program: program, bankMSB: msb, bankLSB: lsb)
            } catch {
                throw SoundEngineError.instrumentLoadFailed("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            return InstrumentLoadResult(requested: self, loaded: self, fallbackReason: nil)
        case .bundledPiano:
            do {
                guard let url = PianoInstrument.bundledPianoURL else {
                    throw SoundEngineError.soundBankMissing(PianoInstrument.bundledPianoName + ".sf2")
                }
                let resolved = PianoInstrument.soundBank(
                    url: url, program: 0, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                    bankLSB: UInt8(kAUSampler_DefaultBankLSB))
                try resolved.load(into: sampler)
                return InstrumentLoadResult(requested: self, loaded: resolved, fallbackReason: nil)
            } catch {
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                let fallback = PianoInstrument.systemPiano
                try fallback.load(into: sampler)
                return InstrumentLoadResult(requested: self, loaded: fallback, fallbackReason: reason)
            }
        }
    }
}

/// Result of the loading: which instrument actually sounds and why, if necessary, not the desired one.
public struct InstrumentLoadResult: Sendable, Hashable {
    public var requested: PianoInstrument
    public var loaded: PianoInstrument
    /// Set if the system DLS was used as a fallback (notice text).
    public var fallbackReason: String?

    public var usedFallback: Bool { fallbackReason != nil }
}

/// Renders notes offline (faster than real-time) into a mono buffer.
///
/// Usage: synthetic test recordings for note recognition, reference audio "This is what the sample sounds
/// like," and export. Runs via AVAudioEngine in manual rendering mode, i.e., without an audio device — also
/// works in `swift test`.
public enum OfflineRenderer {
    /// Multiple AVAudioEngines running in parallel in manual rendering mode occasionally fail with
    /// kAudioUnitErr (measured in parallel tests) — hence serial. `AudioEngine` in offline mode also locks
    /// this (see there) — even during initialization: Simultaneous `prepare()` calls from multiple engines
    /// abort in CoreAudio with `CAVerboseAbort` (measured in parallel tests). This is recursive because
    /// `renderOffline` holds the lock and calls `start()` while doing so.
    static let lock = NSRecursiveLock()

    /// - Parameter tuningCents: global tuning of the sampler in cents (for tuning tests of calibration, e.g.,
    ///   simulate a "out-of-tune keyboard").
    public static func render(notes: [RenderNote], instrument: PianoInstrument = .systemPiano,
                              sampleRate: Double = 48_000, tail: Double = 1.5,
                              tuningCents: Float = 0) throws -> [Float] {
        lock.lock(); defer { lock.unlock() }
        // Disassemble the engine along with all (including auto-released) CoreAudio objects *inside* the
        // lock: Otherwise, the disassembly of an engine occasionally ran in parallel with the `stop()` of the
        // next one, and CoreAudio crashed in the "caulk messenger" (EXC_BAD_ACCESS, parallel tests).
        return try autoreleasepool {
            try renderLocked(notes: notes, instrument: instrument, sampleRate: sampleRate, tail: tail, tuningCents: tuningCents)
        }
    }

    /// Block size 64 frames ⇒ Note timing to ~1.3 ms accurate.
    private static let block: AVAudioFrameCount = 64

    /// A running offline engine with sampler and loaded sound.
    private final class CachedEngine {
        let engine: AVAudioEngine
        let sampler: AVAudioUnitSampler
        init(engine: AVAudioEngine, sampler: AVAudioUnitSampler) {
            self.engine = engine
            self.sampler = sampler
        }
    }

    private struct EngineKey: Hashable {
        var instrument: PianoInstrument
        var sampleRate: Double
    }

    /// Reusable engines according to sound and sampling rate (only under `lock`).
    ///
    /// Why? Previously, each playback built its own AVAudioEngine along with a sampler and then tore it
    /// down. CoreAudio frees up audio units in a time-shifted manner; therefore, `AVAudioEngine.stop()`
    /// crashed (`caulk::concurrent::messenger_impl::wokeUp`, SIGSEGV or SIGABRT “pure virtual”) during
    /// parallel test suites running concurrently—earlier, this occurred in 4 out of 4 parallel runs, even
    /// though the playbacks themselves were serialized. An engine that starts once and never gets torn down
    /// does not know this race; before each playback, `reset()` resets voices and reverb.
    private static var engines: [EngineKey: CachedEngine] = [:]

    private static func cachedEngine(instrument: PianoInstrument, sampleRate: Double) throws -> CachedEngine {
        let key = EngineKey(instrument: instrument, sampleRate: sampleRate)
        if let cached = engines[key] { return cached }
        let engine = AVAudioEngine()
        let sampler = AVAudioUnitSampler()
        engine.attach(sampler)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw SoundEngineError.offlineRenderFailed("Invalid sample rate \(sampleRate) Hz.")
        }
        try engine.tw_connect(sampler, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
        try instrument.load(into: sampler)
        try engine.start()
        let cached = CachedEngine(engine: engine, sampler: sampler)
        engines[key] = cached
        return cached
    }

    private static func renderLocked(notes: [RenderNote], instrument: PianoInstrument, sampleRate: Double, tail: Double,
                                     tuningCents: Float) throws -> [Float] {
        let cached = try cachedEngine(instrument: instrument, sampleRate: sampleRate)
        do {
            return try render(notes: notes, on: cached, sampleRate: sampleRate, tail: tail, tuningCents: tuningCents)
        } catch {
            // Do not reuse an engine in unclear condition.
            engines[EngineKey(instrument: instrument, sampleRate: sampleRate)] = nil
            throw error
        }
    }

    private static func render(notes: [RenderNote], on cached: CachedEngine, sampleRate: Double, tail: Double,
                               tuningCents: Float) throws -> [Float] {
        let engine = cached.engine
        let sampler = cached.sampler
        // Delete the state of the previous playback: ringing voices, echo; time axis back to 0.
        engine.reset()
        sampler.globalTuning = max(-2400, min(2400, tuningCents))
        let block = Self.block

        let end = (notes.map { $0.start + $0.duration }.max() ?? 0) + tail
        let totalFrames = max(0, Int(end * sampleRate))
        var events: [(frame: Int, on: Bool, note: RenderNote)] = []
        for n in notes {
            events.append((Int(n.start * sampleRate), true, n))
            events.append((Int((n.start + n.duration) * sampleRate), false, n))
        }
        // Note-Off before Note-On on the same frame, so that repetitions start over.
        events.sort { $0.frame != $1.frame ? $0.frame < $1.frame : (!$0.on && $1.on) }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: block) else {
            throw SoundEngineError.offlineRenderFailed("Render buffer could not be created.")
        }
        var out = [Float](repeating: 0, count: totalFrames)
        var frame = 0
        var ei = 0
        while frame < totalFrames {
            while ei < events.count && events[ei].frame < frame + Int(block) {
                let e = events[ei]
                let midi = UInt8(max(0, min(127, e.note.midi)))
                if e.on {
                    sampler.startNote(midi, withVelocity: UInt8(max(1, min(127, e.note.velocity))), onChannel: 0)
                } else {
                    sampler.stopNote(midi, onChannel: 0)
                }
                ei += 1
            }
            let n = AVAudioFrameCount(min(Int(block), totalFrames - frame))
            let status = try engine.renderOffline(n, to: buffer)
            guard status == .success else { break }
            if let l = buffer.floatChannelData?[0], let r = buffer.floatChannelData?[1] {
                for i in 0..<Int(buffer.frameLength) where frame + i < totalFrames {
                    out[frame + i] = 0.5 * (l[i] + r[i])
                }
            }
            frame += Int(n)
        }
        return out
    }
}
