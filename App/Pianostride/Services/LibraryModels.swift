import Content
import Foundation
import MusicCore
import Persistence
import Practice
import SwiftUI

// Library data model (display level).
//
// Why a separate entry type instead of using `PieceEntry` or `LibraryItemRecord` directly? The Library
// displays included pieces and own imports in a grid, using the same filters, medals, and practice buttons. A
// common type keeps views and filters free from case sensitivity; the source of the notes is specified in
// `LibraryVariant.source`.

/// A piece of the Library with its editions.
struct LibraryEntry: Identifiable, Hashable {
    enum Kind: String, CaseIterable, Hashable, Identifiable {
        case piece, imported
        var id: String { rawValue }
        var displayName: String { self == .piece ? "Piece" : "Own Import" }
        var pluralName: String { self == .piece ? "Included Pieces" : "Own Imports" }
    }

    /// Piece ID for progress (`piece_progress.pieceID`, `PracticeContext.piece`).
    var id: String
    var title: String
    var composer: String?
    var kind: Kind
    var variants: [LibraryVariant]
    var verification: LibraryVerification
    var source: String?
    var license: String?
    var year: String?
    var addedAt: Date?
    var tags: [String] = []

    var defaultVariant: LibraryVariant? { variants.first }
    var minStage: Int? { variants.compactMap(\.stage).min() }
    var difficultyRange: ClosedRange<Int>? {
        let d = variants.map(\.difficulty)
        guard let lo = d.min(), let hi = d.max() else { return nil }
        return lo...hi
    }

    func variant(id: String?) -> LibraryVariant? {
        guard let id else { return defaultVariant }
        return variants.first { $0.id == id } ?? defaultVariant
    }

    /// Short text for cards ("stage 2 · Difficulty 2/10").
    var stageText: String? {
        guard let s = minStage else { return nil }
        let stages = Set(variants.compactMap(\.stage))
        return stages.count > 1 ? "from stage \(s)" : "Stage \(s)"
    }
}

/// A version of a piece (supplied variant, original import or own simplification).
struct LibraryVariant: Identifiable, Hashable {
    enum Source: Hashable {
        case bundled(pieceID: String, variantID: String)
        /// File relative to `Library/` with associated library entry.
        case file(recordID: String, relativePath: String)
    }

    /// Format ID for progress (`piece_progress.variant`).
    var id: String
    var name: String
    var stage: Int?
    var difficulty: Int
    var source: Source
    /// Self-generated simplification (can be deleted, does not count as original).
    var isOwnSimplification = false

    var recordID: String? {
        if case .file(let id, _) = source { return id }
        return nil
    }
}

/// Check status in words (honestly: what was checked and by whom).
enum LibraryVerification: Hashable {
    /// Included and balanced with a free source.
    case verified
    /// Included, not yet reconciled.
    case unverified
    /// Import without any abnormalities in the automatic inspection.
    case automatic
    /// Import with abnormalities (timing noises, circumference ...).
    case needsReview
    /// Detected from image/PDF, not checked.
    case recognized
    /// Checked by the user after import.
    case userChecked

    var label: String {
        switch self {
        case .verified: return "checked"
        case .unverified: return "unchecked"
        case .automatic: return "checked automatically"
        case .needsReview: return "unchecked – with notes"
        case .recognized: return "recognized from image – unchecked"
        case .userChecked: return "checked by me"
        }
    }

    /// Short form for cards.
    var shortLabel: String {
        switch self {
        case .verified: return "checked"
        case .unverified: return "unchecked"
        case .automatic: return "checked (automatically)"
        case .needsReview: return "with notes"
        case .recognized: return "recognized, unchecked"
        case .userChecked: return "checked by me"
        }
    }

    var symbol: String {
        switch self {
        case .verified, .automatic, .userChecked: return "checkmark.seal"
        case .unverified: return "questionmark.circle"
        case .needsReview, .recognized: return "exclamationmark.triangle"
        }
    }

    var tint: Color {
        switch self {
        case .verified, .automatic, .userChecked: return Theme.correct
        case .unverified: return .secondary
        // Ocker like "due": there's still something to do here (brass is reserved for rewards).
        case .needsReview, .recognized: return Theme.Palette.attention
        }
    }

    var isChecked: Bool { [.verified, .automatic, .userChecked].contains(self) }
}

/// Practice status of a piece (filter "new/practice/repertoire").
enum LibraryStatus: String, CaseIterable, Identifiable, Hashable {
    case new, practicing, repertoire
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .new: return "New"
        case .practicing: return "Practicing"
        case .repertoire: return "Repertoire"
        }
    }
}

/// Progress of a piece across all versions (from `piece_progress`).
struct LibraryProgress: Hashable {
    var records: [PieceProgressRecord] = []

