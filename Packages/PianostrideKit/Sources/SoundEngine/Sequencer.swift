import AudioToolbox
import AVFoundation
import Foundation

/// Handle to a running playback (`Sequencer.play`).
public final class PlaybackHandle: @unchecked Sendable, Hashable {
    public let id: Int
    private weak var sequencer: Sequencer?

    init(id: Int, sequencer: Sequencer) {
        self.id = id
        self.sequencer = sequencer
    }

    /// Is this playback still running (not finished, not replaced)?
    public var isPlaying: Bool { sequencer?.isPlaying(id) ?? false }
    /// Currently audible position in seconds in the piece (original tempo); nil if ended.
    public var position: Double? { sequencer?.position(of: id) }
    public func stop() { sequencer?.stop(id) }
    public func setTempoFactor(_ factor: Double) { sequencer?.setTempoFactor(factor, for: id) }

    public static func == (l: PlaybackHandle, r: PlaybackHandle) -> Bool { l.id == r.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Sample-accurate sequencer for piano (sampler) and metronome clicks.
///
/// Principle: The sequencer is called *in the render thread* per render cycle (`processCycle`) and triggers
/// all events that fall within that cycle with sample offsets: notes via the sampler's
/// `scheduleMIDIEventBlock` (`AUEventSampleTimeImmediate + Versatz`), clicks via the own click voice
/// (`renderClicks`). For each triggered event, the host time is recorded (`playedLog`).
///
/// Rejected alternatives:
/// - Timer/`DispatchQueue.asyncAfter` + `startNote`: jitters by 5–20 ms and does not know the actual output
///   time.
/// - `AVAudioSequencer`/`AVMusicTrack`: no waiting mode, tempo/loop changes only with reload, no host time
///   per triggered note.
/// - `AVAudioPlayerNode.scheduleBuffer(at:)` for clicks: sample-accurate, but a second, independent
///   scheduling that would need to be rebuilt when changing tempo.
///
/// Why two calls (click node *and* render observer of the sampler)? The mixer pulls its inputs in a
/// connection order (measured): If the sampler renders before the node that schedules the MIDI events, they
/// arrive a whole buffer too late. That's why *every* one of the two `processCycle` calls is made; the first
/// call per cycle does the work, the second recognizes the already processed cycle at the sample time. Thus
/// the order doesn't matter.
///
/// Thread safety: All shared state is protected by an `os_unfair_lock`. The render thread holds it only for
/// computation and copying (no allocation); memory is allocated and released only on the calling thread.
public final class Sequencer: @unchecked Sendable {
    // MARK: Internal types (trivially copyable, so they may be placed in raw buffers)

    struct PendingOff {
        var midi: UInt8
        var sample: Double
        var playbackID: Int
    }

    struct ImmediateNote {
        var midi: Int
        var velocity: Int
        var duration: Double
    }

    struct ClickVoice {
        var accent: Bool
        var start: Int64
    }

    struct PlaybackState {
        var id = 0
        var active = false
        var started = false
        var factor = 1.0
        var startDelay = 0.0
        var from = 0.0
        var anchorSample = 0.0
        var anchorPosition = 0.0
        var hasLoop = false
        var loopLower = 0.0
        var loopUpper = 0.0
        var loopEntered = false
        var cursor = 0
        var pendingFactor = Double.nan
        var pendingLoopChange = false
        var pendingHasLoop = false
        var pendingLoopLower = 0.0
        var pendingLoopUpper = 0.0
    }

    // MARK: Constants

    static let offCapacity = 512
    static let immediateCapacity = 64
    static let voiceCapacity = 16
    static let logCapacity = 4_096
    static let historyLimit = 20_000
    static let tempoRange: ClosedRange<Double> = 0.1...4.0
    static let minimumLoopLength = 0.05

    // MARK: State (guarded by `lock`)

    private let lock = UnfairLock()
    private(set) var sampleRate: Double
    private var midiBlock: AUScheduleMIDIEventBlock?
    private var fallbackUnit: AudioUnit?
    private var outputLatency: Double = 0

    private var events: UnsafeMutableBufferPointer<SequencedEvent>
    private var eventCount = 0
    private var state = PlaybackState()
    private var stopPending = false
    private var nextID = 1

    private let offs: UnsafeMutablePointer<PendingOff>
    private var offCount = 0
    private let immediates: UnsafeMutablePointer<ImmediateNote>
    private var immediateCount = 0
    private let voices: UnsafeMutablePointer<ClickVoice>
    private var voiceCount = 0
    private let logRing: UnsafeMutablePointer<PlayedEvent>
    private var logWrite = 0
    private var logPending = 0
    private var logDropped = 0
    private let midiBytes: UnsafeMutablePointer<UInt8>

    private var accentClick: UnsafeMutableBufferPointer<Float>
    private var normalClick: UnsafeMutableBufferPointer<Float>

    // Most recently processed render cycle (for idempotency and position queries).
    private var cycleSample = -1.0
    private var cycleFrames = 0
    private var cycleHostSeconds = 0.0
    private var cycleHostValid = false

    // Only on the requesting thread (behind `historyLock`).
    private let historyLock = NSLock()
    private var history: [PlayedEvent] = []
    private var fresh: [PlayedEvent] = []

    init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        events = .allocate(capacity: 1)
        offs = .allocate(capacity: Sequencer.offCapacity)
        immediates = .allocate(capacity: Sequencer.immediateCapacity)
        voices = .allocate(capacity: Sequencer.voiceCapacity)
        logRing = .allocate(capacity: Sequencer.logCapacity)
        midiBytes = .allocate(capacity: 3)
        midiBytes.initialize(repeating: 0, count: 3)
        accentClick = Sequencer.makeClick(accent: true, sampleRate: sampleRate)
        normalClick = Sequencer.makeClick(accent: false, sampleRate: sampleRate)
    }

    deinit {
        events.deallocate()
        offs.deallocate()
        immediates.deallocate()
        voices.deallocate()
        logRing.deallocate()
        midiBytes.deallocate()
        accentClick.deallocate()
        normalClick.deallocate()
    }

    private static func makeClick(accent: Bool, sampleRate: Double) -> UnsafeMutableBufferPointer<Float> {
        let samples = Metronome.clickSamples(accent: accent, sampleRate: sampleRate)
        let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: max(1, samples.count))
        buffer.initialize(repeating: 0)
        for (i, s) in samples.enumerated() { buffer[i] = s }
        return buffer
    }

