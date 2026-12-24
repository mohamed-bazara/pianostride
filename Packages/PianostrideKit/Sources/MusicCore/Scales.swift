import Foundation

/// A scale with correct notation starting from a notated root note.
///
/// Why letter steps instead of `SpelledPitch.spelling(forMIDI:)`? The MIDI-based spelling only knows "cross
/// or b" as a blanket rule and would write h-minor harmonically as H Cis D E Fis G B. However, a scale uses
/// each root note exactly once (H Cis D E Fis G **Ais**), so each stage is formed on its fixed letter and
/// only the sign is calculated from the semitone interval.
public struct Scale: Hashable, Sendable, CustomStringConvertible {
    public enum Direction: String, Codable, Sendable, CaseIterable {
        case ascending, descending, ascendingDescending
    }

    public var tonic: SpelledPitch
    public var type: ScaleType

    public init(tonic: SpelledPitch, type: ScaleType) {
        self.tonic = tonic
        self.type = type
    }

    /// Letter steps per stage (0 = root-note letter). `nil` = chromatic.
    static func letterSteps(_ type: ScaleType) -> [Int]? {
        switch type {
        case .major, .naturalMinor, .harmonicMinor: return [0, 1, 2, 3, 4, 5, 6]
        case .majorPentatonic: return [0, 1, 2, 4, 5]
        case .minorPentatonic: return [0, 2, 3, 4, 6]
        // Blue Note as a diminished fifth (A-Blues: A C D E F G), that's what it says in textbooks.
        case .blues: return [0, 2, 3, 4, 4, 6]
        case .chromatic: return nil
        }
    }

    /// The steps of an octave upwards from the root note (excluding the upper octave).
    public var degrees: [SpelledPitch] { ascendingDegrees(sharpsForChromatic: tonic.alter >= 0) }

    /// Pitch classes 0–11.
    public var pitchClasses: Set<Int> {
        Set(type.intervals.map { ((tonic.midi + $0) % 12 + 12) % 12 })
    }

    /// Does the pitch (independent of spelling and octave) belong to the scale?
    public func contains(_ pitch: SpelledPitch) -> Bool {
        pitchClasses.contains((pitch.midi % 12 + 12) % 12)
    }

    /// Notes over `octaves` Octaves including the final root note. The sequence starts downward from the
    /// upper root note. Values < 1 produce an empty list.
    public func notes(octaves: Int = 1, direction: Direction = .ascending) -> [SpelledPitch] {
        guard octaves >= 1 else { return [] }
        // Chromatically: upward with crosses, downward with b (standard spelling), unless the root note
        // itself suggests otherwise.
        let up = ascending(octaves: octaves, sharpsForChromatic: tonic.alter >= 0)
        let down = Array(ascending(octaves: octaves, sharpsForChromatic: tonic.alter > 0).reversed())
        switch direction {
        case .ascending: return up
        case .descending: return down
        case .ascendingDescending: return up + down.dropFirst()
        }
    }

    private func ascending(octaves: Int, sharpsForChromatic: Bool) -> [SpelledPitch] {
        let one = ascendingDegrees(sharpsForChromatic: sharpsForChromatic)
        var out: [SpelledPitch] = []
        for o in 0..<octaves {
            out += one.map { SpelledPitch($0.step, $0.alter, octave: $0.octave + o) }
        }
        out.append(SpelledPitch(tonic.step, tonic.alter, octave: tonic.octave + octaves))
        return out
    }

    private func ascendingDegrees(sharpsForChromatic: Bool) -> [SpelledPitch] {
        guard let steps = Scale.letterSteps(type) else {
            return (0..<12).map { i in
                i == 0 ? tonic : SpelledPitch.spelling(forMIDI: tonic.midi + i, preferFlats: !sharpsForChromatic)
            }
        }
        return zip(type.intervals, steps).map { semis, letters in
            Scale.spell(from: tonic, letters: letters, semitones: semis)
        }
    }

    /// Tone `letters` letters and `semitones` half notes over `base`, with the appropriate sign.
    static func spell(from base: SpelledPitch, letters: Int, semitones: Int) -> SpelledPitch {
        let idx = base.diatonicIndex + letters
        let step = Step(rawValue: ((idx % 7) + 7) % 7) ?? .c
        let octave = Int((Double(idx) / 7).rounded(.down))
        let natural = SpelledPitch(step, 0, octave: octave)
        return SpelledPitch(step, base.midi + semitones - natural.midi, octave: octave)
    }

    /// Display name according to the glossary, e.g., "F major Scale", "B harmonic minor Scale", "A minor
    /// pentatonic Scale".
    public var displayName: String {
        let n = PitchNaming.standard.letterName(tonic)
        switch type {
        case .major: return "\(n) major Scale"
        case .naturalMinor: return "\(n) natural minor Scale"
        case .harmonicMinor: return "\(n) harmonic minor Scale"
        case .majorPentatonic: return "\(n) major pentatonic Scale"
        case .minorPentatonic: return "\(n) minor pentatonic Scale"
        case .blues: return "\(n) Blues Scale"
        case .chromatic: return "Chromatic Scale from \(n)"
        }
    }

    /// Deprecated: same as `displayName`.

    public var description: String { displayName }

    // MARK: - Fingerings

