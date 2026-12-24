import Foundation
import Testing
@testable import Content
import Learning
import MusicCore
import MusicIO

/// Content tests of the included learning path against docs/LEARNING-PATH.md.
@Suite("Learning path content")
struct CurriculumContentTests {
    let library = ContentLibrary.bundled

    func curriculum() throws -> Curriculum { try library.curriculum() }

    /// Lesson IDs and titles of stages 0–2 according to docs/LEARNING-PATH.md §2 (fixed to ensure the test
    /// runs even without the document; `matchesLearningPathDocument` also matches the file additionally).
    static let expectedLessons: [Int: [String]] = [
        0: ["Welcome to the Keyboard", "Black Keys in Groups", "Finding C", "Finger Numbers & Hand Shape",
            "The Beat", "High and Low", "Playing on Black Keys", "Stage 0 Finale"],
        1: ["Staff and Treble Clef", "C – D – E", "Quarter Notes and Half Notes", "F and G: C Position",
            "Whole Note and Quarter Rest", "Steps and Skips", "Legato and Staccato", "Do-Re-Mi", "Ode to Joy",
            "Stage 1 Finale"],
        2: ["3/4 Time", "Out of Position: A and Treble C", "G Position", "The Pickup", "Eighth Notes",
            "Dotted Quarter Note and Tie", "The First Sharp: F♯", "Hearing Intervals", "Starting to Sight-Read",
            "Stage 2 Finale"],
    ]

    @Test func loadsAllNineStagesInOrder() throws {
        let c = try curriculum()
        #expect(c.stages.map(\.number) == Array(0...8))
        #expect(c.stages.map(\.id) == (0...8).map { "s\($0)" })
        #expect(c.version == Curriculum.supportedVersion)
        // Each stage has a title, summary and lessons.
        for stage in c.stages {
            #expect(!stage.title.isEmpty && !stage.summary.isEmpty && !stage.subtitle.isEmpty, "\(stage.id)")
            #expect(stage.lessons.count >= 6, "\(stage.id): only \(stage.lessons.count) lessons")
        }
    }

    @Test func stagesZeroToTwoHaveLessonIDsAndTitlesFromTheLearningPath() throws {
        let c = try curriculum()
        for (number, titles) in Self.expectedLessons {
            let stage = try #require(c.stages.first { $0.number == number })
            #expect(stage.lessons.map(\.id) == titles.indices.map { "s\(number).\($0 + 1)" })
            #expect(stage.lessons.map(\.title) == titles)
        }
    }

    @Test func matchesLearningPathDocument() throws {
        // docs/LEARNING-PATH.md is five levels above this file (Tests/ContentTests → Repo root).
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let docURL = url.appendingPathComponent("docs/LEARNING-PATH.md")
        guard let text = try? String(contentsOf: docURL, encoding: .utf8) else {
            // Package without repo (e.g., checked out as a dependency): only the fixed expectations apply.
            return
        }
        let doc = LearningPathDocument(text)
        #expect(doc.lessons.count >= 80, "Lesson tables not found in LEARNING-PATH.md")
        let c = try curriculum()

        for stage in c.stages {
            if let row = doc.stages[stage.number] {
                #expect(stage.title == row.title, "\(stage.id): title")
                #expect(stage.subtitle == row.time, "\(stage.id): guide time")
                #expect(stage.helpLevel.rawValue == row.helpLevel, "\(stage.id): default help level")
            }
            let documented = doc.lessons.filter { LessonID.parse($0.id)?.stage == stage.number }
            guard !documented.isEmpty else { continue } // // Stage 8 does not have a lesson table in the document.
            #expect(stage.lessons.map(\.id) == documented.map(\.id), "\(stage.id): lesson IDs")
            for (lesson, row) in zip(stage.lessons, documented) {
                #expect(lesson.title == row.title, "\(lesson.id): title “\(lesson.title)” ≠ “\(row.title)”")
                #expect(Set(lesson.strands) == row.strands, "\(lesson.id): strands \(lesson.strands) ≠ \(row.strands)")
            }
        }
    }

