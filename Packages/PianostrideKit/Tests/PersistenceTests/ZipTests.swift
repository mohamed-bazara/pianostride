import Compression
import Foundation
import Testing
@testable import Persistence

/// Builds ZIP archives byte by byte — for cases where `ZipWriter` can't intentionally generate one (deflate,
/// manipulated paths, incorrect sizes, symlinks).
enum RawZip {
    struct Entry {
        var name: String
        var payload: Data
        var method: UInt16 = ZipFormat.methodStored
        var crc: UInt32
        var uncompressedSize: UInt32
        var flags: UInt16 = ZipFormat.flagUTF8
        var externalAttributes: UInt32 = ZipFormat.externalAttributesFile

        static func stored(_ name: String, _ data: Data) -> Entry {
            Entry(name: name, payload: data, crc: CRC32.checksum(data), uncompressedSize: UInt32(data.count))
        }

        static func deflated(_ name: String, _ data: Data) throws -> Entry {
            Entry(name: name, payload: try RawZip.deflate(data), method: ZipFormat.methodDeflated,
                  crc: CRC32.checksum(data), uncompressedSize: UInt32(data.count))
        }
    }

    static func build(_ entries: [Entry]) -> Data {
        var body = Data()
        var central = Data()
        for entry in entries {
            let name = Array(entry.name.utf8)
            let offset = UInt32(body.count)
            body.appendLE(ZipFormat.localHeaderSignature)
            body.appendLE(UInt16(20))
            body.appendLE(entry.flags)
            body.appendLE(entry.method)
            body.appendLE(UInt16(0))
            body.appendLE(UInt16(0x21))
            body.appendLE(entry.crc)
            body.appendLE(UInt32(entry.payload.count))
            body.appendLE(entry.uncompressedSize)
            body.appendLE(UInt16(name.count))
            body.appendLE(UInt16(0))
            body.append(contentsOf: name)
            body.append(entry.payload)

            central.appendLE(ZipFormat.centralHeaderSignature)
            central.appendLE(ZipFormat.versionMadeBy)
            central.appendLE(UInt16(20))
            central.appendLE(entry.flags)
            central.appendLE(entry.method)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(entry.crc)
            central.appendLE(UInt32(entry.payload.count))
            central.appendLE(entry.uncompressedSize)
            central.appendLE(UInt16(name.count))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(entry.externalAttributes)
            central.appendLE(offset)
            central.append(contentsOf: name)
        }
        var end = Data()
        end.appendLE(ZipFormat.endOfCentralDirectorySignature)
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt32(central.count))
        end.appendLE(UInt32(body.count))
        end.appendLE(UInt16(0))
        return body + central + end
    }

    /// Raw deflate (RFC 1951) over the compression framework.
    static func deflate(_ data: Data) throws -> Data {
        final class Collector { var data = Data() }
        let collector = Collector()
        let filter = try OutputFilter(.compress, using: .zlib) { chunk in
            if let chunk { collector.data.append(chunk) }
        }
        try filter.write(data)
        try filter.finalize()
        return collector.data
    }
}

@Suite("ZIP: CRC-32, writing and reading")
struct ZipTests {
    // MARK: CRC-32

