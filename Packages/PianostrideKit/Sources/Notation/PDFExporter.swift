import CoreGraphics
import Foundation
import MusicCore

/// PDF export of a sheet of music (A4 as standard, title on the first page, page numbers from the second
/// page).
///
/// Why Core Graphics instead of PDFKit? The screen renderer already draws into a `CGContext`; a PDF context
/// is just another target. PDFKit would add nothing and is bound to AppKit on macOS.
public enum PDFExporter {
    /// Set the score page by page and provide the PDF.
    public static func export(score: Score, options: LayoutOptions = .pdf, style: NotationStyle = .print,
                              font: MusicFont = .bravura) throws -> Data {
        var o = options
        if o.pageFormat == nil { o.pageFormat = .a4 }
        let layout = NotationLayout.layout(score: score, options: o, font: font)
        return try export(layout: layout, title: score.title, author: score.composer, style: style)
    }

    /// Like `export(score:options:)`, but writes atomically to `url`.
    public static func export(score: Score, options: LayoutOptions = .pdf, to url: URL,
                              style: NotationStyle = .print, font: MusicFont = .bravura) throws {
        let data = try export(score: score, options: options, style: style, font: font)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw NotationError.pdfWriteFailed(path: url.path, reason: error.localizedDescription)
        }
    }

    /// PDF from a finished layout (each `LayoutPage` will be a PDF page).
    public static func export(layout: LayoutResult, title: String? = nil, author: String? = nil,
                              style: NotationStyle = .print) throws -> Data {
        guard !layout.pages.isEmpty else { throw NotationError.emptyLayout }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { throw NotationError.pdfContextFailed }
        let firstSize = layout.pages[0].frame.size
        var mediaBox = CGRect(origin: .zero, size: firstSize.height > 0 ? firstSize : layout.size)
        var info: [CFString: Any] = [kCGPDFContextCreator: "Pianostride"]
        if let t = title?.trimmingCharacters(in: .whitespaces), !t.isEmpty { info[kCGPDFContextTitle] = t }
        if let a = author?.trimmingCharacters(in: .whitespaces), !a.isEmpty { info[kCGPDFContextAuthor] = a }
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else {
            throw NotationError.pdfContextFailed
        }
        for p in layout.pages.indices {
            var box = CGRect(origin: .zero, size: layout.pages[p].frame.height > 0 ? layout.pages[p].frame.size : layout.size)
            let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary
            ctx.beginPDFPage(pageInfo)
            NotationRenderer.draw(layout, page: p, in: ctx, style: style, yAxis: .up)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
