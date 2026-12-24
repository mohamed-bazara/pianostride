import Foundation
import MusicCore

// MARK: - Step types (JSON discriminator "type")
//
// Each step is a JSON object with "type" and the fields of the respective type on the same level (no nested
// "payload"), e.g., {"type": "play", "title": "Right Hand", "scoreRef": {"piece": "ode", "mode": "wait"}}.
//
// | type       | required fields                       | optional fields (default)                                    |
// |------------|---------------------------------------|--------------------------------------------------------------|
// | explain    | title, paragraphs                     | animation, snippetTNT                                        |
// | listen     | title, scoreRef                       | hands ("both"), tempoPercent (100), measures, required (false)|
// | play       | title, scoreRef, mode                 | hands ("both"), tempoPercent (100), targetTempoPercent (100), |
// |            |                                       | measures, helpLevel, metronome (mode ≠ wait), countInBars     |
// |            |                                       | (default of the stage), required (true)                       |
// | findKeys   | title, instruction, targets           | ordered (true), anyOctave (false), required (true)           |
// | quiz       | question + (answers & correctIndex    | explanation, anyOctave (false), required (true)              |
// |            |   OR answerMIDI)                      |                                                              |
// | ear        | kind                                  | title, level (1), count (5), required (true)                 |
// | rhythm     | patternTNT ODER generatorLevel        | title, mode ("listenAndRepeat"), count (4), required (true)  |
// | game       | game                                  | title, parameters (object), targetScore, required (false)    |
// | improvise  | scale, tonic, backing                 | title, bars (8), callAndResponse (false), tempo (80),        |
// |            |                                       | required (false)                                             |
// | accompany  | progression, pattern                  | title, key ("C"), tempo (80), bars (8), required (true)      |
// | setup      | cardID                                | title                                                        |
//
// Note pitches (targets, answerMIDI) may be specified as a MIDI number (60) or as a name ("C4", "F#3",
// "Bb2"). Beat ranges (measures) as [3, 4] or "3-4"; these refer to the printed measure numbers
// (`MeasureInfo.number`), and a pickup usually has the number 0.

/// Discriminator of step types.
public enum StepType: String, Codable, Sendable, CaseIterable {
    case explain, listen, play, findKeys, quiz, ear, rhythm, game, improvise, accompany, setup
}

/// A block of a lesson.
public enum LessonStep: Codable, Hashable, Sendable {
    case explain(ExplainCard)
    case listen(ListenStep)
    case play(PlayStep)
    case findKeys(FindKeysStep)
    case quiz(QuizStep)
    case ear(EarStep)
    case rhythm(RhythmStep)
    case game(GameStep)
    case improvise(ImproviseStep)
    case accompany(AccompanyStep)
    case setup(SetupStep)

    public var type: StepType {
        switch self {
        case .explain: return .explain
        case .listen: return .listen
        case .play: return .play
        case .findKeys: return .findKeys
        case .quiz: return .quiz
        case .ear: return .ear
        case .rhythm: return .rhythm
        case .game: return .game
        case .improvise: return .improvise
        case .accompany: return .accompany
        case .setup: return .setup
        }
    }

    /// Display title.
    public var title: String {
        switch self {
        case .explain(let s): return s.title
        case .listen(let s): return s.title
        case .play(let s): return s.title
        case .findKeys(let s): return s.title
        case .quiz(let s): return s.question
        case .ear(let s): return s.displayTitle
        case .rhythm(let s): return s.displayTitle
        case .game(let s): return s.displayTitle
        case .improvise(let s): return s.displayTitle
        case .accompany(let s): return s.displayTitle
        case .setup(let s): return s.title ?? "Set Up Keyboard"
        }
    }

    /// Mandatory step? Explanation cards and setup cards are always mandatory (≤ 60 s, not skipable according
    /// to FEATURE-SPEC §13); otherwise, the `required` field determines this.
    public var isRequired: Bool {
        switch self {
        case .explain, .setup: return true
        case .listen(let s): return s.required
        case .play(let s): return s.required
        case .findKeys(let s): return s.required
        case .quiz(let s): return s.required
        case .ear(let s): return s.required
        case .rhythm(let s): return s.required
        case .game(let s): return s.required
        case .improvise(let s): return s.required
        case .accompany(let s): return s.required
        }
    }

    public var scoreRef: ScoreRef? {
        switch self {
        case .listen(let s): return s.scoreRef
        case .play(let s): return s.scoreRef
        default: return nil
        }
    }

