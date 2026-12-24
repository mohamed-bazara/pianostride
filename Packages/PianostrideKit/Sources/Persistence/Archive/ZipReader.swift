import Compression
import Foundation

/// An entry in the central directory of a ZIP archive.
public struct ZipEntry: Hashable, Sendable {
    /// Path in the archive (NFC, separator "/", without trailing "/").
    public let path: String
    public let isDirectory: Bool
    /// 0 = stored, 8 = deflate (others are rejected during unpacking).
    public let method: UInt16
    public let crc32: UInt32
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    /// Change date (local time, 2-second interval), if readable.
    public let modificationDate: Date?
    public let isEncrypted: Bool
    /// Unix symlink (only recognizable if the archive was created under Unix).
    public let isSymbolicLink: Bool
    let localHeaderOffset: UInt64
}

/// ZIP reader for the "stored" and "deflate" procedures.
///
/// Deflate unpacks the compression framework (`.zlib` is raw Deflate according to RFC 1951, exactly the
/// format in ZIP entries). The reader must be able to deflate, even though `ZipWriter` only writes “stored”:
/// If the user decompresses the backup in the Finder and compresses it again, it returns deflate‑compressed.
///
/// Security measures, because the file comes from outside:
/// - Paths are already checked when opening (no "..", nothing absolute, no backslash) — a single invalid
///   entry makes the archive invalid.
/// - When unpacking, no more is written than the specified original size (protection against "ZIP bombs"),
///   and CRC and size are checked.
/// - Symbolic links are not created.
/// - Reading is done via `FileHandle` instead of via an embedded file (`mmap`): A file that is shortened
///   during reading results in an error instead of a crash.
public final class ZipReader {
    public let url: URL
    public let entries: [ZipEntry]
    private let file: RandomAccessFile
    /// End of the data area (= beginning of the central directory).
    private let dataEnd: UInt64
    private let index: [String: Int]

    static let chunkSize = 1 << 20

    public init(url: URL) throws {
        self.url = url
        let file = try RandomAccessFile(url: url)
        self.file = file
        let (entries, centralOffset) = try Self.readCentralDirectory(file)
        var index: [String: Int] = [:]
        for (i, entry) in entries.enumerated() {
            guard index[entry.path] == nil else { throw ZipError.duplicateEntry(entry.path) }
            index[entry.path] = i
        }
        self.entries = entries
        self.index = index
        self.dataEnd = centralOffset
    }

    /// Entry for a path (formatting will be normalized according to NFC).
    public func entry(at path: String) -> ZipEntry? {
        guard let normalized = try? ZipFormat.normalizedPath(path), let i = index[normalized] else { return nil }
        return entries[i]
    }

    /// Sum of the original sizes of all files (for space checking before unpacking).
    public var totalUncompressedSize: UInt64 {
        entries.reduce(0) { $0 + $1.uncompressedSize }
    }

    /// Content of a record in the storage — only for small files such as `manifest.json`.
    public func contents(of entry: ZipEntry, maximumSize: Int = 16 << 20) throws -> Data {
        guard !entry.isDirectory else { return Data() }
        guard entry.uncompressedSize <= UInt64(maximumSize) else { throw ZipError.entryTooLarge(entry.path) }
        var result = Data(capacity: Int(entry.uncompressedSize))
        try decode(entry) { result.append($0) }
        return result
    }

