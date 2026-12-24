import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MusicCore
import MusicIO
import PDFKit
import UniformTypeIdentifiers

/// Image/PDF Import components: Load images, check quality, combine pages into a PDF, translate the
/// recognition result into a MusicCore score.
///
/// Everything here is `nonisolated` and free from UI state, so it runs in the background.
enum OMRPipeline {
    // MARK: File types

    static let imageTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .bmp, .gif, .image]
    static let musicFileExtensions = MusicFileImporter.supportedExtensions

    enum InputKind: Equatable { case musicFile, pdf, image, unsupported }

    nonisolated static func kind(of url: URL) -> InputKind {
        let ext = url.pathExtension.lowercased()
        if musicFileExtensions.contains(ext) { return .musicFile }
        if ext == "pdf" { return .pdf }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .image) { return .image }
        return .unsupported
    }

    // MARK: Images

    /// Loads all images of a file (multi-page TIFFs → multiple pages), with orientation from the EXIF data
    /// (mobile photos) and a maximum `maxPixel` edge length.
    nonisolated static func images(from data: Data, maxPixel: Int = 4200) -> [CGImage] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        return (0..<CGImageSourceGetCount(source)).compactMap { i in
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let w = props?[kCGImagePropertyPixelWidth] as? Int ?? maxPixel
            let h = props?[kCGImagePropertyPixelHeight] as? Int ?? maxPixel
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxPixel, max(w, h)),
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, i, options as CFDictionary)
        }
    }

    /// The preview shows and the recognition reads at most this many PDF pages. A beginner piece hardly needs
    /// more, and a thick songbook selected by accident neither blocks the recognition for minutes nor keeps
    /// computing long after it was canceled.
    nonisolated static let maxPDFPages = 12

    /// Rasterizes PDF pages for preview (not for recognition - it rasterizes itself).
    nonisolated static func pageImages(fromPDF data: Data, dpi: CGFloat = 110, maxPages: Int = maxPDFPages) -> [CGImage] {
        guard let doc = PDFDocument(data: data) else { return [] }
        var out: [CGImage] = []
        for p in 0..<min(doc.pageCount, maxPages) {
            guard let page = doc.page(at: p) else { continue }
            let box = page.bounds(for: .mediaBox)
            let w = Int(box.width * dpi / 72), h = Int(box.height * dpi / 72)
            guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                    space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: dpi / 72, y: dpi / 72)
            page.draw(with: .mediaBox, to: ctx)
            if let img = ctx.makeImage() { out.append(img) }
        }
        return out
    }

    nonisolated static func pageCount(ofPDF data: Data) -> Int { PDFDocument(data: data)?.pageCount ?? 0 }

    /// The first `maxPages` pages of a PDF as a separate PDF (vector content is retained); unchanged if it no
    /// longer has pages.
    nonisolated static func firstPages(ofPDF data: Data, maxPages: Int = maxPDFPages) -> Data {
        guard let doc = PDFDocument(data: data), doc.pageCount > maxPages else { return data }
        let out = PDFDocument()
        for i in 0..<max(1, maxPages) {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
            out.insert(page, at: out.pageCount)
        }
        guard out.pageCount > 0, let trimmed = out.dataRepresentation() else { return data }
        return trimmed
    }

    /// Combines images into pages of a PDF (PDFKit). The page width corresponds to A4 (595 pt) so that the
    /// note size and resolution of the recognition fit on a printed sheet—this is also how the recognition
    /// was measured (docs/PROTOTYPE-OMR.md).
    nonisolated static func pdf(from images: [CGImage]) -> Data? {
        let doc = PDFDocument()
        for img in images {
            let width: CGFloat = 595.276
            let height = width * CGFloat(img.height) / CGFloat(max(1, img.width))
            let ns = NSImage(cgImage: img, size: NSSize(width: width, height: height))
            if let page = PDFPage(image: ns) { doc.insert(page, at: doc.pageCount) }
        }
        return doc.pageCount > 0 ? doc.dataRepresentation() : nil
    }

    // MARK: Quality check

    struct Quality: Hashable, Sendable {
        enum Level: Int, Comparable, Sendable {
            case good, small, noStaffFound, tooSmall
            static func < (l: Level, r: Level) -> Bool { l.rawValue < r.rawValue }
        }

        var level: Level
        var pixelWidth: Int
        var pixelHeight: Int
        /// Measured distance between staff lines in pixels (nil = no lines found).
        var staffSpace: Double?

        var title: String {
            switch level {
            case .good: return "Image looks good"
            case .small: return "Image is rather small"
            case .noStaffFound: return "No staff found"
            case .tooSmall: return "Image is too small"
            }
        }

        var message: String {
            let size = "\(pixelWidth) × \(pixelHeight) pixels"
            let space = staffSpace.map { String(format: "%.0f", $0) }
            switch level {
            case .good:
                return "\(size), line spacing about \(space ?? "–") pixels. Good conditions for recognition."
            case .small:
                return "\(size), line spacing only about \(space ?? "–") pixels. Recognition may confuse some notes – a larger version or a PDF is better."
            case .noStaffFound:
                return "\(size). The app can't find any straight staff lines. Is the image crooked, very dark or not sheet music? Please take photos straight and well lit."
            case .tooSmall:
                return "\(size). Image too small – please use a larger version or a PDF. You can still try."
            }
        }
    }

    /// Measure the spacing between the note lines using the darker pixel row profile.
    ///
    /// Staff lines are long, horizontal dark lines; their most common spacing is the line spacing. Under ~5
    /// pixels, note heads and lines blur (measurement phase 1d: 85 dpi ≈ 6 pixels was still good). Discarded:
    /// Vision rectangle recognition (finds the page, not the line size).
    nonisolated static func assess(_ image: CGImage) -> Quality {
        let w0 = image.width, h0 = image.height
        let scale = min(1, 1600 / Double(max(1, w0)))
        let w = max(1, Int(Double(w0) * scale)), h = max(1, Int(Double(h0) * scale))
        var pixels = [UInt8](repeating: 255, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        var staffSpace: Double?
        if ok {
            // Lines with many dark pixels = line candidates.
            var lineRows: [Int] = []
            for y in 0..<h {
                var dark = 0
                let row = y * w
                for x in 0..<w where pixels[row + x] < 140 { dark += 1 }
                if Double(dark) / Double(w) > 0.3 { lineRows.append(y) }
            }
            // Consecutive lines → line midpoints.
            var centers: [Double] = []
            var start = -10, last = -10
            for y in lineRows {
                if y != last + 1 {
                    if last >= 0 { centers.append(Double(start + last) / 2) }
                    start = y
                }
                last = y
            }
            if last >= 0 { centers.append(Double(start + last) / 2) }
            if centers.count >= 5 {
                let gaps = zip(centers.dropFirst(), centers).map { $0 - $1 }.filter { $0 >= 2 }
                // Most common distance (±1 pixel) = line spacing.
                var best: (gap: Double, count: Int) = (0, 0)
                for g in gaps {
                    let near = gaps.filter { abs($0 - g) <= 1 }
                    if near.count > best.count { best = (near.reduce(0, +) / Double(near.count), near.count) }
                }
                if best.count >= 4 { staffSpace = best.gap / scale }
            }
        }
        let level: Quality.Level
        if let s = staffSpace {
            level = s < 5 ? .tooSmall : (s < 8 ? .small : .good)
        } else {
            level = max(w0, h0) < 500 ? .tooSmall : .noStaffFound
        }
        return Quality(level: level, pixelWidth: w0, pixelHeight: h0, staffSpace: staffSpace)
    }

    // MARK: Translate result

    /// MIDI result of the recognition → draft for checking (hands by tracks, otherwise by pitch). If the
    /// recognition did not read any accidentals, the `KeyEstimator` estimates the key from the notes; the
    /// draft then respells the notes in this key.
    nonisolated static func draft(fromMIDI data: Data, title: String, composer: String?) throws -> OMRDraft {
        let file = try MIDIFileReader.read(data: data)
        let score = file.toScore(title: title)
        var key: KeySignature?
        if file.keySignatures.allSatisfy({ $0.fifths == 0 }), let estimated = KeyEstimator.estimate(for: score),
           estimated.fifths != 0 {
            key = estimated
        }
        var draft = OMRDraft(score: score, key: key)
        draft.composer = composer
        return draft
    }
}
