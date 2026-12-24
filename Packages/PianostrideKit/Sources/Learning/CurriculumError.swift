import Foundation

/// Error loading or checking a learning path.
///
/// Why a struct with a location instead of just passing on `DecodingError`? Lesson content is written by
/// others. A `DecodingError` says “keyNotFound(CodingKeys(stringValue: "title") … index 2 …)”; what is needed
/// is “Stage s0 › Lesson s0.3 › Step 2 (play): required field “scoreRef” is missing.” Every level (stage,
/// lesson, step) therefore prepends its part of the location.
public struct CurriculumError: LocalizedError, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// File is not a valid JSON.
        case malformedJSON(String)
        case missingField(String)
        case wrongType(field: String, expected: String)
        case invalidValue(field: String, reason: String)
        case unknownStepType(String)
        /// Unknown fields (mostly typos that would otherwise be silently ignored).
        case unknownFields([String])
        case unsupportedVersion(found: Int, supported: Int)
        /// Result of `CurriculumValidator` (only errors, no warnings).
        case validationFailed([CurriculumIssue])
    }

    public var kind: Kind
    /// Location indication from outside to inside, e.g., ["stage s0", "Lesson s0.3", "Step 2 (play)"].
    public var location: [String]

    public init(_ kind: Kind, location: [String] = []) {
        self.kind = kind
        self.location = location
    }

    /// Precedes an external location specification.
    public func prefixed(_ component: String) -> CurriculumError {
        CurriculumError(kind, location: [component] + location)
    }

    public var locationDescription: String { location.joined(separator: " › ") }

    public var errorDescription: String? {
        let prefix = location.isEmpty ? "" : locationDescription + ": "
        switch kind {
        case .malformedJSON(let detail):
            return "The learning path file is not valid JSON (\(detail))."
        case .missingField(let field):
            return prefix + "Required field “\(field)” is missing."
        case .wrongType(let field, let expected):
            return prefix + "Field “\(field)” has the wrong type, expected: \(expected)."
        case .invalidValue(let field, let reason):
            return prefix + "Invalid value in “\(field)”: \(reason)"
        case .unknownStepType(let type):
            let known = StepType.allCases.map(\.rawValue).joined(separator: ", ")
            return prefix + "Unknown step type “\(type)”. Allowed are: \(known)."
        case .unknownFields(let fields):
            let list = fields.map { "“\($0)”" }.joined(separator: ", ")
            return prefix + "Unknown fields \(list) – typo?"
        case .unsupportedVersion(let found, let supported):
            return "Learning path version \(found) is not supported (at most \(supported)). Please update the app."
        case .validationFailed(let issues):
            let lines = issues.prefix(10).map { "• " + $0.description }
            let more = issues.count > 10 ? "\n… and \(issues.count - 10) more." : ""
            return "The learning path contains \(issues.count) errors:\n" + lines.joined(separator: "\n") + more
        }
    }

    /// Translates a `DecodingError` into a German message. The field name is the last key of the error path –
    /// the outer levels provide the location information themselves.
    init(decodingError error: DecodingError) {
        func field(_ path: [CodingKey], extra: CodingKey? = nil) -> String {
            // Last named key; ends the path on a list index, with number (“targets[3]”). External indices
            // (step/lesson number) are already in the location specification.
            let all = path + (extra.map { [$0] } ?? [])
            guard let last = all.last else { return "(root)" }
            if let i = last.intValue {
                let parent = all.dropLast().last(where: { $0.intValue == nil })?.stringValue ?? ""
                return "\(parent)[\(i + 1)]"
            }
            return last.stringValue
        }
        switch error {
        case .keyNotFound(let key, let ctx):
            self.init(.missingField(field(ctx.codingPath, extra: key)))
        case .typeMismatch(let type, let ctx):
            self.init(.wrongType(field: field(ctx.codingPath), expected: CurriculumError.typeDescription(type)))
        case .valueNotFound(let type, let ctx):
            self.init(.wrongType(field: field(ctx.codingPath), expected: CurriculumError.typeDescription(type) + " (not null)"))
        case .dataCorrupted(let ctx):
            if ctx.codingPath.isEmpty {
                self.init(.malformedJSON(ctx.debugDescription))
            } else {
                self.init(.invalidValue(field: field(ctx.codingPath), reason: ctx.debugDescription))
            }
        @unknown default:
            self.init(.malformedJSON(String(describing: error)))
        }
    }

    static func typeDescription(_ type: Any.Type) -> String {
        let name = String(describing: type)
        switch name {
        case "String": return "Text"
        case "Int", "Double", "Float": return "Number"
        case "Bool": return "true/false"
        default:
            if name.hasPrefix("Array") { return "List" }
            if name.hasPrefix("Dictionary") { return "Object" }
            return name
        }
    }
}

