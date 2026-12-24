import Foundation
import MusicCore

/// own-sound mask: Sounds that the app itself plays through the Mac speakers are heard by the microphone.
/// They should not appear as played keys nor count as a response.
///
/// Earlier versions (Ear Training): The MacBook played the task, and the keys on the keyboard display turned
/// gray, “as if they were being played—and not even the right ones” (speaker overtones). The mask knows every
/// app tone (key, output time, duration) and, in the time window [Start − `lead`, End + `tail`], discards the
/// key itself, its overtones (`JudgeParameters.harmonicIntervals`), and the undertones that the model likes
/// to add (`subharmonicIntervals`).
///
/// Kept consciously simple (equality or partiality within the time window) – unlike the `PracticeSession`
/// mask, which still allows a *expected* key to count. The session reads the listener directly and masks
/// itself; this mask applies only to general subscribers (games, lessons, calibration) and the listening
/// indicator.
public struct SelfSoundMask: Sendable {
    public struct Sound: Sendable, Hashable {
        public var midi: Int
        /// Time of issue (host time, seconds).
        public var start: Double
        public var end: Double
    }

    public var harmonicIntervals: Set<Int>
    public var subharmonicIntervals: Set<Int>
    /// Tolerance before the reported output time (strike estimate of the recognition).
    public var lead: Double = 0.05
    /// Decay after the end of the note in which events still count as app sound: release and room sound of
    /// the grand piano (`PianoSound.tailSeconds`).
    public var tail: Double = PianoSound.tailSeconds
    /// Additional release tail for the hearing indicator: The detection still reports "sounds" for a short
    /// while after the sound fades out (hysteresis), otherwise the key flashed gray briefly at the end.
    public var heardExtraTail: Double = 0.15
    public private(set) var sounds: [Sound] = []
    /// Discarded strikes (key → time): The corresponding note output is discarded.
    private var maskedOnsets: [Int: Double] = [:]

    public init(parameters: JudgeParameters = JudgeParameters()) {
        harmonicIntervals = parameters.harmonicIntervals
        subharmonicIntervals = parameters.subharmonicIntervals
    }

    public var isEmpty: Bool { sounds.isEmpty }

    /// Enter app sound (duplicate entries will be ignored).
    public mutating func add(midi: Int, start: Double, duration: Double) {
        guard start.isFinite, duration.isFinite else { return }
        let s = Sound(midi: midi, start: start, end: start + max(0, duration))
        guard !sounds.contains(s) else { return }
        sounds.append(s)
        if sounds.count > 1_024 { sounds.removeFirst(sounds.count - 1_024) }
    }

    /// Same key, overtone or subharmonic (invented by the model) of the app note `app`?
    public func isRelated(_ midi: Int, to app: Int) -> Bool {
        midi == app || harmonicIntervals.contains(midi - app) || subharmonicIntervals.contains(app - midi)
    }

    /// Does the sound of this key currently `time` serve as the app sound?
    public func masks(midi: Int, at time: Double, extraTail: Double = 0) -> Bool {
        sounds.contains { s in
            time >= s.start - lead && time <= s.end + tail + extraTail && isRelated(midi, to: s.midi)
        }
    }

    /// Events without app tones, order remains. The note-out of a thrown strike also disappears (subscribers
    /// would otherwise see an out without an A).
    public mutating func filter(_ events: [NoteEvent]) -> [NoteEvent] {
        guard !sounds.isEmpty || !maskedOnsets.isEmpty else { return events }
        var out: [NoteEvent] = []
        out.reserveCapacity(events.count)
        for e in events {
            switch e.kind {
            case .on:
                if masks(midi: e.midi, at: e.time) {
                    maskedOnsets[e.midi] = e.time
                    continue
                }
                maskedOnsets[e.midi] = nil
                out.append(e)
            case .off:
                if maskedOnsets.removeValue(forKey: e.midi) != nil { continue }
                out.append(e)
            }
        }
        return out
    }

    /// Tuned keys without app tones (display).
    public func filter(keys: Set<Int>, at time: Double) -> Set<Int> {
        guard !sounds.isEmpty else { return keys }
        return keys.filter { !masks(midi: $0, at: time, extraTail: heardExtraTail) }
    }

    /// Forget past app tones (`now` = current host time).
    public mutating func prune(before now: Double) {
        sounds.removeAll { $0.end + tail + heardExtraTail < now }
        maskedOnsets = maskedOnsets.filter { now - $0.value < 30 }
    }
}
