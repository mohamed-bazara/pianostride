import Foundation
import Testing
import Content
import MusicCore
import MusicIO

@Suite("Included Pieces")
struct PiecesTests {
    @Test func catalogReferencesExistingFiles() throws {
        let dir = ContentBundle.piecesDirectory
        let catalog = try ContentLibrary.bundled.pieceCatalog()
        #expect(!catalog.pieces.isEmpty)
        #expect(catalog.pieceIDs.count == catalog.pieces.count, "duplicate piece ID")
        for p in catalog.pieces {
            #expect(!p.variants.isEmpty, "\(p.id): no variant")
            for v in p.variants {
                #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(v.file).path), "missing: \(v.file)")
            }
        }
    }

    @Test func allPiecesParseAndFitKeyboard() throws {
        let dir = ContentBundle.piecesDirectory
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "tnt" }
        #expect(files.count >= 10)
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            do {
                let score = try TNT.parse(text)
                let tl = Timeline(score: score)
                #expect(!tl.notes.isEmpty, "\(f.lastPathComponent): no notes")
                for n in tl.notes { #expect(KeyboardRange.contains(n.midi), "\(f.lastPathComponent): \(n.pitch) outside the 61 keys") }
                #expect(ScoreChecks.problems(in: score).isEmpty, "\(f.lastPathComponent): \(ScoreChecks.problems(in: score))")
            } catch {
                Issue.record("\(f.lastPathComponent): \(error)")
            }
        }
    }

    @Test func everyVariantLoadsThroughTheLibrary() throws {
        let library = ContentLibrary.bundled
        for p in try library.pieces() {
            for v in p.variants {
                let score = try library.score(pieceID: p.id, variantID: v.id)
                #expect(!score.measures.isEmpty, "\(p.id)/\(v.id)")
                #expect((0...8).contains(v.stage) && (1...5).contains(v.difficulty), "\(p.id)/\(v.id)")
            }
        }
    }
}
