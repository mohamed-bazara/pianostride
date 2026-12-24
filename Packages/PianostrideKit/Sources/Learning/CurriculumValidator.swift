import Foundation
import MusicCore

/// A result of the learning path exam.
public struct CurriculumIssue: Hashable, Sendable, CustomStringConvertible {
    public enum Severity: String, Hashable, Sendable {
        /// The learning path is not usable in this way (loading with `loadValidated` fails).
        case error
        /// Probably an accident, but runnable (e.g., lesson > 60 minutes).
        case warning
    }

    public var severity: Severity
    /// Location indication from outside to inside, e.g., ["stage s1", "Lesson s1.3", "Step 2 (play)"].
    public var location: [String]
    public var message: String

    public init(_ severity: Severity, _ location: [String], _ message: String) {
        self.severity = severity
        self.location = location
        self.message = message
    }

    public var description: String {
        (location.isEmpty ? "" : location.joined(separator: " › ") + ": ") + message
    }
}

/// Checks a loaded learning path for content errors that the schema alone does not detect.
///
/// Why separate from decoding? The decoder checks the format and types (missing fields, typos in field names)
/// and stops at the first error. Content rules (order of IDs, references to pieces, sound range), on the
/// other hand, should be reported ALL at once – otherwise authors have to correct errors for errors in many
/// run-throughs. Moreover, the check requires external knowledge (piece IDs from the library) that the
/// decoder does not have.
public struct CurriculumValidator: Sendable {
    /// Piece IDs of the library; nil = do not check references (e.g. in the editor without a library).
    public var knownPieceIDs: Set<String>?
    /// Known animation IDs of the app target; nil = do not check.
    public var knownAnimations: Set<String>?
    /// Allowed tempo range in percent (player: 25–125%).
    public var tempoPercentRange: ClosedRange<Double> = 25...125

    public init(knownPieceIDs: Set<String>? = nil, knownAnimations: Set<String>? = nil) {
        self.knownPieceIDs = knownPieceIDs
        self.knownAnimations = knownAnimations
    }

    /// All findings (errors and warnings) in file order.
    public func validate(_ curriculum: Curriculum) -> [CurriculumIssue] {
        var issues: [CurriculumIssue] = []
        if curriculum.stages.isEmpty {
            issues.append(.init(.error, ["Learning path"], "The learning path contains no stage."))
        }
        var stageIDs = Set<String>()
        var lessonIDs = Set<String>()
        var cardOrigins: [String: String] = [:]
        var previousNumber: Int?

        for (si, stage) in curriculum.stages.enumerated() {
            let sLoc = ["Stage \(stage.id.isEmpty ? "no. \(si + 1)" : stage.id)"]
            func add(_ sev: CurriculumIssue.Severity, _ msg: String) { issues.append(.init(sev, sLoc, msg)) }

            if !stageIDs.insert(stage.id).inserted { add(.error, "Stage ID “\(stage.id)” appears more than once.") }
            if let n = LessonID.parseStage(stage.id) {
                if n != stage.number { add(.error, "ID “\(stage.id)” doesn't match number \(stage.number).") }
            } else {
                add(.error, "Stage ID “\(stage.id)” doesn't have the form “s<number>”, e.g. “s0”.")
            }
            if let prev = previousNumber {
                if stage.number <= prev {
                    add(.error, "Stage \(stage.number) comes after stage \(prev) – stages must be in ascending order.")
                } else if stage.number != prev + 1 {
                    add(.warning, "A stage is missing between stage \(prev) and \(stage.number).")
                }
            }
            previousNumber = stage.number
            if stage.title.trimmingCharacters(in: .whitespaces).isEmpty { add(.error, "Title is missing.") }
            if stage.lessons.isEmpty { add(.error, "The stage contains no lesson.") }

            // Final lesson
            let finals = stage.lessons.filter(\.isStageFinal)
            if stage.lessons.contains(where: { $0.id == stage.finalLessonID }) {
                if let final = stage.finalLesson, !final.isStageFinal {
                    add(.error, "Final lesson “\(stage.finalLessonID)” is not marked with “isStageFinal: true”.")
                }
                if stage.lessons.last?.id != stage.finalLessonID {
                    add(.warning, "The final lesson “\(stage.finalLessonID)” is not the last lesson of the stage.")
                }
            } else {
                add(.error, "There is no final lesson “\(stage.finalLessonID)” in this stage.")
            }
            for extra in finals where extra.id != stage.finalLessonID {
                add(.error, "Lesson “\(extra.id)” is marked as final, but the stage names “\(stage.finalLessonID)”.")
            }

            for (li, lesson) in stage.lessons.enumerated() {
                let lLoc = sLoc + ["Lesson \(lesson.id.isEmpty ? "no. \(li + 1)" : lesson.id)"]
                validate(lesson: lesson, index: li, stage: stage, location: lLoc, lessonIDs: &lessonIDs,
                         cardOrigins: &cardOrigins, issues: &issues)
            }
        }
        return issues
    }

