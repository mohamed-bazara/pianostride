import Foundation
import MusicCore
import SoundEngine

// MARK: - Listen

/// What the app is supposed to play.
public enum DemonstrationTarget: Hashable, Sendable {
    /// The current step (waiting mode) or the current measure (tempo modes).
    case current
    /// A step of the trained timeline (`TimelineStep.id`).
    case step(Int)
    /// Measures (0-based) of the practiced hands.
    case measures(ClosedRange<Int>)
}

/// A listening plan: events in the piece (seconds at the original tempo) and their time span.
public struct DemonstrationPlan: Hashable, Sendable {
    public var events: [SequencedEvent]
    public var start: Double
    public var end: Double
    public var midis: Set<Int> { Set(events.compactMap(\.midi)) }
    public var isEmpty: Bool { events.isEmpty }
}

/// Builds the plans for listening for steps and measures.
///
/// Why not just `Sequencer.play(timeline:)`? When previewing a step, the chord should only sound briefly
/// (otherwise it will cover up the user's own attempt), and the session needs to know exactly until when
/// inputs should be ignored—both of these are planned.
public enum StepDemonstrator {
    /// One step as an chord; long notes are shortened to `maxNoteSeconds`.
    public static func plan(step: TimelineStep, maxNoteSeconds: Double = 1.2) -> DemonstrationPlan {
        let events = step.notes.map {
            SequencedEvent.note($0.midi, at: step.onsetSeconds, duration: min(max(0.05, $0.durationSeconds), maxNoteSeconds),
                                velocity: $0.velocity, tag: $0.id)
        }
        let length = events.compactMap { e -> Double? in
            if case .note(_, _, let d) = e.kind { return d }
            return nil
        }.max() ?? 0
        return DemonstrationPlan(events: events, start: step.onsetSeconds, end: step.onsetSeconds + length)
    }

    /// All notes of the timeline in the measures (the timeline determines the hands).
    public static func plan(timeline: Timeline, measures: ClosedRange<Int>) -> DemonstrationPlan {
        let lower = max(0, measures.lowerBound)
        let upper = min(timeline.measures.count - 1, measures.upperBound)
        guard lower <= upper, timeline.measures.indices.contains(lower) else {
            return DemonstrationPlan(events: [], start: 0, end: 0)
        }
        let start = timeline.seconds(at: timeline.measures[lower].offset)
        let end = timeline.seconds(at: timeline.measures[upper].end)
        let events = timeline.notes.filter { (lower...upper).contains($0.measureIndex) }.map {
            SequencedEvent.note($0.midi, at: $0.onsetSeconds, duration: max(0.05, $0.durationSeconds),
                                velocity: $0.velocity, tag: $0.id)
        }
        return DemonstrationPlan(events: events, start: start, end: max(start, end))
    }
}

// MARK: - Hesitating

/// Detects hesitation in wait mode: no strike for longer than `delay` seconds since the start of the step or
/// since the last note. Reports once per step (the UI then briefly blinks the help window a stage wider,
/// FEATURE-SPEC §5) – continuous blinking would rather disturb than help.
public struct HesitationMonitor: Hashable, Sendable {
    public var delay: Double
    public private(set) var lastActivity: Double
    public private(set) var fired = false

    public init(delay: Double = 3, now: Double) {
        self.delay = delay
        lastActivity = now
    }

    /// New step: Meter back, notification back sharp.
    public mutating func reset(at time: Double) {
        lastActivity = time
        fired = false
    }

    /// A strike counts as activity (even a wrong one – whoever tries is not hesitating).
    public mutating func noteActivity(at time: Double) {
        lastActivity = max(lastActivity, time)
    }

    /// True exactly once, as soon as the waiting time has been exceeded.
    public mutating func check(now: Double) -> Bool {
        guard !fired, delay > 0, now - lastActivity >= delay else { return false }
        fired = true
        return true
    }
}
