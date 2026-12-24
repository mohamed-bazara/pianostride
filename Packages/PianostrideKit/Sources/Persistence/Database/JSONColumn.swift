import Foundation

/// Help for JSON columns (`sectionsJSON`, `detailsJSON`, `planJSON` ...).
///
/// Why text-JSON instead of custom tables or nested Codable types? The corresponding Learning types (section
/// progress, experiment details, daily plan) do not yet exist and will change. As JSON text, the schema
/// remains stable; the Learning module defines its types itself and encodes them accordingly. SQLite checks
/// via `CHECK (json_valid(...))` that only valid JSON is stored and can inspect it using `json_extract` if
/// needed.
public enum JSONColumn {
    /// Sorted keys ⇒ same content results in the same text (stable comparisons, `removeDuplicates` in
    /// observations, quiet backups).
    public static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(json.utf8))
    }

    /// Is `text` syntactically valid JSON (including fragments such as `"x"` or `3`)?
    public static func isValid(_ text: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) != nil
    }

    static func validate(_ text: String, field: String) throws {
        guard isValid(text) else { throw StorageError.invalidValue("\(field) contains no valid JSON") }
    }
}

// MARK: - Joint field tests of the records

enum Check {
    static func unitInterval(_ value: Double, _ field: String) throws {
        guard value.isFinite, (0...1).contains(value) else {
            throw StorageError.invalidValue("\(field) must be between 0 and 1 (is \(value))")
        }
    }

    static func nonNegative(_ value: Double, _ field: String) throws {
        guard value.isFinite, value >= 0 else {
            throw StorageError.invalidValue("\(field) must not be negative (is \(value))")
        }
    }

    static func nonNegative(_ value: Int, _ field: String) throws {
        guard value >= 0 else { throw StorageError.invalidValue("\(field) must not be negative (is \(value))") }
    }

    static func finite(_ value: Double, _ field: String) throws {
        guard value.isFinite else { throw StorageError.invalidValue("\(field) must be a finite number") }
    }

    static func range(_ value: Int, _ range: ClosedRange<Int>, _ field: String) throws {
        guard range.contains(value) else {
            throw StorageError.invalidValue("\(field) must be between \(range.lowerBound) and \(range.upperBound) (is \(value))")
        }
    }

    static func notEmpty(_ value: String, _ field: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StorageError.invalidValue("\(field) must not be empty")
        }
    }

    static func midi(_ value: Int?, _ field: String) throws {
        if let value { try range(value, 0...127, field) }
    }
}
