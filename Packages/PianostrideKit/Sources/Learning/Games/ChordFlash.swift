import Foundation
import MusicCore

/// Chord flash settings. JSON (learning path `parameters`), all fields optional: `{"level": 2,
/// "requireInversion": false, "mode": "seconds60", "chords": ["C", "Am"]}`.
public struct ChordFlashConfig: Codable, Hashable, Sendable {
    /// Chord vocabulary 1–5 (see `ChordFlashVocabulary`).
    public var level: Int
    /// Reversal (base tone) is required. From stage 5 onwards.
    public var requireInversion: Bool
    public var mode: NoteFlashMode
    /// Own stock (chord symbols) instead of stage, e.g., the chords of a song.
    public var chords: [String]?

    public init(level: Int = 1, requireInversion: Bool = false, mode: NoteFlashMode = .seconds60, chords: [String]? = nil) {
        self.level = level
        self.requireInversion = requireInversion
        self.mode = mode
        self.chords = chords
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case level, requireInversion, mode, chords }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.value(.level, default: 1)
        requireInversion = try c.value(.requireInversion, default: false)
        mode = try c.value(.mode, default: .seconds60)
        chords = try c.decodeIfPresent([String].self, forKey: .chords)
        guard ChordFlashVocabulary.levels.contains(level) else {
            throw CurriculumError(.invalidValue(field: "level", reason: "\(level) – allowed are 1 to \(ChordFlashVocabulary.levels.upperBound)."))
        }
        for s in chords ?? [] where TheoryNames.progressionChord(s, in: .cMajor) == nil || TheoryNames.romanNumeral(s, in: .cMajor) != nil {
            throw CurriculumError(.invalidValue(field: "chords", reason: "“\(s)” is not a chord symbol like “Am” or “G7”."))
        }
    }

    /// Is an inversion effectively required?
    public var inversionRequired: Bool { requireInversion || level >= 5 }

    public var bestScoreKey: String {
        let pool = chords.map { $0.joined(separator: ",") } ?? "L\(level)"
        return "chordFlash:\(mode.rawValue):\(pool):\(inversionRequired ? "inv" : "root")"
    }

    /// Effective chord vocabulary.
    public func vocabulary() -> [Chord] {
        if let chords {
            let parsed = chords.compactMap { TheoryNames.progressionChord($0, in: .cMajor) }
            if !parsed.isEmpty { return parsed }
        }
        return ChordFlashVocabulary.chords(level: level)
    }
}

/// Chord inventory per stage (FEATURE-SPEC §8.4): C, F, G → + Am, Dm, Em → + D, A, E, B♭ → Minor/seventh
/// chords → Inversions.
public enum ChordFlashVocabulary {
    public static let levels: ClosedRange<Int> = 1...5

    private static let tiers: [[String]] = [
        ["C", "F", "G"],
        ["Am", "Dm", "Em"],
        ["D", "A", "E", "Bb"],
        ["Cm", "Fm", "Gm", "Bm", "G7", "C7", "D7", "A7", "E7", "Am7", "Dm7", "Em7"],
    ]

    public static func chords(level: Int) -> [Chord] {
        let n = min(max(1, level), tiers.count)
        return tiers.prefix(n).flatMap { $0 }.compactMap { Chord(symbol: $0) }
    }
}

/// An chord exercise.
public struct ChordFlashTask: Codable, Hashable, Sendable {
    public var chord: Chord
    /// Is the inversion (bass tone) part of the task?
    public var requireInversion: Bool

    /// Displayed chord symbol, international (B instead of H, B♭), with inversion as the bass note ("C/E").
    public var displaySymbol: String {
        let root = PitchNaming.standard.letterName(SpelledPitch(chord.rootStep, chord.rootAlter, octave: 4))
        var s = root + chord.quality.symbolSuffix
        if requireInversion, chord.inversion > 0 {
            let tones = chord.voicing(octave: 4)
            if let bass = tones.first { s += "/" + PitchNaming.standard.letterName(bass) }
        }
        return s
    }

    /// Deprecated: same as `displaySymbol`.
}

/// Generates chord exercises without direct repetition.
public struct ChordFlashGenerator: Sendable {
    public let config: ChordFlashConfig
    public let vocabulary: [Chord]
    private var rng: SeededRandom
    private var last: Chord?

    public init(config: ChordFlashConfig, seed: UInt64) {
        self.config = config
        self.vocabulary = config.vocabulary()
        self.rng = SeededRandom(seed: seed)
    }

    public mutating func next() -> ChordFlashTask? {
        guard !vocabulary.isEmpty else { return nil }
        var chord: Chord
        var tries = 0
        repeat {
            chord = rng.pick(vocabulary) ?? vocabulary[0]
            if config.inversionRequired {
                chord.inversion = rng.nextInt(in: 0...(chord.quality.intervals.count - 1))
            }
            tries += 1
        } while chord == last && tries < 20 && (vocabulary.count > 1 || config.inversionRequired)
        last = chord
        return ChordFlashTask(chord: chord, requireInversion: config.inversionRequired)
    }
}

/// Result of an chord test.
public struct ChordCheck: Hashable, Sendable {
    public var isCorrect: Bool
    /// Missing pitch classes (0–11).
    public var missing: Set<Int>
    /// Excessive tone classes.
    public var extra: Set<Int>
    /// Base tone is correct (none if not requested).
    public var bassCorrect: Bool?
}

/// Checks played notes against a chord as a set of pitch classes.
///
/// Why tone classes instead of exact MIDI numbers? Whether you play C-E-G in the third or fourth octave or
/// double a note is musically equivalent; furthermore, microphone detection is the least reliable for
/// octaves. The inversion only checks the lowest note.
public enum ChordFlashChecker {
    public static func pitchClass(_ midi: Int) -> Int { ((midi % 12) + 12) % 12 }

    /// Expected base tone class of a chord (slash bass or inversion).
    public static func expectedBass(_ chord: Chord) -> Int {
        if let b = chord.bass { return pitchClass(b.step.semitone + b.alter) }
        let root = chord.rootStep.semitone + chord.rootAlter
        let intervals = chord.quality.intervals
        let index = min(max(0, chord.inversion), intervals.count - 1)
        return pitchClass(root + intervals[index])
    }

    public static func check(_ chord: Chord, played: [Int], requireInversion: Bool = false) -> ChordCheck {
        let target = chord.pitchClasses
        let got = Set(played.map(pitchClass))
        let missing = target.subtracting(got)
        let extra = got.subtracting(target)
        var bassOK: Bool?
        if requireInversion {
            bassOK = played.min().map { pitchClass($0) == expectedBass(chord) } ?? false
        }
        let ok = !played.isEmpty && missing.isEmpty && extra.isEmpty && (bassOK ?? true)
        return ChordCheck(isCorrect: ok, missing: missing, extra: extra, bassCorrect: bassOK)
    }
}
