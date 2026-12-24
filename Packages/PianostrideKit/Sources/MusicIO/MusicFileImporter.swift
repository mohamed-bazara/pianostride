import Foundation
import MusicCore

/// Common entry for importing sheet music from files.
///
/// It first recognizes the format by the file extension (.musicxml/.xml, .mxl, .mid/.midi, .tnt) and falls
/// back to the content if the extension is unknown or incorrect (“PK” = ZIP/.mxl, “MThd” = MIDI, “<” = XML).
/// Rejected: only the content – text formats (TNT) do not have a signature, and the extension is usually
/// reliable for files from the Finder.
public enum MusicFileImporter {
    public enum Format: String, CaseIterable, Sendable {
        case musicXML, mxl, midi, tnt
    }

    /// Supported file extensions (for opening dialogs).
    public static let supportedExtensions = ["musicxml", "xml", "mxl", "mid", "midi", "tnt"]

    /// Largest supported file (50 MB) - protects against accidentally selected large files.
    public static let maxFileSize = 50 * 1_048_576

    public static func importScore(from url: URL) throws -> Score {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maxFileSize { throw MusicIOError.fileTooLarge(size) }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw MusicIOError.unreadableFile(url.lastPathComponent)
        }
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        return try importScore(data: data, fileExtension: url.pathExtension, fallbackTitle: fallbackTitle)
    }

    /// Import from data (e.g., Drag & Drop). `fallbackTitle` replaces missing titles.
    public static func importScore(data: Data, fileExtension: String, fallbackTitle: String = "Untitled") throws -> Score {
        guard data.count <= maxFileSize else { throw MusicIOError.fileTooLarge(data.count) }
        guard let format = detectFormat(data: data, fileExtension: fileExtension) else {
            throw MusicIOError.unsupportedFormat(fileExtension.isEmpty ? "unknown" : ".\(fileExtension)")
        }
        var score: Score
        switch format {
        case .musicXML:
            score = try MusicXMLReader.read(data: data)
        case .mxl:
            score = try MXLArchive.readScore(data: data)
        case .midi:
            score = try MIDIFileReader.read(data: data).toScore(title: nil)
            if score.title == "MIDI Import" { score.title = fallbackTitle }
        case .tnt:
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw MusicIOError.unreadableFile("Text could not be read")
            }
            score = try TNT.parse(text)
        }
        if score.title.trimmingCharacters(in: .whitespaces).isEmpty || score.title == "Untitled" {
            score.title = fallbackTitle
        }
        return score
    }

    /// Format by extension; if the content clearly matches another binary format, the content wins.
    public static func detectFormat(data: Data, fileExtension: String) -> Format? {
        let sniffed = sniff(data)
        let byExtension: Format?
        switch fileExtension.lowercased() {
        case "musicxml", "xml": byExtension = .musicXML
        case "mxl": byExtension = .mxl
        case "mid", "midi", "smf", "kar": byExtension = .midi
        case "tnt", "txt": byExtension = .tnt
        default: byExtension = nil
        }
        // Binary signatures are clear: an .xml file that starts with "PK" is an archive.
        if let s = sniffed, s == .mxl || s == .midi { return s }
        return byExtension ?? sniffed
    }

    static func sniff(_ data: Data) -> Format? {
        let head = [UInt8](data.prefix(64))
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .mxl }
        if head.starts(with: Array("MThd".utf8)) { return .midi }
        let text = String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{FEFF}"]))
        if text.hasPrefix("<") { return .musicXML }
        return nil
    }
}
