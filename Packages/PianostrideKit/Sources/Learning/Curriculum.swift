import Foundation
import MusicCore

// MARK: - Schema overview (for content authors)
//
// The learning path is A JSON file (content module, `Resources/Curriculum/curriculum.json`):
//
// { "version": 1, "stages": [ { "id": "s0", "number": 0, "title": "Arrival", "subtitle": "Week 1–2",
// "summary": "…", "helpLevel": "A", "finalLessonID": "s0.8", "lessons": [ { "id": "s0.1", "title": "Welcome
// to the Keyboard", "goal": "…", "strands": ["technique"], "estimatedMinutes": 8, "introducesCards":
// ["note:treble:C4", {"id": "term:mittleres-c", "label": "Middle C"}], "setupCard": "keyboard-assistent",
// // optional "isStageFinal": false,                       // optional, Default false "passRules": {
// "threeStarNoteAccuracy": 0.95 },  // optional, overwrites only the above "steps": [ { "type": "explain", …
// }, { "type": "play", … } ] } ] } ] }
//
// Rules (checked by `CurriculumValidator`):
// - Step IDs "s<n>", lesson IDs "s<n>.<m>" with m = 1, 2, 3 ... in file sequence.
// - Each stage names its final lesson in `finalLessonID`; only this one has `isStageFinal: true`.
// - Each lesson has at least one step. Step types and fields: see LessonStep.swift.
// - Unknown fields are an error (typing error protection). New fields require a new schema version
//   (`Curriculum.supportedVersion`).
// - Piece covers (`"scoreRef": {"piece": "ode-an-die-freude"}`) must exist in the Library.
// - Note examples are provided as TNT text in `snippetTNT`/`{"tnt": "…"}`; Learning does NOT learn them
//   (that's done by MusicIO), but only passes them through.

/// Ladder of reading aids (FEATURE-SPEC §5).
public enum HelpLevel: String, Codable, Sendable, CaseIterable, Comparable {
    /// Key lights up + fingering + note name in head.
    case a = "A"
    /// Fingering + note name.
    case b = "B"
    /// Fingering only at new places.
    case c = "C"
    /// Only notes.
    case d = "D"

    private var order: Int { HelpLevel.allCases.firstIndex(of: self) ?? 0 }
    public static func < (l: HelpLevel, r: HelpLevel) -> Bool { l.order < r.order }

    public var highlightsKeys: Bool { self == .a }
    public var showsNoteNames: Bool { self <= .b }
    public var showsFingering: Bool { self <= .b }
    public var showsFingeringAtNewPassages: Bool { self <= .c }

    /// A stage stricter (exams, reading check: "Helps a stage stricter").
    public var stricter: HelpLevel { HelpLevel.allCases[min(order + 1, HelpLevel.allCases.count - 1)] }
    /// A stage is mastered generously (fingering shown briefly after hesitating for > 3 s).
    public var looser: HelpLevel { HelpLevel.allCases[max(order - 1, 0)] }

    public var descriptionText: String {
        switch self {
        case .a: return "Key lights up, fingering and note name"
        case .b: return "Fingering and note name"
        case .c: return "Fingering only in new places"
        case .d: return "Notes Only"
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        guard let level = HelpLevel(rawValue: raw.uppercased()) else {
            throw CurriculumError(.invalidValue(field: "helpLevel", reason: "“\(raw)” – allowed are A, B, C, D."))
        }
        self = level
    }
}

/// The six strands that run through all stages (LEARNING PATH §1).
public enum Strand: String, Codable, Sendable, CaseIterable {
    case reading, rhythm, technique, ear, harmony, creative

    /// Name of the strand according to the glossary - the same everywhere (path, training, progress).
    public var displayName: String {
        switch self {
        case .reading: return "Note Reading"
        case .rhythm: return "Rhythm"
        case .technique: return "Technique"
        case .ear: return "Ear Training"
        case .harmony: return "Chords & Accompaniment"
        case .creative: return "Creativity"
        }
    }

    /// Deprecated: same as `displayName`.

    /// SF Symbol for the colored dots on the path map.
    public var symbolName: String {
        switch self {
        case .reading: return "book"
        case .rhythm: return "metronome"
        case .technique: return "hand.raised"
        case .ear: return "ear"
        case .harmony: return "pianokeys"
        case .creative: return "sparkles"
        }
    }
}

/// A fact card that introduces a lesson and is then repeated.
///
/// JSON: either only the ID as text (`"note:treble:C4"`) or an object `{"id": "chord:Am", "label":
/// "A minor chord"}`. Valid IDs: see `CardID`.
public struct CardSpec: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Optional display; otherwise, `CardID` generates a German title.
    public var label: String?

