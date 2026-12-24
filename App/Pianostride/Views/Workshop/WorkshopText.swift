import MusicCore

/// Display names for workshop, progress and settings according to docs/GLOSSARY.md.
///
/// Note names come exclusively from `PitchLabel`, keys from `KeySignature.displayName` and note values from
/// `BaseValue.displayName` (one source for the whole app); here only composed, nothing self-named.
enum WorkshopText {
    /// "1 note" / "5 notes".
    static func notes(_ n: Int) -> String { n == 1 ? "1 note" : "\(n) notes" }

    /// "1 Measure" / "8 Measures".
    static func measures(_ n: Int) -> String { n == 1 ? "1 measure" : "\(n) measures" }
}
