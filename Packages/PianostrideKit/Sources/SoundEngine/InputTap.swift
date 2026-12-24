import AudioToolbox
import AVFoundation
import Foundation

/// A block of incoming audio (mono) with timestamps.
public struct InputBlock: Sendable {
    /// Mono samples (Float32, −1 … 1; oversampling can produce > 1).
    public var samples: [Float]
    /// Device sampling rate (not converted).
    public var sampleRate: Double
    /// Device sample time of the first sample (to detect gaps).
    public var sampleTime: Double
    /// Host time in seconds (`HostClock`) of the first sample, as reported by the device.
    public var hostTime: Double
    /// Whether `hostTime` is a real device host time (otherwise `sampleTime / sampleRate`).
    public var hostTimeValid: Bool
    /// Device input latency in seconds (converter + safety distance).
    public var inputLatency: Double
    /// Maximum amount over *all* channels before mixing (for the overcharge display: an overcharged channel
    /// should not be masked by averaging with a quiet one).
    public var peak: Float

    public init(samples: [Float], sampleRate: Double, sampleTime: Double, hostTime: Double,
                hostTimeValid: Bool, inputLatency: Double = 0, peak: Float? = nil) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.sampleTime = sampleTime
        self.hostTime = hostTime
        self.hostTimeValid = hostTimeValid
        self.inputLatency = inputLatency
        self.peak = peak ?? samples.reduce(0) { Swift.max($0, abs($1)) }
    }

    public var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }

    /// Host time at which the first sample actually arrived at the microphone (input latency subtracted). The
    /// playback protocol times (`PlayedEvent.hostTime`) also lie on this axis.
    public var captureHostTime: Double { hostTimeValid ? hostTime - inputLatency : hostTime }
}

/// Distribute microphone/cable audio to consumers (detection, recording, level, calibration).
///
/// Why `AVAudioSinkNode` instead of `installTap(onBus:)`? A tap delivers blocks of at least 100 ms
/// (documented range 100–400 ms) – that alone would already be as much latency as the entire audio detection.
/// The sink node gets every IO cycle (e.g., 256 frames ≈ 5 ms).
///
/// Why use ring buffers + background queue instead of delivering directly from the render thread? In the
/// real-time thread, neither memory can be allocated nor blocked; consumers do both (Core ML, file writing).
/// The render thread only copies to pre-allocated memory; a timer on `queue` fetches every `deliveryInterval`
/// seconds, aggregates continuous cycles into a block, and calls the consumers—never on the main thread.
public final class InputTap: @unchecked Sendable {
    public enum ChannelSelection: Sendable, Hashable {
        /// Average of all channels (standard: built-in microphone, stereo microphones).
        case mix
        /// Only one channel (0-based), e.g. cable at input 1 of a USB interface, while input 2 is open - this
        /// would add noise and cost 6 dB level.
        case channel(Int)
    }

    public typealias Consumer = @Sendable (InputBlock) -> Void

    public struct Token: Hashable, Sendable {
        let id: Int
    }

    struct Chunk {
        var start: Int
        var frames: Int
        var sampleTime: Double
        var hostTicks: UInt64
        var hostValid: Bool
        var peak: Float
    }

    static let ringCapacity = 1 << 19 // // ≈ 10.9 s at 48 kHz
    static let chunkCapacity = 4_096

    /// Serial queue, on which all consumers are called.
    public let queue = DispatchQueue(label: "de.tastenweg.input", qos: .userInteractive)
    private let queueKey = DispatchSpecificKey<UInt8>()
    /// Pickup interval in seconds (compromise between latency and wake-up frequency).
    public var deliveryInterval: Double = 0.005

    private let lock = UnfairLock()
    private let ring: UnsafeMutablePointer<Float>
    private let chunks: UnsafeMutablePointer<Chunk>
    // Absolute meter; index in ring = meter % capacity. Read/write only under `lock`.
    private var writeCount = 0
    private var readCount = 0
    private var chunkWrite = 0
    private var chunkRead = 0
    private var overflows = 0
    private var selection: ChannelSelection = .mix
    private var rate: Double = 48_000
    private var latency: Double = 0

