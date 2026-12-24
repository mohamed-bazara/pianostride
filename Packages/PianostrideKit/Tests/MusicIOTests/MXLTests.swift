import Testing
import Foundation
@testable import MusicCore
@testable import MusicIO

@Suite("MXL (ZIP)")
struct MXLTests {
    @Test func crc32KnownValue() {
        #expect(MXLArchive.crc32(Array("123456789".utf8)) == 0xCBF4_3926)
        #expect(MXLArchive.crc32([]) == 0)
    }

    @Test func readsArchiveFromSystemZipWithDeflate() throws {
        // Generated with /usr/bin/zip (deflate, subdirectories, two rootfiles in container.xml).
        let archive = try MXLArchive(data: Fixture.data("two-parts-zip.mxl"))
        #expect(archive.paths.contains("music/piece.xml"))
        #expect(archive.entries.first { $0.path == "music/piece.xml" }?.method == 8)
        #expect(try archive.rootfilePath() == "music/piece.xml")
        let fromZip = try MXLArchive.readScore(data: Fixture.data("two-parts-zip.mxl"))
        let plain = try MusicXMLReader.read(data: Fixture.data("two-parts.musicxml"))
        #expect(fromZip == plain)
    }

    @Test func writerProducesReadableStoredArchive() throws {
        let score = try MusicXMLReader.read(data: Fixture.data("piano-two-staves.musicxml"))
        let mxl = MXLArchive.write(score)
        #expect(mxl.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        let archive = try MXLArchive(data: mxl)
        #expect(archive.paths == ["mimetype", "META-INF/container.xml", "score.musicxml"])
        #expect(archive.entries.allSatisfy { $0.method == 0 })
        #expect(String(decoding: try archive.contents(of: "mimetype"), as: UTF8.self) == MXLArchive.mimeType)
        let back = try MXLArchive.readScore(data: mxl)
        #expect(back == score)
        // Deterministic: same score → same bytes.
        #expect(MXLArchive.write(score) == mxl)
    }

    @Test func deflatedRoundTripAndFallbackWithoutContainer() throws {
        let xml = try Fixture.data("pickup-triplet.musicxml")
        let zip = MXLArchive.zip([("sheets/song.musicxml", xml)], deflate: true)
        let archive = try MXLArchive(data: zip)
        #expect(archive.entries.first?.method == 8)
        #expect(try archive.rootfilePath() == "sheets/song.musicxml")
        #expect(try archive.musicXMLData() == xml)
    }

    @Test func corruptArchivesThrow() throws {
        #expect(throws: MusicIOError.self) { try MXLArchive(data: Data("not a zip".utf8)) }
        #expect(throws: MusicIOError.self) { try MXLArchive(data: Data()) }
        // Tamper with checksum: change one byte in the content.
        var bytes = [UInt8](MXLArchive.zip([("a.xml", Data("<score-partwise/>".utf8))]))
        bytes[30 + 5 + 3] ^= 0xFF
        let damaged = try MXLArchive(data: Data(bytes))
        #expect(throws: MusicIOError.self) { try damaged.contents(of: "a.xml") }
        // Truncated archive.
        let full = MXLArchive.write(ScoreBuilder.build(title: "x", notes: []))
        #expect(throws: MusicIOError.self) { try MXLArchive(data: full.prefix(full.count / 2)) }
        // Archive without score.
        let empty = try MXLArchive(data: MXLArchive.zip([("readme.txt", Data("hello".utf8))]))
        #expect(throws: MusicIOError.self) { try empty.rootfilePath() }
        #expect(throws: MusicIOError.self) { try empty.contents(of: "missing.xml") }
    }
}
