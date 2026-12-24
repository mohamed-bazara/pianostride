import Compression
import Foundation
import MusicCore

/// Compressed MusicXML (.mxl): a ZIP archive with `META-INF/container.xml` that points to the actual score.
///
/// Own, minimal ZIP reader instead of a library: The project has no external dependencies other than GRDB,
/// and .mxl only requires a small part of ZIP (central directory, methods “stored” and “deflate”). Unpacking
/// is done through Apple’s Compression Framework – `COMPRESSION_ZLIB` provides *raw* deflate (without zlib
/// headers), exactly the format used in ZIP. Entries are only unpacked when needed, with a size limit and CRC
/// checksum (protection against damaged files and “ZIP bombs”). Not supported: ZIP64, encryption, multi-part
/// archives – these are practically never encountered with .mxl and are clearly reported.
///
/// The writer writes uncompressed ("stored"): MusicXML files are small, so the output remains deterministic
/// and free from compression risks.
public struct MXLArchive: Sendable {
    public struct Entry: Hashable, Sendable {
        public var path: String
        public var method: Int
        public var crc32: UInt32
        public var compressedSize: Int
        public var uncompressedSize: Int
        var dataOffset: Int
    }

    /// Maximum unpacked entry size (50 MB).
    public static let maxEntrySize = 50 * 1_048_576
    public static let mimeType = "application/vnd.recordare.musicxml"

    public let entries: [Entry]
    private let bytes: [UInt8]

    public var paths: [String] { entries.map(\.path) }

    public init(data: Data) throws {
        let b = [UInt8](data)
        bytes = b
        entries = try MXLArchive.readCentralDirectory(b)
    }

    // MARK: Reading

    /// Content of a record (unpacked and CRC-checked).
    public func contents(of path: String) throws -> Data {
        let wanted = MXLArchive.normalize(path)
        guard let e = entries.first(where: { MXLArchive.normalize($0.path) == wanted }) else {
            throw MusicIOError.invalidArchive("Entry “\(path)” is missing from the archive.")
        }
        guard e.uncompressedSize <= MXLArchive.maxEntrySize else {
            throw MusicIOError.invalidArchive("Entry “\(e.path)” is too large when unpacked.")
        }
        guard e.dataOffset >= 0, e.dataOffset + e.compressedSize <= bytes.count else {
            throw MusicIOError.invalidArchive("Data of “\(e.path)” is outside the file.")
        }
        let raw = Array(bytes[e.dataOffset..<(e.dataOffset + e.compressedSize)])
        let out: [UInt8]
        switch e.method {
        case 0:
            out = raw
        case 8:
            out = try MXLArchive.inflate(raw, expectedSize: e.uncompressedSize, name: e.path)
        default:
            throw MusicIOError.invalidArchive("Compression method \(e.method) is not supported.")
        }
        guard out.count == e.uncompressedSize else {
            throw MusicIOError.invalidArchive("“\(e.path)” is incomplete.")
        }
        guard MXLArchive.crc32(out) == e.crc32 else {
            throw MusicIOError.invalidArchive("Checksum of “\(e.path)” doesn't match.")
        }
        return Data(out)
    }

    /// Score path according to `META-INF/container.xml` (fallback: first XML file outside META-INF).
    public func rootfilePath() throws -> String {
        if paths.contains(where: { MXLArchive.normalize($0) == "META-INF/container.xml" }) {
            let root = try XNode.parse(contents(of: "META-INF/container.xml"))
            let rootfiles = root.child("rootfiles")?.all("rootfile") ?? []
            let preferred = rootfiles.first {
                let type = $0.attributes["media-type"] ?? ""
                return type.isEmpty || type.contains("musicxml")
            } ?? rootfiles.first
            if let p = preferred?.attributes["full-path"], !p.isEmpty { return MXLArchive.normalize(p) }
        }
        if let p = paths.first(where: {
            let n = MXLArchive.normalize($0)
            return !n.hasPrefix("META-INF/") && (n.hasSuffix(".xml") || n.hasSuffix(".musicxml"))
        }) {
            return p
        }
        throw MusicIOError.invalidArchive("No score found in the archive.")
    }

