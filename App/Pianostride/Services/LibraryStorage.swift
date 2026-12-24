import AppKit
import CryptoKit
import Foundation
import MusicCore
import MusicIO
import Notation
import Persistence
import UniformTypeIdentifiers

/// Files from your own library: Save as MusicXML, load, checksum, export.
///
/// Why MusicXML as a storage format? It is open, loss‑resistant for everything MusicCore knows (voices, arcs,
/// fingerings, key signatures), and can also be opened outside the app. The database only keeps the relative
/// path (`Library/<uuid>.musicxml`), see `StorageLayout`.
enum LibraryStorage {
    enum Failure: LocalizedError {
        case noStorage
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .noStorage: return "The library's storage location is not available. The piece can't be saved right now."
            case .writeFailed(let d): return "The sheet music could not be saved (\(d))."
            }
        }
    }

    nonisolated static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Write a score as `<id>.musicxml` in the library folder.
    nonisolated static func write(_ score: Score, id: String, layout: StorageLayout) throws -> (path: String, hash: String) {
        let path = "\(id).musicxml"
        let data = MusicXMLWriter.write(score)
        do {
            try FileManager.default.createDirectory(at: layout.libraryDirectory, withIntermediateDirectories: true)
            let url = try layout.libraryFileURL(forRelativePath: path)
            try data.write(to: url, options: .atomic)
        } catch {
            throw Failure.writeFailed(error.localizedDescription)
        }
        return (path, sha256(data))
    }

    nonisolated static func load(relativePath: String, layout: StorageLayout) throws -> Score {
        let url = try layout.libraryFileURL(forRelativePath: relativePath)
        return try MusicFileImporter.importScore(from: url)
    }

    nonisolated static func remove(relativePath: String, layout: StorageLayout) {
        guard let url = try? layout.libraryFileURL(forRelativePath: relativePath) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Assessment

    /// Rough difficulty 1–10 based on hands, chords, shortest note value, density, and signs. Consciously
    /// simple and understandable; the included pieces have hand-selected values.
    nonisolated static func estimatedDifficulty(_ score: Score) -> Int {
        let timeline = Timeline(score: score)
        guard !timeline.notes.isEmpty else { return 1 }
        var d = 1
        let hands = Set(timeline.notes.map(\.hand))
        if hands.count > 1 { d += 2 }
        let maxChord = timeline.steps.map(\.notes.count).max() ?? 1
        if maxChord >= 3 { d += 1 }
        if maxChord >= 5 { d += 1 }
        let shortest = timeline.notes.map(\.duration).min() ?? Fraction(1, 4)
        if shortest < Fraction(1, 4) { d += 1 }
        if shortest < Fraction(1, 8) { d += 1 }
        let perMeasure = Double(timeline.steps.count) / Double(max(1, score.measures.count))
        if perMeasure > 6 { d += 1 }
        if abs(score.initialKey.fifths) >= 3 { d += 1 }
        let midis = timeline.notes.map(\.midi)
        if let lo = midis.min(), let hi = midis.max(), hi - lo > 24 { d += 1 }
        return min(10, max(1, d))
    }

    // MARK: Export

    enum ExportFormat: String, CaseIterable, Identifiable {
        case musicXML, midi, pdf
        var id: String { rawValue }

        var title: String {
            switch self {
            case .musicXML: return "MusicXML"
            case .midi: return "MIDI"
            case .pdf: return "PDF (Sheet Music)"
            }
        }

        var fileExtension: String {
            switch self {
            case .musicXML: return "musicxml"
            case .midi: return "mid"
            case .pdf: return "pdf"
            }
        }

        var contentType: UTType {
            switch self {
            case .musicXML: return UTType(filenameExtension: "musicxml") ?? .xml
            case .midi: return .midi
            case .pdf: return .pdf
            }
        }

        var symbol: String {
            switch self {
            case .musicXML: return "doc.text"
            case .midi: return "pianokeys"
            case .pdf: return "doc.richtext"
            }
        }
    }

    nonisolated static func exportData(_ score: Score, format: ExportFormat) throws -> Data {
        switch format {
        case .musicXML: return MusicXMLWriter.write(score)
        case .midi: return MIDIFileWriter.write(score)
        case .pdf: return try PDFExporter.export(score: score)
        }
    }

    /// Ask for the storage location (NSSavePanel) and write the file. A message is generated.
    @MainActor
    static func export(_ score: Score, format: ExportFormat, suggestedName: String) async -> String? {
        let panel = NSSavePanel()
        panel.title = "Export Sheet Music"
        panel.prompt = "Export"
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        let safe = suggestedName.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        panel.nameFieldStringValue = (safe.isEmpty ? "Sheet Music" : safe) + "." + format.fileExtension
        let response = await withCheckedContinuation { (c: CheckedContinuation<NSApplication.ModalResponse, Never>) in
            panel.begin { c.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return nil }
        do {
            let data = try exportData(score, format: format)
            try data.write(to: url, options: .atomic)
            return "Exported as \(url.lastPathComponent)."
        } catch {
            return "Export failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }
}