    public func errors(in curriculum: Curriculum) -> [CurriculumIssue] {
        validate(curriculum).filter { $0.severity == .error }
    }

    /// Throws `CurriculumError(.validationFailed)` if there are errors (not warnings).
    public func validateOrThrow(_ curriculum: Curriculum) throws {
        let errors = errors(in: curriculum)
        if !errors.isEmpty { throw CurriculumError(.validationFailed(errors)) }
    }

    // MARK: Lesson

    private func validate(lesson: Lesson, index: Int, stage: Stage, location loc: [String],
                          lessonIDs: inout Set<String>, cardOrigins: inout [String: String],
                          issues: inout [CurriculumIssue]) {
        func add(_ sev: CurriculumIssue.Severity, _ msg: String) { issues.append(.init(sev, loc, msg)) }

        if !lessonIDs.insert(lesson.id).inserted { add(.error, "Lesson ID “\(lesson.id)” appears more than once.") }
        if let parsed = LessonID.parse(lesson.id) {
            if parsed.stage != stage.number {
                add(.error, "According to its ID, lesson “\(lesson.id)” belongs to stage \(parsed.stage) but is in stage \(stage.number).")
            }
            if parsed.number != index + 1 {
                add(.error, "Expected “\(LessonID.make(stage: stage.number, number: index + 1))” at position \(index + 1) – lessons are numbered from 1 without gaps.")
            }
        } else {
            add(.error, "Lesson ID “\(lesson.id)” doesn't have the form “s<stage>.<no>”, e.g. “s0.1”.")
        }
        if lesson.title.trimmingCharacters(in: .whitespaces).isEmpty { add(.error, "Title is missing.") }
        if lesson.strands.isEmpty { add(.warning, "No strands given (for path map and daily plan).") }
        if Set(lesson.strands).count != lesson.strands.count { add(.warning, "A strand is given twice.") }
        if lesson.estimatedMinutes <= 0 {
            add(.error, "“estimatedMinutes” must be greater than 0.")
        } else if lesson.estimatedMinutes > 60 {
            add(.warning, "\(lesson.estimatedMinutes) minutes is very long for a lesson (daily plan: 5–10 minutes).")
        }
        if lesson.steps.isEmpty { add(.error, "The lesson has no steps.") }
        if !lesson.steps.isEmpty && lesson.requiredStepIndices.isEmpty {
            add(.warning, "No required step – the lesson would be “completed” without practice.")
        }
        if let setup = lesson.setupCard, setup.trimmingCharacters(in: .whitespaces).isEmpty {
            add(.error, "“setupCard” is empty.")
        }
        if let rules = lesson.passRules { validate(rules: rules, location: loc, issues: &issues) }

        var seenInLesson = Set<String>()
        for card in lesson.introducesCards {
            guard let parsed = CardID(card.id) else {
                let kinds = CardKind.allCases.map(\.rawValue).joined(separator: ", ")
                add(.error, "Card ID “\(card.id)” is invalid (kinds: \(kinds); e.g. “note:treble:C4”, “chord:Am”, “interval:m3”).")
                continue
            }
            if case .term = parsed, card.label == nil {
                add(.warning, "Term card “\(card.id)” has no “label” – the ID is shown.")
            }
            if parsed.canonical != card.id {
                add(.warning, "Please write card ID “\(card.id)” as “\(parsed.canonical)” (canonical spelling).")
            }
            let key = parsed.canonical
            if !seenInLesson.insert(key).inserted {
                add(.warning, "Card “\(card.id)” appears twice in this lesson.")
            } else if let origin = cardOrigins[key] {
                add(.warning, "Card “\(card.id)” was already introduced in lesson \(origin).")
            } else {
                cardOrigins[key] = lesson.id
            }
        }

        for (i, step) in lesson.steps.enumerated() {
            validate(step: step, location: loc + ["Step \(i + 1) (\(step.type.rawValue))"], issues: &issues)
        }
    }