    /// Strang, to which the step contributes mainly (for statistics/radar).
    public var strand: Strand? {
        switch self {
        case .explain, .setup, .listen: return nil
        case .play, .findKeys: return .reading
        case .quiz: return .reading
        case .ear: return .ear
        case .rhythm: return .rhythm
        case .game(let g): return g.game.strand
        case .improvise: return .creative
        case .accompany: return .harmony
        }
    }

    private static let typeKey = AnyCodingKey("type")

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        guard c.contains(LessonStep.typeKey) else { throw CurriculumError(.missingField("type")) }
        let raw = try c.decode(String.self, forKey: LessonStep.typeKey)
        guard let type = StepType(rawValue: raw) else { throw CurriculumError(.unknownStepType(raw)) }
        switch type {
        case .explain: self = .explain(try ExplainCard(from: decoder))
        case .listen: self = .listen(try ListenStep(from: decoder))
        case .play: self = .play(try PlayStep(from: decoder))
        case .findKeys: self = .findKeys(try FindKeysStep(from: decoder))
        case .quiz: self = .quiz(try QuizStep(from: decoder))
        case .ear: self = .ear(try EarStep(from: decoder))
        case .rhythm: self = .rhythm(try RhythmStep(from: decoder))
        case .game: self = .game(try GameStep(from: decoder))
        case .improvise: self = .improvise(try ImproviseStep(from: decoder))
        case .accompany: self = .accompany(try AccompanyStep(from: decoder))
        case .setup: self = .setup(try SetupStep(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        try c.encode(type.rawValue, forKey: LessonStep.typeKey)
        // The fields of the type end up in the same JSON object as "type".
        switch self {
        case .explain(let s): try s.encode(to: encoder)
        case .listen(let s): try s.encode(to: encoder)
        case .play(let s): try s.encode(to: encoder)
        case .findKeys(let s): try s.encode(to: encoder)
        case .quiz(let s): try s.encode(to: encoder)
        case .ear(let s): try s.encode(to: encoder)
        case .rhythm(let s): try s.encode(to: encoder)
        case .game(let s): try s.encode(to: encoder)
        case .improvise(let s): try s.encode(to: encoder)
        case .accompany(let s): try s.encode(to: encoder)
        case .setup(let s): try s.encode(to: encoder)
        }
    }
}

/// Checks fields against the allowed keys (+ "type").
private func checkStepKeys<K: CodingKey & CaseIterable>(_ decoder: Decoder, _ keys: K.Type) throws {
    try rejectUnknownKeys(in: decoder, allowed: Set(K.allCases.map(\.stringValue)).union(["type"]))
}

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, default fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }

    /// MIDI number as a number or note name ("C4", "F#3").
    func decodeMIDIIfPresent(forKey key: Key) throws -> Int? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let n = try? decode(Int.self, forKey: key) { return n }
        let text = try decode(String.self, forKey: key)
        guard let p = SpelledPitch(text) else {
            throw CurriculumError(.invalidValue(field: key.stringValue, reason: "“\(text)” is not a note name like “C4” or “F#3”."))
        }
        return p.midi
    }

    func decodeMIDIList(forKey key: Key) throws -> [Int] {
        var list = try nestedUnkeyedContainer(forKey: key)
        var out: [Int] = []
        while !list.isAtEnd {
            if let n = try? list.decode(Int.self) { out.append(n); continue }
            let text = try list.decode(String.self)
            guard let p = SpelledPitch(text) else {
                throw CurriculumError(.invalidValue(field: key.stringValue, reason: "“\(text)” is not a note name like “C4”."))
            }
            out.append(p.midi)
        }
        return out
    }
}

// MARK: - Explain

/// Explanation card (≤ 60 s): the why, optionally with app animation and note example.
public struct ExplainCard: Codable, Hashable, Sendable {
    public var title: String
    public var paragraphs: [String]
    /// ID of an animation implemented in the app target (e.g., "sitting position", "thumb down").
    public var animation: String?
    /// Score example in TNT format (parsed by MusicIO, only forwarded here).
    public var snippetTNT: String?

    public init(title: String, paragraphs: [String], animation: String? = nil, snippetTNT: String? = nil) {
        self.title = title
        self.paragraphs = paragraphs
        self.animation = animation
        self.snippetTNT = snippetTNT
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case title, paragraphs, animation, snippetTNT }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        paragraphs = try c.decode([String].self, forKey: .paragraphs)
        animation = try c.decodeIfPresent(String.self, forKey: .animation)
        snippetTNT = try c.decodeIfPresent(String.self, forKey: .snippetTNT)
    }
}

