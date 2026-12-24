import Foundation
import Learning
import MusicCore
import MusicIO

extension ContentLibrary {
    /// All content problems as plain sentences (errors and – with "Warning:" – warnings). Blank means:
    /// deliverable.
    public func validate() -> [String] {
        validationIssues().map(\.description)
    }

    /// Fully check the catalog, notes and learning path and report ALL findings at once.
    ///
    /// Checked:
    /// - Catalog: clear IDs, files available, stages 0–8, difficulty 1–5, each variant matches and passes
    ///   `ScoreChecks` (chord progressions, 61 keys, fingerings 1–5, ties);
    /// - learning path: each step file loads, `CurriculumValidator` with known piece IDs and animations,
    ///   variants of piece references exist, setup cards are known;
    /// - Notes in the learning path: each inline TNT text (exercises, note examples, rhythms) pairs and
    ///   passes `ScoreChecks`, note ranges exist, and the selected hand has notes;
    /// - Sound library: Mandatory play steps and note flash areas of stages 0–2 remain in the lesson’s sound
    ///   library (`LessonVocabulary`).
    public func validationIssues() -> [ContentIssue] {
        var issues: [ContentIssue] = []
        let catalog = validateCatalog(into: &issues)
        if let curriculum = loadCurriculumForValidation(catalog: catalog, into: &issues) {
            validateLessons(curriculum, catalog: catalog, into: &issues)
        }
        return issues
    }

    // MARK: Catalog

    private func validateCatalog(into issues: inout [ContentIssue]) -> PieceCatalog? {
        let loc = ["Pieces/\(Self.catalogFileName)"]
        let catalog: PieceCatalog
        do {
            catalog = try pieceCatalog()
        } catch {
            issues.append(.init(.error, loc, error.contentMessage))
            return nil
        }
        if catalog.pieces.isEmpty { issues.append(.init(.error, loc, "The catalog contains no pieces.")) }

        var pieceIDs = Set<String>()
        var referencedFiles = Set<String>()
        for piece in catalog.pieces {
            let pLoc = loc + ["Piece “\(piece.id)”"]
            func add(_ sev: ContentIssue.Severity, _ msg: String) { issues.append(.init(sev, pLoc, msg)) }
            if !pieceIDs.insert(piece.id).inserted { add(.error, "The piece ID appears more than once.") }
            if piece.id.isEmpty || piece.id.contains(where: { $0.isWhitespace || $0.isUppercase }) {
                add(.error, "Piece IDs consist of lowercase letters, digits and hyphens.")
            }
            if piece.title.trimmingCharacters(in: .whitespaces).isEmpty { add(.error, "Title is missing.") }
            if piece.license.trimmingCharacters(in: .whitespaces).isEmpty { add(.error, "License information is missing.") }
            if piece.variants.isEmpty { add(.error, "The piece has no variant.") }
            var variantIDs = Set<String>()
            for variant in piece.variants {
                let vLoc = pLoc + ["Variant “\(variant.id)”"]
                func addV(_ sev: ContentIssue.Severity, _ msg: String) { issues.append(.init(sev, vLoc, msg)) }
                if !variantIDs.insert(variant.id).inserted { addV(.error, "The variant ID appears more than once.") }
                if !(0...8).contains(variant.stage) { addV(.error, "There is no stage \(variant.stage) (0–8).") }
                if !(1...5).contains(variant.difficulty) {
                    addV(.error, "Difficulty \(variant.difficulty) is outside 1–5.")
                }
                referencedFiles.insert(variant.file)
                do {
                    let score = try score(pieceID: piece.id, variantID: variant.id)
                    for problem in ScoreChecks.problems(in: score) { addV(.error, "\(variant.file): \(problem)") }
                } catch {
                    addV(.error, error.contentMessage)
                }
            }
        }
        // Remaining note files without catalog entry.
        if let files = try? FileManager.default.contentsOfDirectory(atPath: piecesDirectory.path) {
            for file in files.sorted() where file.hasSuffix(".tnt") && !referencedFiles.contains(file) {
                issues.append(.init(.warning, ["Pieces/\(file)"], "The file is not listed in any catalog entry."))
            }
        }
        return catalog
    }

