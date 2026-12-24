import Foundation
import Testing
@testable import Content
import Learning
import MusicCore
import MusicIO

@Suite("Content library")
struct ContentLibraryTests {
    let library = ContentLibrary.bundled

    @Test func catalogHasTypedMetadata() throws {
        let catalog = try library.pieceCatalog()
        #expect(catalog.version == PieceCatalog.supportedVersion)
        let ode = try library.piece(id: "ode-an-die-freude")
        #expect(ode.composer == "Ludwig van Beethoven")
        #expect(ode.verification == .unverified)
        #expect(ode.variants.map(\.id) == ["rh-einfach", "rh-original", "beidhaendig"])
        let ducklings = try library.variant(pieceID: "alle-meine-entchen", variantID: "rh")
        #expect(ducklings.variant.stage == 2 && ducklings.piece.title == "All My Little Ducklings (Alle meine Entchen)")
        #expect(catalog.variants(forStage: 0).map { $0.piece.id } == ["hot-cross-buns"])
    }

    @Test func defaultVariantIsTheFirst() throws {
        #expect(try library.variant(pieceID: "ode-an-die-freude").variant.id == "rh-einfach")
        let byDefault = try library.score(pieceID: "ode-an-die-freude")
        let explicit = try library.score(pieceID: "ode-an-die-freude", variantID: "rh-einfach")
        #expect(byDefault == explicit)
        #expect(try library.score(for: .piece(id: "ode-an-die-freude", variant: nil)) == explicit)
    }

    @Test func unknownPieceAndVariantThrowReadableErrors() {
        let piece = #expect(throws: ContentError.unknownPiece("gibt-es-nicht")) {
            try library.score(pieceID: "gibt-es-nicht")
        }
        #expect(piece?.errorDescription == "There is no piece “gibt-es-nicht” in the library.")
        #expect(throws: ContentError.unknownVariant(piece: "ode-an-die-freude", variant: "lh")) {
            try library.score(pieceID: "ode-an-die-freude", variantID: "lh")
        }
    }

    @Test func inlineScoresParseAndReportTNTErrors() throws {
        let score = try library.score(for: .inlineTNT("time: 3/4\npickup: 1/4\nRH: G4q | C5h. | C5h |."))
        #expect(score.measures.first?.number == 0, "the pickup has the number 0")
        #expect(score.initialTime == TimeSignature(3, 4))
        let error = #expect(throws: ContentError.self) { try library.score(for: .inlineTNT("RH: C4q D4q |")) }
        guard case .invalidScore(_, let detail)? = error else {
            Issue.record("expected invalidScore")
            return
        }
        #expect(detail.contains("Line 1"))
    }

    @Test func pickupMeasureNumberingMatchesLessonMeasures() throws {
        // s2.4 plays "Happy Birthday" measures 0–4 (pickup + four measures).
        let score = try library.score(pieceID: "happy-birthday", variantID: "rh")
        #expect(score.measures.first?.number == 0)
        let range = try #require(ScoreChecks.measureIndexRange(0...4, in: score))
        #expect(range == 0...4)
        let notes = Timeline(score: score, measureRange: range).notes
        #expect(notes.first?.pitch == SpelledPitch(.g, octave: 4))
        #expect(notes.map(\.midi).max() == 74) // // Up to D5
    }

    @Test func curriculumIsCachedAndReloadable() throws {
        let first = try library.curriculum()
        let second = try library.curriculum()
        #expect(first == second)
        let fresh = ContentLibrary(piecesDirectory: ContentBundle.piecesDirectory,
                                   curriculumDirectory: ContentBundle.curriculumDirectory)
        #expect(try fresh.curriculum() == first)
        fresh.clearCache()
        #expect(try fresh.curriculum() == first)
        #expect(try library.curriculumIndex().files == (0...8).map { "stage-\($0).json" })
    }

    @Test func concurrentAccessIsSafe() async throws {
        let fresh = ContentLibrary(piecesDirectory: ContentBundle.piecesDirectory,
                                   curriculumDirectory: ContentBundle.curriculumDirectory)
        let counts = try await withThrowingTaskGroup(of: Int.self) { group in
            for i in 0..<16 {
                group.addTask {
                    if i.isMultiple(of: 2) { return try fresh.curriculum().allLessons.count }
                    return Timeline(score: try fresh.score(pieceID: "mary-lamm")).notes.count
                }
            }
            var out: [Int] = []
            for try await c in group { out.append(c) }
            return out
        }
        #expect(Set(counts).count == 2)
    }

    @Test func catalogRejectsUnknownFieldsAndStatus() throws {
        let tmp = try TemporaryContent()
        defer { tmp.remove() }
        try tmp.write(TemporaryContent.catalog.replacingOccurrences(of: "\"year\"", with: "\"jear\": 1, \"year\""),
                      to: tmp.pieces, "pieces.json")
        #expect(throws: ContentError.unknownFields(context: "Piece “test-stueck”", fields: ["jear"])) {
            try tmp.library.pieceCatalog()
        }
        try tmp.write(TemporaryContent.catalog.replacingOccurrences(of: "unchecked", with: "maybe"),
                      to: tmp.pieces, "pieces.json")
        let error = #expect(throws: ContentError.self) { try ContentLibrary(piecesDirectory: tmp.pieces, curriculumDirectory: tmp.curriculum).pieceCatalog() }
        #expect(error?.errorDescription?.contains("“maybe”") == true)
    }

    @Test func variantFilesMustStayInsideThePiecesFolder() throws {
        let tmp = try TemporaryContent()
        defer { tmp.remove() }
        try tmp.write(TemporaryContent.catalog.replacingOccurrences(of: "test.rh.tnt", with: "../test.rh.tnt"),
                      to: tmp.pieces, "pieces.json")
        #expect(throws: ContentError.self) { try tmp.library.score(pieceID: "test-stueck") }
    }

    @Test func catalogsAreConsistent() {
        #expect(ContentCatalog.setupCards.count == ContentCatalog.setupCardIDs.count)
        for animation in ContentCatalog.animations {
            #expect(!animation.summary.isEmpty && !animation.id.contains(" "), "\(animation.id)")
        }
    }

    @Test func vocabularyCoversEveryPlayLessonOfStagesZeroToTwo() throws {
        for stage in try library.curriculum().stages where LessonVocabulary.coveredStages.contains(stage.number) {
            for lesson in stage.lessons where lesson.steps.contains(where: { $0.type == .play }) {
                #expect(LessonVocabulary.vocabulary(for: lesson.id) != nil, "\(lesson.id)")
            }
        }
        #expect(LessonVocabulary.vocabulary(for: "s1.1")?.allowed == [60])
        #expect(LessonVocabulary.vocabulary(for: "s2.7")?.contains(66) == true)
        #expect(LessonVocabulary.vocabulary(for: "s1.9")?.contains(66) == false)
        #expect(LessonVocabulary.vocabulary(for: "s3.1") == nil)
    }
}