    // MARK: Configuration (from the AudioEngine, not in the render thread)

    /// Sets the target and timeline. Must be called on every (new) start of the engine because the MIDI block
    /// may change after restarting the render resources.
    func configure(sampleRate newRate: Double, midiBlock block: AUScheduleMIDIEventBlock?,
                   fallbackUnit unit: AudioUnit?, outputLatency latency: Double) {
        let rate = newRate > 0 ? newRate : 48_000
        var newAccent: UnsafeMutableBufferPointer<Float>?
        var newNormal: UnsafeMutableBufferPointer<Float>?
        if rate != sampleRate {
            newAccent = Sequencer.makeClick(accent: true, sampleRate: rate)
            newNormal = Sequencer.makeClick(accent: false, sampleRate: rate)
        }
        var oldAccent: UnsafeMutableBufferPointer<Float>?
        var oldNormal: UnsafeMutableBufferPointer<Float>?
        lock.withLock {
            if let a = newAccent, let n = newNormal {
                oldAccent = accentClick
                oldNormal = normalClick
                accentClick = a
                normalClick = n
                // Convert ongoing playback to the new installment (position remains preserved).
                if state.active && state.started {
                    state.anchorSample = state.anchorSample / sampleRate * rate
                }
                for i in 0..<offCount { offs[i].sample = offs[i].sample / sampleRate * rate }
                voiceCount = 0
                sampleRate = rate
            }
            midiBlock = block
            fallbackUnit = unit
            outputLatency = max(0, latency)
            // After a restart, the sample time can start at 0 again.
            cycleSample = -1
        }
        oldAccent?.deallocate()
        oldNormal?.deallocate()
    }

