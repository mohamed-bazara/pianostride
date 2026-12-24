import Foundation

/// Key as the number of fifths (+ = sharps, − = flats) and mode.
public struct KeySignature: Hashable, Codable, Sendable, CustomStringConvertible {
    public enum Mode: String, Codable, Sendable { case major, minor }

    public var fifths: Int
    public var mode: Mode

    public init(fifths: Int, mode: Mode = .major) {
        self.fifths = max(-7, min(7, fifths))
        self.mode = mode
    }

    public static let cMajor = KeySignature(fifths: 0)

    /// Order of key signatures: sharps F C G D A E B, flats B E A D G C F.
    public static let sharpOrder: [Step] = [.f, .c, .g, .d, .a, .e, .b]
    public static let flatOrder: [Step] = [.b, .e, .a, .d, .g, .c, .f]

    /// Accidental that the key signature prescribes for a letter name.
    public func alter(for step: Step) -> Int {
        if fifths > 0 { return KeySignature.sharpOrder.prefix(fifths).contains(step) ? 1 : 0 }
        if fifths < 0 { return KeySignature.flatOrder.prefix(-fifths).contains(step) ? -1 : 0 }
        return 0
    }

    public var prefersFlats: Bool { fifths < 0 }

    /// Root note of the key.
    public var tonic: SpelledPitch {
        // Major tonic on the circle of fifths, then for minor a minor third lower (relative
        // key).
        let majorSteps: [(Step, Int)] = [(.c, -1), (.g, -1), (.d, -1), (.a, -1), (.e, -1), (.b, -1), (.f, 0), (.c, 0),
                                         (.g, 0), (.d, 0), (.a, 0), (.e, 0), (.b, 0), (.f, 1), (.c, 1)]
        let (s, a) = majorSteps[fifths + 7]
        // Index 0..14 ↔ fifths −7..+7. The first entry is Ces (C with −1), the last is Cis (C with +1).
        let major = SpelledPitch(s, a, octave: 4)
        if mode == .major { return major }
        // Relative minor: sixth degree of the major scale.
        let minorStep = Step(rawValue: (s.rawValue + 5) % 7)!
        return SpelledPitch(minorStep, alter(for: minorStep), octave: 4)
    }

    /// Display name according to the glossary, e.g., "C major", "A minor", "F♯ minor", "E♭ major".
    public var displayName: String {
        let n = PitchNaming.standard.letterName(tonic)
        return mode == .major ? "\(n) major" : "\(n) minor"
    }

    /// Obsolete: formerly "C major"/"a minor". Now provides the same as `displayName`, so older callers
    /// automatically show the English names.

    public var description: String { displayName }
}

/// Time signature, e.g. 4/4, 3/4, 6/8.
public struct TimeSignature: Hashable, Codable, Sendable, CustomStringConvertible {
    public var beats: Int
    public var beatType: Int

    public init(_ beats: Int, _ beatType: Int) {
        self.beats = beats
        self.beatType = beatType
    }

    public static let common = TimeSignature(4, 4)

    /// Length of a measure in whole notes.
    public var measureDuration: Fraction { Fraction(beats, beatType) }

    /// beat (for metronome/count). For 6/8, 9/8, and 12/8, counting is done in dotted quarters.
    public var pulse: Fraction {
        if beatType == 8 && beats % 3 == 0 && beats > 3 { return Fraction(3, 8) }
        return Fraction(1, beatType)
    }

    public var pulsesPerMeasure: Int { (measureDuration / pulse).numerator }

    public var description: String { "\(beats)/\(beatType)" }
}

/// Note key.
public enum Clef: String, Codable, Sendable, CaseIterable {
    case treble, bass

    /// Diatonic index of the lowest note line (E4 in the treble clef, G2 in the bass clef).
    public var bottomLineDiatonic: Int {
        switch self {
        case .treble: return SpelledPitch(.e, octave: 4).diatonicIndex
        case .bass: return SpelledPitch(.g, octave: 2).diatonicIndex
        }
    }

    /// Advertisement name according to the glossary: "Treble Clef" or "Bass Clef".
    public var displayName: String { self == .treble ? "Treble Clef" : "Bass Clef" }

    /// Deprecated: same as `displayName`.

    /// Position in the note system: 0 = bottom line, 1 = first space, 8 = top line.
    public func staffPosition(of pitch: SpelledPitch) -> Int { pitch.diatonicIndex - bottomLineDiatonic }
}

/// Tempo indication in beats per minute (reference value is usually quarter).
public struct Tempo: Hashable, Codable, Sendable {
    public var bpm: Double
    public var beatUnit: Fraction

    public init(bpm: Double, beatUnit: Fraction = Fraction(1, 4)) {
        self.bpm = bpm
        self.beatUnit = beatUnit
    }

    /// Seconds per whole note.
    public var secondsPerWhole: Double { 60.0 / bpm / beatUnit.doubleValue }

    public func seconds(_ duration: Fraction) -> Double { duration.doubleValue * secondsPerWhole }
}
