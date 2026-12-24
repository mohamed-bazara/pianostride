import Foundation
import Learning
import MusicCore

/// Terms of the training area according to docs/GLOSSARY.md.
///
/// There is a source for each term (docs/GLOSSARY.md): Where the package has a glossary name
/// (`Interval.displayName`, `Scale.displayName`, `EarTaskKind.displayName`,
/// `AccompanimentPattern.displayName`, `NoteRangePreset.displayName`), this type only passes it through –
/// training, lessons, and the daily plan show the same words. Note names come only from `PitchNaming` or
/// `PitchLabel`, never from their own tables.
enum TrainingTerms {
    /// Note name with octave in the notation of the key signature (e.g., "B♭3").
    static func note(_ p: SpelledPitch, octave: Bool = true) -> String {
        PitchNaming.international.name(p, withOctave: octave)
    }

    /// Key: "G major", "D minor".
    static func key(_ key: KeySignature) -> String {
        PitchNaming.international.letterName(key.tonic) + (key.mode == .major ? " major" : " minor")
    }

    /// Key from a short name ("C", "Am", "Bb") - unknown names unchanged.
    static func key(named name: String) -> String {
        TheoryNames.keySignature(name).map(key) ?? name
    }

    /// Chord symbol with ♯/♭ ("B♭", "F♯m", "C/E" when inversion is required).
    static func chordSymbol(_ chord: Chord, showInversion: Bool) -> String {
        var s = PitchNaming.international.letterName(SpelledPitch(chord.rootStep, chord.rootAlter, octave: 4))
            + chord.quality.symbolSuffix
        if showInversion, chord.inversion > 0, let bass = chord.voicing(octave: 4).first {
            s += "/" + PitchNaming.international.letterName(bass)
        }
        return s
    }

    /// Published chord names: "C major", "A minor", "G7".
    static func chordName(_ chord: Chord) -> String {
        let root = PitchNaming.international.letterName(SpelledPitch(chord.rootStep, chord.rootAlter, octave: 4))
        switch chord.quality {
        case .major: return root + " major"
        case .minor: return root + " minor"
        case .diminished: return root + " diminished"
        case .augmented: return root + " augmented"
        case .dominant7: return root + "7 (Dominant 7th)"
        case .major7: return root + "maj7 (Major 7th)"
        case .minor7: return root + "m7 (Minor 7th)"
        default: return root + chord.quality.symbolSuffix
        }
    }

    /// Interval name from `Interval.displayName`: "Major Third", "Perfect Fifth", "Octave".
    static func interval(_ i: Interval) -> String { i.displayName }

    /// Scale name without root note from `ScaleType.displayName`: "major", "harmonic minor", "major
    /// pentatonic".
    static func scaleType(_ type: ScaleType) -> String { type.displayName }

    /// Scale with root note from `Scale.displayName`: "C major Scale", "C major pentatonic Scale", "A Blues
    /// Scale".
    static func scale(tonic: SpelledPitch, type: ScaleType) -> String {
        Scale(tonic: tonic, type: type).displayName
    }

    static func hand(_ hand: Hand) -> String { hand == .right ? "right hand" : "left hand" }

    static func hands(_ hands: HandSelection) -> String {
        switch hands {
        case .both: return "both hands"
        case .left: return "left hand"
        case .right: return "right hand"
        }
    }
}

// MARK: - Names of the game settings

extension NoteFlashClef {
    var termLabel: String {
        switch self {
        case .treble: return "Treble Clef"
        case .bass: return "Bass Clef"
        case .both: return "both clefs"
        }
    }
}

extension AccidentalSetting {
    var termLabel: String {
        switch self {
        case .natural: return "no accidentals"
        case .sharps: return "with ♯"
        case .flats: return "with ♭"
        case .mixed: return "♯ and ♭ mixed"
        }
    }
}

extension NoteRangePreset {
    /// Name from the package (“Landmark Notes”, “C Position” …).
    var termLabel: String { displayName }
}

extension NoteFlashConfig {
    /// Display volume range: own range (“C4–A5”) or the name of the preset.
    var rangeTermLabel: String {
        customRange.map { "\(PitchLabel.name($0.lowerBound))–\(PitchLabel.name($0.upperBound))" } ?? preset.termLabel
    }
}

extension NoteFlashMode {
    var termLabel: String {
        switch self {
        case .seconds20: return "20 seconds"
        case .seconds60: return "60 seconds"
        case .minutes5: return "5 minutes"
        case .endless: return "Endless (3 Lives)"
        case .zen: return "Zen"
        }
    }

    var shortLabel: String {
        switch self {
        case .seconds20: return "20 s"
        case .seconds60: return "60 s"
        case .minutes5: return "5 min"
        case .endless: return "Endless"
        case .zen: return "Zen"
        }
    }

    var symbol: String {
        switch self {
        case .zen: return "leaf"
        case .endless: return "infinity"
        default: return "timer"
        }
    }
}

/// As the chord lightning bolt shows the task (FEATURE-SPEC §8.4: "Chord symbol or notes").
enum ChordFlashDisplay: String, CaseIterable {
    case symbol, both, notes

    static let storageKey = "training.chordFlashDisplay"

    /// Saved selection (formerly only "Show notes" on/off).
    static var stored: ChordFlashDisplay {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: storageKey), let v = ChordFlashDisplay(rawValue: raw) { return v }
        return (d.object(forKey: "training.chordFlashShowNotes") as? Bool) == false ? .symbol : .both
    }

    var termLabel: String {
        switch self {
        case .symbol: return "Chord Symbol"
        case .both: return "Symbol + Notes"
        case .notes: return "Notes Only"
        }
    }

    var symbol: String {
        switch self {
        case .symbol: return "textformat"
        case .both: return "rectangle.split.2x1"
        case .notes: return "music.note.list"
        }
    }
}

extension RhythmExerciseMode {
    var termLabel: String { self == .read ? "Read" : "Play Back" }
    var symbol: String { self == .read ? "eye" : "ear" }
}

extension NoteFlashSubmode {
    var termLabel: String {
        switch self {
        case .single: return "Single Notes"
        case .interval: return "Intervals"
        case .pattern: return "Pattern"
        }
    }
}

extension EarTaskKind {
    /// Name from the package (as in lesson and daily plan), e.g., "Echo Melodies".
    var termLabel: String { displayName }
}

extension AccompanimentPattern {
    /// Name from the package, such as "Pop-Beat".
    var termLabel: String { displayName }

    var symbol: String {
        switch self {
        case .wholeBlock, .halfBlock, .quarterBlock: return "square.stack"
        case .rootPlusChord, .waltz: return "arrow.down.to.line"
        case .broken, .arpeggio: return "waveform.path"
        case .popPulse: return "metronome"
        }
    }
}

extension EarTask {
    /// Task text from the package (glossary terms, e.g., "major (light) or minor (dark)").
    var termPrompt: String { prompt }

    /// Answer buttons from the package ("major"/"minor" as in the task text, intervals over
    /// `Interval.displayName`), in the same order as `correctChoice`.
    var termChoices: [String] { choices }
}
