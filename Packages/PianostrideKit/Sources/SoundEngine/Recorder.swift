import AVFoundation
import Foundation

/// Records incoming audio (mono) into a file.
///
/// Why not an `AVAudioRecorder`? It turns on the microphone a second time through the engine: its own
/// timeline, its own device selection, and on macOS it occasionally records with stuttering when the buffer
/// size is changed. The recorder, instead, hangs as a consumer on `InputTap` and sees exactly the same
/// samples as the detection (important for the workshop: “Recording → Notes” should produce exactly the same
/// result as live).
public final class Recorder: @unchecked Sendable {
    public enum FileFormat: String, Sendable, CaseIterable {
        /// AAC in MPEG-4 (small; sample rates up to 48 kHz).
        case m4a
        /// Core Audio Format, 32-bit float uncompressed (lossless, any sample rate).
        case caf

        public var fileExtension: String { rawValue }
    }

    /// Finished recording.
    public struct Recording: Sendable, Hashable {
        public var url: URL
        public var format: FileFormat
        public var sampleRate: Double
        public var duration: Double
        /// Host time (`captureHostTime`) of the first recorded sample; nil without a block.
        public var startHostTime: Double?
        /// Note if the recording ended early (e.g., changed the device's sampling rate).
        public var interruption: String?
    }

    private let lock = NSLock()
    private var file: AVAudioFile?
    private var buffer: AVAudioPCMBuffer?
    private var url: URL?
    private var format: FileFormat = .m4a
    private var rate: Double = 0
    private var frames = 0
    private var startHost: Double?
    private var interruption: String?
    private var token: InputTap.Token?
    private weak var tap: InputTap?

    public init() {}

    public var isRecording: Bool { lock.withLock { file != nil } }

    /// Duration recorded so far in seconds.
    public var duration: Double { lock.withLock { rate > 0 ? Double(frames) / rate : 0 } }

    /// A recording begins. Blocks then come in via `append` (or automatically via `attach`).
    public func start(url: URL, format: FileFormat = .m4a, sampleRate: Double) throws {
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000 else {
            throw SoundEngineError.unsupportedSampleRate(sampleRate)
        }
        if format == .m4a && sampleRate > 48_000 { throw SoundEngineError.unsupportedSampleRate(sampleRate) }
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1]
        switch format {
        case .m4a:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = 128_000
        case .caf:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = true
            settings[AVLinearPCMIsNonInterleaved] = false
            settings[AVLinearPCMIsBigEndianKey] = false
        }
        lock.lock(); defer { lock.unlock() }
        guard file == nil else { throw SoundEngineError.recorderFailed("A recording is already running.") }
        do {
            try? FileManager.default.removeItem(at: url)
            let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 8_192) else {
                throw SoundEngineError.recorderFailed("Recording buffer could not be created.")
            }
            file = f
            buffer = b
        } catch let e as SoundEngineError {
            throw e
        } catch {
            throw SoundEngineError.recorderFailed("File “\(url.lastPathComponent)” can't be written: \(error.localizedDescription)")
        }
        self.url = url
        self.format = format
        rate = sampleRate
        frames = 0
        startHost = nil
        interruption = nil
    }

    /// Starts a recording from the engine's input (input must be running: `startInput()`).
    public func start(from engine: AudioEngine, url: URL, format: FileFormat = .m4a) throws {
        let rate = engine.input.sampleRate
        try start(url: url, format: format, sampleRate: rate)
        attach(to: engine.input)
    }

    /// Hang the recorder on an input as a consumer.
    public func attach(to input: InputTap) {
        let t = input.addConsumer { [weak self] block in self?.append(block) }
        lock.withLock {
            token = t
            tap = input
        }
    }

    public func append(_ block: InputBlock) {
        lock.lock()
        if file != nil && startHost == nil { startHost = block.captureHostTime }
        let matches = block.sampleRate == rate
        lock.unlock()
        guard matches else {
            lock.withLock {
                if file != nil && interruption == nil {
                    interruption = "The sample rate of the input has changed (\(Int(block.sampleRate)) Hz); the recording was stopped at this point."
                }
            }
            return
        }
        append(block.samples)
    }

    /// Attach mono samples (sample rate as with `start`).
    public func append(_ samples: [Float]) {
        lock.lock(); defer { lock.unlock() }
        guard let file, let buffer, interruption == nil, !samples.isEmpty,
              let dst = buffer.floatChannelData?[0] else { return }
        var offset = 0
        let capacity = Int(buffer.frameCapacity)
        while offset < samples.count {
            let n = min(capacity, samples.count - offset)
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { dst.update(from: base + offset, count: n) }
            }
            buffer.frameLength = AVAudioFrameCount(n)
            do {
                try file.write(from: buffer)
            } catch {
                interruption = "Writing failed: \(error.localizedDescription)"
                return
            }
            frames += n
            offset += n
        }
    }

    /// End the recording and close the file.
    @discardableResult
    public func stop() -> Recording? {
        lock.lock()
        let t = token
        let input = tap
        token = nil
        tap = nil
        lock.unlock()
        if let t, let input {
            input.flush()
            input.removeConsumer(t)
        }
        lock.lock(); defer { lock.unlock() }
        guard let f = file, let url else { return nil }
        f.close()
        file = nil
        buffer = nil
        return Recording(url: url, format: format, sampleRate: rate, duration: rate > 0 ? Double(frames) / rate : 0,
                         startHostTime: startHost, interruption: interruption)
    }
}

extension NSLock {
    @inline(__always) func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
