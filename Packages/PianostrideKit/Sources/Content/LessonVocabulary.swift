import Foundation
import MusicCore

/// Allowed audio supply for a lesson (what the learner should play in the required exercises).
public struct PitchVocabulary: Hashable, Sendable {
    /// German description for reports ("C-status (C4–G4)").
    public var name: String
    public var allowed: Set<Int>

    public init(_ name: String, _ allowed: Set<Int>) {
        self.name = name
        self.allowed = allowed
    }

    public func contains(_ midi: Int) -> Bool { allowed.contains(midi) }

    /// White keys in a MIDI range.
    static func white(_ range: ClosedRange<Int>) -> Set<Int> {
        Set(range.filter { !KeyboardRange.isBlackKey($0) })
    }
}

/// Audio supply per lesson of stages 0–2 (docs/LEARNING-PATH.md §2).
///
/// Why a fixed table instead of deriving the available notes from `introducesCards`? Cards only exist from
/// stage 1 on and only for note names in the score; stage 0 works with groups of keys (black keys, all Cs,
/// both five-note positions) without note cards. The check should also be INDEPENDENT of the content it
/// checks: if an author forgets the card “note:treble:A4” but uses A4 anyway, a derived rule would not
/// notice. The table is “coarse”: it enforces the frame of the lesson, not every single note.
///
/// Only mandatory play steps (`play` with `required`) are checked; pre-plays (`listen`) and bonus pieces
/// (`required: false`) may go beyond this.
public enum LessonVocabulary {
    private static let cPositionRH = PitchVocabulary.white(60...67)

    static let table: [String: PitchVocabulary] = {
        var t: [String: PitchVocabulary] = [:]
        // Stage 0: Orientation on the entire keyboard, but without reading notes.
        t["s0.4"] = PitchVocabulary("C position left (C3–G3) and right (C4–G4)",
                                    PitchVocabulary.white(48...55).union(cPositionRH))
        t["s0.5"] = PitchVocabulary("Middle C", [60])
        t["s0.6"] = PitchVocabulary("C Position (C4–G4)", cPositionRH)
        t["s0.7"] = PitchVocabulary("black keys", Set(KeyboardRange.range.filter(KeyboardRange.isBlackKey)))
        t["s0.8"] = PitchVocabulary("all Cs and F♯–G♯–A♯",
                                    Set(stride(from: 36, through: 96, by: 12)).union([66, 68, 70]))
        // Stage 1: Tone by tone in the C position.
        t["s1.1"] = PitchVocabulary("Middle C", [60])
        t["s1.2"] = PitchVocabulary("C4–E4", PitchVocabulary.white(60...64))
        t["s1.3"] = PitchVocabulary("C4–E4", PitchVocabulary.white(60...64))
        for n in 4...10 { t["s1.\(n)"] = PitchVocabulary("C Position (C4–G4)", cPositionRH) }
        // Stage 2: unable to play in G position, Fis, high notes in the closing section.
        t["s2.1"] = PitchVocabulary("C Position (C4–G4)", cPositionRH)
        t["s2.2"] = PitchVocabulary("C4–C5 (white keys)", PitchVocabulary.white(60...72))
        for n in 3...5 { t["s2.\(n)"] = PitchVocabulary("C4–D5 (white keys)", PitchVocabulary.white(60...74)) }
        t["s2.6"] = PitchVocabulary("G3–D5 (white keys)", PitchVocabulary.white(55...74))
        for n in 7...9 {
            t["s2.\(n)"] = PitchVocabulary("G3–D5 and F♯4", PitchVocabulary.white(55...74).union([66]))
        }
        t["s2.10"] = PitchVocabulary("G3–G5 and F♯4", PitchVocabulary.white(55...79).union([66]))
        return t
    }()

    /// Lesson audio supply; nil = not set (still open from stage 3 onwards).
    public static func vocabulary(for lessonID: String) -> PitchVocabulary? { table[lessonID] }

    /// Stages for which each lesson must have a sound library with play steps.
    public static let coveredStages: ClosedRange<Int> = 0...2
}
