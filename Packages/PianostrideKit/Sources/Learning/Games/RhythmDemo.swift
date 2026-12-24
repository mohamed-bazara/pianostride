import Foundation
import MusicCore

/// Play along and count along in the rhythm game.
///
/// Why here and not in the view? What is being played must exactly match what is being evaluated: The notes
/// sound for as long as their note values (including ties) – otherwise you will never hear that a half note
/// is held, even though holding is evaluated (`RhythmHoldRule`). And they sound on the key that the note
/// notation refers to (lessons: C4), not on another one.
public enum RhythmDemo {
    /// Key for generated patterns and patterns without pitch: C4 (MIDI 60) - located below `highestHoldKey`
    /// (83), so anyone who imitates the key will also receive the hold rating.
    public static let defaultPitch = SpelledPitch(.c, octave: 4)

    /// Shorter than the note value (s), so that two notes played on the same key sound the same.
    public static let rearticulationGap = 0.06

    /// A tone of pre-play: Usage and audible duration in seconds from the start of the pattern.
    public struct Note: Hashable, Sendable {
        public var time: Double
        public var duration: Double
    }

    /// First sounding (struck) pitch of the first voice of the first note line - the same voice from which
    /// `RhythmPattern(score:level:)` reads the pattern. Without pitch: `defaultPitch`.
    public static func pitch(of score: Score?) -> SpelledPitch {
        guard let voice = score?.staves.first?.voices.first else { return defaultPitch }
        for e in voice.events where !e.notes.isEmpty && !e.notes.allSatisfy(\.tieStop) {
            if let head = e.notes.first { return head.pitch }
        }
        return defaultPitch
    }

    /// The notes of the demo: onsets like `onsetTimes` (the evaluated strikes), durations like
    /// `soundingDurations` (ties included, the same lengths as for holding) minus a small gap before the next
    /// strike (at most a quarter of the value).
    public static func notes(for pattern: RhythmPattern, tempo: Tempo) -> [Note] {
        let onsets = pattern.onsetTimes(tempo: tempo)
        let durations = pattern.soundingDurations(tempo: tempo)
        return zip(onsets, durations).map { t, d in
            Note(time: t, duration: max(0.02, d - min(rearticulationGap, d * 0.25)))
        }
    }

    /// Count-in measures: two for the first stages and when playing back (one has to find the tempo first
    /// before listening or starting), otherwise one.
    public static func countInMeasures(level: Int, mode: RhythmExerciseMode) -> Int {
        level <= 3 || mode == .listenAndRepeat ? 2 : 1
    }

    /// Gradual tempo for generated patterns (quarter note per minute; the view calculates 6/8 itself): stage
    /// 1–2 slow (60/66), so that Half and Whole Notes have time to hold.
    public static func defaultBPM(level: Int) -> Double {
        switch level {
        case ...1: return 60
        case 2: return 66
        default: return 80
        }
    }

    /// Position of the position bar in whole notes, `elapsed` seconds after position 0 (negative in the
    /// count-in); after the end, it stays at the end.
    public static func cursorPosition(elapsed: Double, duration: Double, secondsPerWhole: Double) -> Double? {
        guard secondsPerWhole > 0 else { return nil }
        return min(elapsed, duration) / secondsPerWhole
    }

    /// Beat to count along (play along without sheet music).
    public struct Count: Hashable, Sendable {
        /// In the count-in (measure then counts 1…`countInMeasures`).
        public var inCountIn: Bool
        /// Measure, from 1st.
        public var measure: Int
        /// Beat to the beat, from 1.
        public var beat: Int
    }

    /// Which beat is coming up, `elapsed` seconds after position 0; nil before the count-in and after the
    /// pattern.
    public static func count(elapsed: Double, pulseSeconds: Double, pulsesPerMeasure: Int,
                             bars: Int, countInMeasures: Int) -> Count? {
        guard pulseSeconds > 0, pulsesPerMeasure > 0 else { return nil }
        let pulse = Int((elapsed / pulseSeconds + 1e-6).rounded(.down))
        let lead = countInMeasures * pulsesPerMeasure
        guard pulse >= -lead, pulse < bars * pulsesPerMeasure else { return nil }
        if pulse < 0 {
            let k = pulse + lead
            return Count(inCountIn: true, measure: k / pulsesPerMeasure + 1, beat: k % pulsesPerMeasure + 1)
        }
        return Count(inCountIn: false, measure: pulse / pulsesPerMeasure + 1, beat: pulse % pulsesPerMeasure + 1)
    }
}
