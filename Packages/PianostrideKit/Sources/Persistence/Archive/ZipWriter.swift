import Foundation

/// Minimal ZIP writer: only "stored" (uncompressed) procedures with CRC-32.
///
/// Why no compression? Most of a backup is recordings (AAC/ALAC — already compressed) and the SQLite file;
/// Deflate would gain little but costs time and code. Why ZIP at all instead of a custom format or a folder?
/// A single file can be mailed, put into iCloud and, if necessary, opened with Finder/`unzip` — users can
/// reach their recordings even without the app.
///
/// The data is streamed (in 1-MB blocks), so large recordings never end up fully in memory. Because the CRC
/// is determined only after the data, the local head is written with zeros and then corrected via `seek`—this
/// avoids the bit-3 "Data Descriptor" process, which some unpackers don't master when using "stored" mode.
///
/// Not thread-safe; an archive is written by one caller in one go. After an error the archive is unusable and
/// must be discarded.
public final class ZipWriter {
    public let url: URL
    private let handle: FileHandle
    private var offset: UInt64 = 0
    private var centralDirectory = Data()
    private var entryCount = 0
    /// Names already assigned (NFC, without a trailing "/") against duplicate entries.
    private var usedPaths = Set<String>()
    private var finished = false
    private let calendar: Calendar

    static let chunkSize = 1 << 20

