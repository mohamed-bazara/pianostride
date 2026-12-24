import Foundation

/// Capability area of a test for dashboard analysis.
///
/// Assignment is done via the ID prefix of `attempt.refID` ("read.", "rhythm.", "ear.", "chord.", "tech."),
/// otherwise via the type of attempt. Why a prefix convention instead of a separate `skill` column? The
/// assignment is already derived from the content ID; an additional column could contradict it and would have
/// to be added via migration with every renaming in the curriculum. The classification is done in Swift (not
/// as an SQL `CASE`), so that there is exactly one definition that can be tested.
public enum Skill: String, Codable, Sendable, CaseIterable, Comparable {
    /// Note reading (Note Flash, Sight-Reading).
    case reading = "read"
    case rhythm
    /// Hearing formation.
    case ear
    case chords = "chord"
    /// Technique (finger exercises, scales).
    case technique = "tech"
    /// Pieces (without ability prefix).
    case repertoire
    /// Learning path lessons without skill prefix.
    case lessons
    case other

    /// ID prefixes that determine a skill directly.
    public static let prefixed: [Skill] = [.reading, .rhythm, .ear, .chords, .technique]

    /// Assigns an attempt at a skill. The prefix takes precedence over the type: a lesson "rhythm.s1.02"
    /// counts as rhythm, a game "read.noteflash" as reading music.
    public static func classify(kind: AttemptKind, refID: String) -> Skill {
        for skill in prefixed where refID.hasPrefix(skill.rawValue + ".") { return skill }
        switch kind {
        case .piece: return .repertoire
        case .lesson: return .lessons
        case .game, .exercise: return .other
        }
    }

    public var displayName: String {
        switch self {
        case .reading: return "Note Reading"
        case .rhythm: return "Rhythm"
        case .ear: return "Ear Training"
        case .chords: return "Chords"
        case .technique: return "Technique"
        case .repertoire: return "Pieces"
        case .lessons: return "Learning path"
        case .other: return "Other"
        }
    }

    public static func < (l: Skill, r: Skill) -> Bool {
        (allCases.firstIndex(of: l) ?? 0) < (allCases.firstIndex(of: r) ?? 0)
    }
}
