import Foundation

/// Chord types that appear in the learning path and the companion building block.
public enum ChordQuality: String, Codable, Sendable, CaseIterable {
    case major, minor, diminished, augmented, sus2, sus4, dominant7, major7, minor7, power

    /// Half-tone intervals from the root note.
    public var intervals: [Int] {
        switch self {
        case .major: return [0, 4, 7]
        case .minor: return [0, 3, 7]
        case .diminished: return [0, 3, 6]
        case .augmented: return [0, 4, 8]
        case .sus2: return [0, 2, 7]
        case .sus4: return [0, 5, 7]
        case .dominant7: return [0, 4, 7, 10]
        case .major7: return [0, 4, 7, 11]
        case .minor7: return [0, 3, 7, 10]
        case .power: return [0, 7]
        }
    }

    /// Diatonic intervals of the chord tones (for notation).
    var diatonicSteps: [Int] {
        switch self {
        case .sus2: return [0, 1, 4]
        case .sus4: return [0, 3, 4]
        case .dominant7, .major7, .minor7: return [0, 2, 4, 6]
        case .power: return [0, 4]
        default: return [0, 2, 4]
        }
    }

    public var symbolSuffix: String {
        switch self {
        case .major: return ""
        case .minor: return "m"
        case .diminished: return "dim"
        case .augmented: return "aug"
        case .sus2: return "sus2"
        case .sus4: return "sus4"
        case .dominant7: return "7"
        case .major7: return "maj7"
        case .minor7: return "m7"
        case .power: return "5"
        }
    }

    /// Advertisement name according to glossary (English technical terms).
    public var displayName: String {
        switch self {
        case .major: return "major"
        case .minor: return "minor"
        case .diminished: return "diminished"
        case .augmented: return "augmented"
        case .sus2: return "sus2"
        case .sus4: return "sus4"
        case .dominant7: return "Dominant 7th"
        case .major7: return "Major 7th"
        case .minor7: return "Minor 7th"
        case .power: return "Power Chord"
        }
    }

    /// Deprecated: same as `displayName`.
}

/// A chord with root note (notation without octave), type and inversion.
public struct Chord: Hashable, Codable, Sendable, CustomStringConvertible {
    public var rootStep: Step
    public var rootAlter: Int
    public var quality: ChordQuality
    /// 0 = root position, 1 = 1st inversion (third in the bass), 2 = 2nd inversion (fifth in the bass).
    public var inversion: Int
    /// Optional bass tone with slash chords ("C/E").
    public var bass: (step: Step, alter: Int)? {
        get { bassStep.map { ($0, bassAlter) } }
        set { bassStep = newValue?.step; bassAlter = newValue?.alter ?? 0 }
    }
    private var bassStep: Step?
    private var bassAlter: Int = 0

    public init(root: Step, alter: Int = 0, quality: ChordQuality, inversion: Int = 0) {
        self.rootStep = root
        self.rootAlter = alter
        self.quality = quality
        self.inversion = inversion
    }

    public static func == (l: Chord, r: Chord) -> Bool {
        l.rootStep == r.rootStep && l.rootAlter == r.rootAlter && l.quality == r.quality
            && l.inversion == r.inversion && l.bassStep == r.bassStep && l.bassAlter == r.bassAlter
    }

    public func hash(into h: inout Hasher) {
        h.combine(rootStep); h.combine(rootAlter); h.combine(quality); h.combine(inversion)
        h.combine(bassStep); h.combine(bassAlter)
    }

    /// Pitch classes 0–11.
    public var pitchClasses: Set<Int> {
        let root = (rootStep.semitone + rootAlter + 12) % 12
        var s = Set(quality.intervals.map { (root + $0) % 12 })
        if let b = bassStep { s.insert((b.semitone + bassAlter + 12) % 12) }
        return s
    }

    /// Chord tones as notated pitches starting from an octave, with inversion.
    public func voicing(octave: Int) -> [SpelledPitch] {
        let rootPitch = SpelledPitch(rootStep, rootAlter, octave: octave)
        var tones: [SpelledPitch] = zip(quality.intervals, quality.diatonicSteps).map { semis, dia in
            let idx = rootStep.rawValue + dia
            let step = Step(rawValue: idx % 7)!
            let oct = octave + idx / 7
            let natural = SpelledPitch(step, 0, octave: oct)
            return SpelledPitch(step, rootPitch.midi + semis - natural.midi, octave: oct)
        }
        for _ in 0..<min(inversion, tones.count - 1) {
            var first = tones.removeFirst()
            first.octave += 1
            tones.append(first)
        }
        if let b = bassStep {
            var bassPitch = SpelledPitch(b, bassAlter, octave: octave)
            while bassPitch.midi >= tones[0].midi { bassPitch.octave -= 1 }
            tones.insert(bassPitch, at: 0)
        }
        return tones
    }

    public var symbol: String {
        let name = PitchNaming.international.letterName(SpelledPitch(rootStep, rootAlter, octave: 4))
            .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        var s = name + quality.symbolSuffix
        if let b = bassStep {
            s += "/" + PitchNaming.international.letterName(SpelledPitch(b, bassAlter, octave: 4))
                .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        }
        return s
    }

