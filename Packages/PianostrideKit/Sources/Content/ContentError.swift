import Foundation

/// Error when loading included or reloaded content - with a German message that names the file and location.
///
/// Why provide a custom error type instead of `CurriculumError`/`TNTError`? Content is distributed across
/// many files (index, stages, catalog, notes). Internal errors do not know their file; only here does the
/// filename appear, which an author needs to correct it.
public enum ContentError: LocalizedError, Hashable, Sendable {
    /// File missing (path relative to the contents folder).
    case fileMissing(String)
    case unreadable(file: String, detail: String)
    case malformedJSON(file: String, detail: String)
    /// Unknown fields (mostly typos that would otherwise be silently ignored).
    case unknownFields(context: String, fields: [String])
    case invalidValue(context: String, reason: String)
    case unsupportedVersion(file: String, found: Int, supported: Int)
    /// A learning path file could not be loaded or contains an error (Learning notification).
    case curriculum(file: String, detail: String)
    case unknownPiece(String)
    case unknownVariant(piece: String, variant: String)
    /// Error text could not be read (notification from MusicIO.TNT).
    case invalidScore(context: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .fileMissing(let file):
            return "The content file “\(file)” is missing."
        case .unreadable(let file, let detail):
            return "The content file “\(file)” can't be read (\(detail))."
        case .malformedJSON(let file, let detail):
            return "“\(file)” is not valid JSON (\(detail))."
        case .unknownFields(let context, let fields):
            let list = fields.map { "“\($0)”" }.joined(separator: ", ")
            return "\(context): Unknown fields \(list) – typo?"
        case .invalidValue(let context, let reason):
            return "\(context): \(reason)"
        case .unsupportedVersion(let file, let found, let supported):
            return "“\(file)” has version \(found); this app reads at most version \(supported). Please update the app."
        case .curriculum(let file, let detail):
            return "Learning path “\(file)”: \(detail)"
        case .unknownPiece(let id):
            return "There is no piece “\(id)” in the library."
        case .unknownVariant(let piece, let variant):
            return "The piece “\(piece)” has no variant “\(variant)”."
        case .invalidScore(let context, let detail):
            return "\(context): notation text is faulty – \(detail)"
        }
    }
}

/// A result of the content validation (`ContentLibrary.validationIssues()`).
public struct ContentIssue: Hashable, Sendable, CustomStringConvertible {
    public enum Severity: String, Hashable, Sendable {
        /// The content cannot be delivered in this way.
        case error
        /// Walkable, but probably an accident.
        case warning
    }

    public var severity: Severity
    /// Location specification from outside to inside, e.g. ["stage-1.json", "Lesson s1.3", "Step 2 (play)"].
    public var location: [String]
    public var message: String

    public init(_ severity: Severity, _ location: [String], _ message: String) {
        self.severity = severity
        self.location = location
        self.message = message
    }

    public var description: String {
        let prefix = severity == .warning ? "Warning: " : ""
        return prefix + (location.isEmpty ? "" : location.joined(separator: " › ") + ": ") + message
    }
}

// MARK: - Strenges Decoding

/// Key for any JSON fields (to recognize unknown fields).
struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

/// Throws `ContentError.unknownFields` if the JSON object contains fields outside of `allowed`.
func rejectUnknownFields(in decoder: Decoder, allowed: Set<String>, context: String) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    let unknown = container.allKeys.map(\.stringValue).filter { !allowed.contains($0) }.sorted()
    if !unknown.isEmpty { throw ContentError.unknownFields(context: context, fields: unknown) }
}

extension Error {
    /// German message, if available (`LocalizedError`), otherwise the description.
    var contentMessage: String {
        if let localized = self as? LocalizedError, let text = localized.errorDescription { return text }
        if let decoding = self as? DecodingError { return decoding.summaryText }
        return String(describing: self)
    }
}

extension DecodingError {
    /// Short German summary with field path (for catalog and index files).
    var summaryText: String {
        func path(_ keys: [CodingKey]) -> String {
            let text = keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return text.isEmpty ? "Root" : text
        }
        switch self {
        case .keyNotFound(let key, let ctx):
            return "Required field “\(key.stringValue)” is missing (at \(path(ctx.codingPath)))."
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx):
            return "Field \(path(ctx.codingPath)) has the wrong type."
        case .dataCorrupted(let ctx):
            return "Invalid data at \(path(ctx.codingPath)): \(ctx.debugDescription)"
        @unknown default:
            return String(describing: self)
        }
    }
}