    private func validate(rules: PassRules, location loc: [String], issues: inout [CurriculumIssue]) {
        for (name, value) in rules.allThresholds {
            let upper = name.hasSuffix("TempoRatio") ? 1.5 : 1.0
            if !(0...upper).contains(value) || !value.isFinite {
                issues.append(.init(.error, loc, "“passRules.\(name)” = \(value) is not between 0 and \(upper)."))
            }
        }
        if rules.twoStarNoteAccuracy > rules.threeStarNoteAccuracy || rules.twoStarTiming > rules.threeStarTiming
            || rules.twoStarMinTempoRatio > rules.threeStarMinTempoRatio {
            issues.append(.init(.warning, loc, "The ★★ thresholds are stricter than the ★★★ thresholds."))
        }
        if rules.practicePass > rules.practiceTwoStar || rules.practiceTwoStar > rules.practiceThreeStar {
            issues.append(.init(.warning, loc, "The practice thresholds are not ascending (practicePass ≤ practiceTwoStar ≤ practiceThreeStar)."))
        }
    }

    // MARK: Step

    private func validate(step: LessonStep, location loc: [String], issues: inout [CurriculumIssue]) {
        func add(_ sev: CurriculumIssue.Severity, _ msg: String) { issues.append(.init(sev, loc, msg)) }
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        func checkTempo(_ value: Double, _ field: String) {
            if !tempoPercentRange.contains(value) {
                add(.error, "“\(field)” = \(value) is outside \(Int(tempoPercentRange.lowerBound))–\(Int(tempoPercentRange.upperBound))%.")
            }
        }
        func checkMeasures(_ m: ClosedRange<Int>?) {
            if let m, m.lowerBound < 0 { add(.error, "Measure numbers must not be negative.") }
        }
        func checkMIDI(_ midi: Int, _ field: String) {
            if !KeyboardRange.contains(midi) {
                add(.error, "“\(field)”: note \(midi) is outside the keyboard (C2–C7 = 36–96).")
            }
        }

        switch step {
        case .explain(let s):
            if blank(s.title) { add(.error, "Title is missing.") }
            if s.paragraphs.isEmpty || s.paragraphs.allSatisfy(blank) { add(.error, "The explanation card has no text.") }
            if s.paragraphs.count > 4 { add(.warning, "More than 4 paragraphs – explanation cards should be readable in 60 seconds.") }
            if let anim = s.animation, let known = knownAnimations, !known.contains(anim) {
                add(.error, "Animation “\(anim)” is unknown.")
            }
            if let tnt = s.snippetTNT, blank(tnt) { add(.error, "“snippetTNT” is empty.") }
        case .listen(let s):
            if blank(s.title) { add(.error, "Title is missing.") }
            validate(scoreRef: s.scoreRef, add: add)
            checkTempo(s.tempoPercent, "tempoPercent")
            checkMeasures(s.measures)
        case .play(let s):
            if blank(s.title) { add(.error, "Title is missing.") }
            validate(scoreRef: s.scoreRef, add: add)
            checkTempo(s.tempoPercent, "tempoPercent")
            checkTempo(s.targetTempoPercent, "targetTempoPercent")
            if s.tempoPercent > s.targetTempoPercent {
                add(.warning, "Starting tempo \(s.tempoPercent)% is above target tempo \(s.targetTempoPercent)%.")
            }
            checkMeasures(s.measures)
            if let c = s.countInBars, !(0...4).contains(c) { add(.error, "“countInBars” = \(c) – allowed are 0 to 4 measures.") }
            if s.mode == .wait && s.metronome { add(.warning, "A metronome makes no sense in wait mode.") }
        case .findKeys(let s):
            if blank(s.title) { add(.error, "Title is missing.") }
            if blank(s.instruction) { add(.error, "Instruction is missing.") }
            if s.targets.isEmpty { add(.error, "“targets” is empty.") }
            s.targets.forEach { checkMIDI($0, "targets") }
        case .quiz(let s):
            if blank(s.question) { add(.error, "Question is missing.") }
            let hasChoices = !s.answers.isEmpty || s.correctIndex != nil
            if hasChoices && s.answerMIDI != nil {
                add(.error, "Give either answers with “correctIndex” OR “answerMIDI”, not both.")
            } else if let midi = s.answerMIDI {
                checkMIDI(midi, "answerMIDI")
            } else {
                if s.answers.count < 2 { add(.error, "A quiz needs at least two answers (or “answerMIDI”).") }
                if s.answers.contains(where: blank) { add(.error, "An answer is empty.") }
                if let ci = s.correctIndex {
                    if !s.answers.indices.contains(ci) {
                        add(.error, "“correctIndex” = \(ci) – there are only \(s.answers.count) answers (counting from 0).")
                    }
                } else {
                    add(.error, "“correctIndex” is missing.")
                }
                if Set(s.answers).count != s.answers.count { add(.warning, "Two answers are identical.") }
            }
        case .ear(let s):
            if !(1...s.kind.maxLevel).contains(s.level) {
                add(.error, "“level” = \(s.level) – \(s.kind.displayName) has levels 1–\(s.kind.maxLevel).")
            }
            if !(1...50).contains(s.count) { add(.error, "“count” = \(s.count) – allowed are 1 to 50 tasks.") }
        case .rhythm(let s):
            if let tnt = s.patternTNT, blank(tnt) { add(.error, "“patternTNT” is empty.") }
            if let level = s.generatorLevel, !RhythmPatternGenerator.levels.contains(level) {
                add(.error, "“generatorLevel” = \(level) – allowed are \(RhythmPatternGenerator.levels.lowerBound)–\(RhythmPatternGenerator.levels.upperBound).")
            }
            if !(1...50).contains(s.count) { add(.error, "“count” = \(s.count) – allowed are 1 to 50 tasks.") }
        case .game(let s):
            if let t = s.targetScore, t < 0 { add(.error, "“targetScore” must not be negative.") }
            validate(game: s, add: add)
        case .improvise(let s):
            if TheoryNames.pitchName(s.tonic) == nil { add(.error, "Tonic “\(s.tonic)” is not a note name like “C” or “F#”.") }
            let key = s.backingKey
            let tokens = s.backingTokens
            if tokens.isEmpty { add(.error, "“backing” contains no chords.") }
            if let key {
                for t in tokens where TheoryNames.progressionChord(t, in: key) == nil {
                    add(.error, "Chord “\(t)” in “backing” is unknown.")
                }
            }
            if !(1...64).contains(s.bars) { add(.error, "“bars” = \(s.bars) – allowed are 1 to 64 measures.") }
            if !(30...200).contains(s.tempo) { add(.error, "“tempo” = \(s.tempo) bpm is outside 30–200.") }
            if s.callAndResponse && s.bars % 4 != 0 {
                add(.warning, "Call and response alternates every 2 measures – “bars” should be a multiple of 4.")
            }
        case .accompany(let s):
            if s.keySignature == nil { add(.error, "Key “\(s.key)” is unknown (e.g. “C”, “Am”, “Bb”).") }
            if s.progression.isEmpty { add(.error, "“progression” is empty.") }
            if let k = s.keySignature {
                for t in s.progression where TheoryNames.progressionChord(t, in: k) == nil {
                    add(.error, "Chord “\(t)” is neither a chord symbol nor a scale degree (e.g. “Am” or “vi”).")
                }
            }
            if !(1...64).contains(s.bars) { add(.error, "“bars” = \(s.bars) – allowed are 1 to 64 measures.") }
            if !(30...200).contains(s.tempo) { add(.error, "“tempo” = \(s.tempo) bpm is outside 30–200.") }
        case .setup(let s):
            if blank(s.cardID) { add(.error, "“cardID” is empty.") }
        }
    }

    private func validate(scoreRef: ScoreRef, add: (CurriculumIssue.Severity, String) -> Void) {
        switch scoreRef {
        case .inlineTNT(let t):
            if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add(.error, "The TNT notation text is empty.") }
        case .piece(let id, let variant):
            if id.isEmpty { add(.error, "Piece ID is empty.") }
            if let known = knownPieceIDs, !known.contains(id) {
                add(.error, "There is no piece “\(id)” in the library.")
            }
            if let v = variant, v.isEmpty { add(.error, "“variant” is empty.") }
        }
    }

    /// Read game parameters in a typical way - so typos are already noticeable when loading.
    private func validate(game: GameStep, add: (CurriculumIssue.Severity, String) -> Void) {
        do {
            switch game.game {
            case .noteFlash: _ = try game.decodeParameters(NoteFlashConfig.self)
            case .chordFlash: _ = try game.decodeParameters(ChordFlashConfig.self)
            case .sightReading, .readingCheck: _ = try game.decodeParameters(SightReadingParameters.self)
            case .scales: _ = try game.decodeParameters(ScaleExerciseParameters.self)
            }
        } catch {
            let detail = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            add(.error, "Parameters for \(game.game.displayName) are invalid: \(detail)")
        }
    }
}