/// Provides an error with a location indicator (for `do/catch` in initializers, where closures are not yet
/// allowed to capture `self`).
func locatedError(_ error: Error, _ component: String) -> Error {
    switch error {
    case let e as CurriculumError: return e.prefixed(component)
    case let e as DecodingError: return CurriculumError(decodingError: e).prefixed(component)
    default: return error
    }
}

/// Executes `body` and provides errors with a location.
func withLocation<T>(_ component: String, _ body: () throws -> T) throws -> T {
    do {
        return try body()
    } catch let error as CurriculumError {
        throw error.prefixed(component)
    } catch let error as DecodingError {
        throw CurriculumError(decodingError: error).prefixed(component)
    }
}

// MARK: - Codable helpers

/// Any JSON key (for checking unknown fields).
struct AnyCodingKey: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int?
    init(_ string: String) { stringValue = string; intValue = nil }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { stringValue = "\(intValue)"; self.intValue = intValue }
}

/// Rejects unknown fields. Why so strict? A misspelled "tempoPrecent" would otherwise silently take the
/// default value – the error would only be noticed during practice.
func rejectUnknownKeys(in decoder: Decoder, allowed: Set<String>) throws {
    let container = try decoder.container(keyedBy: AnyCodingKey.self)
    let unknown = container.allKeys.map(\.stringValue).filter { !allowed.contains($0) }.sorted()
    if !unknown.isEmpty { throw CurriculumError(.unknownFields(unknown)) }
}

extension KeyedDecodingContainer {
    /// Beat range: `[3, 4]`, `"3-4"` (also "3–4") or a single number `3`.
    func decodeMeasureRange(forKey key: Key) throws -> ClosedRange<Int>? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let single = try? decode(Int.self, forKey: key) { return single...single }
        if let pair = try? decode([Int].self, forKey: key) {
            guard pair.count == 2 else {
                throw CurriculumError(.invalidValue(field: key.stringValue, reason: "Expected a list with exactly two measure numbers, e.g. [3, 4]."))
            }
            guard pair[0] <= pair[1] else {
                throw CurriculumError(.invalidValue(field: key.stringValue, reason: "Start \(pair[0]) is after end \(pair[1])."))
            }
            return pair[0]...pair[1]
        }
        if let text = try? decode(String.self, forKey: key) {
            let parts = text.replacingOccurrences(of: "–", with: "-").split(separator: "-")
                .map { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2, let a = parts[0], let b = parts[1], a <= b { return a...b }
            throw CurriculumError(.invalidValue(field: key.stringValue, reason: "“\(text)” is not a measure range like “3-4”."))
        }
        throw CurriculumError(.wrongType(field: key.stringValue, expected: "Measure range ([3, 4] or \"3-4\")"))
    }
}

// MARK: - JSONValue

/// Free parameters (e.g. game configuration) as a JSON value, without `Any`.
///
/// Why not `configJSON: String`? A string in JSON would need to be double-escaped and would be unreadable for
/// authors. As a nested object, the file remains readable; typing happens only upon use (`decode(_:)`).
public enum JSONValue: Hashable, Codable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    /// Convert the value into a typed value (via JSON data).
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
