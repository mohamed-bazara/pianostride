import Testing
import Foundation
@testable import MusicCore
@testable import MusicIO

@Suite("File import")
struct ImporterTests {
    /// Own temporary directory per test.
    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pianostride-io-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func importsAllFormatsByExtension() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reference = try MusicXMLReader.read(data: Fixture.data("piano-two-staves.musicxml"))

        let files: [(String, Data)] = [
            ("a.musicxml", MusicXMLWriter.write(reference)),
            ("b.xml", MusicXMLWriter.write(reference)),
            ("c.mxl", MXLArchive.write(reference)),
            ("d.mid", MIDIFileWriter.write(reference)),
            ("e.tnt", Data(TNT.format(reference).utf8)),
        ]
        for (name, data) in files {
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            let s = try MusicFileImporter.importScore(from: url)
            let strip = { (x: Score) in sounding(x).map { Sounding(midi: $0.midi, onset: $0.onset, duration: $0.duration, hand: $0.hand) } }
            #expect(strip(s) == strip(reference), "\(name)")
            checkInvariants(s)
        }
        // MIDI: title from the conductor track.
        #expect(try MusicFileImporter.importScore(from: dir.appendingPathComponent("d.mid")).title == "Two Staves")
    }

    @Test func sniffsContentWhenExtensionIsWrongOrMissing() throws {
        let score = try TNT.parse("title: Test\nRH: C4w |")
        #expect(MusicFileImporter.detectFormat(data: MXLArchive.write(score), fileExtension: "xml") == .mxl)
        #expect(MusicFileImporter.detectFormat(data: MIDIFileWriter.write(score), fileExtension: "") == .midi)
        #expect(MusicFileImporter.detectFormat(data: MusicXMLWriter.write(score), fileExtension: "dat") == .musicXML)
        #expect(MusicFileImporter.detectFormat(data: Data("RH: C4w".utf8), fileExtension: "tnt") == .tnt)
        #expect(MusicFileImporter.detectFormat(data: Data("hello".utf8), fileExtension: "pdf") == nil)
        let s = try MusicFileImporter.importScore(data: MIDIFileWriter.write(score), fileExtension: "bin", fallbackTitle: "File")
        #expect(s.title == "Test")
    }

    @Test func fallbackTitleAndErrors() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("My Song.tnt")
        try Data("RH: C4w |".utf8).write(to: url)
        #expect(try MusicFileImporter.importScore(from: url).title == "My Song")

        #expect(throws: MusicIOError.self) { try MusicFileImporter.importScore(from: dir.appendingPathComponent("missing.mid")) }
        let pdf = dir.appendingPathComponent("sheet.pdf")
        try Data("%PDF-1.7".utf8).write(to: pdf)
        do {
            _ = try MusicFileImporter.importScore(from: pdf)
            Issue.record("PDF should not be importable")
        } catch let e as MusicIOError {
            #expect(e == .unsupportedFormat(".pdf"))
            #expect(e.localizedDescription.contains("not supported"))
        }
        // TNT errors are forwarded unchanged (with row/column).
        let bad = dir.appendingPathComponent("broken.tnt")
        try Data("RH: C4q D4q |".utf8).write(to: bad)
        #expect(throws: TNTError.self) { try MusicFileImporter.importScore(from: bad) }
    }
}
