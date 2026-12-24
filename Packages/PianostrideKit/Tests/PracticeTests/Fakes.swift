import Foundation
import Learning
import MusicCore
import Recognition
@testable import Practice
@testable import SoundEngine

// Staging for sessions without hardware: simulated host time, playback with protocol, recognition as prepared
// events with realistic arrival delay.

final class ManualClock: PracticeClock {
    var time: Double
    init(_ time: Double = 1_000) { self.time = time }
    func now() -> Double { time }
}

/// Playback device: The event is played at the host time `at + (t − from) / Faktor + Ausgabelatenz` and is
/// written to the protocol (as with the sequencer) shortly before that.
final class FakeOutput: PracticeAudioOutput {
    struct Playback {
        var id: Int
        var events: [SequencedEvent]
        var factor: Double
        var from: Double
        var at: Double
    }

    let clock: ManualClock
    var outputLatency = 0.012
    private(set) var playbacks: [Playback] = []
    private(set) var tempoChanges: [Double] = []
    private(set) var stopCount = 0
    private var pending: [PlayedEvent] = []
    private var nextID = 1

    init(clock: ManualClock) { self.clock = clock }

    @discardableResult
    func play(_ events: [SequencedEvent], tempoFactor: Double, from position: Double, at hostTime: Double) -> Int {
        let id = nextID
        nextID += 1
        playbacks.append(Playback(id: id, events: events, factor: tempoFactor, from: position, at: hostTime))
        pending = events.sorted { $0.time < $1.time }.map { e in
            var wall = 0.0
            if case .note(_, _, let d) = e.kind { wall = d / tempoFactor }
            return PlayedEvent(playbackID: id, event: e, hostTime: hostTime + (e.time - position) / tempoFactor + outputLatency,
                               hostTimeValid: true, sampleTime: 0, wallDuration: wall)
        }
        return id
    }

    func stop() {
        stopCount += 1
        pending = []
    }

    func setTempoFactor(_ factor: Double) {
        tempoChanges.append(factor)
        guard let last = playbacks.last else { return }
        let now = clock.now()
        pending = pending.map { p in
            var q = p
            if q.hostTime > now { q.hostTime = now + (q.hostTime - now) * last.factor / factor }
            return q
        }
    }

    var currentPosition: Double? { nil }

    func takePlayedEvents() -> [PlayedEvent] {
        // The sequencer records during rendering, i.e. a little before playback.
        let due = pending.filter { $0.hostTime - outputLatency <= clock.now() + 0.01 }
        pending.removeFirst(due.count)
        return due
    }

    /// Host time at which the `from` position of the last playback plays.
    var lastStartHost: Double? { playbacks.last.map { $0.at + outputLatency } }

    /// Host times of the notes of a playback (for the "monitoring" of the app via the microphone).
    func noteHostTimes(of playback: Playback) -> [(midi: Int, host: Double, duration: Double)] {
        playback.events.compactMap { e in
            guard case .note(let m, _, let d) = e.kind else { return nil }
            return (m, playback.at + (e.time - playback.from) / playback.factor + outputLatency, d / playback.factor)
        }
    }
}

final class FakeInput: PracticeInput {
    private var handler: (@Sendable (LiveListenerOutput) -> Void)?
    var isStarted: Bool { handler != nil }
    func start(_ handler: @escaping @Sendable (LiveListenerOutput) -> Void) { self.handler = handler }
    func stop() { handler = nil }
    func send(_ output: LiveListenerOutput) { handler?(output) }
}

/// Testbed: clock, props, session, and a queue of simulated strikes.
@MainActor
final class Rig {
    let clock = ManualClock()
    let output: FakeOutput
    let input = FakeInput()
    let session: PracticeSession
    /// How long the recognition takes for an event to arrive (≈ measured 105–110 ms).
    var arrivalDelay = 0.11
    private var queue: [(arrival: Double, event: NoteEvent)] = []
    /// Optional additional per measure (e.g., real recognition on rendered audio).
    var onStep: ((Double) -> Void)?

    init(_ configuration: PracticeConfiguration) throws {
        output = FakeOutput(clock: clock)
        session = try PracticeSession(configuration: configuration, output: output, input: input,
                                      clock: clock, ticker: ManualTicker())
    }

