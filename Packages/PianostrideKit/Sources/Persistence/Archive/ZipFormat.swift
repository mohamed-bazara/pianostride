import Foundation

/// Constants and helpers of the ZIP format (PKWARE APPNOTE 6.3), shared for `ZipWriter` and `ZipReader`.
///
/// Deliberately only the classic 32-bit part without ZIP64: A backup contains the database (a few MB), score
/// files (KB), and recordings. 4 GB per file and 65,535 entries are enough for years; the limits are checked
/// and rejected with a clear message, instead of silently writing a broken archive.
enum ZipFormat {
    static let localHeaderSignature: UInt32 = 0x0403_4B50
    static let centralHeaderSignature: UInt32 = 0x0201_4B50
    static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    static let zip64EndLocatorSignature: UInt32 = 0x0706_4B50

    static let localHeaderSize = 30
    static let centralHeaderSize = 46
    static let endOfCentralDirectorySize = 22
    static let maxCommentLength = 0xFFFF

    /// Bit 0: encrypted. Bit 11: Name and comment are UTF-8.
    static let flagEncrypted: UInt16 = 1 << 0
    static let flagUTF8: UInt16 = 1 << 11

    static let methodStored: UInt16 = 0
    static let methodDeflated: UInt16 = 8

    /// "Version made by": upper byte 3 = Unix (then the Unix permissions are listed in the external
    /// attributes), lower byte 20 = Specification 2.0.
    static let versionMadeBy: UInt16 = (3 << 8) | 20
    /// Required version: 1.0 for saved files, 2.0 for folders.
    static let versionNeededFile: UInt16 = 10
    static let versionNeededDirectory: UInt16 = 20

    /// Unix permissions 0644 or 0755 in the upper half of the word, bit 4 = MS-DOS directory attribute.
    static let externalAttributesFile: UInt32 = UInt32(0o100644) << 16
    static let externalAttributesDirectory: UInt32 = (UInt32(0o040755) << 16) | 0x10

    static let unixFileTypeMask: UInt32 = 0o170000
    static let unixSymbolicLink: UInt32 = 0o120000

    static let max32 = UInt64(UInt32.max)
    static let maxEntries = Int(UInt16.max) - 1

    /// Checks and normalizes a path: relative, separator "/", no empty ".", or ".."-components, no backslash
    /// (on Windows a path separator — an archive with "..\\x" would be an escape there), no NUL. Result in
    /// Unicode-NFC: macOS often provides file names broken down (NFD, "U + ¨"), other systems expect composed
    /// characters; uniform NFC makes names comparable (double recognition, lookup in the archive).
    static func normalizedPath(_ raw: String) throws -> String {
        var path = raw.precomposedStringWithCanonicalMapping
        if path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            throw ZipError.unsafeEntryPath(raw)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        for component in components {
            guard !component.isEmpty, component != ".", component != ".." else {
                throw ZipError.unsafeEntryPath(raw)
            }
            guard component.utf8.count <= 255 else { throw ZipError.invalidEntryName(raw) }
        }
        guard path.utf8.count < Int(UInt16.max) else { throw ZipError.invalidEntryName(raw) }
        return path
    }

    // MARK: MS-DOS time stamp

    /// ZIP stores date and time in MS-DOS format (local time, 2-second grid, years 1980–2107). Values outside
    /// of this range are clamped to the boundaries.
    static func dosDateTime(_ date: Date, calendar: Calendar = .current) -> (time: UInt16, date: UInt16) {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = c.year ?? 1980
        if year < 1980 { return (0, (1 << 5) | 1) }
        if year > 2107 { return ((23 << 11) | (59 << 5) | 29, (127 << 9) | (12 << 5) | 31) }
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }

    static func date(dosTime: UInt16, dosDate: UInt16, calendar: Calendar = .current) -> Date? {
        var c = DateComponents()
        c.year = Int(dosDate >> 9) + 1980
        c.month = Int((dosDate >> 5) & 0x0F)
        c.day = Int(dosDate & 0x1F)
        c.hour = Int(dosTime >> 11)
        c.minute = Int((dosTime >> 5) & 0x3F)
        c.second = Int(dosTime & 0x1F) * 2
        guard let month = c.month, (1...12).contains(month), let day = c.day, day >= 1 else { return nil }
        return calendar.date(from: c)
    }
}

// MARK: - Little-endian helpers

extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
    }
}

/// Reads Little-Endian values from a byte buffer; each access is range-checked and throws
/// `ZipError.truncated` instead of crashing.
struct LittleEndianReader {
    let bytes: [UInt8]
    var position: Int
    let context: String

    init(_ bytes: [UInt8], position: Int = 0, context: String) {
        self.bytes = bytes
        self.position = position
        self.context = context
    }

    var remaining: Int { bytes.count - position }

    mutating func u16() throws -> UInt16 {
        guard remaining >= 2 else { throw ZipError.truncated(context) }
        defer { position += 2 }
        return UInt16(bytes[position]) | UInt16(bytes[position + 1]) << 8
    }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw ZipError.truncated(context) }
        defer { position += 4 }
        return UInt32(bytes[position]) | UInt32(bytes[position + 1]) << 8
            | UInt32(bytes[position + 2]) << 16 | UInt32(bytes[position + 3]) << 24
    }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, remaining >= count else { throw ZipError.truncated(context) }
        defer { position += count }
        return bytes[position..<position + count]
    }

    mutating func skip(_ count: Int) throws {
        _ = try take(count)
    }
}
