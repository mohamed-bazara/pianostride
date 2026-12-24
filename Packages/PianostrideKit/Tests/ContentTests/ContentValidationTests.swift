import Foundation
import Testing
@testable import Content
import Learning
import MusicCore
import MusicIO

/// A temporary content folder (Pieces/ + Curriculum/) for error cases.
struct TemporaryContent {
    let root: URL
    var pieces: URL { root.appendingPathComponent("Pieces", isDirectory: true) }
    var curriculum: URL { root.appendingPathComponent("Curriculum", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pianostride-content-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pieces, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: curriculum, withIntermediateDirectories: true)
    }

    func write(_ text: String, to dir: URL, _ name: String) throws {
        try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    var library: ContentLibrary { ContentLibrary(piecesDirectory: pieces, curriculumDirectory: curriculum) }

    func remove() { try? FileManager.default.removeItem(at: root) }

    static let catalog = """
    {"version": 1, "pieces": [
      {"id": "test-stueck", "title": "Test Piece", "composer": "Pianostride", "year": "2026",
       "license": "own work", "sourceURL": null, "verification": "unchecked",
       "variants": [{"id": "rh", "name": "Right Hand", "file": "test.rh.tnt", "stage": 1, "difficulty": 1}]}
    ]}
    """

    static let piece = "title: Test\ntime: 4/4\nRH: C4q:1 D4q:2 E4h:3 |."

    /// A stage with intentional errors in almost every step.
    static let brokenStage = #"""
    {"version": 1, "stages": [{
      "id": "s1", "number": 1, "title": "Test", "helpLevel": "A", "finalLessonID": "s1.2",
      "lessons": [
        {"id": "s1.1", "title": "One", "strands": ["reading"], "steps": [
          {"type": "explain", "title": "Unknown animation", "paragraphs": ["Text"], "animation": "gibt-es-nicht"},
          {"type": "play", "title": "Wrong measure sum", "scoreRef": {"tnt": "RH: C4q D4q | E4w |."}, "mode": "wait"},
          {"type": "setup", "cardID": "gibt-es-nicht"}
        ]},
        {"id": "s1.2", "title": "Two", "strands": ["reading"], "isStageFinal": true, "steps": [
          {"type": "play", "title": "Too high for s1.2", "scoreRef": {"tnt": "RH: G4w:5 |."}, "mode": "wait"},
          {"type": "play", "title": "Bonus may go higher", "scoreRef": {"tnt": "RH: A4w |."}, "mode": "wait", "required": false},
          {"type": "play", "title": "Missing variant", "scoreRef": {"piece": "test-stueck", "variant": "lh"}, "mode": "wait"},
          {"type": "listen", "title": "Missing measures", "scoreRef": {"piece": "test-stueck"}, "measures": [5, 6]},
          {"type": "play", "title": "Wrong hand", "scoreRef": {"tnt": "RH: C4w |."}, "mode": "wait", "hands": "left"},
          {"type": "rhythm", "patternTNT": "RH: C4q D4q C4h |."},
          {"type": "game", "game": "noteFlash", "parameters": {"preset": "gPosition"}}
        ]}
      ]}]}
    """#
}

@Suite("Content check")
struct ContentValidationTests {
    @Test func bundledContentHasNoIssues() {
        let issues = ContentLibrary.bundled.validate()
        for issue in issues { Issue.record("\(issue)") }
        #expect(issues.isEmpty)
    }

    @Test func reportsAllProblemsAtOnce() throws {
        let tmp = try TemporaryContent()
        defer { tmp.remove() }
        try tmp.write(TemporaryContent.catalog, to: tmp.pieces, "pieces.json")
        try tmp.write(TemporaryContent.piece, to: tmp.pieces, "test.rh.tnt")
        try tmp.write("RH: C4w |.", to: tmp.pieces, "orphan.tnt")
        try tmp.write(#"{"version": 1, "files": ["stage-1.json"]}"#, to: tmp.curriculum, "index.json")
        try tmp.write(TemporaryContent.brokenStage, to: tmp.curriculum, "stage-1.json")
        try tmp.write(#"{"version": 1, "stages": []}"#, to: tmp.curriculum, "draft.json")

        let issues = tmp.library.validationIssues()
        let text = issues.map(\.description).joined(separator: "\n")
        func has(_ fragment: String, _ severity: ContentIssue.Severity = .error) -> Bool {
            issues.contains { $0.severity == severity && $0.description.contains(fragment) }
        }
        #expect(has("Animation “gibt-es-nicht” is unknown"), "\(text)")
        #expect(has("Step 2 (play)") && has("Line 1"), "Measure sum error with location is missing:\n\(text)")
        #expect(has("Setup card “gibt-es-nicht”"), "\(text)")
        #expect(has("G4 (Measure 1) is outside the note vocabulary of the lesson: C4–E4"), "\(text)")
        #expect(!text.contains("A4 (Measure 1)"), "Bonus steps may leave the note vocabulary:\n\(text)")
        #expect(has("no variant “lh”"), "\(text)")
        #expect(has("Measures 5–6 don't exist in the score"), "\(text)")
        #expect(has("“Left Hand”"), "\(text)")
        #expect(has("rhythm pattern", .warning), "\(text)")
        #expect(has("Note Flash asks", .error), "\(text)")
        #expect(has("orphan.tnt", .warning), "\(text)")
        #expect(has("draft.json", .warning), "\(text)")
        // Location information indicates stage, lesson and step.
        #expect(issues.contains { $0.location.starts(with: ["Stage s1", "Lesson s1.2"]) })
        #expect(issues.count >= 11)
    }

    @Test func curriculumLoadRejectsInvalidContent() throws {
        let tmp = try TemporaryContent()
        defer { tmp.remove() }
        try tmp.write(TemporaryContent.catalog, to: tmp.pieces, "pieces.json")
        try tmp.write(#"{"version": 1, "files": ["stage-1.json"]}"#, to: tmp.curriculum, "index.json")
        try tmp.write(TemporaryContent.brokenStage, to: tmp.curriculum, "stage-1.json")
        // The loader checks the structure (animations, pieces) - the lesson refers to an unknown animation.
        let error = #expect(throws: ContentError.self) { try tmp.library.curriculum() }
        #expect(error?.errorDescription?.contains("gibt-es-nicht") == true)
    }

    @Test func missingAndMalformedFilesGiveReadableErrors() throws {
        let tmp = try TemporaryContent()
        defer { tmp.remove() }
        let library = tmp.library
        #expect(throws: ContentError.fileMissing("Curriculum/index.json")) { try library.curriculumIndex() }
        #expect(throws: ContentError.fileMissing("Pieces/pieces.json")) { try library.pieceCatalog() }
        let issues = library.validate()
        #expect(issues.contains { $0.contains("“Pieces/pieces.json” is missing") })
        #expect(issues.contains { $0.contains("“Curriculum/index.json” is missing") })

        try tmp.write("{ broken", to: tmp.curriculum, "index.json")
        let malformed = #expect(throws: ContentError.self) { try library.curriculumIndex() }
        if case .malformedJSON(let file, _)? = malformed {
            #expect(file == "Curriculum/index.json")
        } else {
            Issue.record("expected malformedJSON, got: \(String(describing: malformed))")
        }
        try tmp.write(#"{"version": 1, "files": ["../secret.json"]}"#, to: tmp.curriculum, "index.json")
        let traversal = #expect(throws: ContentError.self) { try library.curriculumIndex() }
        #expect(traversal?.errorDescription?.contains("without a path") == true)
        try tmp.write(#"{"version": 1, "files": []}"#, to: tmp.curriculum, "index.json")
        #expect(throws: ContentError.self) { try library.curriculumIndex() }
        try tmp.write(#"{"version": 2, "files": ["a.json"]}"#, to: tmp.curriculum, "index.json")
        #expect(throws: ContentError.unsupportedVersion(file: "Curriculum/index.json", found: 2, supported: 1)) {
            try library.curriculumIndex()
        }
        try tmp.write(#"{"version": 1, "files": ["a.json", "a.json"]}"#, to: tmp.curriculum, "index.json")
        #expect(throws: ContentError.self) { try library.curriculumIndex() }
        try tmp.write(#"{"version": 1, "filse": ["a.json"]}"#, to: tmp.curriculum, "index.json")
        #expect(throws: ContentError.unknownFields(context: "Learning path index", fields: ["filse"])) {
            try library.curriculumIndex()
        }
    }

    @Test func emptyStageFileIsAnError() throws {
        let tmp = try TemporaryContent()
        defer { tmp.remove() }
        try tmp.write(#"{"version": 1, "files": ["empty.json"]}"#, to: tmp.curriculum, "index.json")
        try tmp.write(#"{"version": 1, "stages": []}"#, to: tmp.curriculum, "empty.json")
        let error = #expect(throws: ContentError.self) { try tmp.library.loadCurriculumFile("empty.json") }
        if case .curriculum(let file, let detail)? = error {
            #expect(file == "empty.json" && detail.contains("no stage"))
        } else {
            Issue.record("expected curriculum error, got: \(String(describing: error))")
        }
    }
}