    public var description: String { symbol }

    /// Parses chord symbols such as "C", "Am", "F#m7", "Bbmaj7", "Gsus4", "C/E", "Ddim".
    public init?(symbol: String) {
        var rest = Substring(symbol.trimmingCharacters(in: .whitespaces))
        guard let first = rest.first, let step = Step(letter: first), first != "H", first != "h" else { return nil }
        rest = rest.dropFirst()
        var alter = 0
        if rest.first == "#" || rest.first == "♯" { alter = 1; rest = rest.dropFirst() }
        else if rest.first == "b" || rest.first == "♭" { alter = -1; rest = rest.dropFirst() }
        var bassPart: Substring?
        if let slash = rest.firstIndex(of: "/") {
            bassPart = rest[rest.index(after: slash)...]
            rest = rest[..<slash]
        }
        let suffix = String(rest)
        let table: [(String, ChordQuality)] = [
            ("maj7", .major7), ("m7", .minor7), ("min7", .minor7), ("dim", .diminished), ("°", .diminished),
            ("aug", .augmented), ("+", .augmented), ("sus2", .sus2), ("sus4", .sus4), ("sus", .sus4),
            ("7", .dominant7), ("m", .minor), ("min", .minor), ("5", .power), ("", .major),
        ]
        guard let q = table.first(where: { $0.0 == suffix })?.1 else { return nil }
        self.init(root: step, alter: alter, quality: q)
        if let bp = bassPart, let bf = bp.first, let bs = Step(letter: bf) {
            var ba = 0
            if bp.dropFirst().first == "#" { ba = 1 } else if bp.dropFirst().first == "b" { ba = -1 }
            self.bassStep = bs
            self.bassAlter = ba
        }
    }

    // Codable via the icon (readable content files).
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        let parts = raw.split(separator: "@")
        guard let first = parts.first, var chord = Chord(symbol: String(first)) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown chord symbol \(raw)")
        }
        if parts.count > 1, let inv = Int(parts[1]) { chord.inversion = inv }
        self = chord
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(inversion == 0 ? symbol : symbol + "@\(inversion)")
    }
}

/// Scale types.
public enum ScaleType: String, Codable, Sendable, CaseIterable {
    case major, naturalMinor, harmonicMinor, majorPentatonic, minorPentatonic, blues, chromatic

    public var intervals: [Int] {
        switch self {
        case .major: return [0, 2, 4, 5, 7, 9, 11]
        case .naturalMinor: return [0, 2, 3, 5, 7, 8, 10]
        case .harmonicMinor: return [0, 2, 3, 5, 7, 8, 11]
        case .majorPentatonic: return [0, 2, 4, 7, 9]
        case .minorPentatonic: return [0, 3, 5, 7, 10]
        case .blues: return [0, 3, 5, 6, 7, 10]
        case .chromatic: return Array(0..<12)
        }
    }

    /// Display name according to the glossary, e.g., "major", "harmonic minor", "major pentatonic", "Blues
    /// Scale" (major/minor minor as in "C major").
    public var displayName: String {
        switch self {
        case .major: return "major"
        case .naturalMinor: return "natural minor"
        case .harmonicMinor: return "harmonic minor"
        case .majorPentatonic: return "major pentatonic"
        case .minorPentatonic: return "minor pentatonic"
        case .blues: return "Blues Scale"
        case .chromatic: return "Chromatic Scale"
        }
    }

    /// Deprecated: same as `displayName`.
}

/// Intervals (for hearing training and theory).
public enum Interval: Int, Codable, Sendable, CaseIterable {
    case unison = 0, minorSecond, majorSecond, minorThird, majorThird, perfectFourth, tritone,
         perfectFifth, minorSixth, majorSixth, minorSeventh, majorSeventh, octave

    /// Advertisement name according to the glossary, e.g., "Major Third", "Perfect Fifth".
    public var displayName: String {
        ["Unison", "Minor Second", "Major Second", "Minor Third", "Major Third", "Perfect Fourth", "Tritone",
         "Perfect Fifth", "Minor Sixth", "Major Sixth", "Minor Seventh", "Major Seventh", "Octave"][rawValue]
    }

    /// Deprecated: same as `displayName`.
}

/// Chord steps in a key (for chord progressions such as I–V–vi–IV).
public enum RomanNumeral {
    /// Chord on stage `degree` (based on 1) of the major or minor key.
    public static func chord(degree: Int, in key: KeySignature) -> Chord {
        let tonic = key.tonic
        let idx = tonic.step.rawValue + degree - 1
        let step = Step(rawValue: idx % 7)!
        let alter = key.alter(for: step)
        let majorQualities: [ChordQuality] = [.major, .minor, .minor, .major, .major, .minor, .diminished]
        let minorQualities: [ChordQuality] = [.minor, .diminished, .major, .minor, .minor, .major, .major]
        let q = (key.mode == .major ? majorQualities : minorQualities)[(degree - 1) % 7]
        return Chord(root: step, alter: alter, quality: q)
    }
}
