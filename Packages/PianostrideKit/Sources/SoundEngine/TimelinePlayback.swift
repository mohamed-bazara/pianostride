import Foundation
import MusicCore

public extension SequencedEvent {
    /// Event plan with count-in before `start`.
    ///
    /// Everything that is in the piece before `start` is removed – including notes: Otherwise, the end of the
    /// previous measure would already sound during the count-in (the intro plays everything between `start −
    /// lead-in` and `start`). Metronome clicks of the piece from `start` onward are retained.
    static func withCountIn(_ events: [SequencedEvent], countIn: CountIn, before start: Double) -> [SequencedEvent] {
        events.filter { $0.time >= start } + countIn.events(before: start)
    }
}

public extension PlayedEvent {
    /// For the self-sound mask (`TempoJudge.addSelfSounds`): key, host time of the onset and sounding
    /// duration; nil for metronome clicks (they hardly disturb the note recognition and are not masked, so
    /// that real strikes at the same time count).
    var selfSound: (midi: Int, hostTime: Double, duration: Double)? {
        guard let midi = event.midi else { return nil }
        return (midi, hostTime, wallDuration)
    }
}

public extension Sequencer {
    /// A timeline plays out .
    ///
    /// - Parameters:
    ///   - from: Start position in seconds (original tempo); if it is outside the loop, playback starts at
    ///     the beginning of the loop.
    ///   - Metronome: Play clicks that match the time signature, tempo, and pickup.
    ///   - countInBeats: Number of count-in measures (0 = no count-in) in the pulse of the start section (6/8
    ///     ⇒ dotted quarters).
    @discardableResult
    func play(timeline: Timeline, tempoFactor: Double = 1, from position: Double = 0,
              loop: ClosedRange<Double>? = nil, metronome: Bool = false, countInBeats: Int = 0) -> PlaybackHandle {
        var start = position.isFinite ? max(0, position) : 0
        if let l = loop, l.upperBound > l.lowerBound, !(l.lowerBound..<l.upperBound).contains(start) { start = l.lowerBound }
        let events = SequencedEvent.events(from: timeline, metronome: metronome)
        guard countInBeats > 0 else {
            return play(events, tempoFactor: tempoFactor, startDelay: 0, from: start, loop: loop)
        }
        let beat = Sequencer.pulseSeconds(in: timeline, atSeconds: start)
        let countIn = Metronome.countIn(beats: countInBeats, bpm: 60 / beat)
        return play(SequencedEvent.withCountIn(events, countIn: countIn, before: start), tempoFactor: tempoFactor,
                    startDelay: countIn.startDelay(tempoFactor: tempoFactor), from: start, loop: loop)
    }

    /// Duration of a pulse (beat) in seconds at a point on the timeline.
    static func pulseSeconds(in timeline: Timeline, atSeconds s: Double) -> Double {
        let map = TempoMap(timeline.tempos)
        let whole = map.position(atSeconds: max(0, s))
        let measure = timeline.measures.last { $0.offset.doubleValue <= whole + 1e-9 } ?? timeline.measures.first
        let pulse = measure?.time.pulse ?? Fraction(1, 4)
        let offset = Fraction(Int((whole * 3_840).rounded()), 3_840)
        let seconds = map.seconds(at: offset + pulse) - map.seconds(at: offset)
        return seconds.isFinite && seconds > 0.05 ? seconds : 0.5
    }
}