    @Test func everyLessonHasARequiredStep() throws {
        for stage in try curriculum().stages {
            for lesson in stage.lessons {
                #expect(!lesson.requiredStepIndices.isEmpty, "\(lesson.id): no required step")
                guard stage.number <= 2 else { continue }
                // Stages 0–2: 3–7 steps and at least one mandatory PRACTICE (not just reading/setting up).
                #expect((3...7).contains(lesson.steps.count), "\(lesson.id): \(lesson.steps.count) steps")
                let practice = lesson.steps.filter { step in
                    switch step {
                    case .explain, .setup: return false
                    default: return step.isRequired
                    }
                }
                #expect(!practice.isEmpty, "\(lesson.id): no required exercise")
            }
        }
    }

    @Test func skeletonStagesShowTheWayWithComingSoonSteps() throws {
        for stage in try curriculum().stages where stage.number >= 3 {
            for lesson in stage.lessons {
                #expect(!lesson.goal.isEmpty, "\(lesson.id): goal is missing")
                #expect(!lesson.strands.isEmpty, "\(lesson.id): strands are missing")
                #expect(lesson.steps.count == 1, "\(lesson.id)")
                guard case .explain(let card) = lesson.steps.first else {
                    Issue.record("\(lesson.id): skeleton lesson without explanation card")
                    continue
                }
                #expect(card.paragraphs.joined().contains("will follow soon"), "\(lesson.id)")
            }
        }
    }

    @Test func stageFinalsAreMarkedAndLast() throws {
        for stage in try curriculum().stages {
            let finals = stage.lessons.filter(\.isStageFinal)
            #expect(finals.map(\.id) == [stage.finalLessonID], "\(stage.id)")
            #expect(stage.lessons.last?.id == stage.finalLessonID, "\(stage.id)")
            #expect(stage.finalLesson?.title == "Stage \(stage.number) Finale", "\(stage.id)")
        }
    }

