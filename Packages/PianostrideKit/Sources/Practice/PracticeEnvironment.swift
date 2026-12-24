import Foundation
import Recognition
import SoundEngine

// Dependencies of an exercise session as protocols.
//
// Why protocols instead of direct `AudioEngine`/`LiveListener`? A session connects clock, playback, and
// recognition; with the real classes, it could only be tested with an audio device, microphone, and real-time
// hardware (simulated host time). Through these four narrow interfaces, wait, tempo, and loop logic runs in
// tests completely without hardware and faster than real-time (simulated host time). The adapters below are
// intentionally thin: they only translate; no logic is embedded in them.

// MARK: - Uhr

/// Host time in seconds - same as `PlayedEvent.hostTime` and `NoteEvent.time`.
public protocol PracticeClock: AnyObject {
    func now() -> Double
}

/// Real host time (`HostClock`, mach_absolute_time).
public final class HostPracticeClock: PracticeClock {
    public init() {}
    public func now() -> Double { HostClock.now() }
}

// MARK: - Playback

/// Playback for the session: count-in, metronome, the other hand, listening.
public protocol PracticeAudioOutput: AnyObject {
    /// Starts a playback (replaces a running one). Event times are seconds in the piece at the original
    /// tempo; `position` should sound at host time `hostTime`, events before it (count-in with times <
    /// `position`) in the lead-in. Returns the identifier of the playback (= `PlayedEvent.playbackID`), so
    /// that late events of a replaced playback can be recognized.
    @discardableResult
    func play(_ events: [SequencedEvent], tempoFactor: Double, from position: Double, at hostTime: Double) -> Int
    func stop()
    func setTempoFactor(_ factor: Double)
    /// Audible position in the piece (seconds, original tempo); nil without playback.
    var currentPosition: Double? { get }
    /// Actual events triggered since the last call with host time (self-clocking mask, exact timeline of the
    /// count-in).
    func takePlayedEvents() -> [PlayedEvent]
}

/// Adapter on `AudioEngine` (or its `Sequencer`).
///
/// The sequencer does not know an absolute start time, only a real-time pre-play; the adapter converts the
/// desired host time into this pre-play. The deviation due to buffering and output latency is compensated for
/// during the session by the actual events played.
///
/// Note: `takeNewPlayedEvents` is a shared reader pointer of the sequencer. As long as a session is running,
/// no other part of the app may use it (otherwise the self-sound mask events will be missing); the entire
/// protocol (`playedLog`) remains unaffected.
public final class EnginePracticeOutput: PracticeAudioOutput {
    public let engine: AudioEngine
    private let clock: PracticeClock
    private var handle: PlaybackHandle?

    public init(engine: AudioEngine = .shared, clock: PracticeClock = HostPracticeClock()) {
        self.engine = engine
        self.clock = clock
    }

    @discardableResult
    public func play(_ events: [SequencedEvent], tempoFactor: Double, from position: Double, at hostTime: Double) -> Int {
        let delay = hostTime.isFinite ? max(0, hostTime - clock.now()) : 0
        let h = engine.play(events, tempoFactor: tempoFactor, startDelay: delay, from: position)
        handle = h
        return h.id
    }

    public func stop() {
        handle?.stop()
        handle = nil
    }

    public func setTempoFactor(_ factor: Double) { handle?.setTempoFactor(factor) }

    public var currentPosition: Double? { handle?.position }

    public func takePlayedEvents() -> [PlayedEvent] { engine.sequencer.takeNewPlayedEvents() }
}

// MARK: - Input

/// Source of recognition events (note on/off, pressed keys).
public protocol PracticeInput: AnyObject {
    /// `handler` can be called on any threads.
    func start(_ handler: @escaping @Sendable (LiveListenerOutput) -> Void)
    func stop()
}

/// Adapter to `LiveListener` via its `outputs()` power.
///
/// Why not `onOutput`? The callback has exactly one slot, which the audio service of the app already uses for
/// levels and “heard” keys. The stream allows any number of subscribers.
public final class LiveListenerPracticeInput: PracticeInput {
    public let listener: LiveListener
    private var task: Task<Void, Never>?

    public init(listener: LiveListener) { self.listener = listener }

    public func start(_ handler: @escaping @Sendable (LiveListenerOutput) -> Void) {
        stop()
        let stream = listener.outputs()
        task = Task.detached(priority: .userInitiated) {
            for await output in stream { handler(output) }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

// MARK: - Measure

/// Regular call of the session (cursor, expired time windows, phase changes).
public protocol PracticeTicker: AnyObject {
    /// Calls `action` every `interval` seconds on the main thread until `stop()`.
    func start(interval: TimeInterval, _ action: @escaping @MainActor () -> Void)
    func stop()
}

/// `Timer` in the main runloop (mode `.common`, so that the cursor continues to scroll).
///
/// Discarded: `CADisplayLink` – bound to a window on macOS; the session should run without UI. 30 Hz is
/// sufficient: It is evaluated based on timestamps, not the call time.
public final class TimerTicker: PracticeTicker {
    private var timer: Timer?

    public init() {}

    public func start(interval: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        stop()
        let t = Timer(timeInterval: max(0.005, interval), repeats: true) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    deinit { timer?.invalidate() }
}

/// Measure without timer: The session is only continued via `PracticeSession.tick()` (tests, offline
/// evaluation).
public final class ManualTicker: PracticeTicker {
    public private(set) var isRunning = false
    public init() {}
    public func start(interval: TimeInterval, _ action: @escaping @MainActor () -> Void) { isRunning = true }
    public func stop() { isRunning = false }
}

// MARK: - Inbox

/// Thread-safe handover of recognition events to the main actor.
///
/// Why pick up in time instead of `DispatchQueue.main.async` per event? (1) Order: For each measure, the
/// session *first* retrieves the played events (self-sound mask), *then* the recognition – otherwise, the
/// app's tone could be counted as an error before its mask is known. (2) One MainActor jump per frame instead
/// of per event. (3) Tests determine the flow completely.
final class OutputInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LiveListenerOutput] = []
    /// Protection against unlimited growth, if not collected for a long time (the oldest ones fall off).
    private let capacity = 4_096

    func append(_ output: LiveListenerOutput) {
        lock.lock()
        items.append(output)
        if items.count > capacity { items.removeFirst(items.count - capacity) }
        lock.unlock()
    }

    func drain() -> [LiveListenerOutput] {
        lock.lock()
        defer { lock.unlock() }
        let out = items
        items.removeAll(keepingCapacity: true)
        return out
    }
}
