import Foundation

/// UserDefaults values similar to learning state for all profiles in a backup (`preferences.json`).
///
/// Why do they even belong in the backup? Some progress is not stored in the database, but in UserDefaults
/// (“pinned” flags, stages-driven pieces, training stages, `ProfileDefaultsKeys`). Without them, a restored
/// backup would only be a part of the learning progress. Only the app knows which keys belong
/// (`ProfileSession.perProfileKeys`); this package only stores the values and returns them when restoring.
public struct BackupPreferences: Codable, Hashable, Sendable {
    public static let fileName = "preferences.json"
    public static let currentVersion = 1

    public var version: Int
    /// Full UserDefaults key (with profile prefix) → value.
    public var values: [String: PreferenceValue]

    public init(values: [String: PreferenceValue], version: Int = BackupPreferences.currentVersion) {
        self.version = version
        self.values = values
    }

    /// From a UserDefaults snapshot (e.g., `dictionaryRepresentation()`), the keys `keys`. Values that are
    /// not a simple property list type are omitted.
    public init(defaults: [String: Any], keys: some Sequence<String>) {
        var values: [String: PreferenceValue] = [:]
        for key in keys {
            if let raw = defaults[key], let value = PreferenceValue(propertyList: raw) { values[key] = value }
        }
        self.init(values: values)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> BackupPreferences {
        do {
            return try JSONDecoder().decode(BackupPreferences.self, from: data)
        } catch {
            throw BackupError.manifestInvalid("\(fileName) unreadable")
        }
    }
}

/// A UserDefaults value in JSON: `{"int": 3}`, `{"data": "<Base64>"}`, `{"date": <Sekunden seit 1970>}` …
///
/// Why not just use a property list file? JSON is readable in the Finder and any editor, like `manifest.json`
/// and `profiles.json`. Date as a number instead of ISO text: this keeps it accurate to the second of the
/// hour.
public indirect enum PreferenceValue: Codable, Hashable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case data(Data)
    case date(Date)
    case array([PreferenceValue])

    /// UserDefaults returns numbers as NSNumber; boolean values can only be identified by their CF type.
    public init?(propertyList value: Any) {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
        case let string as String: self = .string(string)
        case let data as Data: self = .data(data)
        case let date as Date: self = .date(date)
        case let array as [Any]:
            let items = array.compactMap(PreferenceValue.init(propertyList:))
            guard items.count == array.count else { return nil }
            self = .array(items)
        default: return nil
        }
    }

    /// Value to write back with `UserDefaults.set(_:forKey:)`.
    public var propertyList: Any {
        switch self {
        case .bool(let v): v
        case .int(let v): v
        case .double(let v): v
        case .string(let v): v
        case .data(let v): v
        case .date(let v): v
        case .array(let items): items.map(\.propertyList)
        }
    }

    private enum CodingKeys: String, CodingKey { case bool, int, double, string, data, date, array }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.allKeys.count == 1, let key = c.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "exactly one type expected"))
        }
        switch key {
        case .bool: self = .bool(try c.decode(Bool.self, forKey: key))
        case .int: self = .int(try c.decode(Int.self, forKey: key))
        case .double: self = .double(try c.decode(Double.self, forKey: key))
        case .string: self = .string(try c.decode(String.self, forKey: key))
        case .data: self = .data(try c.decode(Data.self, forKey: key))
        case .date: self = .date(Date(timeIntervalSince1970: try c.decode(Double.self, forKey: key)))
        case .array: self = .array(try c.decode([PreferenceValue].self, forKey: key))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let v): try c.encode(v, forKey: .bool)
        case .int(let v): try c.encode(v, forKey: .int)
        case .double(let v): try c.encode(v, forKey: .double)
        case .string(let v): try c.encode(v, forKey: .string)
        case .data(let v): try c.encode(v, forKey: .data)
        case .date(let v): try c.encode(v.timeIntervalSince1970, forKey: .date)
        case .array(let v): try c.encode(v, forKey: .array)
        }
    }
}