    // MARK: Public control

    /// It starts a playback and replaces any ongoing playback.
    ///
    /// - Parameters:
    ///   - events: Events with times in the piece (seconds at original tempo), sorted arbitrarily.
    ///   - tempoFactor: 1 = original tempo, 0.5 = half as fast (0.1 … 4).
    ///   - startDelay: Real-time lead-in before position `from` plays (count-in, preparation). Events with
    ///     times between `from − startDelay·tempoFactor` and `from` (e.g., a count-in with negative times)
    ///     play in the lead-in.
    ///   - From: Starting position in the piece.
    ///   - loop: area that is repeated endlessly (end exclusive); `from` outside ⇒ Loop start.
    @discardableResult
    public func play(_ events: [SequencedEvent], tempoFactor: Double = 1, startDelay: Double = 0,
                     from position: Double = 0, loop: ClosedRange<Double>? = nil) -> PlaybackHandle {
        let sorted = events.filter { $0.time.isFinite && Sequencer.isValid($0.kind) }.sorted { $0.time < $1.time }
        let buffer = UnsafeMutableBufferPointer<SequencedEvent>.allocate(capacity: max(1, sorted.count))
        _ = buffer.initialize(from: sorted)
        let factor = Sequencer.clampTempo(tempoFactor)
        let validLoop = Sequencer.validLoop(loop)
        var from = position.isFinite ? position : 0
        if let l = validLoop, !(l.lowerBound..<l.upperBound).contains(from) { from = l.lowerBound }

        var old: UnsafeMutableBufferPointer<SequencedEvent>?
        let id: Int = lock.withLock {
            let id = nextID
            nextID += 1
            if state.active { stopPending = true }
            old = self.events
            self.events = buffer
            eventCount = sorted.count
            var s = PlaybackState()
            s.id = id
            s.active = true
            s.factor = factor
            s.startDelay = max(0, startDelay.isFinite ? startDelay : 0)
            s.from = from
            if let l = validLoop {
                s.hasLoop = true
                s.loopLower = l.lowerBound
                s.loopUpper = l.upperBound
            }
            state = s
            return id
        }
        old?.deallocate()
        return PlaybackHandle(id: id, sequencer: self)
    }

    /// Stops the ongoing playback (sounding notes will be ended in the next cycle).
    public func stop() {
        lock.withLock {
            if state.active { stopPending = true }
            state.active = false
        }
    }

    func stop(_ id: Int) {
        lock.withLock {
            guard state.id == id, state.active else { return }
            stopPending = true
            state.active = false
        }
    }

    /// Changes the speed of the ongoing playback without skipping the position.
    public func setTempoFactor(_ factor: Double) {
        let f = Sequencer.clampTempo(factor)
        lock.withLock {
            guard state.active else { return }
            if state.started { state.pendingFactor = f } else { state.factor = f }
        }
    }

    func setTempoFactor(_ factor: Double, for id: Int) {
        let f = Sequencer.clampTempo(factor)
        lock.withLock {
            guard state.active, state.id == id else { return }
            if state.started { state.pendingFactor = f } else { state.factor = f }
        }
    }

    /// Change or remove the loop during playback (for example, "practice measures 3–4").
    public func setLoop(_ loop: ClosedRange<Double>?) {
        let valid = Sequencer.validLoop(loop)
        lock.withLock {
            guard state.active else { return }
            state.pendingLoopChange = true
            state.pendingHasLoop = valid != nil
            state.pendingLoopLower = valid?.lowerBound ?? 0
            state.pendingLoopUpper = valid?.upperBound ?? 0
        }
    }