    public init(id: String, label: String? = nil) {
        self.id = id
        self.label = label
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case id, label }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            self.init(id: text)
            return
        }
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), label: try c.decodeIfPresent(String.self, forKey: .label))
    }

    public func encode(to encoder: Encoder) throws {
        if label == nil {
            var c = encoder.singleValueContainer()
            try c.encode(id)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(label, forKey: .label)
        }
    }

    /// Display title.
    public var title: String { label ?? CardID(id)?.titleText ?? id }
}

// MARK: - Curriculum

/// The entire learning path.
public struct Curriculum: Codable, Hashable, Sendable {
    /// The highest schema version that this app can read.
    public static let supportedVersion = 1

    public var version: Int
    public var stages: [Stage]

    public init(version: Int = Curriculum.supportedVersion, stages: [Stage]) {
        self.version = version
        self.stages = stages
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case version, stages }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try withLocation("Learning path") { try c.decode(Int.self, forKey: .version) }
        guard version <= Curriculum.supportedVersion, version >= 1 else {
            throw CurriculumError(.unsupportedVersion(found: version, supported: Curriculum.supportedVersion))
        }
        self.version = version
        self.stages = try withLocation("Learning path") { try c.decode([Stage].self, forKey: .stages) }
    }

    /// Loads a learning path from JSON data. Throws `CurriculumError` with a German location specification.
    public static func load(from data: Data) throws -> Curriculum {
        do {
            return try JSONDecoder().decode(Curriculum.self, from: data)
        } catch let error as CurriculumError {
            throw error
        } catch let error as DecodingError {
            throw CurriculumError(decodingError: error)
        } catch {
            throw CurriculumError(.malformedJSON(error.localizedDescription))
        }
    }

    /// Loads and validates in one step (error → `CurriculumError.Kind.validationFailed`).
    public static func loadValidated(from data: Data, knownPieceIDs: Set<String>? = nil) throws -> Curriculum {
        let curriculum = try load(from: data)
        try CurriculumValidator(knownPieceIDs: knownPieceIDs).validateOrThrow(curriculum)
        return curriculum
    }

    /// JSON with sorted keys (stable diffs in Git).
    public func jsonData(prettyPrinted: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys]
        return try encoder.encode(self)
    }

    // MARK: Queries

    public var allLessons: [Lesson] { stages.flatMap(\.lessons) }

    public func lesson(id: String) -> Lesson? { allLessons.first { $0.id == id } }

    public func stage(id: String) -> Stage? { stages.first { $0.id == id } }

    public func stage(containing lessonID: String) -> Stage? {
        stages.first { $0.lessons.contains { $0.id == lessonID } }
    }

    /// Lesson immediately after `lessonID` throughout the path (across grade levels).
    public func lesson(after lessonID: String) -> Lesson? {
        let all = allLessons
        guard let i = all.firstIndex(where: { $0.id == lessonID }), i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    public func lesson(before lessonID: String) -> Lesson? {
        let all = allLessons
        guard let i = all.firstIndex(where: { $0.id == lessonID }), i > 0 else { return nil }
        return all[i - 1]
    }

    /// All fact cards that have been introduced up to and including `lessonID`.
    public func cardsIntroduced(through lessonID: String) -> [CardSpec] {
        var out: [CardSpec] = []
        var seen = Set<String>()
        for lesson in allLessons {
            for card in lesson.introducesCards where seen.insert(card.id).inserted { out.append(card) }
            if lesson.id == lessonID { break }
        }
        return out
    }
}

// MARK: - Stage