    public func musicXMLData() throws -> Data { try contents(of: rootfilePath()) }

    public static func readScore(data: Data) throws -> Score {
        try MusicXMLReader.read(data: MXLArchive(data: data).musicXMLData())
    }

    // MARK: Writing

    /// .mxl with `mimetype`, `META-INF/container.xml` and `score.musicxml` (uncompressed).
    public static func write(_ score: Score) -> Data {
        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container>
          <rootfiles>
            <rootfile full-path="score.musicxml" media-type="application/vnd.recordare.musicxml+xml"/>
          </rootfiles>
        </container>

        """
        return zip([("mimetype", Data(mimeType.utf8)),
                    ("META-INF/container.xml", Data(container.utf8)),
                    ("score.musicxml", MusicXMLWriter.write(score))])
    }

    /// Generates a ZIP archive. `deflate` is for testing (the export writes "stored").
    public static func zip(_ files: [(path: String, data: Data)], deflate: Bool = false) -> Data {
        var out: [UInt8] = []
        var central: [UInt8] = []
        let dosTime: UInt16 = 0
        let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1 // 1980-01-01: deterministic
        for (path, data) in files {
            let name = [UInt8](path.utf8)
            let raw = [UInt8](data)
            let crc = crc32(raw)
            var method: UInt16 = 0
            var payload = raw
            if deflate, path != "mimetype", let packed = MXLArchive.deflate(raw), packed.count < raw.count {
                method = 8
                payload = packed
            }
            let offset = out.count
            // Lokaler Header
            put32(&out, 0x0403_4b50)
            put16(&out, 20); put16(&out, 0x0800); put16(&out, method)
            put16(&out, dosTime); put16(&out, dosDate)
            put32(&out, crc); put32(&out, UInt32(payload.count)); put32(&out, UInt32(raw.count))
            put16(&out, UInt16(name.count)); put16(&out, 0)
            out += name
            out += payload
            // Entry in the central directory
            put32(&central, 0x0201_4b50)
            put16(&central, 20); put16(&central, 20); put16(&central, 0x0800); put16(&central, method)
            put16(&central, dosTime); put16(&central, dosDate)
            put32(&central, crc); put32(&central, UInt32(payload.count)); put32(&central, UInt32(raw.count))
            put16(&central, UInt16(name.count)); put16(&central, 0); put16(&central, 0)
            put16(&central, 0); put16(&central, 0); put32(&central, 0)
            put32(&central, UInt32(offset))
            central += name
        }
        let cdOffset = out.count
        out += central
        put32(&out, 0x0605_4b50)
        put16(&out, 0); put16(&out, 0)
        put16(&out, UInt16(files.count)); put16(&out, UInt16(files.count))
        put32(&out, UInt32(central.count)); put32(&out, UInt32(cdOffset))
        put16(&out, 0)
        return Data(out)
    }

    // MARK: - Intern

    static func normalize(_ p: String) -> String {
        var s = p.replacingOccurrences(of: "\\", with: "/")
        while s.hasPrefix("./") { s.removeFirst(2) }
        while s.hasPrefix("/") { s.removeFirst() }
        return s
    }

    static func readCentralDirectory(_ b: [UInt8]) throws -> [Entry] {
        guard b.count >= 22 else { throw MusicIOError.invalidArchive("File is too short for a ZIP archive.") }
        // Search backwards at the end of the central directory (max. 64 KB comment).
        var eocd = -1
        var i = b.count - 22
        let lowest = max(0, b.count - 22 - 65_535)
        while i >= lowest {
            if u32(b, i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw MusicIOError.invalidArchive("No ZIP directory found.") }
        let count = Int(u16(b, eocd + 10))
        let cdSize = Int(u32(b, eocd + 12))
        let cdOffset = Int(u32(b, eocd + 16))
        if count == 0xFFFF || cdOffset == 0xFFFF_FFFF {
            throw MusicIOError.invalidArchive("ZIP64 archives are not supported.")
        }
        guard cdOffset + cdSize <= eocd else { throw MusicIOError.invalidArchive("Archive directory is damaged.") }
        var entries: [Entry] = []
        var p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(b, p) == 0x0201_4b50 else {
                throw MusicIOError.invalidArchive("Entry in the archive directory is damaged.")
            }
            let flags = u16(b, p + 8)
            let method = Int(u16(b, p + 10))
            let crc = u32(b, p + 16)
            let comp = Int(u32(b, p + 20))
            let uncomp = Int(u32(b, p + 24))
            let nameLen = Int(u16(b, p + 28))
            let extraLen = Int(u16(b, p + 30))
            let commentLen = Int(u16(b, p + 32))
            let local = Int(u32(b, p + 42))
            guard p + 46 + nameLen <= b.count else { throw MusicIOError.invalidArchive("File name is truncated.") }
            let nameBytes = Array(b[(p + 46)..<(p + 46 + nameLen)])
            let name = String(bytes: nameBytes, encoding: .utf8) ?? String(bytes: nameBytes, encoding: .isoLatin1) ?? ""
            if flags & 1 != 0 { throw MusicIOError.invalidArchive("Encrypted archives are not supported.") }
            if comp == 0xFFFF_FFFF || uncomp == 0xFFFF_FFFF || local == 0xFFFF_FFFF {
                throw MusicIOError.invalidArchive("ZIP64 archives are not supported.")
            }
            // Local header: Name/Extra lengths may differ from the central directory.
            guard local + 30 <= b.count, u32(b, local) == 0x0403_4b50 else {
                throw MusicIOError.invalidArchive("Local header of “\(name)” is missing.")
            }
            let dataOffset = local + 30 + Int(u16(b, local + 26)) + Int(u16(b, local + 28))
            if !name.hasSuffix("/") {
                entries.append(Entry(path: name, method: method, crc32: crc, compressedSize: comp,
                                     uncompressedSize: uncomp, dataOffset: dataOffset))
            }
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    static func inflate(_ src: [UInt8], expectedSize: Int, name: String) throws -> [UInt8] {
        if expectedSize == 0 { return [] }
        guard !src.isEmpty else { throw MusicIOError.invalidArchive("“\(name)” is empty.") }
        var dst = [UInt8](repeating: 0, count: expectedSize)
        let written = dst.withUnsafeMutableBufferPointer { d -> Int in
            src.withUnsafeBufferPointer { s -> Int in
                guard let dp = d.baseAddress, let sp = s.baseAddress else { return 0 }
                return compression_decode_buffer(dp, expectedSize, sp, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else {
            throw MusicIOError.invalidArchive("“\(name)” could not be unpacked.")
        }
        return dst
    }

    static func deflate(_ src: [UInt8]) -> [UInt8]? {
        guard !src.isEmpty else { return nil }
        let capacity = src.count + src.count / 2 + 1024
        var dst = [UInt8](repeating: 0, count: capacity)
        let written = dst.withUnsafeMutableBufferPointer { d -> Int in
            src.withUnsafeBufferPointer { s -> Int in
                guard let dp = d.baseAddress, let sp = s.baseAddress else { return 0 }
                return compression_encode_buffer(dp, capacity, sp, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return Array(dst.prefix(written))
    }

    // CRC-32 (IEEE 802.3, as in ZIP).
    static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
        guard i >= 0, i + 2 <= b.count else { return 0 }
        return UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }

    static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i >= 0, i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }

    static func put16(_ out: inout [UInt8], _ v: UInt16) {
        out.append(UInt8(v & 0xFF)); out.append(UInt8(v >> 8))
    }

    static func put32(_ out: inout [UInt8], _ v: UInt32) {
        for k in 0..<4 { out.append(UInt8((v >> (8 * UInt32(k))) & 0xFF)) }
    }
}