// MARK: - Listen

/// Listen/Watch: The app plays, and the keys and notes light up.
public struct ListenStep: Codable, Hashable, Sendable {
    public var title: String
    public var scoreRef: ScoreRef
    public var hands: HandSelection
    public var tempoPercent: Double
    public var measures: ClosedRange<Int>?
    public var required: Bool

    public init(title: String, scoreRef: ScoreRef, hands: HandSelection = .both, tempoPercent: Double = 100,
                measures: ClosedRange<Int>? = nil, required: Bool = false) {
        self.title = title
        self.scoreRef = scoreRef
        self.hands = hands
        self.tempoPercent = tempoPercent
        self.measures = measures
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case title, scoreRef, hands, tempoPercent, measures, required }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        scoreRef = try c.decode(ScoreRef.self, forKey: .scoreRef)
        hands = try c.value(.hands, default: .both)
        tempoPercent = try c.value(.tempoPercent, default: 100)
        measures = try c.decodeMeasureRange(forKey: .measures)
        required = try c.value(.required, default: false)
    }
}

// MARK: - Play

/// Play in the Player (wait, tempo, guided mode, or run-through).
public struct PlayStep: Codable, Hashable, Sendable {
    public var title: String
    public var scoreRef: ScoreRef
    public var mode: PracticeMode
    public var hands: HandSelection
    /// Start tempo as a percentage of the piece tempo.
    public var tempoPercent: Double
    /// Target speed in percent (auto speed increases up to here; stars refer to this).
    public var targetTempoPercent: Double
    /// Printed measure numbers (nil = whole piece).
    public var measures: ClosedRange<Int>?
    /// Overwrites the help guides of stage.
    public var helpLevel: HelpLevel?
    public var metronome: Bool
    /// count-in in measures; nil = standard of the stage (`defaultCountInBars(stage:)`).
    public var countInBars: Int?
    public var required: Bool

    public init(title: String, scoreRef: ScoreRef, mode: PracticeMode, hands: HandSelection = .both,
                tempoPercent: Double = 100, targetTempoPercent: Double = 100, measures: ClosedRange<Int>? = nil,
                helpLevel: HelpLevel? = nil, metronome: Bool? = nil, countInBars: Int? = nil, required: Bool = true) {
        self.title = title
        self.scoreRef = scoreRef
        self.mode = mode
        self.hands = hands
        self.tempoPercent = tempoPercent
        self.targetTempoPercent = targetTempoPercent
        self.measures = measures
        self.helpLevel = helpLevel
        self.metronome = metronome ?? mode.isTimed
        self.countInBars = countInBars
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case title, scoreRef, mode, hands, tempoPercent, targetTempoPercent, measures, helpLevel, metronome,
             countInBars, required
    }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        scoreRef = try c.decode(ScoreRef.self, forKey: .scoreRef)
        mode = try c.decode(PracticeMode.self, forKey: .mode)
        hands = try c.value(.hands, default: .both)
        tempoPercent = try c.value(.tempoPercent, default: 100)
        targetTempoPercent = try c.value(.targetTempoPercent, default: 100)
        measures = try c.decodeMeasureRange(forKey: .measures)
        helpLevel = try c.decodeIfPresent(HelpLevel.self, forKey: .helpLevel)
        metronome = try c.value(.metronome, default: mode.isTimed)
        countInBars = try c.decodeIfPresent(Int.self, forKey: .countInBars)
        required = try c.value(.required, default: true)
    }

    /// count-in: stage 0–1 two measures, then one (FEATURE-SPEC §5).
    public static func defaultCountInBars(stage: Int) -> Int { stage <= 1 ? 2 : 1 }

    public func effectiveCountInBars(stage: Int) -> Int { countInBars ?? PlayStep.defaultCountInBars(stage: stage) }

    /// Indices (0-based) of the measures with the printed numbers `measures` in a score – for
    /// `Timeline(score:hands:measureRange:)`. nil if no range is set or the numbers are missing from the
    /// score.
    public func measureIndexRange(in score: Score) -> ClosedRange<Int>? {
        guard let measures else { return nil }
        let indices = score.measures.indices.filter { measures.contains(score.measures[$0].number) }
        guard let first = indices.first, let last = indices.last else { return nil }
        return first...last
    }
}