/// A stage of the learning path (0–8).
public struct Stage: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var number: Int
    public var title: String
    public var subtitle: String
    public var summary: String
    /// Standard of the help guides in this stage (individual steps may vary).
    public var helpLevel: HelpLevel
    /// Lessons in a fixed order.
    public var lessons: [Lesson]
    /// Closing lesson (closing piece); ★★ in it the next stage opens.
    public var finalLessonID: String

    public init(id: String, number: Int, title: String, subtitle: String = "", summary: String = "",
                helpLevel: HelpLevel, lessons: [Lesson], finalLessonID: String) {
        self.id = id
        self.number = number
        self.title = title
        self.subtitle = subtitle
        self.summary = summary
        self.helpLevel = helpLevel
        self.lessons = lessons
        self.finalLessonID = finalLessonID
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, number, title, subtitle, summary, helpLevel, lessons, finalLessonID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let index = decoder.codingPath.last?.intValue.map { $0 + 1 }
        let fallbackName = "Stage no. \(index.map(String.init) ?? "?")"
        let id = (try? c.decode(String.self, forKey: .id)) ?? ""
        let name = id.isEmpty ? fallbackName : "Stage \(id)"
        do {
            try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
            self.id = try c.decode(String.self, forKey: .id)
            number = try c.decode(Int.self, forKey: .number)
            title = try c.decode(String.self, forKey: .title)
            subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
            summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
            helpLevel = try c.decode(HelpLevel.self, forKey: .helpLevel)
            lessons = try c.decode([Lesson].self, forKey: .lessons)
            finalLessonID = try c.decode(String.self, forKey: .finalLessonID)
        } catch {
            throw locatedError(error, name)
        }
    }

    public var finalLesson: Lesson? { lessons.first { $0.id == finalLessonID } }
}

// MARK: - Lesson

/// A lesson: goal, strands and a sequence of blocks (steps).
public struct Lesson: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// What one can do afterwards (one sentence).
    public var goal: String
    public var strands: [Strand]
    public var estimatedMinutes: Int
    public var steps: [LessonStep]
    /// Facts that will be repeated from this lesson.
    public var introducesCards: [CardSpec]
    /// ID of a setup card (keyboard setting) that appears before the lesson.
    public var setupCard: String?
    public var isStageFinal: Bool
    /// Overwrites the standard star thresholds only for this lesson.
    public var passRules: PassRules?

    public init(id: String, title: String, goal: String = "", strands: [Strand], estimatedMinutes: Int = 10,
                steps: [LessonStep], introducesCards: [CardSpec] = [], setupCard: String? = nil,
                isStageFinal: Bool = false, passRules: PassRules? = nil) {
        self.id = id
        self.title = title
        self.goal = goal
        self.strands = strands
        self.estimatedMinutes = estimatedMinutes
        self.steps = steps
        self.introducesCards = introducesCards
        self.setupCard = setupCard
        self.isStageFinal = isStageFinal
        self.passRules = passRules
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, goal, strands, estimatedMinutes, steps, introducesCards, setupCard, isStageFinal, passRules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let index = decoder.codingPath.last?.intValue.map { $0 + 1 }
        let id = (try? c.decode(String.self, forKey: .id)) ?? ""
        let name = id.isEmpty ? "Lesson no. \(index.map(String.init) ?? "?")" : "Lesson \(id)"
        do {
            try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
            self.id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
            strands = try c.decodeIfPresent([Strand].self, forKey: .strands) ?? []
            estimatedMinutes = try c.decodeIfPresent(Int.self, forKey: .estimatedMinutes) ?? 10
            introducesCards = try c.decodeIfPresent([CardSpec].self, forKey: .introducesCards) ?? []
            setupCard = try c.decodeIfPresent(String.self, forKey: .setupCard)
            isStageFinal = try c.decodeIfPresent(Bool.self, forKey: .isStageFinal) ?? false
            passRules = try c.decodeIfPresent(PassRules.self, forKey: .passRules)
            // Go through the steps individually so the error message includes the step number and type.
            var stepsContainer = try c.nestedUnkeyedContainer(forKey: .steps)
            var steps: [LessonStep] = []
            while !stepsContainer.isAtEnd {
                let elementDecoder = try stepsContainer.superDecoder()
                let typeName = (try? elementDecoder.container(keyedBy: AnyCodingKey.self)
                    .decode(String.self, forKey: AnyCodingKey("type"))) ?? "without type"
                let step = try withLocation("Step \(steps.count + 1) (\(typeName))") {
                    try LessonStep(from: elementDecoder)
                }
                steps.append(step)
            }
            self.steps = steps
        } catch {
            throw locatedError(error, name)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(goal, forKey: .goal)
        try c.encode(strands, forKey: .strands)
        try c.encode(estimatedMinutes, forKey: .estimatedMinutes)
        try c.encode(steps, forKey: .steps)
        if !introducesCards.isEmpty { try c.encode(introducesCards, forKey: .introducesCards) }
        try c.encodeIfPresent(setupCard, forKey: .setupCard)
        if isStageFinal { try c.encode(isStageFinal, forKey: .isStageFinal) }
        try c.encodeIfPresent(passRules, forKey: .passRules)
    }

    /// Effective star thresholds (lesson overrides the standard).
    public var effectivePassRules: PassRules { passRules ?? .standard }

    /// (stage, number) from the ID "s<n>.<m>".
    public var parsedID: (stage: Int, number: Int)? { LessonID.parse(id) }

    public var requiredStepIndices: [Int] { steps.indices.filter { steps[$0].isRequired } }

    /// All piece IDs that the lesson references.
    public var referencedPieceIDs: Set<String> {
        Set(steps.compactMap { $0.scoreRef?.pieceID })
    }

    /// Main strand (first mentioned) - for interleaving in the daily plan.
    public var primaryStrand: Strand? { strands.first }
}

