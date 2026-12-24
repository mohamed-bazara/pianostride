import Foundation
import Learning
import MusicCore
import MusicIO
import Synchronization

/// Index of learning path files (`Resources/Curriculum/index.json`).
public struct CurriculumIndex: Codable, Hashable, Sendable {
    public static let supportedVersion = 1

    public var version: Int
    public var note: String?
    /// Step files in learning path order (file names only, no paths).
    public var files: [String]

    public init(version: Int = CurriculumIndex.supportedVersion, note: String? = nil, files: [String]) {
        self.version = version
        self.note = note
        self.files = files
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case version, note, files }

    public init(from decoder: Decoder) throws {
        try rejectUnknownFields(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)), context: "Learning path index")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        files = try c.decode([String].self, forKey: .files)
    }
}

/// Loads the content (learning path, piece catalog, scores) and stores it in memory.
///
/// Why a class with a `Mutex` instead of an `actor`? The contents are immutable after the first load and are
/// read from SwiftUI views, the to-do list, and background tasks. An actor would make every access
/// asynchronous (including `body` calculations); the mutex only protects the small cache, which is read
/// synchronously. File accesses are intentionally performed OUTSIDE the lock—if a second caller loads the
/// same file at the same time, it is harmless (same result) and does not block anyone.
///
/// Why not have a `@MainActor`-Singleton that loads on startup? The learning path is also used in tests, the
/// daily planner, and database restoration; therefore, the library must be thread-safe and usable without a
/// UI. `bundled` only loads on the first access.
public final class ContentLibrary: Sendable {
    /// The content included with the module bundle.
    public static let bundled = ContentLibrary(piecesDirectory: ContentBundle.piecesDirectory,
                                               curriculumDirectory: ContentBundle.curriculumDirectory)

    public let piecesDirectory: URL
    public let curriculumDirectory: URL

    static let indexFileName = "index.json"
    static let catalogFileName = "pieces.json"

    private struct Cache: Sendable {
        var curriculum: Curriculum?
        var catalog: PieceCatalog?
        /// Sheet music by key ("piece:<id>#<variant>“ or “tnt:<Text>“).
        var scores: [String: Score] = [:]
    }

    private let cache = Mutex(Cache())

    public init(piecesDirectory: URL, curriculumDirectory: URL) {
        self.piecesDirectory = piecesDirectory
        self.curriculumDirectory = curriculumDirectory
    }

    /// Discards all intermediate content (e.g., after a content update).
    public func clearCache() {
        cache.withLock { $0 = Cache() }
    }

    // MARK: Learning path

    /// The complete learning path: all step files in index order, checked with `CurriculumValidator` (piece
    /// references against the catalog, animations against `ContentCatalog`).
    ///
    /// The deep test (each note text is parsed, sound library, beat counting) calls `validate()`; it runs in
    /// the tests instead of at every app start, because it has to parse all the notes.
    public func curriculum() throws -> Curriculum {
        if let cached = cache.withLock({ $0.curriculum }) { return cached }
        let files = try curriculumIndex().files
        var stages: [Stage] = []
        var version = 1
        for file in files {
            let part = try loadCurriculumFile(file)
            version = max(version, part.version)
            stages += part.stages
        }
        let curriculum = Curriculum(version: version, stages: stages)
        let validator = CurriculumValidator(knownPieceIDs: try pieceCatalog().pieceIDs,
                                            knownAnimations: ContentCatalog.animationIDs)
        do {
            try validator.validateOrThrow(curriculum)
        } catch {
            throw ContentError.curriculum(file: Self.indexFileName, detail: error.contentMessage)
        }
        cache.withLock { $0.curriculum = curriculum }
        return curriculum
    }

    /// Read the index of the step files.
    public func curriculumIndex() throws -> CurriculumIndex {
        let data = try readData(Self.indexFileName, in: curriculumDirectory, displayName: "Curriculum/\(Self.indexFileName)")
        let index: CurriculumIndex
        do {
            index = try JSONDecoder().decode(CurriculumIndex.self, from: data)
        } catch let error as ContentError {
            throw error
        } catch {
            throw ContentError.malformedJSON(file: "Curriculum/\(Self.indexFileName)", detail: error.contentMessage)
        }
        guard index.version >= 1, index.version <= CurriculumIndex.supportedVersion else {
            throw ContentError.unsupportedVersion(file: "Curriculum/\(Self.indexFileName)", found: index.version,
                                                  supported: CurriculumIndex.supportedVersion)
        }
        guard !index.files.isEmpty else {
            throw ContentError.invalidValue(context: "Learning path index", reason: "The file list “files” is empty.")
        }
        var seen = Set<String>()
        for file in index.files {
            guard Self.isPlainFileName(file), file.hasSuffix(".json"), file != Self.indexFileName else {
                throw ContentError.invalidValue(context: "Learning path index",
                                                reason: "“\(file)” is not a stage file name (expected e.g. “stage-0.json”, without a path).")
            }
            guard seen.insert(file).inserted else {
                throw ContentError.invalidValue(context: "Learning path index", reason: "“\(file)” appears in the list more than once.")
            }
        }
        return index
    }