    /// Current speed factor (also a new value that has not yet been applied).
    public var tempoFactor: Double {
        lock.withLock { state.pendingFactor.isNaN ? state.factor : state.pendingFactor }
    }

    public var isPlaying: Bool { lock.withLock { state.active } }

    func isPlaying(_ id: Int) -> Bool { lock.withLock { state.active && state.id == id } }

    /// Currently *audible* position in seconds in the piece (original tempo), taking tempo, loop and output
    /// latency into account. Negative during the lead-in/count-in; nil without playback.
    public var currentPosition: Double? { lock.withLock { positionLocked() } }

    func position(of id: Int) -> Double? {
        lock.withLock { state.id == id ? positionLocked() : nil }
    }

    /// Plays a single tone immediately (next render cycle), e.g., ear training or screen keyboard. Is logged
    /// as sequencer events (self-sound mask).
    public func playNote(midi: Int, velocity: Int = 90, duration: Double = 1.0) {
        guard (0...127).contains(midi), duration.isFinite else { return }
        lock.withLock {
            guard immediateCount < Sequencer.immediateCapacity else { return }
            immediates[immediateCount] = ImmediateNote(midi: midi, velocity: max(1, min(127, velocity)),
                                                       duration: max(0.01, min(30, duration)))
            immediateCount += 1
        }
    }

    /// All events triggered so far (limited to the last 20,000).
    public var playedLog: [PlayedEvent] {
        drainLog()
        historyLock.lock(); defer { historyLock.unlock() }
        return history
    }

    /// Only the events newly triggered since the last call (for ongoing tracking of the self-sound mask,
    /// without having to search through the log completely each time).
    public func takeNewPlayedEvents() -> [PlayedEvent] {
        drainLog()
        historyLock.lock(); defer { historyLock.unlock() }
        let out = fresh
        fresh = []
        return out
    }

    public func clearPlayedLog() {
        drainLog()
        historyLock.lock()
        history = []
        fresh = []
        historyLock.unlock()
    }

    /// Number of log entries that were lost because the log was not read for a long time.
    public var droppedLogEntries: Int { lock.withLock { logDropped } }

    /// Counter help (see `Metronome.countIn`).
    public static func countIn(beats: Int, bpm: Double) -> CountIn { Metronome.countIn(beats: beats, bpm: bpm) }

    // MARK: Render-Thread

    /// Processes a render cycle. Idempotent: A second call with the same sample time does nothing (see class
    /// comment).
    func processCycle(sampleTime: Double, frames: Int, hostTicks: UInt64, hostValid: Bool) {
        guard frames > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        if sampleTime == cycleSample { return }

        // Jump of the render timeline (restart, device change): continue the ongoing playback seamlessly
        // instead of catching up on all events until the new time.
        if cycleSample >= 0 {
            let expected = cycleSample + Double(cycleFrames)
            let jump = sampleTime - expected
            if abs(jump) > Double(max(cycleFrames, frames) * 4) {
                if state.active && state.started { state.anchorSample += jump }
                for i in 0..<offCount { offs[i].sample += jump }
                for i in 0..<voiceCount { voices[i].start += Int64(jump) }
            }
        }
        cycleSample = sampleTime
        cycleFrames = frames
        cycleHostValid = hostValid
        cycleHostSeconds = hostValid ? HostClock.seconds(fromTicks: hostTicks) : 0

        let end = sampleTime + Double(frames)

        if stopPending {
            var i = 0
            while i < offCount {
                if offs[i].playbackID > 0 {
                    sendMIDI(0x80, offs[i].midi, 0, offset: 0)
                    removeOff(at: i)
                } else {
                    i += 1
                }
            }
            stopPending = false
        }

        // Individual tones immediately.
        if immediateCount > 0 {
            for k in 0..<immediateCount {
                let n = immediates[k]
                let ev = SequencedEvent.note(n.midi, at: 0, duration: n.duration, velocity: n.velocity)
                fireNote(midi: n.midi, velocity: n.velocity, offSample: sampleTime + n.duration * sampleRate,
                         eventSample: sampleTime, cycleStart: sampleTime, frames: frames, playbackID: 0)
                appendLog(PlayedEvent(playbackID: 0, event: ev, hostTime: hostSeconds(ofSample: sampleTime),
                                      hostTimeValid: hostValid, sampleTime: sampleTime, wallDuration: n.duration))
            }
            immediateCount = 0
        }

        if state.active {
            advancePlayback(cycleStart: sampleTime, end: end, frames: frames)
        }
        // Due note-offs without ongoing playback (individual tones, after stopping).
        var i = 0
        while i < offCount {
            if offs[i].sample < end {
                sendMIDI(0x80, offs[i].midi, 0, offset: offset(of: offs[i].sample, cycleStart: sampleTime, frames: frames))
                removeOff(at: i)
            } else {
                i += 1
            }
        }
    }

