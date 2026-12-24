// OMR feasibility test for swift-sheet-music (Phase 1d). Process for each piece: Ground-Truth MusicXML →
// Score → Vector PDF → Grids (various resolutions, optional JPEG) → Image PDF → OMR (Core ML) → Note list →
// Comparison with the ground truth.
import AppKit
import CoreGraphics
import Foundation
import PDFKit
import SheetMusicCore
import SheetMusicMIDI
import SheetMusicMusicXML
import SheetMusicOMRModel
import SheetMusicPDF

struct N: Hashable { var track: Int; var onset: Double; var dur: Double; var pitch: Int }

func notes(of score: Score) throws -> [N] {
    let midi = try MidiRenderer.render(score: score)
    let q = Double(midi.division)
    var out: [N] = []
    for (ti, t) in midi.tracks.enumerated() {
        var open: [Int: Int] = [:]
        for e in t.events {
            switch e.event {
            case .noteOn(_, let p, let v) where v > 0: open[p] = e.tick
            case .noteOn(_, let p, _), .noteOff(_, let p, _):
                if let s = open.removeValue(forKey: p) {
                    out.append(N(track: ti, onset: Double(s) / q, dur: Double(e.tick - s) / q, pitch: p))
                }
            default: break
            }
        }
    }
    return out.sorted { ($0.onset, $0.pitch) < ($1.onset, $1.pitch) }
}

/// Comparison independent of traces (hands can be assigned differently): LCS based on the temporally sorted
/// pitch sequence; duration match among the paired notes.
func compare(_ gt: [N], _ det: [N]) -> (recall: Double, precision: Double, durAcc: Double, onsetAcc: Double) {
    let a = gt, b = det
    var dp = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
    for i in 0..<a.count { for j in 0..<b.count {
        dp[i + 1][j + 1] = a[i].pitch == b[j].pitch ? dp[i][j] + 1 : max(dp[i][j + 1], dp[i + 1][j])
    } }
    var i = a.count, j = b.count, pairs: [(N, N)] = []
    while i > 0 && j > 0 {
        if a[i - 1].pitch == b[j - 1].pitch && dp[i][j] == dp[i - 1][j - 1] + 1 { pairs.append((a[i - 1], b[j - 1])); i -= 1; j -= 1 }
        else if dp[i - 1][j] >= dp[i][j - 1] { i -= 1 } else { j -= 1 }
    }
    let m = Double(pairs.count)
    let durOK = Double(pairs.filter { abs($0.0.dur - $0.1.dur) < 0.01 }.count)
    // Onset relative: distance to the preceding onset is the same (robust against shift of entire measures)
    let onsetOK = Double(pairs.filter { abs($0.0.onset - $0.1.onset) < 0.01 }.count)
    return (a.isEmpty ? 1 : m / Double(a.count), b.isEmpty ? 0 : m / Double(b.count), m == 0 ? 0 : durOK / m, m == 0 ? 0 : onsetOK / m)
}

func rasterize(pdf: Data, dpi: CGFloat, jpegQuality: Double?) -> (Data, Int)? {
    guard let doc = PDFDocument(data: pdf) else { return nil }
    let out = PDFDocument()
    var width = 0
    for p in 0..<doc.pageCount {
        guard let page = doc.page(at: p) else { continue }
        let box = page.bounds(for: .mediaBox)
        let w = Int(box.width * dpi / 72), h = Int(box.height * dpi / 72)
        width = w
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: dpi / 72, y: dpi / 72)
        page.draw(with: .mediaBox, to: ctx)
        guard var img = ctx.makeImage() else { return nil }
        if let q = jpegQuality {
            let rep = NSBitmapImageRep(cgImage: img)
            guard let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: q]),
                  let back = NSBitmapImageRep(data: jpg)?.cgImage else { return nil }
            img = back
        }
        let ns = NSImage(cgImage: img, size: NSSize(width: box.width, height: box.height))
        if let ip = PDFPage(image: ns) { out.insert(ip, at: out.pageCount) }
    }
    return out.dataRepresentation().map { ($0, width) }
}

@MainActor
func run() throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "musicxml" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    let classifier = try CoreMLTileClassifier()
    var omr = PDFImportOptions(); omr.omrTileClassifier = classifier
    let variants: [(String, CGFloat, Double?)] = [("300dpi", 300, nil), ("150dpi", 150, nil), ("110dpi", 110, nil),
                                                  ("85dpi", 85, nil), ("150dpi-jpg60", 150, 0.6), ("110dpi-jpg40", 110, 0.4)]
    print("| Piece | Variant | Width px | Recall notes | Precision | Duration ok | Onset ok | Time s |")
    print("|---|---|---|---|---|---|---|---|")
    for f in files {
        let name = f.deletingPathExtension().lastPathComponent
        let gtScore = try MusicXMLParser.parse(Data(contentsOf: f))
        let gt = try notes(of: gtScore)
        let pdf = try PDFExporter.export(score: gtScore)
        try pdf.write(to: dir.appendingPathComponent("\(name).pdf"))
        // Vector path (upper limit)
        if let vec = try? PDFImporter.parse(pdfData: pdf), let vn = try? notes(of: vec) {
            let c = compare(gt, vn)
            print(String(format: "| %@ | vector | – | %.2f | %.2f | %.2f | %.2f | – |", name, c.recall, c.precision, c.durAcc, c.onsetAcc))
        }
        for (vname, dpi, q) in variants {
            guard let (img, width) = rasterize(pdf: pdf, dpi: dpi, jpegQuality: q) else { print("| \(name) | \(vname) | rasterizing failed |"); continue }
            if vname == "110dpi-jpg40" { try img.write(to: dir.appendingPathComponent("\(name)-\(vname).pdf")) }
            let t0 = Date()
            do {
                let s = try PDFImporter.parse(pdfData: img, options: omr)
                let c = compare(gt, try notes(of: s))
                print(String(format: "| %@ | %@ | %d | %.2f | %.2f | %.2f | %.2f | %.1f |", name, vname, width, c.recall, c.precision, c.durAcc, c.onsetAcc, Date().timeIntervalSince(t0)))
            } catch {
                print("| \(name) | \(vname) | \(width) | Error: \(error) |")
            }
        }
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    do { try run() } catch { print("ERROR: \(error)") }
}