// MARK: - FindKeys

/// Find keys (screen keyboard, without notes): e.g., "all Cs from left to right".
public struct FindKeysStep: Codable, Hashable, Sendable {
    public var title: String
    public var instruction: String
    /// Target keys (MIDI 36–96).
    public var targets: [Int]
    /// Does the order have to be followed?
    public var ordered: Bool
    /// Does the same pitch class count in every octave (e.g., "any C")?
    public var anyOctave: Bool
    public var required: Bool

    public init(title: String, instruction: String, targets: [Int], ordered: Bool = true,
                anyOctave: Bool = false, required: Bool = true) {
        self.title = title
        self.instruction = instruction
        self.targets = targets
        self.ordered = ordered
        self.anyOctave = anyOctave
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case title, instruction, targets, ordered, anyOctave, required }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        instruction = try c.decode(String.self, forKey: .instruction)
        targets = try c.decodeMIDIList(forKey: .targets)
        ordered = try c.value(.ordered, default: true)
        anyOctave = try c.value(.anyOctave, default: false)
        required = try c.value(.required, default: true)
    }

    /// Does a played tone fit the goal?
    public func matches(played: Int, target: Int) -> Bool {
        anyOctave ? ((played - target) % 12 + 12) % 12 == 0 : played == target
    }

    /// Evaluates a played episode: proportion of found targets (0...1) and wrong notes.
    public func evaluate(played: [Int]) -> (found: Int, wrong: Int, complete: Bool) {
        var found = 0, wrong = 0
        if ordered {
            var next = 0
            for p in played where next < targets.count {
                if matches(played: p, target: targets[next]) { found += 1; next += 1 } else { wrong += 1 }
            }
        } else {
            var open = targets
            for p in played {
                if let i = open.firstIndex(where: { matches(played: p, target: $0) }) { open.remove(at: i); found += 1 }
                else { wrong += 1 }
            }
        }
        return (found, wrong, found == targets.count)
    }
}

// MARK: - Quiz

/// Quiz question: Answer by button (`answers` + `correctIndex`) OR by key (`answerMIDI`).
public struct QuizStep: Codable, Hashable, Sendable {
    public var question: String
    public var answers: [String]
    public var correctIndex: Int?
    public var explanation: String?
    /// Answer by pressing a key (e.g., "Where is the middle C?" → 60).
    public var answerMIDI: Int?
    /// With `answerMIDI`: every octave counts.
    public var anyOctave: Bool
    public var required: Bool

    public init(question: String, answers: [String] = [], correctIndex: Int? = nil, explanation: String? = nil,
                answerMIDI: Int? = nil, anyOctave: Bool = false, required: Bool = true) {
        self.question = question
        self.answers = answers
        self.correctIndex = correctIndex
        self.explanation = explanation
        self.answerMIDI = answerMIDI
        self.anyOctave = anyOctave
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case question, answers, correctIndex, explanation, answerMIDI, anyOctave, required
    }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        question = try c.decode(String.self, forKey: .question)
        answers = try c.value(.answers, default: [])
        correctIndex = try c.decodeIfPresent(Int.self, forKey: .correctIndex)
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation)
        answerMIDI = try c.decodeMIDIIfPresent(forKey: .answerMIDI)
        anyOctave = try c.value(.anyOctave, default: false)
        required = try c.value(.required, default: true)
    }

    public var isKeyAnswer: Bool { answerMIDI != nil }

    public func isCorrect(choice: Int) -> Bool { correctIndex == choice }

    public func isCorrect(midi: Int) -> Bool {
        guard let target = answerMIDI else { return false }
        return anyOctave ? ((midi - target) % 12 + 12) % 12 == 0 : midi == target
    }
}

// MARK: - Ear

/// Hearing development block (tasks generated by `EarTrainingGenerator`).
public struct EarStep: Codable, Hashable, Sendable {
    public var title: String?
    public var kind: EarTaskKind
    public var level: Int
    public var count: Int
    public var required: Bool

    public init(title: String? = nil, kind: EarTaskKind, level: Int = 1, count: Int = 5, required: Bool = true) {
        self.title = title
        self.kind = kind
        self.level = level
        self.count = count
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case title, kind, level, count, required }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        kind = try c.decode(EarTaskKind.self, forKey: .kind)
        level = try c.value(.level, default: 1)
        count = try c.value(.count, default: 5)
        required = try c.value(.required, default: true)
    }

    public var displayTitle: String { title ?? kind.displayName }
}