    private func advancePlayback(cycleStart: Double, end: Double, frames: Int) {
        let sr = sampleRate
        if !state.started {
            state.started = true
            state.anchorSample = cycleStart + state.startDelay * sr
            state.anchorPosition = state.from
            state.cursor = lowerBound(state.from - state.startDelay * state.factor)
        }
        if !state.pendingFactor.isNaN {
            let p = positionAt(sample: cycleStart)
            state.anchorSample = cycleStart
            state.anchorPosition = p
            state.factor = state.pendingFactor
            state.pendingFactor = .nan
        }
        if state.pendingLoopChange {
            state.pendingLoopChange = false
            let p = positionAt(sample: cycleStart)
            state.hasLoop = state.pendingHasLoop
            state.loopLower = state.pendingLoopLower
            state.loopUpper = state.pendingLoopUpper
            state.loopEntered = false
            if state.hasLoop && !(state.loopLower..<state.loopUpper).contains(p) {
                // Outside of the new loop: jump straight to the beginning of the loop.
                state.anchorSample = cycleStart
                state.anchorPosition = state.loopLower
                state.cursor = lowerBound(state.loopLower)
            } else {
                state.anchorSample = cycleStart
                state.anchorPosition = p
                state.cursor = lowerBound(p)
            }
        }

        var guardCounter = 0
        while guardCounter < 100_000 {
            guardCounter += 1
            var nextEvent = Double.infinity
            if state.cursor < eventCount {
                let t = events[state.cursor].time
                if !state.hasLoop || t < state.loopUpper { nextEvent = sampleAt(position: t) }
            }
            let wrap = state.hasLoop ? sampleAt(position: state.loopUpper) : Double.infinity
            var nextOff = Double.infinity
            var offIndex = -1
            for k in 0..<offCount where offs[k].playbackID == state.id && offs[k].sample < nextOff {
                nextOff = offs[k].sample
                offIndex = k
            }
            let earliest = min(nextEvent, wrap, nextOff)
            if earliest >= end { break }
            if nextOff <= nextEvent && nextOff <= wrap && offIndex >= 0 {
                sendMIDI(0x80, offs[offIndex].midi, 0, offset: offset(of: nextOff, cycleStart: cycleStart, frames: frames))
                removeOff(at: offIndex)
            } else if nextEvent <= wrap {
                fire(events[state.cursor], atSample: nextEvent, cycleStart: cycleStart, frames: frames)
                state.cursor += 1
            } else {
                state.anchorSample = wrap
                state.anchorPosition = state.loopLower
                state.loopEntered = true
                state.cursor = lowerBound(state.loopLower)
            }
        }

        if !state.hasLoop && state.cursor >= eventCount {
            var stillSounding = false
            for k in 0..<offCount where offs[k].playbackID == state.id { stillSounding = true; break }
            if !stillSounding { state.active = false }
        }
    }

