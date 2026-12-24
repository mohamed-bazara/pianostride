import Foundation
import MusicCore

/// Reading and writing of tone, key, and degree names, as they appear in learning path files.
///
/// Why a dedicated namespace instead of extensions for MusicCore types? MusicCore is being expanded in
/// parallel (scales, intervals, chord recognition). Members with the same name in two modules lead to
/// "ambiguous use" in modules that both import them. A dedicated namespace cannot collide.
///
/// Spelling in content files: **international** as with chord symbols (C, F#, Bb, B = H). The German “H” is
/// additionally accepted as B, whereas the German “B” (= B♭) is not, because it conflicts with the
/// international B. International notation is always displayed (`PitchNaming.standard`: C♯, B♭, B – see
/// docs/GLOSSARY.md).
public enum TheoryNames {
    /// Note name without octave ("C", "F#", "Bb", "Eb", "H") → (root note, accidentals).
    public static func pitchName(_ text: String) -> (step: Step, alter: Int)? {
        var chars = Array(text.trimmingCharacters(in: .whitespaces))
        guard let first = chars.first, let step = Step(letter: first) else { return nil }
        chars.removeFirst()
        var alter = 0
        while let c = chars.first {
            if c == "#" || c == "♯" { alter += 1 } else if c == "b" || c == "♭" { alter -= 1 } else { break }
            chars.removeFirst()
        }
        guard chars.isEmpty, abs(alter) <= 2 else { return nil }
        return (step, alter)
    }

    /// Tone class 0–11 of a tone name.
    public static func pitchClass(_ text: String) -> Int? {
        pitchName(text).map { (($0.step.semitone + $0.alter) % 12 + 12) % 12 }
    }

    /// Note name with selected octave as notated pitch.
    public static func pitch(_ text: String, octave: Int) -> SpelledPitch? {
        pitchName(text).map { SpelledPitch($0.step, $0.alter, octave: octave) }
    }

    /// Key from "C", "G", "Bb", "F#" (major) or "Am", "F#m", "Cmin", "a-Moll", "G-Dur".
    public static func keySignature(_ text: String) -> KeySignature? {
        var t = text.trimmingCharacters(in: .whitespaces)
        var mode = KeySignature.Mode.major
        let lower = t.lowercased()
        for suffix in ["-moll", " moll", "moll", "min", "m"] where lower.hasSuffix(suffix) && t.count > suffix.count {
            mode = .minor
            t = String(t.dropLast(suffix.count))
            break
        }
        if mode == .major {
            for suffix in ["-dur", " dur", "dur", "maj"] where lower.hasSuffix(suffix) && t.count > suffix.count {
                t = String(t.dropLast(suffix.count))
                break
            }
        }
        // "a-Moll": German writes minor keys in lowercase – here only the suffix decides.
        guard let name = pitchName(t.capitalizedFirst) else { return nil }
        for fifths in -7...7 {
            let key = KeySignature(fifths: fifths, mode: mode)
            if key.tonic.step == name.step && key.tonic.alter == name.alter { return key }
        }
        return nil
    }

    /// Short name of a key for content files ("C", "Am", "Bb", "F#m").
    public static func keyName(_ key: KeySignature) -> String {
        let t = key.tonic
        let acc = t.alter > 0 ? String(repeating: "#", count: t.alter) : String(repeating: "b", count: -t.alter)
        return t.step.letter + acc + (key.mode == .minor ? "m" : "")
    }

    /// Note name for a MIDI number (international: C♯, B♭, B), spelling appropriate to the key.
    public static func displayName(midi: Int, key: KeySignature = .cMajor, withOctave: Bool = false) -> String {
        let p = spelling(midi: midi, key: key)
        return PitchNaming.standard.name(p, withOctave: withOctave)
    }

    /// Deprecated: same as `displayName(midi:key:withOctave:)`.
    public static func noteName(midi: Int, key: KeySignature = .cMajor, withOctave: Bool = false) -> String {
        displayName(midi: midi, key: key, withOctave: withOctave)
    }