    /// Standard fingering set (1 = thumb ... 5 = little finger) for the scale.
    ///
    /// Only for the scales the learning path actually practices (C, G, D, A, E, B, F major; A, E, D minor
    /// natural/harmonic). Others give `nil` instead of a guessed fingering – a wrong "standard" would be
    /// worse for beginners than none.
    ///
    /// Several octaves are created from the one-octave pattern: on the right, the first seven fingers repeat,
    /// and the pinky finger comes only at the very top; on the left, the first finger is the starting finger,
    /// after which the fingers from stages 2–8 repeat (C major left: 5 4 3 2 1 3 2 1 | 4 3 2 1 3 2 1). The
    /// reverse is true going downward.
    public func standardFingering(hand: Hand, octaves: Int = 1, direction: Direction = .ascending) -> [Int]? {
        guard octaves >= 1, let entry = Scale.fingeringTable.first(where: { $0.matches(self) }) else { return nil }
        let one = hand == .right ? entry.right : entry.left
        var up: [Int]
        if hand == .right {
            up = []
            for _ in 0..<octaves { up += one.prefix(7) }
            up.append(one[7])
        } else {
            up = [one[0]]
            for _ in 0..<octaves { up += one.dropFirst() }
        }
        switch direction {
        case .ascending: return up
        case .descending: return up.reversed()
        case .ascendingDescending: return up + up.reversed().dropFirst()
        }
    }

    struct FingeringEntry: Sendable {
        var step: Step
        var alter: Int
        var types: Set<ScaleType>
        var right: [Int]
        var left: [Int]

        func matches(_ s: Scale) -> Bool {
            s.tonic.step == step && s.tonic.alter == alter && types.contains(s.type)
        }
    }

    static let fingeringTable: [FingeringEntry] = {
        let rhStd = [1, 2, 3, 1, 2, 3, 4, 5]
        let lhStd = [5, 4, 3, 2, 1, 3, 2, 1]
        let minor: Set<ScaleType> = [.naturalMinor, .harmonicMinor]
        return [
            FingeringEntry(step: .c, alter: 0, types: [.major], right: rhStd, left: lhStd),
            FingeringEntry(step: .g, alter: 0, types: [.major], right: rhStd, left: lhStd),
            FingeringEntry(step: .d, alter: 0, types: [.major], right: rhStd, left: lhStd),
            FingeringEntry(step: .a, alter: 0, types: [.major], right: rhStd, left: lhStd),
            FingeringEntry(step: .e, alter: 0, types: [.major], right: rhStd, left: lhStd),
            // H-major: the 4th finger starts on the left because the little finger would otherwise have to
            // cross over on Cis.
            FingeringEntry(step: .b, alter: 0, types: [.major], right: rhStd, left: [4, 3, 2, 1, 4, 3, 2, 1]),
            // F major: right thumb only after the B (4th finger on B), so that the thumb does not land on the
            // black key.
            FingeringEntry(step: .f, alter: 0, types: [.major], right: [1, 2, 3, 4, 1, 2, 3, 4], left: lhStd),
            FingeringEntry(step: .a, alter: 0, types: minor, right: rhStd, left: lhStd),
            FingeringEntry(step: .e, alter: 0, types: minor, right: rhStd, left: lhStd),
            FingeringEntry(step: .d, alter: 0, types: minor, right: rhStd, left: lhStd),
        ]
    }()
}

/// Five-note position (“C position”, “G position” in the interface – docs/GLOSSARY.md): the first five
/// degrees of a major or minor scale, every finger on exactly one key.
///
/// This is the basic position of beginner lessons ("C position", "G position"); therefore, it is available in
/// all twelve keys, while real scale finger sets are only available for a few keys.
public struct Pentascale: Hashable, Sendable, CustomStringConvertible {
    public var tonic: SpelledPitch
    public var mode: KeySignature.Mode

    public init(tonic: SpelledPitch, mode: KeySignature.Mode) {
        self.tonic = tonic
        self.mode = mode
    }

    /// The five notes upward.
    public var notes: [SpelledPitch] {
        let semis = mode == .major ? [0, 2, 4, 5, 7] : [0, 2, 3, 5, 7]
        return semis.enumerated().map { Scale.spell(from: tonic, letters: $0.offset, semitones: $0.element) }
    }

    /// Fingering upwards: right 1 2 3 4 5, left 5 4 3 2 1.
    public func fingering(hand: Hand) -> [Int] {
        hand == .right ? [1, 2, 3, 4, 5] : [5, 4, 3, 2, 1]
    }

    /// Display name according to glossary: "C Position", "B♭ Position", "F♯ minor Position" (not "Pentascale"
    /// or "Five-Finger Position").
    public var displayName: String {
        let n = PitchNaming.standard.letterName(tonic)
        return mode == .major ? "\(n) Position" : "\(n) minor Position"
    }

    /// Deprecated: same as `displayName`.

    public var description: String { displayName }

    /// All twelve fifth-tone scales of a tonal class, chromatic from C.
    ///
    /// Writing the root notes according to the more common key signature (D♭ major instead of C♯ major, but
    /// cis-minor instead of des-minor), so that no double signs are created.
    public static func all(mode: KeySignature.Mode, octave: Int = 4) -> [Pentascale] {
        let majorRoots: [(Step, Int)] = [(.c, 0), (.d, -1), (.d, 0), (.e, -1), (.e, 0), (.f, 0),
                                         (.f, 1), (.g, 0), (.a, -1), (.a, 0), (.b, -1), (.b, 0)]
        let minorRoots: [(Step, Int)] = [(.c, 0), (.c, 1), (.d, 0), (.e, -1), (.e, 0), (.f, 0),
                                         (.f, 1), (.g, 0), (.g, 1), (.a, 0), (.b, -1), (.b, 0)]
        return (mode == .major ? majorRoots : minorRoots).map {
            Pentascale(tonic: SpelledPitch($0.0, $0.1, octave: octave), mode: mode)
        }
    }
}