    private func fire(_ e: SequencedEvent, atSample s: Double, cycleStart: Double, frames: Int) {
        let factor = state.factor
        switch e.kind {
        case .note(let midi, let velocity, let duration):
            let wall = max(0.005, duration / factor)
            fireNote(midi: midi, velocity: velocity, offSample: s + wall * sampleRate, eventSample: s,
                     cycleStart: cycleStart, frames: frames, playbackID: state.id)
            appendLog(PlayedEvent(playbackID: state.id, event: e, hostTime: hostSeconds(ofSample: s),
                                  hostTimeValid: cycleHostValid, sampleTime: s, wallDuration: wall))
        case .click(let accent):
            if voiceCount == Sequencer.voiceCapacity {
                for k in 1..<voiceCount { voices[k - 1] = voices[k] }
                voiceCount -= 1
            }
            voices[voiceCount] = ClickVoice(accent: accent, start: Int64(s.rounded()))
            voiceCount += 1
            appendLog(PlayedEvent(playbackID: state.id, event: e, hostTime: hostSeconds(ofSample: s),
                                  hostTimeValid: cycleHostValid, sampleTime: s, wallDuration: 0))
        }
    }

    private func fireNote(midi: Int, velocity: Int, offSample: Double, eventSample: Double,
                          cycleStart: Double, frames: Int, playbackID: Int) {
        let m = UInt8(max(0, min(127, midi)))
        let v = UInt8(max(1, min(127, velocity)))
        let off = offset(of: eventSample, cycleStart: cycleStart, frames: frames)
        // Tone repetition: Only end a still sounding same key, otherwise its later note-off would cut off the
        // new note.
        var k = 0
        while k < offCount {
            if offs[k].midi == m {
                sendMIDI(0x80, m, 0, offset: off)
                removeOff(at: k)
            } else {
                k += 1
            }
        }
        sendMIDI(0x90, m, v, offset: off)
        if offCount < Sequencer.offCapacity {
            offs[offCount] = PendingOff(midi: m, sample: offSample, playbackID: playbackID)
            offCount += 1
        }
    }

    /// Mix the due clicks in the output buffer (after `processCycle` of the same cycle).
    /// - Returns: true if the buffer contains only silence.
    func renderClicks(into abl: UnsafeMutablePointer<AudioBufferList>, sampleTime: Double, frames: Int) -> Bool {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        for b in list {
            if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
        }
        guard frames > 0, let first = list.first, let raw = first.mData else { return true }
        let channelsInFirst = max(1, Int(first.mNumberChannels))
        let capacity = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channelsInFirst
        let n = min(frames, capacity)
        let out = raw.assumingMemoryBound(to: Float.self)
        lock.lock()
        let start = Int64(sampleTime)
        var silent = true
        var k = 0
        while k < voiceCount {
            let v = voices[k]
            let sound = v.accent ? accentClick : normalClick
            let rel = v.start - start
            let length = Int64(sound.count)
            if rel + length <= 0 {
                for j in (k + 1)..<max(k + 1, voiceCount) { voices[j - 1] = voices[j] }
                voiceCount -= 1
                continue
            }
            if rel < Int64(n) {
                silent = false
                var i = Int(max(0, rel))
                while i < n {
                    let idx = Int64(i) - rel
                    if idx >= length { break }
                    out[i * channelsInFirst] += sound[Int(idx)]
                    i += 1
                }
            }
            k += 1
        }
        lock.unlock()
        if silent { return true }
        // Copy channel 0 to all other channels/buffers (click is mono).
        if channelsInFirst > 1 {
            for i in 0..<n { for c in 1..<channelsInFirst { out[i * channelsInFirst + c] = out[i * channelsInFirst] } }
        }
        for b in list.dropFirst() {
            guard let d = b.mData else { continue }
            let dst = d.assumingMemoryBound(to: Float.self)
            let m = min(n, Int(b.mDataByteSize) / MemoryLayout<Float>.size)
            dst.update(from: out, count: m)
        }
        return false
    }

    // MARK: Help (all under `lock`)

    @inline(__always) private func positionAt(sample s: Double) -> Double {
        state.anchorPosition + (s - state.anchorSample) / sampleRate * state.factor
    }

