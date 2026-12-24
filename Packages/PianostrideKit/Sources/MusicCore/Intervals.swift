import Foundation

/// Diatonic quality of an interval (pure, small, large, diminished, augmented ...).
///
/// Why in addition to `Interval` (semitones)? `Interval` only describes the sound (listening training: "6
/// semitones"). For theory and reading music, the notation matters: C–F# is an excessive perfect fourth, C–G#
/// is a diminished perfect fifth, even though both sound the same. This can only be deduced from
/// `SpelledPitch`.
public enum IntervalQuality: String, Codable, Sendable, CaseIterable {
    case doublyDiminished, diminished, minor, perfect, major, augmented, doublyAugmented

    /// English quality according to the glossary ("Major Third", "Perfect Fifth").
    public var displayName: String {
        switch self {
        case .doublyDiminished: return "Doubly Diminished"
        case .diminished: return "Diminished"
        case .minor: return "Minor"
        case .perfect: return "Perfect"
        case .major: return "Major"
        case .augmented: return "Augmented"
        case .doublyAugmented: return "Doubly Augmented"
        }
    }

    /// Deprecated: same as `displayName`.

    /// Abbreviations as in English theory books: m3, M3, P5, A4, d5.
    public var shortSymbol: String {
        switch self {
        case .doublyDiminished: return "dd"
        case .diminished: return "d"
        case .minor: return "m"
        case .perfect: return "P"
        case .major: return "M"
        case .augmented: return "A"
        case .doublyAugmented: return "AA"
        }
    }
}

/// Named interval between two notated notes.
///
/// The direction is normalized (always from lower to higher pitch), because theory books name intervals that
/// way; whether it went downward is indicated by `isDescending`.
public struct IntervalName: Hashable, Sendable, CustomStringConvertible {
    /// Interval number: 1 = unison, 3 = third, 8 = octave, 10 = tenth …
    public var number: Int
    public var quality: IntervalQuality
    /// Half-tone interval (low → high). Can be negative in exotic notations (E♯–F♭).
    public var semitones: Int
    /// `true` if the second note is pitched lower than the first.
    public var isDescending: Bool

    /// Calculate the interval from `a` to `b`.
    public init(from a: SpelledPitch, to b: SpelledPitch) {
        // Arrange according to diatonic position; for the same stage (C–Cis) according to pitch, so that a
        // prime is never "reduced".
        let aFirst = a.diatonicIndex != b.diatonicIndex ? a.diatonicIndex < b.diatonicIndex : a.midi <= b.midi
        let (low, high) = aFirst ? (a, b) : (b, a)
        isDescending = !aFirst
        number = high.diatonicIndex - low.diatonicIndex + 1
        semitones = high.midi - low.midi
        quality = IntervalName.quality(number: number, semitones: semitones)
    }

    /// As a tuple: number, quality, display name (English, e.g., "Major Third").
    public static func between(_ a: SpelledPitch, _ b: SpelledPitch)
        -> (number: Int, quality: IntervalQuality, displayName: String) {
        let i = IntervalName(from: a, to: b)
        return (i.number, i.quality, i.displayName)
    }

    /// Stage within an octave (1…7); the octave itself counts as the 8th.
    public var simpleNumber: Int { number == 8 ? 8 : (number - 1) % 7 + 1 }

    /// Larger than an octave (ninth, tenth ...).
    public var isCompound: Bool { number > 8 }

    /// Display name according to the glossary, e.g., "Major Third", "Augmented Fourth", "Perfect Octave",
    /// "Minor Tenth".
    public var displayName: String {
        if let noun = IntervalName.numberNames[number] {
            return "\(quality.displayName) \(noun)"
        }
        // There are no more common single names beyond the Double Octave.
        let simple = (number - 1) % 7 + 1
        let octaves = (number - 1) / 7
        let noun = IntervalName.numberNames[simple] ?? "\(simple)"
        return "\(quality.displayName) \(noun) + \(octaves) Octaves"
    }

    /// Deprecated: same as `displayName`.

    /// Short form such as "M3", "P5", "A4", "m10".
    public var shortName: String { "\(quality.shortSymbol)\(number)" }

    public var description: String { displayName }

    static let numberNames: [Int: String] = [
        1: "Unison", 2: "Second", 3: "Third", 4: "Fourth", 5: "Fifth", 6: "Sixth", 7: "Seventh",
        8: "Octave", 9: "Ninth", 10: "Tenth", 11: "Eleventh", 12: "Twelfth", 13: "Thirteenth",
        14: "Fourteenth", 15: "Double Octave",
    ]

    /// Quality from the note and half-tones. The reference is the major scale over the lower note: the tonic,
    /// dominant, subdominant, and dominant are "pure" there, while all others are "major."
    static func quality(number: Int, semitones: Int) -> IntervalQuality {
        let simple = (number - 1) % 7 + 1
        let octaves = (number - 1) / 7
        let reference = [0, 2, 4, 5, 7, 9, 11][simple - 1] + 12 * octaves
        let diff = semitones - reference
        if [1, 4, 5].contains(simple) {
            switch diff {
            case ...(-2): return .doublyDiminished
            case -1: return .diminished
            case 0: return .perfect
            case 1: return .augmented
            default: return .doublyAugmented
            }
        }
        switch diff {
        case ...(-3): return .doublyDiminished
        case -2: return .diminished
        case -1: return .minor
        case 0: return .major
        case 1: return .augmented
        default: return .doublyAugmented
        }
    }
}

extension Chord {
    /// "Root Position", "1st Inversion", "2nd Inversion", "3rd Inversion".
    public var inversionName: String {
        switch inversion {
        case ...0: return "Root Position"
        case 1: return "1st Inversion"
        case 2: return "2nd Inversion"
        case 3: return "3rd Inversion"
        default: return "\(inversion)th Inversion"
        }
    }

    /// Display name according to the glossary, e.g., "C major", "A minor", "G dominant 7th", "B diminished",
    /// "C major with E in the bass".
    public var displayName: String {
        let root = PitchNaming.standard.letterName(SpelledPitch(rootStep, rootAlter, octave: 4))
        let name: String
        switch quality {
        case .major: name = "\(root) major"
        case .minor: name = "\(root) minor"
        case .diminished: name = "\(root) diminished"
        case .augmented: name = "\(root) augmented"
        case .sus2: name = "\(root) sus2"
        case .sus4: name = "\(root) sus4"
        case .dominant7: name = "\(root) Dominant 7th"
        case .major7: name = "\(root) Major 7th"
        case .minor7: name = "\(root) Minor 7th"
        case .power: name = "\(root) Power Chord"
        }
        if let b = bass {
            return name + " with " + PitchNaming.standard.letterName(SpelledPitch(b.step, b.alter, octave: 4)) + " in the bass"
        }
        return name
    }

    /// Deprecated: same as `displayName`.
}