    /// Create the archive file (an existing file will be overwritten).
    public init(creatingFileAt url: URL, calendar: Calendar = .current) throws {
        self.url = url
        self.calendar = calendar
        let fm = FileManager.default
        guard fm.createFile(atPath: url.path, contents: nil) else {
            throw ZipError.io("Archive “\(url.lastPathComponent)” can't be created")
        }
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw ZipError.io(error.localizedDescription)
        }
    }

    deinit {
        try? handle.close()
    }

    /// Number of entries written so far.
    public var count: Int { entryCount }

    // MARK: Entries

    /// Adds data from storage as a file.
    public func addFile(at path: String, data: Data, modificationDate: Date = Date()) throws {
        guard UInt64(data.count) <= ZipFormat.max32 else { throw ZipError.entryTooLarge(path) }
        var pending = try beginEntry(path: path, isDirectory: false, modificationDate: modificationDate)
        try write(data, to: &pending)
        try endEntry(pending)
    }

    /// Adds a file from the disk (streamed). If no date is specified, the file's modification date is used.
    public func addFile(at path: String, contentsOf source: URL, modificationDate: Date? = nil) throws {
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        if let size = values?.fileSize, UInt64(size) > ZipFormat.max32 { throw ZipError.entryTooLarge(path) }
        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: source)
        } catch {
            throw ZipError.io("“\(source.lastPathComponent)” can't be read: \(error.localizedDescription)")
        }
        defer { try? input.close() }
        var pending = try beginEntry(path: path, isDirectory: false,
                                     modificationDate: modificationDate ?? values?.contentModificationDate ?? Date())
        while true {
            let chunk: Data
            do {
                chunk = try input.read(upToCount: Self.chunkSize) ?? Data()
            } catch {
                throw ZipError.io("“\(source.lastPathComponent)” can't be read: \(error.localizedDescription)")
            }
            if chunk.isEmpty { break }
            try write(chunk, to: &pending)
        }
        try endEntry(pending)
    }

    /// Add a (possibly empty) folder. Necessary for empty folders to survive the round trip; folders with
    /// content also appear when unpacking.
    public func addDirectory(at path: String, modificationDate: Date = Date()) throws {
        let pending = try beginEntry(path: path, isDirectory: true, modificationDate: modificationDate)
        try endEntry(pending)
    }

    /// Statistics of `addDirectoryTree`.
    public struct TreeStatistics: Hashable, Sendable {
        public var files = 0
        public var directories = 0
        public var bytes: UInt64 = 0
    }

    /// Recursively adds a folder under the archive path `prefix` (including the folder itself and empty
    /// subfolders), entries alphabetically.
    ///
    /// Symbolic links and special files are skipped: A link to a file outside the data folder would have lost
    /// nothing in a backup, and links are never created when restoring anyway. `.DS_Store` (Finder view data)
    /// is also excluded.
    @discardableResult
    public func addDirectoryTree(_ directory: URL, as prefix: String) throws -> TreeStatistics {
        var stats = TreeStatistics()
        try addTree(directory, prefix: try ZipFormat.normalizedPath(prefix), stats: &stats)
        return stats
    }

    private func addTree(_ directory: URL, prefix: String, stats: inout TreeStatistics) throws {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                      .contentModificationDateKey, .fileSizeKey]
        let dirDate = (try? directory.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        try addDirectory(at: prefix, modificationDate: dirDate ?? Date())
        stats.directories += 1
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        } catch {
            throw ZipError.io("Folder “\(directory.lastPathComponent)” can't be read: \(error.localizedDescription)")
        }
        let sorted = children
            .map { ($0, $0.lastPathComponent.precomposedStringWithCanonicalMapping) }
            .sorted { $0.1 < $1.1 }
        for (child, name) in sorted where name != ".DS_Store" {
            let values = try? child.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { continue }
            let childPath = prefix + "/" + name
            if values?.isDirectory == true {
                try addTree(child, prefix: childPath, stats: &stats)
            } else if values?.isRegularFile == true {
                try addFile(at: childPath, contentsOf: child, modificationDate: values?.contentModificationDate)
                stats.files += 1
                stats.bytes += UInt64(values?.fileSize ?? 0)
            }
        }
    }

    // MARK: Finish

    /// Write the central directory and close the file.
    public func finish() throws {
        guard !finished else { throw ZipError.alreadyFinished }
        finished = true
        let centralOffset = offset
        guard centralOffset <= ZipFormat.max32,
              UInt64(centralDirectory.count) <= ZipFormat.max32,
              entryCount <= ZipFormat.maxEntries else { throw ZipError.archiveTooLarge }
        var end = Data()
        end.appendLE(ZipFormat.endOfCentralDirectorySignature)
        end.appendLE(UInt16(0))                          // // Number of this data carrier
        end.appendLE(UInt16(0))                          // // Data carriers with the central directory
        end.appendLE(UInt16(entryCount))                 // // Entries on this storage medium
        end.appendLE(UInt16(entryCount))                 // // Total entries
        end.appendLE(UInt32(centralDirectory.count))
        end.appendLE(UInt32(centralOffset))
        end.appendLE(UInt16(0))                          // // Comment length
        try rawWrite(centralDirectory)
        try rawWrite(end)
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            throw ZipError.io(error.localizedDescription)
        }
    }

    // MARK: Internals

    private struct PendingEntry {
        var path: String
        var nameBytes: [UInt8]
        var isDirectory: Bool
        var headerOffset: UInt64
        var dos: (time: UInt16, date: UInt16)
        var crc = CRC32()
        var size: UInt64 = 0
    }

    private func beginEntry(path rawPath: String, isDirectory: Bool, modificationDate: Date) throws -> PendingEntry {
        guard !finished else { throw ZipError.alreadyFinished }
        let path = try ZipFormat.normalizedPath(rawPath)
        guard !usedPaths.contains(path) else { throw ZipError.duplicateEntry(path) }
        guard entryCount < ZipFormat.maxEntries, offset <= ZipFormat.max32 else { throw ZipError.archiveTooLarge }
        usedPaths.insert(path)
        let nameBytes = Array((isDirectory ? path + "/" : path).utf8)
        let dos = ZipFormat.dosDateTime(modificationDate, calendar: calendar)

        var header = Data(capacity: ZipFormat.localHeaderSize + nameBytes.count)
        header.appendLE(ZipFormat.localHeaderSignature)
        header.appendLE(isDirectory ? ZipFormat.versionNeededDirectory : ZipFormat.versionNeededFile)
        header.appendLE(ZipFormat.flagUTF8)
        header.appendLE(ZipFormat.methodStored)
        header.appendLE(dos.time)
        header.appendLE(dos.date)
        header.appendLE(UInt32(0))                       // // CRC-32 (will be added)
        header.appendLE(UInt32(0))                       // // Compressed size (ditto)
        header.appendLE(UInt32(0))                       // // Original size (same)
        header.appendLE(UInt16(nameBytes.count))
        header.appendLE(UInt16(0))                       // // Length of additional field
        header.append(contentsOf: nameBytes)
        let headerOffset = offset
        try rawWrite(header)
        return PendingEntry(path: path, nameBytes: nameBytes, isDirectory: isDirectory,
                            headerOffset: headerOffset, dos: dos)
    }

    private func write(_ data: Data, to pending: inout PendingEntry) throws {
        guard !data.isEmpty else { return }
        pending.size += UInt64(data.count)
        guard pending.size <= ZipFormat.max32 else { throw ZipError.entryTooLarge(pending.path) }
        pending.crc.update(data)
        try rawWrite(data)
    }

    private func endEntry(_ pending: PendingEntry) throws {
        let crc = pending.crc.value
        let size = UInt32(pending.size)
        if pending.size > 0 {
            // Add CRC and sizes to the local header (offset 14 from the start of the header).
            var patch = Data()
            patch.appendLE(crc)
            patch.appendLE(size)
            patch.appendLE(size)
            do {
                try handle.seek(toOffset: pending.headerOffset + 14)
                try handle.write(contentsOf: patch)
                try handle.seekToEnd()
            } catch {
                throw ZipError.io(error.localizedDescription)
            }
        }

        var central = Data(capacity: ZipFormat.centralHeaderSize + pending.nameBytes.count)
        central.appendLE(ZipFormat.centralHeaderSignature)
        central.appendLE(ZipFormat.versionMadeBy)
        central.appendLE(pending.isDirectory ? ZipFormat.versionNeededDirectory : ZipFormat.versionNeededFile)
        central.appendLE(ZipFormat.flagUTF8)
        central.appendLE(ZipFormat.methodStored)
        central.appendLE(pending.dos.time)
        central.appendLE(pending.dos.date)
        central.appendLE(crc)
        central.appendLE(size)
        central.appendLE(size)
        central.appendLE(UInt16(pending.nameBytes.count))
        central.appendLE(UInt16(0))                      // Extra field
        central.appendLE(UInt16(0))                      // Comment
        central.appendLE(UInt16(0))                      // // data carrier
        central.appendLE(UInt16(0))                      // internal attributes
        central.appendLE(pending.isDirectory ? ZipFormat.externalAttributesDirectory : ZipFormat.externalAttributesFile)
        central.appendLE(UInt32(pending.headerOffset))
        central.append(contentsOf: pending.nameBytes)
        centralDirectory.append(central)
        entryCount += 1
    }

    private func rawWrite(_ data: Data) throws {
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw ZipError.io(error.localizedDescription)
        }
        offset += UInt64(data.count)
    }
}