    @inline(__always) private func sampleAt(position p: Double) -> Double {
        state.anchorSample + (p - state.anchorPosition) / state.factor * sampleRate
    }

    @inline(__always) private func offset(of sample: Double, cycleStart: Double, frames: Int) -> Int {
        let o = Int((sample - cycleStart).rounded(.down))
        return max(0, min(frames - 1, o))
    }

    @inline(__always) private func hostSeconds(ofSample s: Double) -> Double {
        if cycleHostValid {
            return cycleHostSeconds + (s - cycleSample) / sampleRate + outputLatency
        }
        return s / sampleRate
    }

    /// First event index with time ≥ `time` (binary search).
    private func lowerBound(_ time: Double) -> Int {
        var lo = 0, hi = eventCount
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func removeOff(at index: Int) {
        offCount -= 1
        if index < offCount { offs[index] = offs[offCount] }
    }

    @inline(__always) private func sendMIDI(_ status: UInt8, _ d1: UInt8, _ d2: UInt8, offset: Int) {
        if let block = midiBlock {
            midiBytes[0] = status
            midiBytes[1] = d1
            midiBytes[2] = d2
            block(AUEventSampleTimeImmediate + AUEventSampleTime(offset), 0, 3, midiBytes)
        } else if let unit = fallbackUnit {
            MusicDeviceMIDIEvent(unit, UInt32(status), UInt32(d1), UInt32(d2), UInt32(offset))
        }
    }

    private func appendLog(_ e: PlayedEvent) {
        logRing[logWrite] = e
        logWrite = (logWrite + 1) % Sequencer.logCapacity
        if logPending < Sequencer.logCapacity { logPending += 1 } else { logDropped += 1 }
    }

    private func positionLocked() -> Double? {
        guard state.active else { return nil }
        guard state.started else { return state.from - state.startDelay * state.factor }
        let sNow: Double
        if cycleHostValid {
            sNow = cycleSample + (HostClock.now() - outputLatency - cycleHostSeconds) * sampleRate
        } else {
            sNow = cycleSample + Double(cycleFrames)
        }
        var p = positionAt(sample: sNow)
        if state.hasLoop && state.loopEntered {
            let len = state.loopUpper - state.loopLower
            if len > 0 {
                p = state.loopLower + (p - state.loopLower).truncatingRemainder(dividingBy: len)
                if p < state.loopLower { p += len }
            }
        }
        return p
    }

    private func drainLog() {
        var batch: [PlayedEvent] = []
        lock.lock()
        let n = logPending
        if n > 0 {
            batch.reserveCapacity(n)
            var idx = (logWrite - n + Sequencer.logCapacity) % Sequencer.logCapacity
            for _ in 0..<n {
                batch.append(logRing[idx])
                idx = (idx + 1) % Sequencer.logCapacity
            }
            logPending = 0
        }
        lock.unlock()
        guard !batch.isEmpty else { return }
        historyLock.lock()
        history += batch
        if history.count > Sequencer.historyLimit { history.removeFirst(history.count - Sequencer.historyLimit) }
        fresh += batch
        if fresh.count > Sequencer.historyLimit { fresh.removeFirst(fresh.count - Sequencer.historyLimit) }
        historyLock.unlock()
    }

    private static func clampTempo(_ f: Double) -> Double {
        guard f.isFinite else { return 1 }
        return min(tempoRange.upperBound, max(tempoRange.lowerBound, f))
    }

    private static func validLoop(_ loop: ClosedRange<Double>?) -> ClosedRange<Double>? {
        guard let l = loop, l.lowerBound.isFinite, l.upperBound.isFinite,
              l.upperBound - l.lowerBound >= minimumLoopLength else { return nil }
        return l
    }

    private static func isValid(_ kind: SequencedEvent.Kind) -> Bool {
        if case .note(let m, _, let d) = kind { return (0...127).contains(m) && d.isFinite && d > 0 }
        return true
    }
}
