import AppKit
import Foundation
import MusicCore
import MusicIO
import Observation

/// An image for previewing the original (CGImage across task boundaries).
struct OMRPageImage: @unchecked Sendable, Identifiable {
    let id = UUID()
    let image: CGImage
}

/// Process of a note import: Choose source → (quality check) → Recognition → Check & correct → Entries →
/// Transfer to the Library.
///
/// Why import a separate object in the first place? Importing works in a sheet through several steps, has a
/// background task (cancelable), and a correction history (reversible). When you close the sheet, everything
/// is gone—none of it belongs in the library state.
@MainActor
@Observable
final class LibraryImportSession: Identifiable {
    enum Phase: Equatable {
        case choose
        case loading(String)
        case quality
        case recognizing
        case review
        case saving
        case failed(String)
    }

    enum Origin: Equatable {
        case musicFile, pdf, images

        var isRecognized: Bool { self != .musicFile }
    }

    enum ReviewStep: Hashable { case check, details }

    let id = UUID()
    var phase: Phase = .choose
    var reviewStep: ReviewStep = .check
    private(set) var origin: Origin = .musicFile
    private(set) var sourceName = ""
    private(set) var sourceHash = "" {
        didSet {
            guard sourceHash != oldValue else { return }
            duplicateTitle = nil
            if !sourceHash.isEmpty { onSourceLoaded?(self) }
        }
    }
    /// Will be called after each newly loaded source (duplicate check in the coordinator).
    @ObservationIgnored var onSourceLoaded: ((LibraryImportSession) -> Void)?
    private(set) var pages: [OMRPageImage] = []
    /// Number of pages of the selected PDF (up to `OMRPipeline.maxPDFPages` are recognized).
    private(set) var pdfPageCount = 0
    private(set) var qualities: [OMRPipeline.Quality] = []
    private(set) var progress: Double = 0
    private(set) var progressText = ""
    private(set) var diagnostics: [String] = []
    private(set) var recognitionSeconds: Double?

    /// Image/PDF import: editable draft.
    private(set) var draft: OMRDraft?
    /// File import (MusicXML, MIDI, TNT): Score unchanged (corrections later in the workshop).
    private(set) var fileScore: Score?
    /// Currently set score and their examination report.
    private(set) var score: Score?
    private(set) var report: ValidationReport?
    private(set) var eventMap: [Int: [Int]] = [:]
    private(set) var fitHints: [String] = []
    /// Plausibility findings (examiner + bar-line heuristics), sorted by measure.
    private(set) var checks: [CheckItem] = []

    struct CheckItem: Identifiable, Hashable {
        var id: Int
        var severity: ValidationIssue.Severity
        var measure: Int?
        var noteID: Int?
        var eventID: Int?
        var message: String
    }

    /// Selected draft notes (IDs from `OMRDraft.Note`).
    var selection: Set<Int> = []
    var currentMeasure = 0
    var shiftFollowing = true
    private var undoStack: [OMRDraft] = []
    var canUndo: Bool { !undoStack.isEmpty }

    // Information for the Library
    var title = ""
    var composer = ""
    var sourceText = ""
    var rightsNote = ""
    var userChecked = false
    var duplicateTitle: String?

    /// Prefilled title (e.g. from the list of popular songs).
    let prefillTitle: String?
    let playback = LibraryPlayback()

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pdfData: Data?

    init(prefillTitle: String? = nil) {
        self.prefillTitle = prefillTitle
    }

    // MARK: Load the source