    private let consumerLock = NSLock()
    private var consumers: [Int: Consumer] = [:]
    private var nextToken = 1
    private var timer: DispatchSourceTimer?

    public init() {
        ring = .allocate(capacity: InputTap.ringCapacity)
        ring.initialize(repeating: 0, count: InputTap.ringCapacity)
        chunks = .allocate(capacity: InputTap.chunkCapacity)
        chunks.initialize(repeating: Chunk(start: 0, frames: 0, sampleTime: 0, hostTicks: 0, hostValid: false, peak: 0),
                          count: InputTap.chunkCapacity)
        queue.setSpecific(key: queueKey, value: 1)
    }

    /// Executes `body` on `queue` – directly when we are already there (e.g., a consumer calls `flush()` or
    /// `Recorder.stop()` from its callback); `queue.sync` would then deadlock.
    private func onQueue(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil { body() } else { queue.sync(execute: body) }
    }

    deinit {
        timer?.cancel()
        ring.deallocate()
        chunks.deallocate()
    }

    // MARK: Consumers

    @discardableResult
    public func addConsumer(_ consumer: @escaping Consumer) -> Token {
        consumerLock.lock(); defer { consumerLock.unlock() }
        let id = nextToken
        nextToken += 1
        consumers[id] = consumer
        return Token(id: id)
    }

    public func removeConsumer(_ token: Token) {
        consumerLock.lock(); defer { consumerLock.unlock() }
        consumers[token.id] = nil
    }

    /// Registered consumers (e.g. recognition, recording, calibration) – also while the input is stopped.
    public var consumerCount: Int {
        consumerLock.lock(); defer { consumerLock.unlock() }
        return consumers.count
    }

    public var channelSelection: ChannelSelection {
        get { lock.withLock { selection } }
        set { lock.withLock { selection = newValue } }
    }

    /// Sampling rate of the currently connected input.
    public var sampleRate: Double { lock.withLock { rate } }

    /// Number of cycles that were discarded because the consumers were too slow.
    public var overflowCount: Int { lock.withLock { overflows } }

    /// Feed a pre-built block directly (e.g., Diagnosis: File instead of microphone, tests).
    public func inject(_ block: InputBlock) {
        queue.async { [weak self] in self?.deliver(block) }
    }

    // MARK: Control (from the AudioEngine)

    func configure(sampleRate newRate: Double, inputLatency: Double) {
        lock.withLock {
            rate = newRate > 0 ? newRate : 48_000
            latency = max(0, inputLatency)
        }
    }