    /// Simulated strike (recognition timestamp `time`), with note-out after `duration`.
    func play(_ midi: Int, at time: Double, duration: Double = 0.3, confidence: Float = 0.9) {
        queue.append((time + arrivalDelay, NoteEvent(kind: .on, midi: midi, time: time, confidence: confidence, activation: confidence)))
        queue.append((time + duration + arrivalDelay,
                      NoteEvent(kind: .off, midi: midi, time: time + duration, confidence: 0.5, activation: 0.5)))
        queue.sort { $0.arrival < $1.arrival }
    }

    func chord(_ midis: [Int], at time: Double, duration: Double = 0.3) {
        for m in midis { play(m, at: time, duration: duration) }
    }

    /// Runs the time in 30-Hz steps up to `t`.
    func advance(to t: Double, step: Double = 1.0 / 30) {
        while clock.time < t - 1e-9 {
            clock.time = min(t, clock.time + step)
            deliver()
            onStep?(clock.time)
            session.tick()
        }
    }

    func advance(by dt: Double) { advance(to: clock.time + dt) }

    /// Runs until the condition is met (up to `limit` seconds).
    @discardableResult
    func advance(until condition: () -> Bool, limit: Double = 60) -> Bool {
        let end = clock.time + limit
        while !condition() && clock.time < end { advance(by: 1.0 / 30) }
        return condition()
    }

    private func deliver() {
        let now = clock.time
        let due = queue.prefix { $0.arrival <= now }
        guard !due.isEmpty else { return }
        let events = due.map(\.event)
        queue.removeFirst(due.count)
        input.send(.notes(events))
    }

    /// Playback app sounds come back through the microphone (just like in a real room).
    func echoAppNotes(of playback: FakeOutput.Playback, confidence: Float = 0.95) {
        for n in output.noteHostTimes(of: playback) {
            play(n.midi, at: n.host + 0.01, duration: min(n.duration, 1.0), confidence: confidence)
        }
    }
}

// MARK: - Test scores

enum Scores {
    static let c4 = 60, d4 = 62, e4 = 64, f4 = 65, g4 = 67, a4 = 69

    /// Two measures 4/4, 120 BPM: RH C D E F | G (Half) G (Half); LH C3 (Whole) | G2 (Whole).
    static func twoBars(leftHand: Bool = true, bpm: Double = 120) -> Score {
        var notes: [BuilderNote] = [c4, d4, e4, f4].enumerated().map {
            BuilderNote(midi: $0.element, onset: Fraction($0.offset, 4), duration: Fraction(1, 4), staff: 0)
        }
        notes.append(BuilderNote(midi: g4, onset: Fraction(1), duration: Fraction(1, 2), staff: 0))
        notes.append(BuilderNote(midi: g4, onset: Fraction(3, 2), duration: Fraction(1, 2), staff: 0))
        if leftHand {
            notes.append(BuilderNote(midi: 48, onset: .zero, duration: Fraction(1), staff: 1))
            notes.append(BuilderNote(midi: 43, onset: Fraction(1), duration: Fraction(1), staff: 1))
        }
        return ScoreBuilder.build(title: "Two Measures", notes: notes, tempo: Tempo(bpm: bpm))
    }

    /// A measure of single notes (quarters) only with the right hand.
    static func melody(_ midis: [Int], bpm: Double = 120) -> Score {
        let notes = midis.enumerated().map {
            BuilderNote(midi: $0.element, onset: Fraction($0.offset, 4), duration: Fraction(1, 4), staff: 0)
        }
        return ScoreBuilder.build(title: "Melody", notes: notes, tempo: Tempo(bpm: bpm))
    }

    /// Chord C-E-G (quarter), then D4 and E4.
    static func chordThenNotes() -> Score {
        var notes = [c4, e4, g4].map { BuilderNote(midi: $0, onset: .zero, duration: Fraction(1, 4), staff: 0) }
        notes.append(BuilderNote(midi: d4, onset: Fraction(1, 4), duration: Fraction(1, 4), staff: 0))
        notes.append(BuilderNote(midi: e4, onset: Fraction(2, 4), duration: Fraction(1, 2), staff: 0))
        return ScoreBuilder.build(title: "Akkord", notes: notes, tempo: Tempo(bpm: 120))
    }
}