    /// Files from the Open dialog or Drag & Drop.
    func load(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let kinds = urls.map(OMRPipeline.kind(of:))
        var datas: [Data] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // Check the size before reading - an accidentally selected huge file should not freeze the
            // interface or fill up the memory.
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > MusicFileImporter.maxFileSize {
                fail("“\(url.lastPathComponent)” is larger than 50 MB. Please choose a smaller file.")
                return
            }
            guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                fail("“\(url.lastPathComponent)” could not be read.")
                return
            }
            guard d.count <= MusicFileImporter.maxFileSize else {
                fail("“\(url.lastPathComponent)” is larger than 50 MB. Please choose a smaller file.")
                return
            }
            datas.append(d)
        }
        let name = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent
            : "\(urls[0].deletingPathExtension().lastPathComponent) (+\(urls.count - 1))"
        if kinds.contains(.unsupported) {
            fail("The app doesn't know this format. Possible are MusicXML (.musicxml, .mxl), MIDI, TNT, PDF and images (PNG, JPEG, HEIC, TIFF).")
        } else if urls.count == 1, kinds[0] == .musicFile {
            loadMusicFile(datas[0], fileExtension: urls[0].pathExtension, name: name)
        } else if urls.count == 1, kinds[0] == .pdf {
            loadPDF(datas[0], name: name)
        } else if kinds.allSatisfy({ $0 == .image }) {
            loadImages(datas, name: name)
        } else {
            fail("Please choose either one notation file, one PDF or one or more images (= pages) – not a mix.")
        }
    }

    /// Insert from the clipboard: files, PDF, or images.
    func loadPasteboard(_ pb: NSPasteboard = .general) {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            load(urls: urls)
        } else if let pdf = pb.data(forType: .pdf) {
            loadPDF(pdf, name: "From the Clipboard")
        } else if let image = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            loadImages([image], name: "From the Clipboard")
        } else {
            fail("There is no sheet music on the clipboard. Copy an image, a PDF or a notation file and try again.")
        }
    }

    // Checksum (duplicate check) and reading are running in the background – a large file should not slow
    // down the interface. `sourceHash` is only valid once the new source has been read.

    private func loadMusicFile(_ data: Data, fileExtension: String, name: String) {
        origin = .musicFile
        sourceName = name
        sourceHash = ""
        phase = .loading("Reading file …")
        task = Task { [weak self] in
            let (hash, result) = await Task.detached(priority: .userInitiated) { () -> (String, Result<Score, Error>) in
                (LibraryStorage.sha256(data),
                 Result { try MusicFileImporter.importScore(data: data, fileExtension: fileExtension, fallbackTitle: name) })
            }.value
            guard let self, !Task.isCancelled else { return }
            self.sourceHash = hash
            switch result {
            case .success(let score):
                self.fileScore = score
                self.beginReview(defaultTitle: score.title)
            case .failure(let error):
                self.fail((error as? LocalizedError)?.errorDescription ?? "The file could not be read.")
            }
        }
    }

    private func loadPDF(_ data: Data, name: String) {
        origin = .pdf
        sourceName = name
        sourceHash = ""
        pdfData = data
        pdfPageCount = 0
        phase = .loading("Opening PDF …")
        task = Task { [weak self] in
            let (hash, pages, count) = await Task.detached(priority: .userInitiated) {
                (LibraryStorage.sha256(data), OMRPipeline.pageImages(fromPDF: data).map { OMRPageImage(image: $0) },
                 OMRPipeline.pageCount(ofPDF: data))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.sourceHash = hash
            guard !pages.isEmpty else {
                self.fail("The PDF could not be opened or has no pages.")
                return
            }
            self.pages = pages
            self.pdfPageCount = count
            self.startRecognition()
        }
    }

    private func loadImages(_ datas: [Data], name: String) {
        origin = .images
        sourceName = name
        sourceHash = ""
        phase = .loading("Checking images …")
        task = Task { [weak self] in
            let (hash, loaded) = await Task.detached(priority: .userInitiated) { () -> (String, [(OMRPageImage, OMRPipeline.Quality)]) in
                (LibraryStorage.sha256(datas.reduce(into: Data()) { $0.append($1) }),
                 datas.flatMap { OMRPipeline.images(from: $0) }.map { (OMRPageImage(image: $0), OMRPipeline.assess($0)) })
            }.value
            guard let self, !Task.isCancelled else { return }
            self.sourceHash = hash
            guard !loaded.isEmpty else {
                self.fail("The images could not be opened.")
                return
            }
            self.pages = loaded.map(\.0)
            self.qualities = loaded.map(\.1)
            // Recognize good pictures directly (fewer clicks); if in doubt, ask honestly first.
            if self.worstQuality == .good { self.startRecognition() } else { self.phase = .quality }
        }
    }

    var worstQuality: OMRPipeline.Quality.Level { qualities.map(\.level).max() ?? .good }

    // MARK: Recognition

    /// Detection starts in the background (low priority). The detection itself does not report page progress;
    /// the display estimates it from the measured duration (~0.5 s/page). From a PDF, as shown in the
    /// preview, at most `OMRPipeline.maxPDFPages` pages are read.
    func startRecognition() {
        task?.cancel()
        phase = .recognizing
        progress = 0.05
        progressText = "Preparing pages …"
        let pageImages = pages
        let existingPDF = origin == .pdf ? pdfData : nil
        let fallbackTitle = prefillTitle ?? sourceName
        let started = Date()
        let expected = 1.5 + 0.8 * Double(max(1, pageImages.count))
        let pagesText = origin == .pdf && pdfPageCount > pageImages.count
            ? "the first \(pageImages.count) of \(pdfPageCount) pages" : "\(pageImages.count) pages"
        let work = Task.detached(priority: .utility) { () -> Result<(OMRDraft, [String]), Error> in
            Result {
                guard let pdf = existingPDF.map({ OMRPipeline.firstPages(ofPDF: $0) })
                    ?? OMRPipeline.pdf(from: pageImages.map(\.image)) else {
                    throw OMRRecognizer.Failure.unreadable("no pages")
                }
                try Task.checkCancellation()
                let output = try OMRRecognizer.recognize(pdfData: pdf)
                try Task.checkCancellation()
                let draft = try OMRPipeline.draft(fromMIDI: output.midi, title: output.title ?? fallbackTitle,
                                                  composer: output.composer)
                return (draft, output.diagnostics)
            }
        }
        task = Task { [weak self] in
            // Estimate progress until the result is there.
            let ticker = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard let self, self.phase == .recognizing else { return }
                    let t = Date().timeIntervalSince(started)
                    self.progress = min(0.92, 0.1 + 0.82 * (1 - exp(-t / expected * 1.6)))
                    self.progressText = t < 0.6 ? "Preparing pages …"
                        : (pageImages.count > 1 ? "Recognizing notes (\(pagesText)) …" : "Recognizing notes …")
                }
            }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            ticker.cancel()
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let (draft, diagnostics)):
                self.progress = 1
                self.recognitionSeconds = Date().timeIntervalSince(started)
                self.diagnostics = diagnostics
                if draft.notes.isEmpty {
                    self.fail("No notes were recognized on the pages. Does the image show sheet music with a staff (five lines)? A sharper or larger image often helps.")
                    return
                }
                self.draft = draft
                self.beginReview(defaultTitle: draft.title)
            case .failure(let error):
                if error is CancellationError { return }
                self.fail((error as? LocalizedError)?.errorDescription ?? "Recognition failed.")
            }
        }
    }

    /// The loading/recognition process is aborted. Recognition checks for the abort before each model tile
    /// (`OMRRecognizer`): The model then does not continue. The remaining pages (up to
    /// `OMRPipeline.maxPDFPages`) are only briefly rasterized and measured – this cannot be stopped in the
    /// Library in the middle of the document. A later result is discarded.
    func cancel() {
        task?.cancel()
        task = nil
        playback.stop()
        guard phase == .recognizing || phase.isLoading else { return }
        if origin == .images, !pages.isEmpty { phase = .quality } else { restart() }
    }

    func restart() {
        task?.cancel()
        playback.stop()
        phase = .choose
        pages = []
        qualities = []
        draft = nil
        fileScore = nil
        score = nil
        report = nil
        selection = []
        undoStack = []
        fitHints = []
        reviewStep = .check
    }

    func fail(_ message: String) {
        task = nil
        phase = .failed(message)
    }

    // MARK: Check & Correct

    private func beginReview(defaultTitle: String) {
        let t = defaultTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        title = prefillTitle ?? ((t.isEmpty || t == "Untitled" || t == "MIDI Import") ? sourceName : t)
        composer = (draft?.composer ?? fileScore?.composer) ?? ""
        currentMeasure = 0
        selection = []
        recompute()
        phase = .review
        reviewStep = .check
    }

    private func recompute() {
        let s: Score
        if let draft {
            var d = draft
            d.title = title
            s = d.build()
            eventMap = d.eventMap(for: s)
        } else if let fileScore {
            s = fileScore
            eventMap = [:]
        } else {
            return
        }
        score = s
        let r = ScoreValidator.validate(s)
        report = r
        var items: [CheckItem] = []
        if let draft {
            for (i, b) in draft.barlineIssues(measures: s.measures).enumerated() {
                items.append(CheckItem(id: 100_000 + i, severity: .warning, measure: b.measure, noteID: b.noteID,
                                       eventID: nil, message: b.message))
            }
        }
        for issue in r.issues where issue.severity >= .warning {
            items.append(CheckItem(id: issue.id, severity: issue.severity, measure: issue.measureIndex, noteID: nil,
                                   eventID: issue.eventID, message: LibraryText.issueText(issue, in: s)))
        }
        checks = items.sorted { ($0.measure ?? -1, -$0.severity.rawValue) < ($1.measure ?? -1, -$1.severity.rawValue) }
        currentMeasure = min(currentMeasure, max(0, s.measures.count - 1))
        if let draft { selection = selection.filter { id in draft.notes.contains { $0.id == id } } }
    }

    /// Apply a correction to the draft (with undo).
    func edit(_ change: (inout OMRDraft) -> Void) {
        guard var d = draft else { return }
        undoStack.append(d)
        if undoStack.count > 60 { undoStack.removeFirst() }
        change(&d)
        draft = d
        userChecked = false
        recompute()
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        draft = last
        userChecked = false
        recompute()
    }

    func transposeSelection(_ semitones: Int) { edit { $0.transpose(selection, by: semitones) } }
    func deleteSelection() { edit { $0.delete(selection) }; selection = [] }
    func switchHandOfSelection() { edit { $0.switchHand(selection) } }
    func setDurationOfSelection(_ value: Fraction) {
        let shift = shiftFollowing
        edit { $0.setDuration(selection, to: value, shiftFollowing: shift) }
    }

    /// Bring all notes into the 61 keys (shift whole hands by octaves, then move single notes).
    func fitToKeyboard() {
        guard let s = score else { return }
        let before = ScoreValidator.validate(s).noteRange
        let fitted = ScoreTransform.fittedToKeyboard(s).0
        let after = ScoreValidator.validate(fitted).noteRange
        if let before, let after, before != after {
            fitHints = ["Before \(LibraryText.span(before)), now \(LibraryText.span(after)). Notes were moved by whole octaves – listen to those spots again."]
        } else {
            fitHints = []
        }
        if var d = draft {
            undoStack.append(d)
            let rebuilt = OMRDraft(score: fitted)
            d.notes = rebuilt.notes
            draft = d
        } else {
            fileScore = fitted
        }
        // Changed notes must be compared again before they are considered "reviewed by me".
        userChecked = false
        recompute()
    }

    /// Click on an event in the score: selects its notes (another click clears the selection).
    func selectEvent(_ eventID: Int) {
        let ids = Set(eventMap[eventID] ?? [])
        guard !ids.isEmpty else { return }
        selection = selection == ids ? [] : ids
        if let s = score, let event = event(eventID, in: s), let m = s.measureIndex(at: event.offset) { currentMeasure = m }
    }

    func selectMeasure(_ index: Int) {
        guard let s = score, s.measures.indices.contains(index) else { return }
        currentMeasure = index
    }

    private func event(_ id: Int, in s: Score) -> VoiceEvent? {
        for staff in s.staves { for v in staff.voices { if let e = v.events.first(where: { $0.id == id }) { return e } } }
        return nil
    }

    /// Events that show the selection (for highlighting).
    var selectedEventIDs: Set<Int> {
        Set(eventMap.filter { !$0.value.filter(selection.contains).isEmpty }.map(\.key))
    }

    /// Events with examination results.
    var issueEventIDs: Set<Int> {
        var ids = Set(checks.compactMap(\.eventID))
        let notes = Set(checks.compactMap(\.noteID))
        for (event, n) in eventMap where !notes.isDisjoint(with: n) { ids.insert(event) }
        return ids
    }

    /// Select the result: go to the measure and select the affected note.
    func focus(_ item: CheckItem) {
        if let m = item.measure { currentMeasure = m }
        if let n = item.noteID { selection = [n] } else if let e = item.eventID, let ids = eventMap[e] { selection = Set(ids) }
    }

    /// Description of the selection in words ("E4 · right hand · quarter note · measure 2").
    var selectionDescription: String? {
        guard let draft, !selection.isEmpty else { return nil }
        let notes = draft.notes.filter { selection.contains($0.id) }.sorted { $0.midi < $1.midi }
        guard let first = notes.first else { return nil }
        let hand = draft.hasTwoHands ? (first.hand == .right ? "right hand" : "left hand") : "one hand"
        let names = notes.map { LibraryText.pitchName($0.midi) }.joined(separator: " · ")
        let value = LibraryText.valueName(first.duration)
        let measure = score.flatMap { $0.measureIndex(at: first.onset) }.map { " · " + LibraryText.measures($0...$0, in: score) } ?? ""
        return notes.count == 1 ? "\(names) · \(hand) · \(value)\(measure)"
            : "Chord \(names) · \(hand) · \(value)\(measure)"
    }

    var selectedDuration: Fraction? {
        guard let draft else { return nil }
        let d = Set(draft.notes.filter { selection.contains($0.id) }.map(\.duration))
        return d.count == 1 ? d.first : nil
    }

    var measureCount: Int { score?.measures.count ?? 0 }

    // MARK: Takeover

    var canSave: Bool { score != nil && !title.trimmingCharacters(in: .whitespaces).isEmpty && phase == .review }

    /// The final score with the registered details.
    func finalScore() -> Score? {
        guard var s = score else { return nil }
        s.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = composer.trimmingCharacters(in: .whitespacesAndNewlines)
        s.composer = c.isEmpty ? nil : c
        return s
    }

    // MARK: Example states (snapshots)

    /// Condition for visual inspections without detection: original image, design, inspection.
    func loadSample(origin: Origin, name: String, pages: [CGImage], qualities: [OMRPipeline.Quality],
                    draft: OMRDraft?, fileScore: Score?, phase: Phase) {
        self.origin = origin
        sourceName = name
        self.pages = pages.map { OMRPageImage(image: $0) }
        self.qualities = qualities
        self.draft = draft
        self.fileScore = fileScore
        recognitionSeconds = 1.2
        if draft != nil || fileScore != nil { beginReview(defaultTitle: draft?.title ?? fileScore?.title ?? name) }
        self.phase = phase
        if phase == .recognizing {
            progress = 0.58
            progressText = "Recognizing notes …"
        }
    }
}

extension LibraryImportSession.Phase {
    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}