    /// Loads a single step file as a standalone learning path (without reference examination).
    public func loadCurriculumFile(_ file: String) throws -> Curriculum {
        let data = try readData(file, in: curriculumDirectory, displayName: "Curriculum/\(file)")
        do {
            let part = try Curriculum.load(from: data)
            guard !part.stages.isEmpty else {
                throw ContentError.curriculum(file: file, detail: "The file contains no stage.")
            }
            return part
        } catch let error as ContentError {
            throw error
        } catch {
            throw ContentError.curriculum(file: file, detail: error.contentMessage)
        }
    }

    // MARK: Pieces

    /// The piece catalog (`pieces.json`).
    public func pieceCatalog() throws -> PieceCatalog {
        if let cached = cache.withLock({ $0.catalog }) { return cached }
        let data = try readData(Self.catalogFileName, in: piecesDirectory, displayName: "Pieces/\(Self.catalogFileName)")
        let catalog: PieceCatalog
        do {
            catalog = try JSONDecoder().decode(PieceCatalog.self, from: data)
        } catch let error as ContentError {
            throw error
        } catch {
            throw ContentError.malformedJSON(file: "Pieces/\(Self.catalogFileName)", detail: error.contentMessage)
        }
        guard catalog.version >= 1, catalog.version <= PieceCatalog.supportedVersion else {
            throw ContentError.unsupportedVersion(file: "Pieces/\(Self.catalogFileName)", found: catalog.version,
                                                  supported: PieceCatalog.supportedVersion)
        }
        cache.withLock { $0.catalog = catalog }
        return catalog
    }

    public func pieces() throws -> [PieceEntry] { try pieceCatalog().pieces }

    public func piece(id: String) throws -> PieceEntry {
        guard let piece = try pieceCatalog().piece(id: id) else { throw ContentError.unknownPiece(id) }
        return piece
    }

    /// Piece + variant; without `variantID` the default variant (first in the catalog).
    public func variant(pieceID: String, variantID: String? = nil) throws -> (piece: PieceEntry, variant: PieceVariant) {
        let piece = try piece(id: pieceID)
        guard let variant = piece.resolveVariant(variantID) else {
            throw ContentError.unknownVariant(piece: pieceID, variant: variantID ?? "(default)")
        }
        return (piece, variant)
    }

    /// Score of a piece variant (paired from the TNT file, stored in between).
    public func score(pieceID: String, variantID: String? = nil) throws -> Score {
        let (_, variant) = try variant(pieceID: pieceID, variantID: variantID)
        let key = "piece:\(pieceID)#\(variant.id)"
        if let cached = cache.withLock({ $0.scores[key] }) { return cached }
        guard Self.isPlainFileName(variant.file) else {
            throw ContentError.invalidValue(context: "Piece “\(pieceID)”, variant “\(variant.id)”",
                                            reason: "“\(variant.file)” is not a file name in the pieces folder.")
        }
        let data = try readData(variant.file, in: piecesDirectory, displayName: "Pieces/\(variant.file)")
        guard let text = String(data: data, encoding: .utf8) else {
            throw ContentError.unreadable(file: "Pieces/\(variant.file)", detail: "not a UTF-8 text file")
        }
        let score: Score
        do {
            score = try TNT.parse(text)
        } catch {
            throw ContentError.invalidScore(context: "Pieces/\(variant.file)", detail: error.contentMessage)
        }
        cache.withLock { $0.scores[key] = score }
        return score
    }

    /// Score for a note reference of the learning path (Inline-TNT or piece from the Library).
    public func score(for ref: ScoreRef) throws -> Score {
        switch ref {
        case .piece(let id, let variant):
            return try score(pieceID: id, variantID: variant)
        case .inlineTNT(let text):
            return try inlineScore(text, context: "Inline notes")
        }
    }

    /// Match a TNT text from the learning path (saved halfway through after the full text – it is short, and
    /// a hash as a key could provide the wrong exercise in case of collision).
    func inlineScore(_ text: String, context: String) throws -> Score {
        let key = "tnt:" + text
        if let cached = cache.withLock({ $0.scores[key] }) { return cached }
        let score: Score
        do {
            score = try TNT.parse(text)
        } catch {
            throw ContentError.invalidScore(context: context, detail: error.contentMessage)
        }
        cache.withLock { $0.scores[key] = score }
        return score
    }

    // MARK: Files

    /// Only a filename without path components - contents must not refer from their folder.
    static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && name != "." && name != ".." && !name.hasPrefix(".")
    }

    func readData(_ file: String, in directory: URL, displayName: String) throws -> Data {
        let url = directory.appendingPathComponent(file, isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ContentError.fileMissing(displayName) }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ContentError.unreadable(file: displayName, detail: error.localizedDescription)
        }
    }
}