    var bestMedal: Medal { records.map(\.medal).max() ?? .noMedal }
    var inRepertoire: Bool { records.contains(where: \.inRepertoire) }
    var lastPracticed: Date? { records.compactMap(\.lastPracticedAt).max() }
    var nextReview: Date? { records.filter(\.inRepertoire).compactMap(\.nextReviewAt).min() }

    func record(variant: String) -> PieceProgressRecord? { records.first { $0.variant == variant } }

    var status: LibraryStatus {
        if inRepertoire || bestMedal == .gold { return .repertoire }
        if lastPracticed != nil || bestMedal > .noMedal || records.contains(where: { $0.bestAccuracy > 0 }) { return .practicing }
        return .new
    }

    func isDue(at date: Date) -> Bool {
        guard inRepertoire else { return false }
        guard let next = nextReview else { return true }
        return next <= date
    }
}

/// Filter and search of the Library.
struct LibraryFilter: Equatable {
    var search = ""
    var stage: Int?
    var status: LibraryStatus?
    var kind: LibraryEntry.Kind?

    var isActive: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty || stage != nil || status != nil || kind != nil }

    func matches(_ entry: LibraryEntry, progress: LibraryProgress) -> Bool {
        if let kind, entry.kind != kind { return false }
        if let status, progress.status != status { return false }
        if let stage, !entry.variants.contains(where: { $0.stage == stage }) { return false }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            let haystack = [entry.title, entry.composer ?? "", entry.source ?? ""] + entry.tags + entry.variants.map(\.name)
            if !haystack.contains(where: { $0.localizedStandardContains(q) }) { return false }
        }
        return true
    }
}

extension Medal {
    var tint: Color {
        switch self {
        case .gold: return Theme.gold
        case .silver: return Theme.silver
        case .bronze: return Theme.bronze
        case .noMedal: return .secondary
        }
    }

    var symbol: String { self == .noMedal ? "medal" : "medal.fill" }

    /// What is needed for this medal (FEATURE-SPEC §7).
    var requirement: String {
        switch self {
        case .noMedal: return "No medal yet."
        case .bronze: return "Bronze: all sections with ★★ in tempo mode."
        case .silver: return "Silver: a run-through with at least 90% at full tempo."
        case .gold: return "Gold: silver, repeated after a night, with at least 96%."
        }
    }
}

// MARK: - Popular songs

/// A popular song with a recommended stage. Placeholder data model: fact sheets will follow.
struct PopularSong: Identifiable, Hashable {
    enum Rights: Hashable {
        /// public domain - own arrangement in the app (or planned).
        case publicDomain
        /// Protected - fact sheet + notes obtained legally from import.
        case protected
    }

    var title: String
    /// Recommended stage (from).
    var stage: Int
    var stageLabel: String
    var rights: Rights
    var id: String { title }

    /// Fixed list, sorted by recommended stage.
    static let all: [PopularSong] = {
        func p(_ t: String, _ s: Int, _ label: String) -> PopularSong {
            PopularSong(title: t, stage: s, stageLabel: label, rights: .publicDomain)
        }
        func c(_ t: String, _ s: Int, _ label: String) -> PopularSong {
            PopularSong(title: t, stage: s, stageLabel: label, rights: .protected)
        }
        var list: [PopularSong] = [
            p("Happy Birthday", 2, "Stage 2 / 4"),
            p("Für Elise", 2, "Stage 2 / 5 / 8"),
            p("Wellerman (Folk Song Part)", 4, "Stage 4"),
            p("The Entertainer", 7, "Stage 7 / 8"),
            p("William Tell Overture", 7, "Stage 7 / 8"),
        ]
        let s4: [String] = [
            "Imagine", "Let It Be", "Someone Like You", "Perfect", "Let It Go", "Counting Stars",
            "Shape of You", "See You Again", "Clocks", "7 Years", "Blinding Lights",
        ]
        let s5: [String] = [
            "Comptine d'un autre été", "River Flows in You", "Nuvole Bianche", "Experience",
            "Interstellar", "All of Me", "Hallelujah", "Star Wars: Imperial March", "Pirates of the Caribbean",
        ]
        let s7: [String] = [
            "Bohemian Rhapsody", "Pirates of the Caribbean – Medley",
        ]
        list += s4.map { c($0, 4, "from stage 4") }
        list += s5.map { c($0, 5, "Stage 5–6") }
        list += s7.map { c($0, 7, "from stage 7") }
        return list
    }()
}

// MARK: - Texts

enum LibraryText {
    /// Note name according to docs/GLOSSARY.md (English, C4 = Middle C) - only via `PitchLabel`.
    static func pitchName(_ midi: Int) -> String { PitchLabel.name(midi) }

    /// Pitch range in words, for example, "C4–G5".
    static func span(_ range: ClosedRange<Int>) -> String { "\(pitchName(range.lowerBound))–\(pitchName(range.upperBound))" }