    // MARK: Load the learning path

    private func loadCurriculumForValidation(catalog: PieceCatalog?, into issues: inout [ContentIssue]) -> Curriculum? {
        let index: CurriculumIndex
        do {
            index = try curriculumIndex()
        } catch {
            issues.append(.init(.error, ["Curriculum/\(Self.indexFileName)"], error.contentMessage))
            return nil
        }
        var stages: [Stage] = []
        var loadedAll = true
        for file in index.files {
            do {
                let part = try loadCurriculumFile(file)
                if part.stages.count != 1 {
                    issues.append(.init(.warning, ["Curriculum/\(file)"],
                                        "The file contains \(part.stages.count) stages – one stage per file is intended."))
                }
                stages += part.stages
            } catch {
                loadedAll = false
                issues.append(.init(.error, ["Curriculum/\(file)"], error.contentMessage))
            }
        }
        if let files = try? FileManager.default.contentsOfDirectory(atPath: curriculumDirectory.path) {
            let listed = Set(index.files)
            for file in files.sorted() where file.hasSuffix(".json") && file != Self.indexFileName && !listed.contains(file) {
                issues.append(.init(.warning, ["Curriculum/\(file)"], "The file is not in the index and is not loaded."))
            }
        }
        guard !stages.isEmpty else { return nil }
        let curriculum = Curriculum(stages: stages)
        // If a file is missing, reports about gaps and order would only be consequential errors.
        let validator = CurriculumValidator(knownPieceIDs: catalog?.pieceIDs, knownAnimations: ContentCatalog.animationIDs)
        for issue in validator.validate(curriculum) {
            if !loadedAll && issue.severity == .warning { continue }
            issues.append(.init(issue.severity == .error ? .error : .warning, issue.location, issue.message))
        }
        return curriculum
    }

    // MARK: Lessons and steps

    private func validateLessons(_ curriculum: Curriculum, catalog: PieceCatalog?, into issues: inout [ContentIssue]) {
        for stage in curriculum.stages {
            for lesson in stage.lessons {
                let lLoc = ["Stage \(stage.id)", "Lesson \(lesson.id)"]
                if let card = lesson.setupCard, !ContentCatalog.setupCardIDs.contains(card) {
                    issues.append(.init(.error, lLoc, "Setup card “\(card)” is unknown."))
                }
                let vocabulary = LessonVocabulary.vocabulary(for: lesson.id)
                let hasPlay = lesson.steps.contains { if case .play = $0 { return true } else { return false } }
                if vocabulary == nil, hasPlay, LessonVocabulary.coveredStages.contains(stage.number) {
                    issues.append(.init(.warning, lLoc, "No note vocabulary is defined for this lesson (LessonVocabulary)."))
                }
                for (i, step) in lesson.steps.enumerated() {
                    let sLoc = lLoc + ["Step \(i + 1) (\(step.type.rawValue))"]
                    validate(step: step, vocabulary: vocabulary, catalog: catalog, location: sLoc, into: &issues)
                }
            }
        }
    }