    /// Notation of a MIDI number in a key: leading tones as in the key, otherwise a cross in a C-major key, b
    /// in a b-major key.
    public static func spelling(midi: Int, key: KeySignature) -> SpelledPitch {
        let pc = ((midi % 12) + 12) % 12
        for step in Step.allCases {
            let alter = key.alter(for: step)
            if ((step.semitone + alter) % 12 + 12) % 12 == pc {
                // Choose the octave so that the MIDI number is correct (Ces/His change the octave).
                let octave = (midi - step.semitone - alter) / 12 - 1
                return SpelledPitch(step, alter, octave: octave)
            }
        }
        return SpelledPitch.spelling(forMIDI: midi, preferFlats: key.prefersFlats)
    }

    // MARK: Stages (Roman numerals)

    private static let numerals: [(String, Int)] = [
        ("VII", 7), ("VI", 6), ("IV", 4), ("V", 5), ("III", 3), ("II", 2), ("I", 1),
    ]

    /// Chord corresponding to a step designation in a key: "I", "V7", "vi", "ii°", "bVII", "IVmaj7".
    ///
    /// Uppercase letters = major, lowercase letters = minor (independent of the key, as is customary in
    /// pop/jazz practice: “V” in minor is the major dominant chord). The accidentals before them shift the
    /// root note chromatically.
    public static func romanNumeral(_ text: String, in key: KeySignature) -> Chord? {
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        var shift = 0
        while let c = rest.first, c == "b" || c == "♭" || c == "#" || c == "♯" {
            shift += (c == "#" || c == "♯") ? 1 : -1
            rest = rest.dropFirst()
        }
        guard let (numeral, degree) = numerals.first(where: { rest.uppercased().hasPrefix($0.0) }) else { return nil }
        let written = rest.prefix(numeral.count)
        let isUpper = written == Substring(numeral)
        let isLower = written == Substring(numeral.lowercased())
        guard isUpper || isLower else { return nil }
        let suffix = String(rest.dropFirst(numeral.count))
        let quality: ChordQuality
        switch suffix {
        case "": quality = isUpper ? .major : .minor
        case "°", "o", "dim": quality = .diminished
        case "+", "aug": quality = .augmented
        case "7": quality = isUpper ? .dominant7 : .minor7
        case "maj7", "M7", "Δ": quality = .major7
        case "m7": quality = .minor7
        case "sus4", "sus": quality = .sus4
        case "sus2": quality = .sus2
        case "5": quality = .power
        default: return nil
        }
        let tonic = key.tonic
        guard let step = Step(rawValue: (tonic.step.rawValue + degree - 1) % 7) else { return nil }
        let alter = key.alter(for: step) + shift
        guard abs(alter) <= 2 else { return nil }
        return Chord(root: step, alter: alter, quality: quality)
    }

    /// An entry of a chord progression: chord symbol ("Am", "G/B", "F#m7") or stage ("vi").
    public static func progressionChord(_ token: String, in key: KeySignature) -> Chord? {
        if let roman = romanNumeral(token, in: key) { return roman }
        // Allow German H in the chord symbol (H7 = B7).
        var t = token.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("H") { t = "B" + t.dropFirst() }
        return Chord(symbol: t)
    }

    /// Break down "C G Am F", "I-V-vi-IV" or "C | G | Am | F" into entries.
    public static func progressionTokens(_ text: String) -> [String] {
        // Chord symbols do not contain hyphens, so "I-V-vi-IV" is also separated cleanly.
        let separators: Set<Character> = [" ", "\t", "\n", "–", "—", "-", "|", ","]
        return text.split(whereSeparator: { separators.contains($0) }).map(String.init)
    }
}

extension String {
    /// First letter in uppercase, rest unchanged ("a" → "A", "bb" → "Bb").
    var capitalizedFirst: String {
        guard let f = first else { return self }
        return f.uppercased() + dropFirst()
    }
}