// MARK: - Rhythm

/// How a rhythm is practiced.
public enum RhythmExerciseMode: String, Codable, Sendable, CaseIterable {
    /// Listen → play on a key.
    case listenAndRepeat
    /// Read the rhythm in the single-line system → play.
    case read

    public var displayName: String { self == .read ? "Read Rhythm" : "Play back rhythm" }
}

/// Rhythm block: fixed rhythm (TNT) or generated (`RhythmPatternGenerator` level).
public struct RhythmStep: Codable, Hashable, Sendable {
    public var title: String?
    public var patternTNT: String?
    public var generatorLevel: Int?
    public var mode: RhythmExerciseMode
    public var count: Int
    public var required: Bool

    public init(title: String? = nil, patternTNT: String? = nil, generatorLevel: Int? = nil,
                mode: RhythmExerciseMode = .listenAndRepeat, count: Int = 4, required: Bool = true) {
        self.title = title
        self.patternTNT = patternTNT
        self.generatorLevel = generatorLevel
        self.mode = mode
        self.count = count
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case title, patternTNT, generatorLevel, mode, count, required }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        patternTNT = try c.decodeIfPresent(String.self, forKey: .patternTNT)
        generatorLevel = try c.decodeIfPresent(Int.self, forKey: .generatorLevel)
        mode = try c.value(.mode, default: .listenAndRepeat)
        count = try c.value(.count, default: 4)
        required = try c.value(.required, default: true)
        if (patternTNT == nil) == (generatorLevel == nil) {
            throw CurriculumError(.invalidValue(field: "patternTNT/generatorLevel",
                                                reason: "Give exactly one of the two."))
        }
    }

    public var displayTitle: String { title ?? mode.displayName }
}

// MARK: - Game

/// Games that appear as a lesson component.
public enum GameKind: String, Codable, Sendable, CaseIterable {
    case noteFlash, chordFlash, sightReading, readingCheck, scales

    public var displayName: String {
        switch self {
        case .noteFlash: return "Note Flash"
        case .chordFlash: return "Chord Flash"
        case .sightReading: return "Sight-Reading"
        case .readingCheck: return "Reading Check"
        case .scales: return "Scales & Technique"
        }
    }

    public var strand: Strand {
        switch self {
        case .noteFlash, .sightReading, .readingCheck: return .reading
        case .chordFlash: return .harmony
        case .scales: return .technique
        }
    }
}

/// Play as a block, with freely structured parameters.
///
/// `parameters` is typed and readable per game type, e.g., for the Note Flash `{"clef": "treble", "preset":
/// "cPosition", "mode": "seconds60"}` → `NoteFlashConfig`.
public struct GameStep: Codable, Hashable, Sendable {
    public var title: String?
    public var game: GameKind
    public var parameters: JSONValue?
    /// Target point number (points in the game) from which the block is considered "good".
    public var targetScore: Int?
    public var required: Bool

    public init(title: String? = nil, game: GameKind, parameters: JSONValue? = nil, targetScore: Int? = nil,
                required: Bool = false) {
        self.title = title
        self.game = game
        self.parameters = parameters
        self.targetScore = targetScore
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case title, game, parameters, targetScore, required }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        game = try c.decode(GameKind.self, forKey: .game)
        parameters = try c.decodeIfPresent(JSONValue.self, forKey: .parameters)
        targetScore = try c.decodeIfPresent(Int.self, forKey: .targetScore)
        required = try c.value(.required, default: false)
    }

    public var displayTitle: String { title ?? game.displayName }

    /// Read parameter type (nil if none are specified).
    public func decodeParameters<T: Decodable>(_ type: T.Type) throws -> T? {
        guard let parameters else { return nil }
        return try parameters.decode(T.self)
    }
}

// MARK: - Improvise

/// Improvisation about a accompaniment (feedback without right/wrong).
public struct ImproviseStep: Codable, Hashable, Sendable {
    public var title: String?
    public var scale: ScaleType
    /// International root note ("C", "F#", "Bb").
    public var tonic: String
    /// Chord progression of the accompaniment ("C G Am F" or "I V vi IV").
    public var backing: String
    public var bars: Int
    /// Call and Response: The app plays 2 measures, you respond 2 measures.
    public var callAndResponse: Bool
    public var tempo: Double
    public var required: Bool

