import Foundation
import MusicCore

/// Musical velocities for playback.
///
/// Why? Imported pieces rarely carry any dynamics; every note would come with exactly `mf` = 80 and sound
/// mechanical. A pianist emphasizes the start of the measures, lets the melody (the highest note) sound above
/// the accompaniment, and never strikes two notes exactly the same time. This is being deterministically
/// replicated here: The deviation depends only on the `tag` of the note (no coincidence), so that recordings,
/// screenshots, and tests remain reproducible.
///
/// The grand piano sound has four velocity layers (1–48, 49–72, 73–100, 101–127); with all additions, `mf` 80
/// lands at ~77–91 and so stays in the same layer – no audible jump in timbre between neighboring notes.
public enum PianoVoicing {
    /// Strike for single notes without a score (sight reading, screen keyboard, practice tone): strong
    /// mezzo-forte, in the middle of stage 73–100.
    public static let defaultVelocity = 88

    /// Greatest deviation of "humanity" (±).
    public static let humanizeRange = 3
    /// Addition on the first beat of a measure.
    public static let downbeatAccent = 4
    /// Accidental for the highest note of an chord (melody over accompaniment).
    public static let topNoteAccent = 4

    /// Velocity of a note for playback.
    /// - Parameters:
    ///   - base: notated attack strength (from the dynamics, standard `mf` = 80).
    ///   - Tag: stable identifier of the note (e.g., `TimelineNote.id`) for the deviation.
    ///   - isDownbeat: Note starts on the first beat of a measure.
    ///   - isTopOfChord: highest note of a chord made up of at least two notes.
    public static func playbackVelocity(base: Int, tag: Int, isDownbeat: Bool = false, isTopOfChord: Bool = false) -> Int {
        var v = base + humanize(tag: tag)
        if isDownbeat { v += downbeatAccent }
        if isTopOfChord { v += topNoteAccent }
        return min(127, max(1, v))
    }

    /// Deterministic deviation −`humanizeRange` … +`humanizeRange` from the `tag` (SplitMix64).
    public static func humanize(tag: Int) -> Int {
        var z = UInt64(bitPattern: Int64(tag)) &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        let span = UInt64(2 * humanizeRange + 1)
        return Int(z % span) - humanizeRange
    }

    /// Playback velocities of all notes of a timeline (key `TimelineNote.id`).
    public static func velocities(for timeline: Timeline) -> [Int: Int] {
        var out: [Int: Int] = [:]
        out.reserveCapacity(timeline.notes.count)
        for step in timeline.steps {
            let top = step.notes.count >= 2 ? step.notes.map(\.midi).max() : nil
            for n in step.notes {
                out[n.id] = playbackVelocity(base: n.velocity, tag: n.id,
                                             isDownbeat: isDownbeat(n, measures: timeline.measures),
                                             isTopOfChord: n.midi == top)
            }
        }
        return out
    }

    /// Does the note start on the first beat of its measure? The pickup (the abbreviated first measure) does
    /// not count as the start of the beat.
    static func isDownbeat(_ n: TimelineNote, measures: [MeasureInfo]) -> Bool {
        guard measures.indices.contains(n.measureIndex) else { return false }
        let m = measures[n.measureIndex]
        if n.measureIndex == 0, m.actualDuration != nil { return false }
        return n.onset == m.offset
    }
}
