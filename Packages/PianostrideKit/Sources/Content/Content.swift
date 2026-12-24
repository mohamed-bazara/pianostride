import Foundation

// MARK: - Structure of the included content
//
// Resources/ Curriculum/ index.json        {"version": 1, "files": ["stufe-0.json", …, "stufe-8.json"]}
// stufe-N.json      a complete learning path in the learning schema with exactly one stage ({"version": 1,
// "stages": [ { "id": "sN", … } ]}) Pieces/ pieces.json       Piece catalog (PieceCatalog): Metadata +
// variants → *.tnt *.tnt             Notes in TNT format (MusicIO.TNT) fact sheet/        Song sheets (to
// follow)
//
// Why one file per stage instead of ONE curriculum.json, as Learning describes?
// - Content is written in parallel, one stage per author. A single file with several thousand lines would
//   cause merge conflicts all the time; separate files can be changed and checked independently.
// - Each step file is itself a valid learning path (`Curriculum.load(from:)`), i.e., learning remains
//   unchanged, and error messages retain their location information ("stage s1 › Lesson s1.3 › Step 2
//   (play)") - supplemented with the filename.
// - The order is stated explicitly in the index instead of following from file names: a forgotten draft file
//   can never become part of the learning path by accident (the check reports it as a warning).

/// Access to the included content (learning path, pieces, fact sheet).
///
/// Why a separate module just for content? This way, content and logic can be tested separately: Every piece
/// of content must be parsed, validated, and fit on 61 keys (ContentTests) before it is added to the app.
public enum ContentBundle {
    /// Root of the copied resources. `resourceURL` is only missing for broken bundles; in that case, the
    /// bundle directory itself is the best assumption (the loading errors indicate the path).
    public static var resourcesDirectory: URL {
        (Bundle.module.resourceURL ?? Bundle.module.bundleURL).appendingPathComponent("Resources", isDirectory: true)
    }

    /// Folder with the pieces (`*.tnt` + `pieces.json`).
    public static var piecesDirectory: URL {
        resourcesDirectory.appendingPathComponent("Pieces", isDirectory: true)
    }

    /// Folder with the learning path (`index.json` + `stufe-N.json`).
    public static var curriculumDirectory: URL {
        resourcesDirectory.appendingPathComponent("Curriculum", isDirectory: true)
    }

    public static var factSheetsDirectory: URL {
        resourcesDirectory.appendingPathComponent("FactSheets", isDirectory: true)
    }
}

// MARK: - Catalogs (contract with the app target)

/// Fixed catalogs of IDs that learning path content may reference.
///
/// Why fixed lists in the content module instead of free texts? Animations and setup cards are implemented in
/// the App Target as SwiftUI views; a typo in the JSON (“sitting-posure”) would otherwise only become
/// noticeable when opening the lesson as an empty card. The validation (`ContentLibrary.validate()`) compares
/// each ID against these lists, and the App Target can test in the test that it has a representation for
/// every ID. New animations are entered here first.
public enum ContentCatalog {
    /// An explanatory animation (implemented in the app target).
    public struct Animation: Hashable, Sendable, Identifiable {
        public let id: String
        /// What the animation shows (brief for the implementation).
        public let summary: String

        public init(_ id: String, _ summary: String) {
            self.id = id
            self.summary = summary
        }
    }

    /// Animations for explanatory cards, in the order of their first appearance in the learning path.
    public static let animations: [Animation] = [
        Animation("sitting-posture", "Posture: front half of the chair, feet flat, keys at elbow height"),
        Animation("black-key-groups", "Black keys in groups of two and three across the whole keyboard"),
        Animation("find-c", "C to the left of every group of two, all six Cs light up one after another"),
        Animation("middle-c", "Middle C: scientifically C4, C3 in the Yamaha manual"),
        Animation("hand-shape", "Let the arm hang, carry the natural curve over to the keys"),
        Animation("finger-numbers", "Finger numbers 1–5 on both hands, mirrored"),
        Animation("beat-pulse", "Even beat with metronome, counting 1 2 3 4"),
        Animation("note-values", "Note values as lengths: whole, half, quarter, dotted half note"),
        Animation("high-low", "Right is high, left is low; pitch as movement on the keyboard"),
        Animation("steps-and-skips", "Step (neighboring key) and skip (key left out); in notation line → space or line → line"),
        Animation("call-and-response", "Call and response: the app plays two measures, then you"),
        Animation("staff-lines", "Five lines and four spaces, counted from the bottom"),
        Animation("treble-clef", "Treble clef curling around the G line"),
        Animation("ledger-lines", "Ledger lines below and above the staff, middle C on the ledger line"),
        Animation("c-position", "C position: thumb on C4, little finger on G4"),
        Animation("rests", "Rests as counted silence: quarter rest, lift the finger, keep counting"),
        Animation("legato-staccato", "Legato (fingers hand over) and staccato (bounce off), note length as a bar"),
        Animation("solfege", "Do – Re – Mi – Fa – So on C – D – E – F – G"),
        Animation("three-four-time", "3/4 time with a stressed one (waltz beat)"),
        Animation("position-shift", "Position shift: the whole hand moves during rests or on a long note"),
        Animation("g-position", "G position: thumb on G4, F♯ with the thumb"),
        Animation("pickup", "Pickup before the one and shortened last measure"),
        Animation("eighth-notes", "Two eighth notes = one quarter note, counting “1 and 2 and”"),
        Animation("dotted-quarter", "Dotted quarter note + eighth note as “long – short”"),
        Animation("tie", "Tie across the bar line: hold instead of striking again"),
        Animation("sharp-sign", "A sharp raises by a half step: F → F♯"),
        Animation("intervals", "2nd, 3rd and 5th on the keyboard and in notation"),
        Animation("sight-reading-preview", "Sight-reading: preview (time signature, range, patterns), then play without stopping"),
    ]

    public static let animationIDs: Set<String> = Set(animations.map(\.id))

    /// A setup card (keyboard settings, docs/KEYBOARD.md §3).
    public struct SetupCard: Hashable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let summary: String

        public init(_ id: String, _ title: String, _ summary: String) {
            self.id = id
            self.title = title
            self.summary = summary
        }
    }

    /// PSR-F52 setup cards (KEYBOARD.md §3.1/§3.2).
    public static let setupCards: [SetupCard] = [
        SetupCard("keyboard-setup", "Keyboard Assistant",
                  "Initial setup: power adapter, VOICE 001, DUO off, TRANSPOSE 0, TUNING 440 Hz, Sustain off"),
        SetupCard("sound-check", "Quick check", "VOICE 001? No STYLE? (only if something stands out in the listening test)"),
        SetupCard("panel-sustain", "Panel sustain", "[SHIFT] + [VOICE] on, off again after the lesson"),
        SetupCard("transpose-experiment", "Transpose experiment",
                  "Transpose +2 via [SHIFT] + G3 (Yamaha: G2), then safely back to 0"),
        SetupCard("style-accompaniment", "STYLE (auto accompaniment)",
                  "Get to know the built-in styles; left of F♯3 (Yamaha: F♯2) chords only, then off again"),
    ]

    public static let setupCardIDs: Set<String> = Set(setupCards.map(\.id))
}
