import Foundation

/// Root tone (without signs). Raw values correspond to the order in the note system, so the "note line
/// spacing" is simply the difference of `step.rawValue`.
public enum Step: Int, CaseIterable, Codable, Sendable {
    case c = 0, d, e, f, g, a, b

    /// Half-tone interval from C of the same octave.
    public var semitone: Int { [0, 2, 4, 5, 7, 9, 11][rawValue] }

    public var letter: String { ["C", "D", "E", "F", "G", "A", "B"][rawValue] }

    public init?(letter: Character) {
        switch letter.uppercased() {
        case "C": self = .c
        case "D": self = .d
        case "E": self = .e
        case "F": self = .f
        case "G": self = .g
        case "A": self = .a
        case "B": self = .b
        // German H = international B (German "B" is B major B = Bb, see parser).
        case "H": self = .b
        default: return nil
        }
    }
}

/// Notated pitch with notation (root note + sign + octave).
///
/// Why not just MIDI numbers? Fis and Ges sound the same but are notated differently. Notation, note flash,
/// and theory require the spelling; tone recognition, on the other hand, works only with `midi`. Octave
/// numbering: scientific (C4 = middle C = MIDI 60).
public struct SpelledPitch: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public var step: Step
    /// -2 = double-b, -1 = b, 0 = natural, +1 = cross, +2 = double cross.
    public var alter: Int
    public var octave: Int

    public init(_ step: Step, _ alter: Int = 0, octave: Int) {
        self.step = step
        self.alter = alter
        self.octave = octave
    }

    public var midi: Int { (octave + 1) * 12 + step.semitone + alter }

    /// Diatonic position (C0 = 0, D0 = 1 …) for the vertical position in the musical system.
    public var diatonicIndex: Int { octave * 7 + step.rawValue }

    public static func < (l: SpelledPitch, r: SpelledPitch) -> Bool {
        l.midi != r.midi ? l.midi < r.midi : l.diatonicIndex < r.diatonicIndex
    }

    public var description: String { PitchNaming.international.name(self) }

    /// Standard notation for a MIDI number depending on the key signature (sharpened keys → sharps, flat keys
    /// → flats).
    public static func spelling(forMIDI midi: Int, preferFlats: Bool = false) -> SpelledPitch {
        let pc = ((midi % 12) + 12) % 12
        let octave = midi / 12 - 1
        let sharpTable: [(Step, Int)] = [(.c, 0), (.c, 1), (.d, 0), (.d, 1), (.e, 0), (.f, 0),
                                         (.f, 1), (.g, 0), (.g, 1), (.a, 0), (.a, 1), (.b, 0)]
        let flatTable: [(Step, Int)] = [(.c, 0), (.d, -1), (.d, 0), (.e, -1), (.e, 0), (.f, 0),
                                        (.g, -1), (.g, 0), (.a, -1), (.a, 0), (.b, -1), (.b, 0)]
        let (step, alter) = (preferFlats ? flatTable : sharpTable)[pc]
        return SpelledPitch(step, alter, octave: octave)
    }

    /// Transposes by half tones and selects a meaningful spelling.
    public func transposed(semitones: Int, preferFlats: Bool? = nil) -> SpelledPitch {
        if semitones % 12 == 0 { return SpelledPitch(step, alter, octave: octave + semitones / 12) }
        return .spelling(forMIDI: midi + semitones, preferFlats: preferFlats ?? (alter < 0))
    }

    /// Parses "C4", "F#3", "Bb2", "Eb5", "C##4" (international notation).
    public init?(_ text: String) {
        var chars = Array(text.trimmingCharacters(in: .whitespaces))
        guard let first = chars.first, let step = Step(letter: first), first.uppercased() != "H" else { return nil }
        chars.removeFirst()
        var alter = 0
        while let c = chars.first, c == "#" || c == "b" || c == "♯" || c == "♭" {
            alter += (c == "#" || c == "♯") ? 1 : -1
            chars.removeFirst()
        }
        guard let octave = Int(String(chars)) else { return nil }
        self.init(step, alter, octave: octave)
    }
}

/// How tone names are displayed.
///
/// English/international is standard (C D E F G A B with ♯/♭, e.g., C♯, E♭, B♭ – see docs/GLOSSARY.md).
/// `german` (C D E F G A H; B = B♭; Cis, Es, As …) is retained only so that saved profiles and old data
/// remain readable; the interface uses `PitchNaming.standard`. Octaves are counted scientifically (C4 =
/// Middle C, MIDI 60). Yamaha counts an octave lower in its manuals (Middle C = C3) — for this there is
/// `yamahaOctave`, which appears only as an extension where the keyboard itself is meant.
public enum PitchNaming: String, Codable, Sendable, CaseIterable {
    /// Obsolete for the surface (H instead of B, Cis, Es ...); only for old data.
    case german
    case international

    /// The spelling of the app: international (C♯, B♭, B instead of H).
    public static let standard: PitchNaming = .international

    public func letterName(_ p: SpelledPitch) -> String {
        switch self {
        case .international:
            let acc: String
            switch p.alter {
            case 2: acc = "𝄪"
            case 1: acc = "♯"
            case -1: acc = "♭"
            case -2: acc = "𝄫"
            default: acc = ""
            }
            return p.step.letter + acc
        case .german:
            return PitchNaming.germanNoteName(step: p.step, alter: p.alter)
        }
    }

    public func name(_ p: SpelledPitch, withOctave: Bool = true) -> String {
        withOctave ? letterName(p) + "\(p.octave)" : letterName(p)
    }

    static func germanNoteName(step: Step, alter: Int) -> String {
        let base = step == .b ? "H" : step.letter
        switch alter {
        case 0: return base
        case 1: return base + "is"
        case 2: return base + "isis"
        case -1:
            switch step {
            case .b: return "B"
            case .e: return "Es"
            case .a: return "As"
            default: return base + "es"
            }
        case -2:
            switch step {
            case .b: return "Heses"
            case .e: return "Eses"
            case .a: return "Asas"
            default: return base + "eses"
            }
        default: return base
        }
    }

    /// Octave number in Yamaha numbering (Middle C = C3).
    public static func yamahaOctave(_ p: SpelledPitch) -> Int { p.octave - 1 }
}

/// The keyboard range of the Yamaha PSR-F52: 61 keys from C2 to C7 (MIDI 36–96), scientific numbering. The
/// middle C (C4, MIDI 60) is on key 25.
public enum KeyboardRange {
    public static let lowest = 36
    public static let highest = 96
    public static let middleC = 60
    public static let keyCount = highest - lowest + 1
    public static let range: ClosedRange<Int> = lowest...highest

    public static func contains(_ midi: Int) -> Bool { range.contains(midi) }

    public static func isBlackKey(_ midi: Int) -> Bool {
        [1, 3, 6, 8, 10].contains(((midi % 12) + 12) % 12)
    }

    /// Frequency in Hz at equal tuning.
    public static func frequency(midi: Double, a4: Double = 440) -> Double {
        a4 * pow(2, (midi - 69) / 12)
    }

    public static func midi(forFrequency f: Double, a4: Double = 440) -> Double {
        69 + 12 * log2(f / a4)
    }
}