    @Test func stageFinalsZeroToTwoPlayTheirFinalPiecesInTempo() throws {
        let c = try curriculum()
        // Final piece per stage according to LEARNING PATH §1 (table) and §2.
        let expected: [String: (piece: String, variant: String)] = [
            "s0.8": ("hot-cross-buns", "schwarz"),
            "s1.10": ("ode-an-die-freude", "rh-einfach"),
            "s2.10": ("happy-birthday", "rh"),
        ]
        for (lessonID, final) in expected {
            let lesson = try #require(c.lesson(id: lessonID))
            #expect(lesson.isStageFinal)
            let timed = lesson.steps.compactMap { step -> PlayStep? in
                guard case .play(let p) = step, p.required, p.mode.isTimed else { return nil }
                return p
            }
            #expect(timed.contains { $0.scoreRef == .piece(id: final.piece, variant: final.variant) && $0.targetTempoPercent >= 100 },
                    "\(lessonID): final piece \(final.piece)/\(final.variant) is missing in tempo mode")
        }
        // Stage 0: additionally "All Cs in time" in tempo mode, only Cs.
        let s08 = try #require(c.lesson(id: "s0.8"))
        let allCs = s08.steps.compactMap { step -> PlayStep? in
            guard case .play(let p) = step, p.mode == .tempo, case .inlineTNT = p.scoreRef else { return nil }
            return p
        }
        let cs = try #require(allCs.first)
        let notes = Timeline(score: try library.score(for: cs.scoreRef)).notes
        #expect(Set(notes.map(\.midi)) == Set([36, 48, 60, 72, 84, 96]))
        // Stages 1 and 2: Reading check as mandatory.
        for id in ["s1.10", "s2.10"] {
            let lesson = try #require(c.lesson(id: id))
            #expect(lesson.steps.contains { step in
                if case .game(let g) = step { return g.game == .readingCheck && g.required }
                return false
            }, "\(id): reading check is missing")
        }
        // Bonus in stage 2: For-Elise theme, voluntary.
        let s210 = try #require(c.lesson(id: "s2.10"))
        #expect(s210.steps.contains { step in
            if case .play(let p) = step { return p.scoreRef.pieceID == "fuer-elise" && !p.required }
            return false
        })
    }

    @Test func everyListenAndPlayScoreParsesAndFitsKeyboard() throws {
        var checked = 0
        for lesson in try curriculum().allLessons {
            for (i, step) in lesson.steps.enumerated() {
                guard let ref = step.scoreRef else { continue }
                let score = try library.score(for: ref)
                let notes = Timeline(score: score).notes
                #expect(!notes.isEmpty, "\(lesson.id) step \(i + 1): no notes")
                for n in notes {
                    #expect(KeyboardRange.contains(n.midi), "\(lesson.id) step \(i + 1): \(n.pitch) outside C2–C7")
                }
                #expect(ScoreChecks.problems(in: score).isEmpty, "\(lesson.id) step \(i + 1)")
                checked += 1
            }
        }
        #expect(checked >= 60, "only \(checked) score references found")
    }

    /// Fixed rhythm of the lessons: valid patterns, own pace, ties are not struck.
    @Test func everyFixedRhythmIsAValidPattern() throws {
        var checked = 0, tiedPatterns = 0
        for lesson in try curriculum().allLessons {
            for (i, step) in lesson.steps.enumerated() {
                guard case .rhythm(let r) = step, let tnt = r.patternTNT else { continue }
                let score = try TNT.parse(tnt)
                let pattern = try #require(RhythmPattern(score: score, level: 1), "\(lesson.id) step \(i + 1)")
                #expect(pattern.isValid, "\(lesson.id) step \(i + 1): measures not filled exactly")
                #expect(!score.tempos.isEmpty, "\(lesson.id) step \(i + 1): without tempo")
                let onsets = pattern.onsetTimes(tempo: score.initialTempo)
                #expect(onsets.count == pattern.events.filter { !$0.isRest && !$0.tied }.count)
                if pattern.events.contains(where: \.tied) {
                    tiedPatterns += 1
                    #expect(onsets.count < pattern.events.filter { !$0.isRest }.count)
                }
                checked += 1
            }
        }
        #expect(checked >= 8, "only \(checked) fixed rhythms found")
        // Stage 2 "Long - short reading" contains a Tie (C4q~ | C4q).
        #expect(tiedPatterns >= 1)
    }

    @Test func everyPieceReferenceExists() throws {
        let catalog = try library.pieceCatalog()
        var referenced = Set<String>()
        for lesson in try curriculum().allLessons {
            for step in lesson.steps {
                guard case .piece(let id, let variant)? = step.scoreRef else { continue }
                let piece = try #require(catalog.piece(id: id), "\(lesson.id): piece \(id) is missing")
                #expect(piece.resolveVariant(variant) != nil, "\(lesson.id): \(id)/\(variant ?? "-") is missing")
                referenced.insert(id)
            }
        }
        // The pieces of stages 0–2 from LEARNING-PATH are included in the learning path.
        let stagePieces: Set<String> = ["hot-cross-buns", "mary-lamm", "haenschen-klein", "ode-an-die-freude",
                                        "jingle-bells", "alle-meine-entchen", "happy-birthday", "fuer-elise"]
        #expect(stagePieces.isSubset(of: referenced), "missing: \(stagePieces.subtracting(referenced).sorted())")
    }

    @Test func cardsIntroduceNoteNamesBeforeTheyArePlayed() throws {
        // From stage 1, every note of a compulsory exercise (violin fingering) must be introduced as a card -
        // no later than in the same lesson.
        var introduced = Set<String>()
        for stage in try curriculum().stages where stage.number <= 2 {
            for lesson in stage.lessons {
                introduced.formUnion(lesson.introducesCards.map(\.id))
                guard stage.number >= 1 else { continue }
                for step in lesson.steps {
                    guard case .play(let p) = step, p.required else { continue }
                    let score = try library.score(for: p.scoreRef)
                    let timeline = Timeline(score: score, hands: p.hands, measureRange: p.measureIndexRange(in: score))
                    for note in timeline.notes {
                        let card = CardID.note(clef: .treble, pitch: note.pitch).canonical
                        #expect(introduced.contains(card), "\(lesson.id): \(card) is played but not introduced")
                    }
                }
            }
        }
        // Stage 1 and 2 introduce note names and note values.
        let c = try curriculum()
        let stage1Cards = c.stages[1].lessons.flatMap(\.introducesCards).compactMap { CardID($0.id) }
        #expect(stage1Cards.contains { $0.kind == .note } && stage1Cards.contains { $0.kind == .rhythm })
        let stage2Cards = c.stages[2].lessons.flatMap(\.introducesCards).compactMap { CardID($0.id) }
        #expect(stage2Cards.contains { $0.kind == .note } && stage2Cards.contains { $0.kind == .rhythm })
    }

    @Test func middleCExplanationsNameTheYamahaC3() throws {
        let c = try curriculum()
        func namesYamahaC3(_ text: String) -> Bool { text.contains("keyboard calls it C3") }
        // The lessons that introduce middle C say it explicitly.
        for id in ["s0.1", "s0.3", "s1.1"] {
            let lesson = try #require(c.lesson(id: id))
            let texts = lesson.steps.compactMap { step -> String? in
                if case .explain(let e) = step { return e.paragraphs.joined(separator: " ") }
                if case .quiz(let q) = step { return [q.question, q.explanation ?? ""].joined(separator: " ") }
                return nil
            }
            #expect(texts.contains(where: namesYamahaC3), "\(id): note about Yamaha C3 is missing")
        }
        // Wherever the app names middle C as C4, the Yamaha note is displayed.
        for lesson in c.allLessons {
            for step in lesson.steps {
                guard case .explain(let e) = step else { continue }
                for p in e.paragraphs where p.contains("C4") && p.lowercased().contains("middle c") {
                    #expect(namesYamahaC3(p), "\(lesson.id): “\(p)”")
                }
            }
        }
    }

    @Test func animationsComeFromTheCatalogAndAreAllUsed() throws {
        var used = Set<String>()
        for lesson in try curriculum().allLessons {
            for step in lesson.steps {
                if case .explain(let e) = step, let a = e.animation { used.insert(a) }
            }
        }
        #expect(used.isSubset(of: ContentCatalog.animationIDs), "unknown: \(used.subtracting(ContentCatalog.animationIDs).sorted())")
        #expect(ContentCatalog.animationIDs.isSubset(of: used), "never used: \(ContentCatalog.animationIDs.subtracting(used).sorted())")
        #expect(ContentCatalog.animations.count == ContentCatalog.animationIDs.count, "duplicate animation ID")
    }

    @Test func setupLessonUsesTheKeyboardAssistant() throws {
        let lesson = try #require(try curriculum().lesson(id: "s0.1"))
        #expect(lesson.steps.contains { step in
            if case .setup(let s) = step { return s.cardID == "keyboard-setup" }
            return false
        })
        #expect(ContentCatalog.setupCardIDs.contains("keyboard-setup"))
    }

    @Test func blackKeyImprovisationInLessonZeroSeven() throws {
        let lesson = try #require(try curriculum().lesson(id: "s0.7"))
        let improvisations = lesson.steps.compactMap { step -> ImproviseStep? in
            if case .improvise(let s) = step { return s }
            return nil
        }
        #expect(!improvisations.isEmpty)
        for s in improvisations {
            // F♯ major pentatonic = exactly the five black keys.
            let tonic = try #require(s.tonicPitchClass)
            let pcs = Set(s.scale.intervals.map { (tonic + $0) % 12 })
            #expect(pcs == [1, 3, 6, 8, 10])
            #expect(s.backingChords != nil)
        }
        #expect(improvisations.contains { $0.callAndResponse && $0.required })
    }

    @Test func noTextContainsSongLyrics() throws {
        // Lyrics do not belong in the app (including public domain ones: no syllables under notes, no text
        // lines in explanations). Typical text lines of the used songs are checked – deliberately not the
        // titles themselves (“Mary Had a Little Lamb” appears as a source reference in the file).
        let forbidden = [
            "happy birthday to you", "happy birthday, dear", "schöner götterfunken", "tochter aus elysium",
            "ging allein", "in die weite welt", "schwimmen auf dem see", "köpfchen in das wasser",
            "schwänzchen in die höh", "little lamb, little lamb", "white as snow", "jingle all the way",
            "one-horse open sleigh", "one a penny", "when the saints go marching in, oh",
            "how sweet the sound", "soon may the wellerman", "alas, my love",
        ]
        var texts: [String] = []
        let c = try curriculum()
        for stage in c.stages {
            texts += [stage.title, stage.subtitle, stage.summary]
            for lesson in stage.lessons {
                texts += [lesson.title, lesson.goal] + lesson.introducesCards.map(\.title)
                for step in lesson.steps {
                    texts.append(step.title)
                    switch step {
                    case .explain(let e): texts += e.paragraphs + [e.snippetTNT ?? ""]
                    case .findKeys(let f): texts.append(f.instruction)
                    case .quiz(let q): texts += q.answers + [q.explanation ?? ""]
                    case .rhythm(let r): texts.append(r.patternTNT ?? "")
                    case .listen(let l): if case .inlineTNT(let t) = l.scoreRef { texts.append(t) }
                    case .play(let p): if case .inlineTNT(let t) = p.scoreRef { texts.append(t) }
                    default: break
                    }
                }
            }
        }
        let catalog = try library.pieceCatalog()
        for piece in catalog.pieces {
            texts += [piece.title, piece.license] + piece.variants.map(\.name)
            for variant in piece.variants {
                let file = library.piecesDirectory.appendingPathComponent(variant.file)
                texts.append(try String(contentsOf: file, encoding: .utf8))
                // No text annotations (song syllables) in the notes.
                let score = try library.score(pieceID: piece.id, variantID: variant.id)
                let annotated = score.allNotes().contains { $0.event.annotation != nil }
                #expect(!annotated, "\(piece.id)/\(variant.id): notes carry text")
            }
        }
        for text in texts {
            let lower = text.lowercased()
            for fragment in forbidden {
                #expect(!lower.contains(fragment), "Lyrics “\(fragment)” in: \(text.prefix(80))")
            }
        }
    }

    /// Everything the user can read from the learning path and piece catalog – for TNT snippets only the
    /// title line (the notes themselves are not texts). Piece titles are excluded (proper names).
    func visibleTexts() throws -> [String] {
        func tntTitle(_ tnt: String?) -> String {
            tnt?.split(separator: "\n").first { $0.hasPrefix("title:") }.map(String.init) ?? ""
        }
        func scoreTitle(_ ref: ScoreRef) -> String {
            if case .inlineTNT(let t) = ref { return tntTitle(t) }
            return ""
        }
        var texts: [String] = []
        for stage in try curriculum().stages {
            texts += [stage.title, stage.subtitle, stage.summary]
            for lesson in stage.lessons {
                texts += [lesson.title, lesson.goal] + lesson.introducesCards.map(\.title)
                for step in lesson.steps {
                    texts.append(step.title)
                    switch step {
                    case .explain(let e): texts += e.paragraphs + [tntTitle(e.snippetTNT)]
                    case .findKeys(let f): texts.append(f.instruction)
                    case .quiz(let q): texts += [q.question] + q.answers + [q.explanation ?? ""]
                    case .rhythm(let r): texts.append(tntTitle(r.patternTNT))
                    case .listen(let l): texts.append(scoreTitle(l.scoreRef))
                    case .play(let p): texts.append(scoreTitle(p.scoreRef))
                    default: break
                    }
                }
            }
        }
        for piece in try library.pieceCatalog().pieces {
            texts += [piece.license] + piece.variants.map(\.name)
        }
        for animation in ContentCatalog.animations { texts.append(animation.summary) }
        for card in ContentCatalog.setupCards { texts += [card.title, card.summary] }
        return texts.filter { !$0.isEmpty }
    }

    @Test func textsFollowTheGlossary() throws {
        // docs/GLOSSARY.md: one word per thing, American terms (quarter note, measure, staff), note names
        // in English (B and B♭, F♯). Leftovers of the German version count as violations too.
        let forbidden = [
            "[Cc]rotchet", "[Qq]uaver", "\\b[Mm]inims?\\b", "[Ss]emibreve", "\\bstave\\b", "\\b[Tt]onic key\\b",
            "[Tt]reble [Kk]ey\\b", "[Bb]ass [Kk]ey\\b", "[Ll]eger", "[Uu]pbeat", "[Aa]nacrusis", "[Pp]rima [Vv]ista",
            "[Aa]nchor note", "[Cc]hord sequence", "[Ff]inger setting", "[Hh]and posture shift",
            "Akkord", "Dreiklang", "Tonleiter", "\\bTakt", "Viertel", "Achtel", "Schlüssel", "schlüssel", "Vorzeichen",
            "Kreuz", "Hilfslinie", "Notensystem", "-Dur\\b", "\\bDur\\b", "\\bMoll\\b", "Terz", "Quinte", "Oktave",
            "Halbton", "Auftakt", "Fingersatz", "Begleit", "Melodie\\b", "Rhythmus", "Notenwert", "Grundton", "Tonart",
            "Kadenz", "\\b(Cis|Dis|Fis|Gis|Ais|Eses)\\b", "ß",
        ]
        let texts = try visibleTexts()
        #expect(texts.count > 400, "only \(texts.count) texts found")
        for pattern in forbidden {
            let regex = try Regex(pattern)
            for text in texts where text.contains(regex) {
                Issue.record("“\(pattern)” (glossary) in: \(text.prefix(100))")
            }
        }
    }
}

