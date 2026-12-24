import Foundation
import SheetMusicCore
import SheetMusicMIDI
import SheetMusicOMRModel
import SheetMusicPDF
import Synchronization

/// Bridge to note detection of swift-sheet-music (MIT, pinned, docs/PROTOTYPE-OMR.md).
///
/// Why is this stored in a separate, small file? swift-sheet-music includes its own types `Score`,
/// `Fraction`, `KeySignature`, etc., which conflict with MusicCore. Only this file imports the external
/// modules; only a standard MIDI file is exported outward.
///
/// Why the detour through MIDI instead of a direct type adapter? Their score model is very extensive (voices,
/// grace notes, repeats, octave signs …). Their MIDI export resolves all of that correctly into sounding
/// notes, and our `MIDIFileReader` builds a clean MusicCore model from it (hands per track, time/key
/// signature from the meta events). Rejected: a structural adapter of our own (a lot of code, breaks with
/// every library update).
enum OMRRecognizer {
    struct Output: Sendable {
        var midi: Data
        var title: String?
        var composer: String?
        /// Recognition hints (English, for diagnosis only).
        var diagnostics: [String]
    }

    enum Failure: LocalizedError {
        case modelUnavailable(String)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .modelUnavailable(let d): return "The recognition model could not be loaded (\(d))."
            case .unreadable(let d): return "The notes could not be read (\(d))."
            }
        }
    }

    /// Reads a PDF (vector notes directly, image pages via the Core ML model). Synchronous and
    /// computationally intensive – launch from just one background task.
    nonisolated static func recognize(pdfData: Data) throws -> Output {
        var options = PDFImportOptions()
        do {
            // Cancelable: The detection checks the model tile by tile. If the task is cancelled, the next
            // tile is already thrown, and the model does not continue. The Library catches this error on each
            // side and still rasterizes the remaining sides (without the model); therefore
            // `OMRPipeline.firstPages` limits the number of pages.
            options.omrTileClassifier = CancellableTileClassifier(base: try CoreMLTileClassifier())
        } catch {
            throw Failure.modelUnavailable(error.localizedDescription)
        }
        let collected = Mutex<[String]>([])
        options.diagnostics = { d in collected.withLock { $0.append("\(d.location): \(d.message)") } }
        let score: Score
        do {
            score = try PDFImporter.parse(pdfData: pdfData, options: options)
        } catch {
            // After a break, every error is a consequence of it (skipped pages).
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw Failure.unreadable(String(describing: error).prefix(160).description)
        }
        // Abrupt termination during the last pages: The partial result is incomplete.
        try Task.checkCancellation()
        let midi = try MidiWriter.write(try MidiRenderer.render(score: score))
        func tag(_ key: String) -> String? {
            let t = score.metaTags[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        return Output(midi: midi, title: tag("workTitle"), composer: tag("composer"),
                      diagnostics: collected.withLock { $0 })
    }
}

/// Passes tiles to the actual model and throws them away as soon as the task is completed.
private struct CancellableTileClassifier: OMRTileClassifier {
    let base: any OMRTileClassifier
    var manifest: OMRModelManifest { base.manifest }

    func run(tile: [Float]) throws -> OMRHeadOutputs {
        try Task.checkCancellation()
        return try base.run(tile: tile)
    }
}