    public init(title: String? = nil, scale: ScaleType, tonic: String, backing: String, bars: Int = 8,
                callAndResponse: Bool = false, tempo: Double = 80, required: Bool = false) {
        self.title = title
        self.scale = scale
        self.tonic = tonic
        self.backing = backing
        self.bars = bars
        self.callAndResponse = callAndResponse
        self.tempo = tempo
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case title, scale, tonic, backing, bars, callAndResponse, tempo, required
    }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        scale = try c.decode(ScaleType.self, forKey: .scale)
        tonic = try c.decode(String.self, forKey: .tonic)
        backing = try c.decode(String.self, forKey: .backing)
        bars = try c.value(.bars, default: 8)
        callAndResponse = try c.value(.callAndResponse, default: false)
        tempo = try c.value(.tempo, default: 80)
        required = try c.value(.required, default: false)
    }

    public var tonicPitchClass: Int? { TheoryNames.pitchClass(tonic) }
    public var backingTokens: [String] { TheoryNames.progressionTokens(backing) }

    /// Key of the accompaniment: Minor-type progressions (minor, minor pentatonic, blues) → minor, otherwise
    /// major. The stages in `backing` (`I V vi IV`) refer to this key.
    public var backingKey: KeySignature? {
        let minorish: Set<ScaleType> = [.naturalMinor, .harmonicMinor, .minorPentatonic, .blues]
        return TheoryNames.keySignature(tonic + (minorish.contains(scale) ? "m" : ""))
    }

    /// Resolved chords of the accompaniment (nil if an entry cannot be read).
    public var backingChords: [Chord]? {
        guard let key = backingKey else { return nil }
        let resolved = backingTokens.map { TheoryNames.progressionChord($0, in: key) }
        return resolved.contains { $0 == nil } ? nil : resolved.compactMap { $0 }
    }

    public var displayTitle: String {
        if let title { return title }
        let name = TheoryNames.pitch(tonic, octave: 4).map { PitchNaming.standard.letterName($0) } ?? tonic
        return "Improvise: \(name) \(scale.displayName)"
    }
}

// MARK: - Accompany

/// Accompanying block: Chord progression with accompanying pattern in the left hand.
public struct AccompanyStep: Codable, Hashable, Sendable {
    public var title: String?
    /// Chord symbols ("C", "Am") or steps ("I", "vi"). In JSON also as a text "I V vi IV".
    public var progression: [String]
    /// Key ("C", "Am", "F").
    public var key: String
    public var pattern: AccompanimentPattern
    public var tempo: Double
    public var bars: Int
    public var required: Bool

    public init(title: String? = nil, progression: [String], key: String = "C", pattern: AccompanimentPattern,
                tempo: Double = 80, bars: Int = 8, required: Bool = true) {
        self.title = title
        self.progression = progression
        self.key = key
        self.pattern = pattern
        self.tempo = tempo
        self.bars = bars
        self.required = required
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case title, progression, key, pattern, tempo, bars, required }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        if let text = try? c.decode(String.self, forKey: .progression) {
            progression = TheoryNames.progressionTokens(text)
        } else {
            progression = try c.decode([String].self, forKey: .progression)
        }
        key = try c.value(.key, default: "C")
        pattern = try c.decode(AccompanimentPattern.self, forKey: .pattern)
        tempo = try c.value(.tempo, default: 80)
        bars = try c.value(.bars, default: 8)
        required = try c.value(.required, default: true)
    }

    public var keySignature: KeySignature? { TheoryNames.keySignature(key) }

    /// Resolved chords (nil if an entry or the key signature is not readable).
    public var chords: [Chord]? {
        guard let k = keySignature else { return nil }
        let resolved = progression.map { TheoryNames.progressionChord($0, in: k) }
        return resolved.contains { $0 == nil } ? nil : resolved.compactMap { $0 }
    }

    public var displayTitle: String { title ?? "Accompany: " + progression.joined(separator: " – ") }
}

// MARK: - Setup

/// Setup card (keyboard setting), e.g. turn on panel sustain.
public struct SetupStep: Codable, Hashable, Sendable {
    public var cardID: String
    public var title: String?

    public init(cardID: String, title: String? = nil) {
        self.cardID = cardID
        self.title = title
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case cardID, title }

    public init(from decoder: Decoder) throws {
        try checkStepKeys(decoder, CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cardID = try c.decode(String.self, forKey: .cardID)
        title = try c.decodeIfPresent(String.self, forKey: .title)
    }
}