    @Test func crc32KnownValues() {
        #expect(CRC32.checksum(Data()) == 0)
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data("The quick brown fox jumps over the lazy dog".utf8)) == 0x414F_A339)
        #expect(CRC32.checksum(Data([0])) == 0xD202_EF8D)
    }

    @Test func crc32IncrementalEqualsOneShot() {
        var generator = SystemRandomNumberGenerator()
        let data = Data((0..<10_007).map { _ in UInt8.random(in: 0...255, using: &generator) })
        let expected = CRC32.checksum(data)
        for split in [0, 1, 7, 8, 9, 63, 4096, 10_006, 10_007] {
            var crc = CRC32()
            crc.update(data.prefix(split))
            crc.update(data.dropFirst(split))
            #expect(crc.value == expected, "Split at \(split)")
        }
        // Counterexample with the simple byte-by-byte formula.
        var simple: UInt32 = 0xFFFF_FFFF
        for byte in data {
            simple ^= UInt32(byte)
            for _ in 0..<8 { simple = (simple & 1) != 0 ? (simple >> 1) ^ 0xEDB8_8320 : simple >> 1 }
        }
        #expect(expected == simple ^ 0xFFFF_FFFF)
    }

    // MARK: Round trip

    @Test func writerReaderRoundTripWithEmptyFilesSubfoldersAndUmlauts() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let archive = dir.appendingPathComponent("test.zip")
            let date = try TestSupport.date(2026, 10, 22, 18, 31, 14)
            var generator = SystemRandomNumberGenerator()
            let big = Data((0..<(2_500_000)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            let bigURL = dir.appendingPathComponent("gross.bin")
            try big.write(to: bigURL)

            let files: [String: Data] = [
                "manifest.json": Data("{\"a\":1}".utf8),
                "empty.txt": Data(),
                "Übungen/Für Elise – Beginning.musicxml": Data("<score-partwise/>".utf8),
                "Übungen/Deeper/even deeper/ß.txt": Data("Straße".utf8),
                "Recordings/big.bin": big,
            ]
            let writer = try ZipWriter(creatingFileAt: archive)
            for (path, data) in files.sorted(by: { $0.key < $1.key }) where path != "Recordings/big.bin" {
                try writer.addFile(at: path, data: data, modificationDate: date)
            }
            try writer.addFile(at: "Recordings/big.bin", contentsOf: bigURL)
            try writer.addDirectory(at: "Empty Folder/", modificationDate: date)
            // NFD encoding (as provided by the macOS file system) is converted to NFC.
            try writer.addFile(at: "Mu\u{0308}ller.txt", data: Data("x".utf8), modificationDate: date)
            #expect(writer.count == 7)
            try writer.finish()
            #expect(throws: ZipError.alreadyFinished) { try writer.finish() }

            let reader = try ZipReader(url: archive)
            #expect(reader.entries.count == 7)
            #expect(Set(reader.entries.filter { !$0.isDirectory }.map(\.path))
                    == Set(files.keys).union(["Müller.txt"]))
            #expect(reader.entries.allSatisfy { $0.method == ZipFormat.methodStored && !$0.isEncrypted })
            for (path, data) in files {
                let entry = try #require(reader.entry(at: path), "\(path) is missing")
                #expect(entry.uncompressedSize == UInt64(data.count))
                #expect(entry.crc32 == CRC32.checksum(data))
                if data.count < 1 << 20 { #expect(try reader.contents(of: entry) == data) }
            }
            #expect(reader.entry(at: "Empty Folder")?.isDirectory == true)
            // Also look up in NFD spelling.
            #expect(reader.entry(at: "U\u{0308}bungen/Fu\u{0308}r Elise – Beginning.musicxml") != nil)
            let stamp = try #require(reader.entry(at: "empty.txt")?.modificationDate)
            #expect(abs(stamp.timeIntervalSince(date)) <= 2)
            #expect(reader.totalUncompressedSize == UInt64(files.values.reduce(0) { $0 + $1.count } + 1))
            #expect(throws: ZipError.entryTooLarge("Recordings/big.bin")) {
                _ = try reader.contents(of: try #require(reader.entry(at: "Recordings/big.bin")), maximumSize: 1000)
            }

            let out = dir.appendingPathComponent("unpacked", isDirectory: true)
            let extracted = try reader.extractAll(into: out)
            #expect(extracted == 6)
            var expectedTree = files
            expectedTree["Müller.txt"] = Data("x".utf8)
            #expect(try TestSupport.fileTree(out) == expectedTree)
            #expect(try TestSupport.directoryTree(out).contains("Empty Folder"))
            #expect(try TestSupport.directoryTree(out).contains("Übungen/Deeper/even deeper"))
        }
    }

    @Test func emptyArchiveRoundTrip() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let archive = dir.appendingPathComponent("empty.zip")
            let writer = try ZipWriter(creatingFileAt: archive)
            try writer.finish()
            let size = try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int
            #expect(size == ZipFormat.endOfCentralDirectorySize)
            let reader = try ZipReader(url: archive)
            #expect(reader.entries.isEmpty)
            #expect(try reader.extractAll(into: dir.appendingPathComponent("x")) == 0)
        }
    }

    @Test func directoryTreeSkipsSymlinksAndFinderFiles() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let fm = FileManager.default
            let source = dir.appendingPathComponent("Library", isDirectory: true)
            try fm.createDirectory(at: source.appendingPathComponent("Bach/Empty", isDirectory: true),
                                   withIntermediateDirectories: true)
            try Data("menuett".utf8).write(to: source.appendingPathComponent("Bach/Minuet.musicxml"))
            try Data().write(to: source.appendingPathComponent("Bach/empty.mxl"))
            try Data("finder".utf8).write(to: source.appendingPathComponent(".DS_Store"))
            try Data("secret".utf8).write(to: dir.appendingPathComponent("secret.txt"))
            try fm.createSymbolicLink(at: source.appendingPathComponent("link.txt"),
                                      withDestinationURL: dir.appendingPathComponent("secret.txt"))

            let archive = dir.appendingPathComponent("tree.zip")
            let writer = try ZipWriter(creatingFileAt: archive)
            let stats = try writer.addDirectoryTree(source, as: "Library")
            try writer.finish()
            #expect(stats.files == 2 && stats.directories == 3 && stats.bytes == 7)

            let reader = try ZipReader(url: archive)
            #expect(reader.entries.map(\.path) == ["Library", "Library/Bach", "Library/Bach/Empty",
                                                   "Library/Bach/Minuet.musicxml", "Library/Bach/empty.mxl"])
        }
    }

    @Test func writerRejectsUnsafeAndDuplicatePaths() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let writer = try ZipWriter(creatingFileAt: dir.appendingPathComponent("x.zip"))
            for bad in ["../x", "/abs", "a/../b", "a\\b", "", "a//b", "./a"] {
                #expect(throws: ZipError.unsafeEntryPath(bad)) { try writer.addFile(at: bad, data: Data()) }
            }
            try writer.addFile(at: "Ä.txt", data: Data())
            #expect(throws: ZipError.duplicateEntry("Ä.txt")) { try writer.addFile(at: "A\u{0308}.txt", data: Data()) }
            try writer.addDirectory(at: "Folder")
            #expect(throws: ZipError.duplicateEntry("Folder")) { try writer.addDirectory(at: "Folder/") }
            #expect(throws: ZipError.self) {
                try writer.addFile(at: "missing", contentsOf: dir.appendingPathComponent("gibt-es-nicht"))
            }
            try writer.finish()
            #expect(try ZipReader(url: dir.appendingPathComponent("x.zip")).entries.count == 2)
        }
    }

    // MARK: Damaged and foreign archives

    @Test func readerRejectsNonZipAndTruncatedFiles() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let garbage = dir.appendingPathComponent("garbage.zip")
            try Data(repeating: 0x41, count: 5000).write(to: garbage)
            #expect(throws: ZipError.notAZipArchive) { _ = try ZipReader(url: garbage) }
            let tiny = dir.appendingPathComponent("tiny.zip")
            try Data([0x50, 0x4B]).write(to: tiny)
            #expect(throws: ZipError.notAZipArchive) { _ = try ZipReader(url: tiny) }
            #expect(throws: ZipError.self) { _ = try ZipReader(url: dir.appendingPathComponent("missing.zip")) }

            // Valid archive, cut off at the end → the end record is missing.
            let good = RawZip.build([.stored("a.txt", Data("Hello World".utf8))])
            let cut = dir.appendingPathComponent("cut.zip")
            try good.prefix(good.count - 5).write(to: cut)
            #expect(throws: ZipError.notAZipArchive) { _ = try ZipReader(url: cut) }

            // Table of contents shows behind the end of the file.
            var broken = good
            let offsetPosition = broken.count - 6
            broken.replaceSubrange(offsetPosition..<offsetPosition + 4, with: [0xFF, 0xFF, 0x00, 0x00])
            let brokenURL = dir.appendingPathComponent("broken.zip")
            try broken.write(to: brokenURL)
            #expect(throws: ZipError.truncated("Directory")) { _ = try ZipReader(url: brokenURL) }
        }
    }

    @Test func readerDetectsCorruptedContent() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let archive = dir.appendingPathComponent("a.zip")
            let writer = try ZipWriter(creatingFileAt: archive)
            try writer.addFile(at: "data.txt", data: Data("Pianostride practices every day".utf8))
            try writer.finish()
            var bytes = try Data(contentsOf: archive)
            // Flip the first data byte after the local header (30 bytes + name).
            let position = ZipFormat.localHeaderSize + "data.txt".utf8.count
            bytes[position] ^= 0xFF
            try bytes.write(to: archive)
            let reader = try ZipReader(url: archive)
            let entry = try #require(reader.entry(at: "data.txt"))
            #expect(throws: ZipError.checksumMismatch("data.txt")) { _ = try reader.contents(of: entry) }
            let target = dir.appendingPathComponent("out/data.txt")
            #expect(throws: ZipError.checksumMismatch("data.txt")) { try reader.extract(entry, to: target) }
            #expect(!FileManager.default.fileExists(atPath: target.path), "half-written file must be removed")
        }
    }

    @Test func readerRejectsPathTraversalSymlinksAndUnknownMethods() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            func open(_ entries: [RawZip.Entry]) throws -> ZipReader {
                let url = dir.appendingPathComponent(UUID().uuidString + ".zip")
                try RawZip.build(entries).write(to: url)
                return try ZipReader(url: url)
            }
            #expect(throws: ZipError.unsafeEntryPath("../../evil.sh")) {
                _ = try open([.stored("ok.txt", Data()), .stored("../../evil.sh", Data("x".utf8))])
            }
            #expect(throws: ZipError.unsafeEntryPath("/etc/passwd")) { _ = try open([.stored("/etc/passwd", Data())]) }
            #expect(throws: ZipError.unsafeEntryPath("a\\..\\b")) { _ = try open([.stored("a\\..\\b", Data())]) }
            #expect(throws: ZipError.duplicateEntry("duplicate.txt")) {
                _ = try open([.stored("duplicate.txt", Data()), .stored("duplicate.txt", Data())])
            }

            var link = RawZip.Entry.stored("link", Data("/etc/passwd".utf8))
            link.externalAttributes = UInt32(0o120777) << 16
            let linkReader = try open([link])
            let linkEntry = try #require(linkReader.entries.first)
            #expect(linkEntry.isSymbolicLink)
            #expect(throws: ZipError.unsupportedEntryType("link")) {
                try linkReader.extract(linkEntry, to: dir.appendingPathComponent("link"))
            }

            var bzip = RawZip.Entry.stored("b.txt", Data("x".utf8))
            bzip.method = 12
            let bzipReader = try open([bzip])
            #expect(throws: ZipError.unsupportedMethod(entry: "b.txt", method: 12)) {
                _ = try bzipReader.contents(of: try #require(bzipReader.entries.first))
            }

            var encrypted = RawZip.Entry.stored("secret.txt", Data("x".utf8))
            encrypted.flags |= ZipFormat.flagEncrypted
            let encryptedReader = try open([encrypted])
            #expect(throws: ZipError.encrypted("secret.txt")) {
                _ = try encryptedReader.contents(of: try #require(encryptedReader.entries.first))
            }
        }
    }

    // MARK: Deflate

    @Test func readerInflatesDeflateEntries() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let text = Data(String(repeating: "Alle meine Entchen schwimmen auf dem See. ", count: 5000).utf8)
            var generator = SystemRandomNumberGenerator()
            let random = Data((0..<300_000).map { _ in UInt8.random(in: 0...255, using: &generator) })
            let url = dir.appendingPathComponent("deflate.zip")
            try RawZip.build([
                try .deflated("Library/text.txt", text),
                try .deflated("Recordings/random.bin", random),
                try .deflated("empty.txt", Data()),
                .stored("raw.txt", Data("raw".utf8)),
            ]).write(to: url)
            let reader = try ZipReader(url: url)
            let textEntry = try #require(reader.entry(at: "Library/text.txt"))
            #expect(textEntry.method == ZipFormat.methodDeflated && textEntry.compressedSize < 5_000)
            #expect(try reader.contents(of: textEntry) == text)
            let out = dir.appendingPathComponent("out", isDirectory: true)
            #expect(try reader.extractAll(into: out) == 4)
            #expect(try TestSupport.fileTree(out) == [
                "Library/text.txt": text, "Recordings/random.bin": random, "empty.txt": Data(), "raw.txt": Data("raw".utf8),
            ])
        }
    }

    @Test func readerStopsDeflateBombsAndSizeLies() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let payload = Data(repeating: 0, count: 1_000_000)
            // Announces 1,000 bytes, but delivers 1 MB when unpacking.
            var bomb = try RawZip.Entry.deflated("bomb.bin", payload)
            bomb.uncompressedSize = 1000
            var shortStored = RawZip.Entry.stored("short.txt", Data("abc".utf8))
            shortStored.uncompressedSize = 10
            let url = dir.appendingPathComponent("bomb.zip")
            try RawZip.build([bomb, shortStored]).write(to: url)
            let reader = try ZipReader(url: url)
            #expect(throws: ZipError.sizeMismatch("bomb.bin")) {
                _ = try reader.contents(of: try #require(reader.entry(at: "bomb.bin")))
            }
            let target = dir.appendingPathComponent("bomb.bin")
            #expect(throws: ZipError.sizeMismatch("bomb.bin")) {
                try reader.extract(try #require(reader.entry(at: "bomb.bin")), to: target)
            }
            #expect(!FileManager.default.fileExists(atPath: target.path))
            #expect(throws: ZipError.sizeMismatch("short.txt")) {
                _ = try reader.contents(of: try #require(reader.entry(at: "short.txt")))
            }

            var garbage = RawZip.Entry.stored("broken.bin", Data(repeating: 0xFF, count: 64))
            garbage.method = ZipFormat.methodDeflated
            let garbageURL = dir.appendingPathComponent("garbage.zip")
            try RawZip.build([garbage]).write(to: garbageURL)
            let garbageReader = try ZipReader(url: garbageURL)
            #expect(throws: ZipError.self) {
                _ = try garbageReader.contents(of: try #require(garbageReader.entries.first))
            }
        }
    }

    // MARK: Interaction with system tools

    /// `unzip -t` checks the archive from `ZipWriter`; `ditto` creates a Deflate archive like Finder's
    /// ("Compress"), which `ZipReader` must read. If the tools are missing, only the user's own part is
    /// checked.
    @Test func interoperatesWithSystemTools() async throws {
        try await TestSupport.withTemporaryDirectory { dir in
            let source = dir.appendingPathComponent("Source", isDirectory: true)
            try FileManager.default.createDirectory(at: source.appendingPathComponent("Übungen/empty"),
                                                    withIntermediateDirectories: true)
            let content = Data(String(repeating: "C D E F G G A A A A G ", count: 2000).utf8)
            try content.write(to: source.appendingPathComponent("Übungen/Entchen.txt"))
            try Data().write(to: source.appendingPathComponent("empty.txt"))

            let ours = dir.appendingPathComponent("ours.zip")
            let writer = try ZipWriter(creatingFileAt: ours)
            try writer.addDirectoryTree(source, as: "Source")
            try writer.finish()

            let unzip = URL(fileURLWithPath: "/usr/bin/unzip")
            if FileManager.default.isExecutableFile(atPath: unzip.path) {
                #expect(try run(unzip, ["-tqq", ours.path]) == 0, "unzip -t reports errors")
            }

            let ditto = URL(fileURLWithPath: "/usr/bin/ditto")
            guard FileManager.default.isExecutableFile(atPath: ditto.path) else { return }
            let theirs = dir.appendingPathComponent("theirs.zip")
            #expect(try run(ditto, ["-c", "-k", "--norsrc", "--keepParent", source.path, theirs.path]) == 0)
            let reader = try ZipReader(url: theirs)
            #expect(reader.entries.contains { $0.method == ZipFormat.methodDeflated })
            let out = dir.appendingPathComponent("from-ditto", isDirectory: true)
            try reader.extractAll(into: out)
            #expect(try TestSupport.fileTree(out.appendingPathComponent("Source")) == [
                "Übungen/Entchen.txt": content, "empty.txt": Data(),
            ])
        }
    }

    private func run(_ tool: URL, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    // MARK: Timestamps

    @Test func dosDateTimeRoundTripAndClamping() throws {
        let cal = TestSupport.calendar
        let date = try TestSupport.date(2026, 3, 29, 3, 15, 41)
        let dos = ZipFormat.dosDateTime(date, calendar: cal)
        let back = try #require(ZipFormat.date(dosTime: dos.time, dosDate: dos.date, calendar: cal))
        #expect(date.timeIntervalSince(back) >= 0 && date.timeIntervalSince(back) <= 2)
        let early = ZipFormat.dosDateTime(Date(timeIntervalSince1970: 0), calendar: cal)
        #expect(ZipFormat.date(dosTime: early.time, dosDate: early.date, calendar: cal).map { cal.component(.year, from: $0) } == 1980)
        #expect(ZipFormat.date(dosTime: 0, dosDate: 0, calendar: cal) == nil)
    }
}