/// Lesson IDs in the form "s<stage>.<Nr>".
public enum LessonID {
    public static func parse(_ id: String) -> (stage: Int, number: Int)? {
        guard id.hasPrefix("s") else { return nil }
        let parts = id.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let s = Int(parts[0]), let n = Int(parts[1]), s >= 0, n >= 1,
              String(s) == parts[0], String(n) == parts[1] else { return nil }
        return (s, n)
    }

    public static func make(stage: Int, number: Int) -> String { "s\(stage).\(number)" }

    /// Step ID "s<n>" → n.
    public static func parseStage(_ id: String) -> Int? {
        guard id.hasPrefix("s"), let n = Int(id.dropFirst()), n >= 0, "s\(n)" == id else { return nil }
        return n
    }
}

// MARK: - ScoreRef

/// Reference to notes: either directly as TNT text or to a piece of the Library.
///
/// JSON: `{"tnt": "…"}` or `{"piece": "ode-an-die-freude", "variant": "rh"}`. Why not have a score directly
/// in the learning path? TNT is readable by authors and is parsed by MusicIO; learning is deliberately not
/// dependent on MusicIO (only on MusicCore).
public enum ScoreRef: Codable, Hashable, Sendable {
    case inlineTNT(String)
    case piece(id: String, variant: String?)

    private enum CodingKeys: String, CodingKey, CaseIterable { case tnt, piece, variant }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tnt = try c.decodeIfPresent(String.self, forKey: .tnt)
        let piece = try c.decodeIfPresent(String.self, forKey: .piece)
        switch (tnt, piece) {
        case (let t?, nil):
            guard try c.decodeIfPresent(String.self, forKey: .variant) == nil else {
                throw CurriculumError(.invalidValue(field: "variant", reason: "“variant” is only allowed together with “piece”."))
            }
            self = .inlineTNT(t)
        case (nil, let p?):
            self = .piece(id: p, variant: try c.decodeIfPresent(String.self, forKey: .variant))
        case (nil, nil):
            throw CurriculumError(.missingField("tnt or piece"))
        default:
            throw CurriculumError(.invalidValue(field: "scoreRef", reason: "Give either “tnt” or “piece”, not both."))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .inlineTNT(let t): try c.encode(t, forKey: .tnt)
        case .piece(let id, let variant):
            try c.encode(id, forKey: .piece)
            try c.encodeIfPresent(variant, forKey: .variant)
        }
    }

    public var pieceID: String? {
        if case .piece(let id, _) = self { return id }
        return nil
    }

    /// Stable key (attempts of the same emergency text are considered together).
    public var key: String {
        switch self {
        case .inlineTNT(let t): return "tnt:" + String(SeededRandom.seed(from: t), radix: 16)
        case .piece(let id, let variant): return "piece:" + id + (variant.map { "#" + $0 } ?? "")
        }
    }
}

// MARK: - Practice mode

/// Player's practice modes (FEATURE-SPEC §5).
public enum PracticeMode: String, Codable, Sendable, CaseIterable {
    /// Waiting for the right tone.
    case wait
    /// Cursor runs at a steady pace, metronome.
    case tempo
    /// Guided practice: Section by section RH → LH → both, slowly → target tempo.
    case guided
    /// Run-through without stops throughout the entire piece (conclusion, medal).
    case runThrough

    /// Does the music continue at the same tempo (timing is being evaluated)?
    public var isTimed: Bool { self != .wait }

    public var displayName: String {
        switch self {
        case .wait: return "Wait Mode"
        case .tempo: return "Tempo Mode"
        case .guided: return "Guided Practice"
        case .runThrough: return "Run-Through"
        }
    }
}
