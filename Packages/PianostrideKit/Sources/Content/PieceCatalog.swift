import Foundation

/// Piece catalog (`Resources/Pieces/pieces.json`): metadata per piece and its variants.
///
/// Why a catalog next to the TNT files instead of metadata in the TNT header? License, check status and stage concern
/// the piece as a whole and several variants at once; the library needs them without parsing every score file. TNT
/// stays a pure notation format.
///
/// Unknown fields are an error (protection against typos, as in the learning path).
public struct PieceCatalog: Codable, Hashable, Sendable {
    /// Highest catalog version that this app can read.
    public static let supportedVersion = 1

    public var version: Int
    /// Free note for authors (will not be displayed).
    public var note: String?
    public var pieces: [PieceEntry]

    public init(version: Int = PieceCatalog.supportedVersion, note: String? = nil, pieces: [PieceEntry]) {
        self.version = version
        self.note = note
        self.pieces = pieces
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case version, note, pieces }

    public init(from decoder: Decoder) throws {
        try rejectUnknownFields(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)), context: "Piece catalog")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        pieces = try c.decode([PieceEntry].self, forKey: .pieces)
    }

    public func piece(id: String) -> PieceEntry? { pieces.first { $0.id == id } }

    public var pieceIDs: Set<String> { Set(pieces.map(\.id)) }

    /// All variants of a stage (for the library: "matches your stage").
    public func variants(forStage stage: Int) -> [(piece: PieceEntry, variant: PieceVariant)] {
        pieces.flatMap { p in p.variants.filter { $0.stage == stage }.map { (p, $0) } }
    }
}

/// Check the status of an arrangement against a public domain source.
public enum PieceVerification: String, Codable, Hashable, Sendable, CaseIterable {
    /// Not yet automatically compared with a non-infringing source.
    case unverified = "unchecked"
    /// Verified (tools/verify-pieces).
    case verified = "checked"

    public var displayName: String { rawValue }
}

/// A piece of the Library with its variants (difficulty levels/versions).
public struct PieceEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var composer: String
    /// Year of origin as text ("1824", "around 1725", "19th century").
    public var year: String
    public var license: String
    public var sourceURL: String?
    public var verification: PieceVerification
    /// Variants from light to heavy; the first is the standard for `{"piece": id}` without a variant.
    public var variants: [PieceVariant]

    public init(id: String, title: String, composer: String, year: String, license: String,
                sourceURL: String? = nil, verification: PieceVerification = .unverified,
                variants: [PieceVariant]) {
        self.id = id
        self.title = title
        self.composer = composer
        self.year = year
        self.license = license
        self.sourceURL = sourceURL
        self.verification = verification
        self.variants = variants
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, composer, year, license, sourceURL, verification, variants
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = (try? c.decode(String.self, forKey: .id)).map { "Piece “\($0)”" } ?? "Piece without ID"
        try rejectUnknownFields(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)), context: name)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        composer = try c.decode(String.self, forKey: .composer)
        year = try c.decode(String.self, forKey: .year)
        license = try c.decode(String.self, forKey: .license)
        sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        let rawVerification = try c.decode(String.self, forKey: .verification)
        guard let verification = PieceVerification(rawValue: rawVerification) else {
            let allowed = PieceVerification.allCases.map { "“\($0.rawValue)”" }.joined(separator: ", ")
            throw ContentError.invalidValue(context: name, reason: "Check status “\(rawVerification)” is unknown (allowed: \(allowed)).")
        }
        self.verification = verification
        variants = try c.decode([PieceVariant].self, forKey: .variants)
    }

    public func variant(id: String) -> PieceVariant? { variants.first { $0.id == id } }

    /// Variant according to ID; without ID the standard variant (first in the catalog).
    public func resolveVariant(_ variantID: String?) -> PieceVariant? {
        guard let variantID else { return variants.first }
        return variant(id: variantID)
    }
}

/// A version of a piece (own TNT file).
public struct PieceVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Advertisement name ("Right Hand, simple").
    public var name: String
    /// File name in the pieces folder (without a path).
    public var file: String
    /// Learning path level (0–8), from which the variant fits.
    public var stage: Int
    /// Difficulty 1–5 within the Library.
    public var difficulty: Int

    public init(id: String, name: String, file: String, stage: Int, difficulty: Int) {
        self.id = id
        self.name = name
        self.file = file
        self.stage = stage
        self.difficulty = difficulty
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case id, name, file, stage, difficulty }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = (try? c.decode(String.self, forKey: .id)).map { "Variant “\($0)”" } ?? "Variant without ID"
        try rejectUnknownFields(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)), context: name)
        id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        file = try c.decode(String.self, forKey: .file)
        stage = try c.decode(Int.self, forKey: .stage)
        difficulty = try c.decode(Int.self, forKey: .difficulty)
    }
}