/// Read the tables from docs/LEARNING-PATH.md (level overview and lesson tables).
struct LearningPathDocument {
    struct StageRow { var title: String; var time: String; var helpLevel: String }
    struct LessonRow { var id: String; var title: String; var strands: Set<Strand> }

    var stages: [Int: StageRow] = [:]
    var lessons: [LessonRow] = []

    static let strandSymbols: [(String, Strand)] = [
        ("📖", .reading), ("🥁", .rhythm), ("✋", .technique), ("👂", .ear), ("🎹", .harmony), ("✨", .creative),
    ]

    init(_ text: String) {
        for line in text.split(separator: "\n").map(String.init) where line.hasPrefix("|") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "") }
            guard cells.count >= 6 else { continue }
            if let n = Int(cells[1]), cells.count >= 7 {
                // | stage | title | guide time | default aids | final piece |
                stages[n] = StageRow(title: cells[2], time: cells[3], helpLevel: String(cells[4].prefix(1)))
            } else if LessonID.parse(cells[1]) != nil, cells.count >= 7 {
                // | ID | lesson | goal | content / exercises | strands |
                let column = cells[5]
                let strands = column.contains("all")
                    ? Set(Strand.allCases)
                    : Set(Self.strandSymbols.filter { column.contains($0.0) }.map(\.1))
                lessons.append(LessonRow(id: cells[1], title: cells[2], strands: strands))
            }
        }
    }
}