    func startDelivery() {
        onQueue {
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            let interval = max(0.001, deliveryInterval)
            t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.drain() }
            t.resume()
            timer = t
        }
    }

    func stopDelivery() {
        onQueue {
            timer?.cancel()
            timer = nil
            drain()
        }
    }

    /// Retrieve everything available immediately (synchronously; do not call from the main thread in loops).
    public func flush() {
        onQueue { drain() }
    }

    // MARK: Render-Thread

    /// Reception block for `AVAudioSinkNode` (Real-time thread: no allocation, no waiting except `lock`).
    func receive(_ ts: UnsafePointer<AudioTimeStamp>, _ frames: AVAudioFrameCount,
                 _ abl: UnsafePointer<AudioBufferList>) -> OSStatus {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
        let t = ts.pointee
        ingest(list, frames: Int(frames), sampleTime: t.mSampleTime, hostTicks: t.mHostTime,
               hostValid: t.mFlags.contains(.hostTimeValid))
        return noErr
    }

    func ingest(_ list: UnsafeMutableAudioBufferListPointer, frames: Int, sampleTime: Double,
                hostTicks: UInt64, hostValid: Bool) {
        guard frames > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard frames <= InputTap.ringCapacity - (writeCount - readCount),
              chunkWrite - chunkRead < InputTap.chunkCapacity else {
            overflows += 1
            return
        }
        // Gather channels: unbundled (one buffer per channel) or bundled.
        var totalChannels = 0
        for b in list { totalChannels += max(1, Int(b.mNumberChannels)) }
        guard totalChannels > 0 else { return }
        var wanted: Int? = nil
        if case .channel(let c) = selection { wanted = min(max(0, c), totalChannels - 1) }
        let mixCount = wanted == nil ? Float(totalChannels) : 1
        let start = writeCount
        var peak: Float = 0
        for i in 0..<frames { ring[(start + i) & (InputTap.ringCapacity - 1)] = 0 }
        var channelIndex = 0
        for b in list {
            let ch = max(1, Int(b.mNumberChannels))
            guard let raw = b.mData else { channelIndex += ch; continue }
            let data = raw.assumingMemoryBound(to: Float.self)
            let available = Int(b.mDataByteSize) / MemoryLayout<Float>.size / ch
            let n = min(frames, available)
            for c in 0..<ch {
                let use = wanted == nil || wanted == channelIndex
                for i in 0..<n {
                    let v = data[i * ch + c]
                    let a = abs(v)
                    if a > peak { peak = a }
                    if use { ring[(start + i) & (InputTap.ringCapacity - 1)] += v }
                }
                channelIndex += 1
            }
        }
        if mixCount > 1 {
            let scale = 1 / mixCount
            for i in 0..<frames { ring[(start + i) & (InputTap.ringCapacity - 1)] *= scale }
        }
        chunks[chunkWrite % InputTap.chunkCapacity] = Chunk(start: start, frames: frames, sampleTime: sampleTime,
                                                            hostTicks: hostTicks, hostValid: hostValid, peak: peak)
        chunkWrite += 1
        writeCount += frames
    }

    // MARK: Pick up (on `queue`)

    private func drain() {
        lock.lock()
        let cFrom = chunkRead, cTo = chunkWrite
        let sampleRateNow = rate
        let latencyNow = latency
        lock.unlock()
        guard cTo > cFrom else { return }
        // Individual producer/individual consumer: The [readCount, writeCount) area remains stable until we
        // shift `readCount` further – therefore it may be copied outside the lock.
        var blocks: [InputBlock] = []
        var current: InputBlock?
        var expectedNext = -1.0
        var lastEnd = 0
        for k in cFrom..<cTo {
            let c = chunks[k % InputTap.chunkCapacity]
            var samples = [Float](repeating: 0, count: c.frames)
            for i in 0..<c.frames { samples[i] = ring[(c.start + i) & (InputTap.ringCapacity - 1)] }
            lastEnd = c.start + c.frames
            let host = c.hostValid ? HostClock.seconds(fromTicks: c.hostTicks) : c.sampleTime / sampleRateNow
            if var cur = current, abs(c.sampleTime - expectedNext) < 0.5, cur.hostTimeValid == c.hostValid {
                cur.samples += samples
                cur.peak = max(cur.peak, c.peak)
                current = cur
            } else {
                if let cur = current { blocks.append(cur) }
                current = InputBlock(samples: samples, sampleRate: sampleRateNow, sampleTime: c.sampleTime,
                                     hostTime: host, hostTimeValid: c.hostValid, inputLatency: latencyNow, peak: c.peak)
            }
            expectedNext = c.sampleTime + Double(c.frames)
        }
        if let cur = current { blocks.append(cur) }
        lock.lock()
        chunkRead = cTo
        readCount = lastEnd
        lock.unlock()
        for b in blocks { deliver(b) }
    }

    private func deliver(_ block: InputBlock) {
        consumerLock.lock()
        let list = Array(consumers.values)
        consumerLock.unlock()
        for c in list { c(block) }
    }
}