    /// Key in English, e.g., "G major," "A minor" (Glossary: "C major" → "C major").
    static func keyName(_ key: KeySignature) -> String {
        "\(PitchNaming.international.letterName(key.tonic)) \(key.mode == .major ? "major" : "minor")"
    }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    /// Note Value in words from `NoteValue.description` (Glossary: "dotted half" → "Dotted Half Note").
    static func valueName(_ duration: Fraction) -> String {
        NoteValue.exact(duration)?.description ?? "Length \(duration)"
    }

    /// Measure notation: "Measure 3" or "Measures 1–4" (numbers as shown in the score).
    static func measures(_ range: ClosedRange<Int>, in score: Score?) -> String {
        func number(_ i: Int) -> Int {
            guard let score, score.measures.indices.contains(i) else { return i + 1 }
            return score.measures[i].number
        }
        return range.count == 1 ? "Measure \(number(range.lowerBound))"
            : "Measures \(number(range.lowerBound))–\(number(range.upperBound))"
    }

    /// Name of a simplification - the same as in the player (`SimplificationLevel.displayName`, glossary).
    static func simplificationName(_ level: SimplificationLevel) -> String { level.displayName }

    /// What makes a simplification (for menu help).
    static func simplificationHelp(_ level: SimplificationLevel) -> String {
        switch level {
        case .melodyOnly: return "Only the top melody line of the right hand, as single notes."
        case .rightHandOnly: return "The complete right hand, without the left hand."
        case .melodyAndBass: return "Melody plus the root in the left hand per chord or half measure."
        case .chordsInsteadOfAccompaniment: return "The right hand stays, simple chords in the left instead of the accompaniment."
        case .fewerNotes: return "Right-hand chords reduced to the melody, repetitions merged."
        }
    }

    /// Title of a stage of guided practice, e.g., "Measures 1–4 · right hand · 60%".
    static func guidedStageTitle(_ stage: GuidedStage, score: Score?) -> String {
        switch stage.kind {
        case .wholePiece: return "Whole piece at the target tempo"
        case .chain: return "Link \(measures(stage.measures, in: score))"
        case .section:
            return "\(measures(stage.measures, in: score)) · \(handName(stage.hands)) · \(Int(stage.tempoPercent.rounded()))%"
        }
    }

    static func handName(_ hands: HandSelection) -> String {
        switch hands {
        case .right: return "right hand"
        case .left: return "left hand"
        case .both: return "both hands"
        }
    }

    /// Test result in simple words according to the glossary (instead of the technical tester's report).
    static func issueText(_ issue: ValidationIssue, in score: Score?) -> String {
        let at = issue.measureIndex.map { measures($0...$0, in: score) + ": " } ?? ""
        switch issue.kind {
        case .emptyScore: return "No notes found."
        case .emptyStaff:
            if let si = issue.staffIndex, let staves = score?.staves, staves.indices.contains(si) {
                let hand = staves[si].hand
                return "The \(hand == .right ? "right" : "left") hand has no notes."
            }
            return "One hand has no notes."
        case .measureUnderfull: return "\(at)too short – a note or a rest is probably missing."
        case .crossesBarline: return "\(at)a note extends past the bar line. Often a note value just before it is wrong."
        case .overlappingEvents: return "\(at)notes of the same hand overlap."
        case .danglingTie, .tieWithoutStart, .tieAcrossVoices: return "\(at)a tie without a matching note."
        case .outOfRange: return "\(at)notes outside your 61 keys (C2–C7)."
        case .keyMismatch, .modeMismatch:
            if let k = issue.suggestedKey { return "The key signature doesn't quite match the notes – more likely \(keyName(k))." }
            return "The key signature doesn't quite match the notes."
        case .largeLeap: return "\(at)unusually large jump – listen to check whether it is right."
        case .wideSpan: return "\(at)chord with a wide span – hard to reach with one hand."
        case .tinyValue: return "\(at)very short note value."
        case .duplicateNote: return "\(at)a note appears twice in the chord."
        case .implausibleTempo: return "\(at)unusual tempo marking – please check."
        case .missingTempo: return "No tempo given – the app uses tempo 80."
        case .invalidTimeSignature: return "\(at)unusual time signature."
        case .invalidNoteValue: return "\(at)invalid note value."
        case .invalidFinger: return "\(at)invalid fingering (only 1–5)."
        case .invalidPitch: return "\(at)unusual accidental or invalid note."
        default: return "\(at)technical error in the notation file."
        }
    }

    /// Summary of the automatic check (for test status and database note).
    static func reportSummary(_ report: ValidationReport) -> String {
        if report.isAutomaticallyVerified { return "Checked automatically: nothing unusual." }
        let n = report.errors.count + report.warnings.count
        return "Automatic check: \(n) issue\(n == 1 ? "" : "s")."
    }

    static let legalHint = "Only import sheet music you are allowed to use (e.g. bought, public domain or written by you). Everything stays on your Mac – nothing is uploaded."

    static func date(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB")))
    }

    static func shortDate(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_GB")))
    }
}