    /// Unpacks an entry after `destination` (file or folder). An existing file is replaced. In case of an
    /// error, half of the file is removed.
    public func extract(_ entry: ZipEntry, to destination: URL) throws {
        let fm = FileManager.default
        if entry.isDirectory {
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } catch {
                throw ZipError.io(error.localizedDescription)
            }
            return
        }
        guard !entry.isSymbolicLink else { throw ZipError.unsupportedEntryType(entry.path) }
        let output: FileHandle
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: destination.path, contents: nil) else {
                throw ZipError.io("“\(entry.path)” can't be created")
            }
            output = try FileHandle(forWritingTo: destination)
        } catch let error as ZipError {
            throw error
        } catch {
            throw ZipError.io(error.localizedDescription)
        }
        do {
            try decode(entry) { chunk in
                do {
                    try output.write(contentsOf: chunk)
                } catch {
                    throw ZipError.io(error.localizedDescription)
                }
            }
            try output.close()
        } catch {
            try? output.close()
            try? fm.removeItem(at: destination)
            throw error
        }
        if let date = entry.modificationDate {
            try? fm.setAttributes([.modificationDate: date], ofItemAtPath: destination.path)
        }
    }

    /// Unpacks all entries for which `include` applies under `directory`. Returns the number of unpacked
    /// files (excluding directories).
    @discardableResult
    public func extractAll(into directory: URL, where include: (ZipEntry) -> Bool = { _ in true }) throws -> Int {
        var files = 0
        for entry in entries where include(entry) {
            // The path was checked when opening; appendingPathComponent remains in the destination directory.
            try extract(entry, to: directory.appendingPathComponent(entry.path, isDirectory: entry.isDirectory))
            if !entry.isDirectory { files += 1 }
        }
        return files
    }

    // MARK: Decoding

    /// Delivers the unpacked content in blocks to `sink`, checks size and CRC.
    private func decode(_ entry: ZipEntry, into sink: @escaping (Data) throws -> Void) throws {
        guard !entry.isEncrypted else { throw ZipError.encrypted(entry.path) }
        guard entry.method == ZipFormat.methodStored || entry.method == ZipFormat.methodDeflated else {
            throw ZipError.unsupportedMethod(entry: entry.path, method: entry.method)
        }
        let dataStart = try dataOffset(of: entry)
        guard dataStart <= dataEnd, entry.compressedSize <= dataEnd - dataStart else {
            throw ZipError.truncated(entry.path)
        }

        var crc = CRC32()
        var produced: UInt64 = 0
        let expected = entry.uncompressedSize
        let checkedSink: (Data) throws -> Void = { chunk in
            produced += UInt64(chunk.count)
            // Never accept more than announced — otherwise a tiny deflate current could fill the plate.
            guard produced <= expected else { throw ZipError.sizeMismatch(entry.path) }
            crc.update(chunk)
            try sink(chunk)
        }

        var position = dataStart
        let end = dataStart + entry.compressedSize
        if entry.method == ZipFormat.methodStored {
            guard entry.compressedSize == entry.uncompressedSize else { throw ZipError.sizeMismatch(entry.path) }
            while position < end {
                let count = Int(min(UInt64(Self.chunkSize), end - position))
                try checkedSink(try file.read(at: position, count: count, context: entry.path))
                position += UInt64(count)
            }
        } else {
            let box = SinkBox(checkedSink)
            let filter: OutputFilter
            do {
                filter = try OutputFilter(.decompress, using: .zlib) { data in
                    if let data, !data.isEmpty { try box.write(data) }
                }
            } catch {
                throw ZipError.decompressionFailed(entry.path)
            }
            do {
                while position < end {
                    let count = Int(min(UInt64(Self.chunkSize), end - position))
                    try filter.write(try file.read(at: position, count: count, context: entry.path))
                    position += UInt64(count)
                }
                try filter.finalize()
            } catch let error as ZipError {
                throw error
            } catch {
                throw ZipError.decompressionFailed(entry.path)
            }
        }
        guard produced == expected else { throw ZipError.sizeMismatch(entry.path) }
        guard crc.value == entry.crc32 else { throw ZipError.checksumMismatch(entry.path) }
    }

    /// The local header can have different lengths for the name and additional field than the central entry;
    /// the local one is decisive for the start of the data.
    private func dataOffset(of entry: ZipEntry) throws -> UInt64 {
        let header = try file.read(at: entry.localHeaderOffset, count: ZipFormat.localHeaderSize, context: entry.path)
        var reader = LittleEndianReader([UInt8](header), context: entry.path)
        guard try reader.u32() == ZipFormat.localHeaderSignature else { throw ZipError.truncated(entry.path) }
        try reader.skip(22)
        let nameLength = UInt64(try reader.u16())
        let extraLength = UInt64(try reader.u16())
        return entry.localHeaderOffset + UInt64(ZipFormat.localHeaderSize) + nameLength + extraLength
    }

    // MARK: Central directory

    private static func readCentralDirectory(_ file: RandomAccessFile) throws -> ([ZipEntry], UInt64) {
        let minimum = UInt64(ZipFormat.endOfCentralDirectorySize)
        guard file.size >= minimum else { throw ZipError.notAZipArchive }

        // The end of file marker is at the end of the file, followed by a maximum of 65,535 bytes of
        // comments.
        let tailLength = min(file.size, minimum + UInt64(ZipFormat.maxCommentLength))
        let tailStart = file.size - tailLength
        let tail = [UInt8](try file.read(at: tailStart, count: Int(tailLength), context: "End of archive"))
        var eocdIndex: Int?
        var i = tail.count - ZipFormat.endOfCentralDirectorySize
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4B, tail[i + 2] == 0x05, tail[i + 3] == 0x06 {
                let commentLength = Int(tail[i + 20]) | Int(tail[i + 21]) << 8
                if i + ZipFormat.endOfCentralDirectorySize + commentLength == tail.count {
                    eocdIndex = i
                    break
                }
            }
            i -= 1
        }
        guard let eocdIndex else { throw ZipError.notAZipArchive }
        let eocdOffset = tailStart + UInt64(eocdIndex)

        var eocd = LittleEndianReader(tail, position: eocdIndex + 4, context: "End of archive")
        let diskNumber = try eocd.u16()
        let centralDisk = try eocd.u16()
        let entriesOnDisk = try eocd.u16()
        let totalEntries = try eocd.u16()
        let centralSize = try eocd.u32()
        let centralOffset = try eocd.u32()

        if eocdIndex >= 20 {
            let l = eocdIndex - 20
            if tail[l] == 0x50, tail[l + 1] == 0x4B, tail[l + 2] == 0x06, tail[l + 3] == 0x07 {
                throw ZipError.zip64NotSupported
            }
        }
        if totalEntries == UInt16.max || centralSize == UInt32.max || centralOffset == UInt32.max {
            throw ZipError.zip64NotSupported
        }
        guard diskNumber == 0, centralDisk == 0, entriesOnDisk == totalEntries else {
            throw ZipError.multiVolumeNotSupported
        }
        guard UInt64(centralOffset) + UInt64(centralSize) <= eocdOffset else {
            throw ZipError.truncated("Directory")
        }

        let directory = [UInt8](try file.read(at: UInt64(centralOffset), count: Int(centralSize),
                                              context: "Directory"))
        var reader = LittleEndianReader(directory, context: "Directory")
        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(totalEntries))
        for _ in 0..<Int(totalEntries) {
            guard try reader.u32() == ZipFormat.centralHeaderSignature else {
                throw ZipError.truncated("Directory")
            }
            let madeBy = try reader.u16()
            _ = try reader.u16()                                   // // Required version
            let flags = try reader.u16()
            let method = try reader.u16()
            let dosTime = try reader.u16()
            let dosDate = try reader.u16()
            let crc = try reader.u32()
            let compressed = try reader.u32()
            let uncompressed = try reader.u32()
            let nameLength = Int(try reader.u16())
            let extraLength = Int(try reader.u16())
            let commentLength = Int(try reader.u16())
            _ = try reader.u16()                                   // // data carrier
            _ = try reader.u16()                                   // internal attributes
            let external = try reader.u32()
            let localOffset = try reader.u32()
            let nameBytes = try reader.take(nameLength)
            try reader.skip(extraLength + commentLength)

            if compressed == UInt32.max || uncompressed == UInt32.max || localOffset == UInt32.max {
                throw ZipError.zip64NotSupported
            }
            let rawName = try decodeName(nameBytes, utf8Flag: flags & ZipFormat.flagUTF8 != 0)
            let isUnix = madeBy >> 8 == 3
            let isSymlink = isUnix && (external >> 16) & ZipFormat.unixFileTypeMask == ZipFormat.unixSymbolicLink
            let isDirectory = rawName.hasSuffix("/") || (!isUnix && external & 0x10 != 0 && uncompressed == 0)
            entries.append(ZipEntry(
                path: try ZipFormat.normalizedPath(rawName), isDirectory: isDirectory, method: method, crc32: crc,
                compressedSize: UInt64(compressed), uncompressedSize: UInt64(uncompressed),
                modificationDate: ZipFormat.date(dosTime: dosTime, dosDate: dosDate),
                isEncrypted: flags & ZipFormat.flagEncrypted != 0, isSymbolicLink: isSymlink,
                localHeaderOffset: UInt64(localOffset)))
        }
        return (entries, UInt64(centralOffset))
    }

    /// Names are UTF-8 when bit 11 is set. Without the bit, the standard Codepage 437 is applied; many tools
    /// (including macOS) still write UTF-8 without the bit. Therefore: assume valid UTF-8, otherwise CP437.
    private static func decodeName(_ bytes: ArraySlice<UInt8>, utf8Flag: Bool) throws -> String {
        let data = Data(bytes)
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if utf8Flag { throw ZipError.invalidEntryName(String(decoding: data, as: UTF8.self)) }
        let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
        guard let name = String(data: data, encoding: cp437) else {
            throw ZipError.invalidEntryName(String(decoding: data, as: UTF8.self))
        }
        return name
    }
}

