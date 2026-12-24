import Foundation
import Testing
@testable import Learning
import MusicCore

/// Example learning path: one stage, three lessons, all step types. Also serves as a template for content
/// authors.
let fixtureJSON = #"""
{
  "version": 1,
  "stages": [
    {
      "id": "s0", "number": 0, "title": "Arrival", "subtitle": "Weeks 1–2",
      "summary": "Getting to know the keyboard, beat, first notes.", "helpLevel": "A", "finalLessonID": "s0.3",
      "lessons": [
        {
          "id": "s0.1", "title": "Find C", "goal": "Find every C and middle C.",
          "strands": ["reading", "technique"], "estimatedMinutes": 8,
          "introducesCards": ["note:treble:C4", {"id": "term:mittleres-c", "label": "Middle C"}],
          "setupCard": "keyboard-assistent",
          "steps": [
            {"type": "setup", "cardID": "keyboard-assistent", "title": "Prepare the Keyboard"},
            {"type": "explain", "title": "Where Is C?",
             "paragraphs": ["C is to the left of the group of two.", "There are six Cs on your keyboard."],
             "animation": "c-finden", "snippetTNT": "treble 4/4 | c4/4 |"},
            {"type": "findKeys", "title": "All Cs", "instruction": "Play all Cs from left to right.",
             "targets": [36, "C3", 60, "C5", 84, "C7"]},
            {"type": "quiz", "question": "Where is middle C?", "answerMIDI": "C4",
             "explanation": "Your keyboard calls it C3."},
            {"type": "quiz", "question": "How many Cs does your keyboard have?", "answers": ["5", "6", "7"],
             "correctIndex": 1, "required": false}
          ]
        },
        {
          "id": "s0.2", "title": "The Beat", "goal": "Play evenly with the metronome.",
          "strands": ["rhythm", "ear", "creative"], "estimatedMinutes": 10,
          "introducesCards": ["rhythm:quarter", "interval:P8"],
          "passRules": {"practiceTwoStar": 0.8},
          "steps": [
            {"type": "listen", "title": "Listen", "scoreRef": {"tnt": "treble 4/4 | c4/4 c4/4 c4/4 c4/4 |"}, "tempoPercent": 80},
            {"type": "rhythm", "patternTNT": "rhythm 4/4 | q q h |", "mode": "read", "count": 3},
            {"type": "rhythm", "title": "Play Back", "generatorLevel": 1},
            {"type": "ear", "kind": "higherLower", "level": 1, "count": 5},
            {"type": "improvise", "scale": "majorPentatonic", "tonic": "F#", "backing": "I IV V I", "bars": 8,
             "callAndResponse": true}
          ]
        },
        {
          "id": "s0.3", "title": "Stage 0 Finale", "goal": "All Cs in time and a first song.",
          "strands": ["reading", "rhythm", "technique", "ear", "harmony", "creative"], "estimatedMinutes": 12,
          "isStageFinal": true,
          "steps": [
            {"type": "play", "title": "Hot Cross Buns – Learn the Notes",
             "scoreRef": {"piece": "hot-cross-buns", "variant": "schwarz"}, "mode": "wait", "hands": "right"},
            {"type": "play", "title": "In Time", "scoreRef": {"piece": "hot-cross-buns", "variant": "schwarz"},
             "mode": "tempo", "hands": "right", "tempoPercent": 70, "targetTempoPercent": 100, "measures": "1-4",
             "helpLevel": "A", "countInBars": 2},
            {"type": "game", "game": "noteFlash",
             "parameters": {"clef": "treble", "preset": "landmarks", "mode": "seconds60"}, "targetScore": 2000},
            {"type": "accompany", "progression": "I V vi IV", "key": "C", "pattern": "wholeBlock", "tempo": 70,
             "bars": 4, "required": false}
          ]
        }
      ]
    }
  ]
}
"""#

func loadFixture(_ text: String = fixtureJSON) throws -> Curriculum {
    try Curriculum.load(from: Data(text.utf8))
}

/// Error text of a failed loading operation.
func loadError(_ text: String) -> String {
    do {
        _ = try loadFixture(text)
        return "no error"
    } catch {
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

@Suite("Learning path schema")
struct CurriculumSchemaTests {
    @Test func fixtureLoadsWithAllStepTypes() throws {
        let c = try loadFixture()
        #expect(c.version == 1)
        #expect(c.stages.count == 1)
        let stage = try #require(c.stages.first)
        #expect(stage.lessons.map(\.id) == ["s0.1", "s0.2", "s0.3"])
        #expect(stage.helpLevel == .a)
        let types = Set(c.allLessons.flatMap { $0.steps.map(\.type) })
        #expect(types == Set(StepType.allCases))
        #expect(stage.finalLesson?.id == "s0.3")
    }

    @Test func fieldDetailsAndDefaults() throws {
        let c = try loadFixture()
        let s01 = try #require(c.lesson(id: "s0.1"))
        guard case .findKeys(let fk) = s01.steps[2] else { Issue.record("findKeys expected"); return }
        #expect(fk.targets == [36, 48, 60, 72, 84, 96])
        #expect(fk.ordered && !fk.anyOctave && fk.required)
        guard case .quiz(let q) = s01.steps[3] else { Issue.record("quiz expected"); return }
        #expect(q.answerMIDI == 60 && q.isKeyAnswer && q.isCorrect(midi: 60) && !q.isCorrect(midi: 72))
        #expect(!s01.steps[4].isRequired)
        #expect(s01.introducesCards[1].title == "Middle C")
        #expect(s01.introducesCards[0].title == "Note C4 in the Treble Clef")

        let s03 = try #require(c.lesson(id: "s0.3"))
        guard case .play(let wait) = s03.steps[0], case .play(let tempo) = s03.steps[1] else {
            Issue.record("play expected"); return
        }
        #expect(wait.metronome == false && wait.tempoPercent == 100 && wait.required)
        #expect(tempo.metronome == true && tempo.measures == 1...4 && tempo.countInBars == 2 && tempo.helpLevel == .a)
        #expect(tempo.effectiveCountInBars(stage: 3) == 2)
        #expect(wait.effectiveCountInBars(stage: 0) == 2 && wait.effectiveCountInBars(stage: 2) == 1)
        guard case .accompany(let acc) = s03.steps[3] else { Issue.record("accompany expected"); return }
        #expect(acc.progression == ["I", "V", "vi", "IV"])
        #expect(acc.chords?.map(\.symbol) == ["C", "G", "Am", "F"])
        guard case .game(let g) = s03.steps[2] else { Issue.record("game expected"); return }
        let config = try #require(try g.decodeParameters(NoteFlashConfig.self))
        #expect(config.preset == .landmarks && config.mode == .seconds60)
        #expect(s03.referencedPieceIDs == ["hot-cross-buns"])
        #expect(c.lesson(id: "s0.2")?.effectivePassRules.practiceTwoStar == 0.8)
        #expect(c.lesson(id: "s0.2")?.effectivePassRules.practiceThreeStar == PassRules.standard.practiceThreeStar)

        let s02 = try #require(c.lesson(id: "s0.2"))
        guard case .improvise(let imp) = s02.steps[4] else { Issue.record("improvise expected"); return }
        #expect(imp.backingChords?.map(\.symbol) == ["F#", "B", "C#", "F#"])
        #expect(imp.displayTitle == "Improvise: F♯ major pentatonic")
    }

    @Test func roundTripKeepsEverything() throws {
        let original = try loadFixture()
        let data = try original.jsonData()
        let again = try Curriculum.load(from: data)
        #expect(again == original)
        // Second round: identical bytes (sorted keys, stable diffs).
        #expect(try again.jsonData() == data)
    }

    @Test func queriesAcrossThePath() throws {
        let c = try loadFixture()
        #expect(c.lesson(after: "s0.1")?.id == "s0.2")
        #expect(c.lesson(after: "s0.3") == nil)
        #expect(c.lesson(before: "s0.1") == nil)
        #expect(c.stage(containing: "s0.2")?.id == "s0")
        #expect(c.cardsIntroduced(through: "s0.1").map(\.id) == ["note:treble:C4", "term:mittleres-c"])
        #expect(c.cardsIntroduced(through: "s0.3").count == 4)
    }

    @Test func unknownStepTypeNamesLocation() {
        let text = fixtureJSON.replacingOccurrences(of: #""type": "ear""#, with: #""type": "dance""#)
        let message = loadError(text)
        #expect(message.contains("Stage s0 › Lesson s0.2 › Step 4 (dance)"))
        #expect(message.contains("Unknown step type “dance”"))
    }

    @Test func missingFieldNamesLocation() {
        let text = fixtureJSON.replacingOccurrences(of: #""mode": "wait", "#, with: "")
        let message = loadError(text)
        #expect(message.contains("Lesson s0.3 › Step 1 (play)"))
        #expect(message.contains("Required field “mode” is missing"))
    }

    @Test func typoInFieldIsRejected() {
        let text = fixtureJSON.replacingOccurrences(of: #""tempoPercent": 80"#, with: #""tempoPrecent": 80"#)
        let message = loadError(text)
        #expect(message.contains("Unknown fields “tempoPrecent”"))
        #expect(message.contains("Step 1 (listen)"))
    }

    @Test func wrongTypeAndBadValues() {
        let text = fixtureJSON.replacingOccurrences(of: #""estimatedMinutes": 8"#, with: #""estimatedMinutes": "eight""#)
        #expect(loadError(text).contains("wrong type"))
        let help = fixtureJSON.replacingOccurrences(of: #""helpLevel": "A""#, with: #""helpLevel": "E""#)
        #expect(loadError(help).contains("allowed are A, B, C, D"))
        let rhythm = fixtureJSON.replacingOccurrences(of: #""title": "Play Back", "generatorLevel": 1"#,
                                                      with: #""title": "Play Back""#)
        #expect(loadError(rhythm).contains("exactly one of the two"))
        let note = fixtureJSON.replacingOccurrences(of: #""answerMIDI": "C4""#, with: #""answerMIDI": "X9""#)
        #expect(loadError(note).contains("not a note name"))
        let version = fixtureJSON.replacingOccurrences(of: #""version": 1"#, with: #""version": 7"#)
        #expect(loadError(version).contains("version 7 is not supported"))
        #expect(loadError("{ not json").contains("not valid JSON"))
    }

    @Test func measureRangeVariants() throws {
        for (raw, expected) in [(#""3-4""#, 3...4), ("[3, 4]", 3...4), ("5", 5...5), (#""2–6""#, 2...6)] {
            let json = #"{"type": "listen", "title": "x", "scoreRef": {"piece": "p"}, "measures": \#(raw)}"#
            let step = try JSONDecoder().decode(LessonStep.self, from: Data(json.utf8))
            guard case .listen(let l) = step else { Issue.record("listen expected"); continue }
            #expect(l.measures == expected)
        }
        let bad = #"{"type": "listen", "title": "x", "scoreRef": {"piece": "p"}, "measures": [4, 3]}"#
        #expect(throws: CurriculumError.self) { try JSONDecoder().decode(LessonStep.self, from: Data(bad.utf8)) }
        let both = #"{"type": "listen", "title": "x", "scoreRef": {"piece": "p", "tnt": "x"}}"#
        #expect(throws: CurriculumError.self) { try JSONDecoder().decode(LessonStep.self, from: Data(both.utf8)) }
    }
}

@Suite("Measure ranges with a pickup")
struct MeasureRangeTests {
    @Test func printedNumbersMapToIndices() {
        // Pickup (measure 0, a quarter) + 4 full measures.
        var measures = [MeasureInfo(number: 0, offset: .zero, time: .common, key: .cMajor, actualDuration: Fraction(1, 4))]
        for n in 1...4 {
            measures.append(MeasureInfo(number: n, offset: Fraction(1, 4) + Fraction(n - 1), time: .common, key: .cMajor))
        }
        let score = Score(title: "Auftakt", measures: measures, staves: [Staff(clef: .treble, hand: .right)], tempos: [])
        let step = PlayStep(title: "Measures 1–2", scoreRef: .piece(id: "x", variant: nil), mode: .wait, measures: 1...2)
        #expect(step.measureIndexRange(in: score) == 1...2)
        let withPickup = PlayStep(title: "Auftakt + 1", scoreRef: .piece(id: "x", variant: nil), mode: .wait, measures: 0...1)
        #expect(withPickup.measureIndexRange(in: score) == 0...1)
        let outside = PlayStep(title: "too wide", scoreRef: .piece(id: "x", variant: nil), mode: .wait, measures: 7...9)
        #expect(outside.measureIndexRange(in: score) == nil)
        #expect(PlayStep(title: "everything", scoreRef: .inlineTNT("x"), mode: .wait).measureIndexRange(in: score) == nil)
    }
}

@Suite("Learning path check")
struct CurriculumValidatorTests {
    @Test func fixtureIsValid() throws {
        let c = try loadFixture()
        let issues = CurriculumValidator(knownPieceIDs: ["hot-cross-buns"]).validate(c)
        #expect(issues.filter { $0.severity == .error }.isEmpty, "\(issues)")
        _ = try Curriculum.loadValidated(from: Data(fixtureJSON.utf8), knownPieceIDs: ["hot-cross-buns"])
    }

    @Test func unknownPieceIsAnError() throws {
        let c = try loadFixture()
        let errors = CurriculumValidator(knownPieceIDs: ["ode"]).errors(in: c)
        #expect(errors.count == 2)
        #expect(errors.allSatisfy { $0.description.contains("There is no piece “hot-cross-buns” in the library") })
        #expect(errors.first?.location == ["Stage s0", "Lesson s0.3", "Step 1 (play)"])
        #expect(throws: CurriculumError.self) {
            try Curriculum.loadValidated(from: Data(fixtureJSON.utf8), knownPieceIDs: [])
        }
    }

    @Test func idOrderAndFinalLesson() throws {
        var c = try loadFixture()
        c.stages[0].lessons[1].id = "s0.5"
        c.stages[0].finalLessonID = "s0.9"
        let messages = CurriculumValidator().errors(in: c).map(\.description)
        #expect(messages.contains { $0.contains("Expected “s0.2”") })
        #expect(messages.contains { $0.contains("There is no final lesson “s0.9” in this stage") })
        #expect(messages.contains { $0.contains("marked as final") })

        var d = try loadFixture()
        d.stages[0].lessons[0].id = "s1.1"
        d.stages[0].lessons[2].id = "s0.1"
        let m2 = CurriculumValidator().errors(in: d).map(\.description)
        #expect(m2.contains { $0.contains("belongs to stage 1") })
        #expect(m2.contains { $0.contains("appears more than once") || $0.contains("Expected") })
    }

    @Test func emptyThingsAreErrors() throws {
        var c = try loadFixture()
        c.stages[0].lessons[1].steps = []
        c.stages[0].lessons[0].title = " "
        let messages = CurriculumValidator().errors(in: c).map(\.description)
        #expect(messages.contains { $0.contains("Lesson s0.2: The lesson has no steps") })
        #expect(messages.contains { $0.contains("Lesson s0.1: Title is missing") })
        #expect(CurriculumValidator().errors(in: Curriculum(stages: [])).count == 1)
    }

    @Test func stepContentChecks() throws {
        var c = try loadFixture()
        c.stages[0].lessons[0].steps[2] = .findKeys(FindKeysStep(title: "x", instruction: "y", targets: [30, 60]))
        c.stages[0].lessons[0].steps[4] = .quiz(QuizStep(question: "?", answers: ["a", "b"], correctIndex: 5))
        c.stages[0].lessons[1].steps[3] = .ear(EarStep(kind: .majorMinor, level: 9))
        c.stages[0].lessons[2].steps[1] = .play(PlayStep(title: "t", scoreRef: .inlineTNT("x"), mode: .tempo, tempoPercent: 10))
        c.stages[0].lessons[2].steps[3] = .accompany(AccompanyStep(progression: ["I", "Xyz"], pattern: .waltz))
        c.stages[0].lessons[1].introducesCards = [CardSpec(id: "note:alto:C4")]
        let messages = CurriculumValidator().errors(in: c).map(\.description)
        #expect(messages.contains { $0.contains("note 30 is outside the keyboard") })
        #expect(messages.contains { $0.contains("“correctIndex” = 5") })
        #expect(messages.contains { $0.contains("Major or Minor? has levels 1–2") })
        #expect(messages.contains { $0.contains("“tempoPercent” = 10.0") })
        #expect(messages.contains { $0.contains("Chord “Xyz”") })
        #expect(messages.contains { $0.contains("Card ID “note:alto:C4” is invalid") })
    }

    @Test func badGameParametersAreReported() throws {
        var c = try loadFixture()
        c.stages[0].lessons[2].steps[2] = .game(GameStep(game: .noteFlash, parameters: .object(["clef": .string("alto")])))
        let errors = CurriculumValidator().errors(in: c).map(\.description)
        #expect(errors.contains { $0.contains("Parameters for Note Flash are invalid") })
        c.stages[0].lessons[2].steps[2] = .game(GameStep(game: .chordFlash, parameters: .object(["levle": .number(2)])))
        #expect(CurriculumValidator().errors(in: c).contains { $0.description.contains("levle") })
    }

    @Test func warningsDoNotBlockLoading() throws {
        var c = try loadFixture()
        c.stages[0].lessons[0].estimatedMinutes = 90
        let issues = CurriculumValidator(knownPieceIDs: ["hot-cross-buns"]).validate(c)
        #expect(issues.contains { $0.severity == .warning && $0.message.contains("90 minutes") })
        #expect(throws: Never.self) { try CurriculumValidator(knownPieceIDs: ["hot-cross-buns"]).validateOrThrow(c) }
    }
}

@Suite("Card IDs and names")
struct CardIDTests {
    @Test func parseAndCanonical() {
        for id in ["note:treble:C5", "note:bass:F#3", "chord:Am", "chord:G7", "interval:m3", "interval:P5",
                   "key:G", "key:Dm", "key:Bb", "rhythm:dotted-half", "rhythm:eighth-triplet", "term:mittleres-c"] {
            #expect(CardID(id)?.canonical == id, "\(id)")
        }
        #expect(CardID("note:treble:C9") == nil)  // // Outside C2–C7
        #expect(CardID("chord:Xm") == nil)
        #expect(CardID("interval:X") == nil)
        #expect(CardID("foo:bar") == nil)
        #expect(CardID("term:") == nil)
        #expect(CardID("note:treble:Bb4")?.midi == 70)
        #expect(CardID("chord:Bm")?.titleText == "Chord B minor")
        #expect(CardID("chord:Bb")?.titleText == "Chord B♭ major")
        #expect(CardID("chord:Bb7")?.titleText == "Chord B♭7")
        #expect(CardID("key:F#m")?.titleText == "Key F♯ minor")
        #expect(CardID("interval:m3")?.titleText == "Interval: Minor Third")
        #expect(CardID("note:treble:C5")?.titleText == "Note C5 in the Treble Clef")
        #expect(CardID("note:bass:F3")?.kind.strand == .reading)
    }

    @Test func theoryNames() {
        #expect(TheoryNames.keySignature("G")?.fifths == 1)
        #expect(TheoryNames.keySignature("Am") == KeySignature(fifths: 0, mode: .minor))
        #expect(TheoryNames.keySignature("a-Moll") == KeySignature(fifths: 0, mode: .minor))
        #expect(TheoryNames.keySignature("Bb")?.fifths == -2)
        #expect(TheoryNames.keySignature("H")?.fifths == 5)
        #expect(TheoryNames.romanNumeral("vi", in: .cMajor)?.symbol == "Am")
        #expect(TheoryNames.romanNumeral("V7", in: .cMajor)?.symbol == "G7")
        #expect(TheoryNames.romanNumeral("bVII", in: .cMajor)?.symbol == "Bb")
        #expect(TheoryNames.romanNumeral("ii°", in: .cMajor)?.symbol == "Ddim")
        #expect(TheoryNames.progressionTokens("I–V–vi–IV") == ["I", "V", "vi", "IV"])
        #expect(TheoryNames.progressionChord("H7", in: .cMajor)?.symbol == "B7")
        #expect(TheoryNames.displayName(midi: 70, key: KeySignature(fifths: -1)) == "B♭")
        #expect(TheoryNames.displayName(midi: 70, key: KeySignature(fifths: 2)) == "A♯")
        #expect(TheoryNames.displayName(midi: 71) == "B")
        #expect(TheoryNames.displayName(midi: 60, withOctave: true) == "C4")
        #expect(TheoryNames.noteName(midi: 71) == "B")
        #expect(TheoryNames.spelling(midi: 59, key: KeySignature(fifths: -7)).description == "C♭4")
    }
}