    private func validate(step: LessonStep, vocabulary: PitchVocabulary?, catalog: PieceCatalog?,
                          location loc: [String], into issues: inout [ContentIssue]) {
        func add(_ sev: ContentIssue.Severity, _ msg: String) { issues.append(.init(sev, loc, msg)) }

        switch step {
        case .explain(let s):
            if let snippet = s.snippetTNT, !snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = checkedInline(snippet, what: "Notation example", add: add)
            }
        case .rhythm(let s):
            if let pattern = s.patternTNT, !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let score = checkedInline(pattern, what: "Rhythm", add: add) {
                let pitches = Set(Timeline(score: score).notes.map(\.midi))
                if pitches.count > 1 {
                    add(.warning, "A rhythm pattern is played on one key but contains \(pitches.count) different notes.")
                }
            }
        case .listen(let s):
            if let score = checkedScore(s.scoreRef, catalog: catalog, add: add) {
                _ = checkedTimeline(score, hands: s.hands, measures: s.measures, add: add)
            }
        case .play(let s):
            if let score = checkedScore(s.scoreRef, catalog: catalog, add: add),
               let timeline = checkedTimeline(score, hands: s.hands, measures: s.measures, add: add),
               let vocabulary, s.required {
                var reported = Set<Int>()
                for note in timeline.notes where !vocabulary.contains(note.midi) && reported.insert(note.midi).inserted {
                    let measure = timeline.measures.indices.contains(note.measureIndex)
                        ? "Measure \(timeline.measures[note.measureIndex].number)" : "?"
                    add(.error, "\(PitchNaming.standard.name(note.pitch)) (\(measure)) is outside the note vocabulary of the lesson: \(vocabulary.name).")
                }
            }
        case .game(let s):
            if s.game == .noteFlash, let vocabulary, let config = try? s.decodeParameters(NoteFlashConfig.self) {
                let outside = Set(config.candidates().map(\.midi)).subtracting(vocabulary.allowed).sorted()
                if !outside.isEmpty {
                    let names = outside.map { PitchNaming.standard.name(SpelledPitch.spelling(forMIDI: $0)) }
                    add(.error, "Note Flash asks for \(names.joined(separator: ", ")) – outside the note vocabulary: \(vocabulary.name).")
                }
            }
        case .setup(let s):
            if !ContentCatalog.setupCardIDs.contains(s.cardID) {
                add(.error, "Setup card “\(s.cardID)” is unknown (known: \(ContentCatalog.setupCardIDs.sorted().joined(separator: ", "))).")
            }
        case .findKeys, .quiz, .ear, .improvise, .accompany:
            break // // The CurriculumValidator already checks pitch, stages and chords.
        }
    }

    /// Score of a musical reference; errors (unknown piece/variation, TNT) are reported. The catalog section
    /// already checks the piece scores itself – here only inline notes.
    private func checkedScore(_ ref: ScoreRef, catalog: PieceCatalog?,
                              add: (ContentIssue.Severity, String) -> Void) -> Score? {
        switch ref {
        case .inlineTNT(let text):
            return checkedInline(text, what: "Inline notes", add: add)
        case .piece(let id, let variantID):
            guard let catalog else { return nil } // // The catalog error has already been reported.
            guard let piece = catalog.piece(id: id) else { return nil } // // reports the CurriculumValidator
            guard piece.resolveVariant(variantID) != nil else {
                let known = piece.variants.map(\.id).joined(separator: ", ")
                add(.error, "Piece “\(id)” has no variant “\(variantID ?? "(default)")” (available: \(known)).")
                return nil
            }
            return try? score(pieceID: id, variantID: variantID)
        }
    }

    private func checkedInline(_ text: String, what: String, add: (ContentIssue.Severity, String) -> Void) -> Score? {
        do {
            let score = try inlineScore(text, context: what)
            for problem in ScoreChecks.problems(in: score) { add(.error, "\(what): \(problem)") }
            return score
        } catch {
            add(.error, error.contentMessage)
            return nil
        }
    }

    /// Timeline for hand and tap area; reports missing measures and empty selection.
    private func checkedTimeline(_ score: Score, hands: HandSelection, measures: ClosedRange<Int>?,
                                 add: (ContentIssue.Severity, String) -> Void) -> Timeline? {
        var indexRange: ClosedRange<Int>?
        if let measures {
            guard let range = ScoreChecks.measureIndexRange(measures, in: score) else {
                let numbers = score.measures.map(\.number)
                let available = numbers.isEmpty ? "none" : "\(numbers.min() ?? 0)–\(numbers.max() ?? 0)"
                add(.error, "Measures \(measures.lowerBound)–\(measures.upperBound) don't exist in the score (available: \(available)).")
                return nil
            }
            indexRange = range
        }
        let timeline = Timeline(score: score, hands: hands, measureRange: indexRange)
        if timeline.notes.isEmpty {
            add(.error, "The chosen measures contain no notes for “\(hands.displayName)”.")
            return nil
        }
        return timeline
    }
}