/// Reference to the test sink because `OutputFilter` requires a leaking closure that must not directly modify
/// the local state (CRC, counter).
private final class SinkBox {
    let write: (Data) throws -> Void
    init(_ write: @escaping (Data) throws -> Void) { self.write = write }
}

/// Choice-free reading access to a file with exact lengths.
final class RandomAccessFile {
    let handle: FileHandle
    let size: UInt64

    init(url: URL) throws {
        do {
            handle = try FileHandle(forReadingFrom: url)
            size = try handle.seekToEnd()
        } catch {
            throw ZipError.io("“\(url.lastPathComponent)” can't be read: \(error.localizedDescription)")
        }
    }

    deinit {
        try? handle.close()
    }

    /// Reads exactly `count` bytes from `offset`, otherwise `ZipError.truncated`.
    func read(at offset: UInt64, count: Int, context: String) throws -> Data {
        guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw ZipError.truncated(context) }
        if count == 0 { return Data() }
        var result = Data(capacity: count)
        do {
            try handle.seek(toOffset: offset)
            while result.count < count {
                guard let chunk = try handle.read(upToCount: count - result.count), !chunk.isEmpty else { break }
                result.append(chunk)
            }
        } catch {
            throw ZipError.io(error.localizedDescription)
        }
        guard result.count == count else { throw ZipError.truncated(context) }
        return result
    }
}
