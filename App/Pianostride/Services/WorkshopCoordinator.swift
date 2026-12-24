import Foundation
import MusicCore
import Observation
import Persistence
import Recognition
import SwiftUI

/// State and flows for: Workshop (recording → notes, editor, export), Progress/dashboard, settings and health
/// (break reminder).
///
/// Workshop workflow: `recorder` records → `finishRecording()` recognizes the entire recording offline again
/// (Basic Pitch) → `requantize()` applies a document with the quantization settings → `editor` edits it. The
/// recognized raw notes are preserved so that quantization, trills, and dynamics can be changed later without
/// running the recognition again.
@MainActor
@Observable
final class WorkshopCoordinator {
    weak var app: AppModel? {
        didSet { if app != nil && oldValue == nil { start() } }
    }

    enum Stage: Equatable {
        /// Home page: Prepare recording, empty sheet, last saved.
        case start
        case recording
        /// Offline detection is running.
        case analyzing
        case editor
    }

    var stage: Stage = .start {
        didSet { if stage != oldValue { busyNotice = nil } }
    }
    let recorder = WorkshopRecorder()
    var quantize = WorkshopQuantizeSettings()
    private(set) var editor: WorkshopEditor?
    private(set) var analysisError: String?
    private(set) var lastTake: WorkshopTake?
    private(set) var performedNotes: [PerformedNote] = []
    /// Note why opening is not possible at the moment (e.g., recording is still running).
    private(set) var busyNotice: String?

    /// Break notice and "Something hurts" - usable from all areas.
    let health = HealthMonitor()
    /// Progress dashboard.
    let dashboard = DashboardStore()
    /// Weekly pre-play (dashboard): own recording without note recognition.
    let performance = WorkshopRecorder()
    /// Error while saving the weekly performance (the sheet will then remain open).
    private(set) var performanceError: String?

    @ObservationIgnored private var offlineModel: BasicPitchModel?

    private func start() {
        guard !SnapshotRunner.isActive, let app else { return }
        health.start(audio: app.audio)
        health.onPain = { [weak self] in self?.stopForPain() }
        // NSApp and Engine are only ready after the event loop has started.
        Task { @MainActor [weak app] in
            guard let app else { return }
            AppSettings.applyStoredSettings(to: app.audio.engine)
        }
    }

    /// "Something hurts": stop everything running in the workshop and weekly performance, and replay
    /// everything through the shared engine (listening in Library, import check, and lesson). (Player, games,
    /// and recording playback respond to `HealthMonitor.painReported`.)
    private func stopForPain() {
        guard let app else { return }
        if recorder.isActive { cancelRecording() }
        if performance.isActive { performance.cancel(audio: app.audio) }
        setMicStepInput(false)
        editor?.stopPlayback()
        app.library.playback.stop()
        app.library.importSession?.playback.stop()
        // Other playback options (e.g., "Listen" in a lesson) notice the end themselves.
        app.audio.engine.stopPlayback()
    }

    private var latencyMs: Double {
        app?.onboarding.calibration.activeProfile?.latencyMs ?? 0
    }

    /// Learner's stage for the recognition thresholds (`AudioService.judgeParameters`).
    private var learnerLevel: Int { app?.learning.currentStage?.number ?? 0 }

    private var noiseFloorDB: Float? {
        app?.onboarding.calibration.activeProfile.map { Float($0.noiseFloorDB) }
    }

    // MARK: Workshop: Recording

    func startRecording() {
        guard let app, !performance.isActive else { return }
        analysisError = nil
        stage = .recording
        Task {
            await recorder.start(audio: app.audio, recordingsDirectory: app.data.layout?.recordingsDirectory,
                                 level: learnerLevel)
            if case .failed = recorder.phase { stage = .start }
        }
    }

    func cancelRecording() {
        guard let app else { return }
        recorder.cancel(audio: app.audio)
        stage = .start
    }

    /// Stop → offline recognition → quantize → editor.
    func finishRecording() {
        guard let app, let take = recorder.stop(audio: app.audio, latencyMs: latencyMs) else {
            stage = .start
            return
        }
        stage = .analyzing
        Task {
            let keepError = await keepRecording(take)
            // The lossless file is only temporary (`keepRecording` has copied it if needed).
            await transcribeAndOpen(take, deleteAnalysisFile: true, title: nil, statusMessage: keepError)
        }
    }

    /// Offline detection (Basic Pitch, full window) → Quantize → `ScoreBuilder` → Editor. Without a metronome
    /// reference (`beatOne == nil`), the tempo is estimated from the game.
    private func transcribeAndOpen(_ take: WorkshopTake, deleteAnalysisFile: Bool, title: String?,
                                   statusMessage: String? = nil) async {
        analysisError = nil
        stage = .analyzing
        // Always delete the temporary file - even if the detection fails.
        defer { if deleteAnalysisFile { try? FileManager.default.removeItem(at: take.analysisURL) } }
        let floor = noiseFloorDB
        do {
            let model = try await loadModel()
            let notes = try await Task.detached(priority: .userInitiated) {
                try WorkshopTranscriber.transcribe(url: take.analysisURL, model: model, noiseFloorDB: floor)
            }.value
            guard !notes.isEmpty else {
                analysisError = "No notes were recognized in the recording. Play a little louder or closer to the microphone, and check under “Setup” whether the app can hear you."
                stage = .start
                return
            }
            var take = take
            if take.beatOne == nil {
                take.settings.tempoBPM = WorkshopTranscriber.estimateTempo(notes, fallback: take.settings.tempoBPM)
            }
            var document = makeDocument(from: notes, take: take)
            if let title { document.title = title }
            requestOpen(EditorSource(document: document, take: take, performed: notes, statusMessage: statusMessage))
        } catch {
            analysisError = "The analysis failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            stage = .start
        }
    }

    private func loadModel() async throws -> BasicPitchModel {
        if let offlineModel { return offlineModel }
        let m = try await Task.detached(priority: .userInitiated) { try BasicPitchModel() }.value
        offlineModel = m
        return m
    }

    /// Add the recording to the recordings index (Progress → Recordings). It will provide an error message if
    /// this does not work; a file without an entry will not then be orphaned.
    private func keepRecording(_ take: WorkshopTake) async -> String? {
        guard let db = app?.data.database, let layout = app?.data.layout else {
            if let kept = take.keptRelativePath, let dir = app?.data.layout?.recordingsDirectory {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(kept))
            }
            return "Storing the recording failed: the data folder is not available right now."
        }
        var relative = take.keptRelativePath
        if relative == nil {
            // No m4a possible (e.g., 96 kHz): save the lossless file.
            let name = "Werkstatt/werkstatt-\(WorkshopRecorder.fileStamp(take.createdAt)).caf"
            let dest = layout.recordingsDirectory.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? FileManager.default.copyItem(at: take.analysisURL, to: dest)) != nil { relative = name }
        }
        guard let relative else { return "Storing the recording failed: the file could not be copied." }
        let title = "Workshop · " + take.createdAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()
            .locale(Locale(identifier: "en_GB")))
        do {
            _ = try await db.recordings.insert(RecordingRecord(filePath: relative, durationSeconds: take.duration,
                                                               createdAt: take.createdAt, title: title))
            return nil
        } catch {
            try? FileManager.default.removeItem(at: layout.recordingsDirectory.appendingPathComponent(relative))
            return "Storing the recording failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    private func makeDocument(from notes: [PerformedNote], take: WorkshopTake) -> WorkshopDocument {
        var d = WorkshopDocument()
        d.title = "Recording from " + take.createdAt.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB")))
        d.time = take.settings.time
        d.tempoBPM = take.settings.tempoBPM
        d.splitPoint = quantize.splitPoint
        d.notes = WorkshopTranscriber.quantize(notes, take: take, options: quantize)
        d.nextID = (d.notes.map(\.id).max() ?? 0) + 1
        return d
    }

    /// Grid/Triplets/Thickness/Split point changed: set anew from the recognized raw notes (can be undone).
    ///
    /// Without a metronome, the tempo was only estimated: If the user corrected it in the inspector (for
    /// example, because the estimate was at half tempo), it is quantized again at the corrected tempo. With a
    /// metronome, the recording tempo is exact; a later tempo indication only changes the display.
    func requantize() {
        guard let editor, var take = lastTake, !performedNotes.isEmpty else {
            editor?.setSplitPoint(quantize.splitPoint)
            return
        }
        if take.beatOne == nil {
            take.settings.tempoBPM = editor.document.tempoBPM
            lastTake = take
        }
        var d = makeDocument(from: performedNotes, take: take)
        d.title = editor.document.title
        d.key = editor.document.key
        d.time = editor.document.time
        d.tempoBPM = editor.document.tempoBPM
        editor.replaceDocument(d)
    }

    var canRequantize: Bool { lastTake != nil && !performedNotes.isEmpty }

    /// Recording without metronome: The tempo is estimated (note in the inspector).
    var tempoWasEstimated: Bool { lastTake.map { $0.beatOne == nil } ?? false }

    // MARK: Interface for other areas
    //
    // Other areas open scores or recordings like this in the Workshop: app.workshop.openEditor(with: score)
    // // edit score app.workshop.openEditor(with: score, libraryID: id) // own piece, “Save” overwrites
    // app.workshop.openRecording(at: url, title: “My Song”) // audio file → score Both automatically switch
    // to the Workshop (`app.selectedSection = .workshop`). If the open editor has unsaved changes, the
    // Workshop asks before replacing them (`pendingOpen`).

    /// Unsafe changes in the open editor.
    var hasUnsavedChanges: Bool {
        guard let editor else { return false }
        return editor.isDirty && !editor.document.notes.isEmpty
    }

    /// What should be opened in the editor: document and its origin.
    struct EditorSource: Identifiable {
        let id = UUID()
        var document: WorkshopDocument
        /// A piece of the Library that overwrites “Save”.
        var libraryID: String?
        /// Recording and recognized raw notes ("set notes anew").
        var take: WorkshopTake?
        var performed: [PerformedNote] = []
        /// Short feedback after opening (e.g., errors when saving the recording).
        var statusMessage: String?
        /// Permanent note in the editor (e.g., what was not taken over from the score).
        var notice: String?
    }

    /// Waiting for the decision on what to do with the uncertain changes to the open piece.
    private(set) var pendingOpen: EditorSource?

    /// Opens a score in the Workshop Editor and switches to the Workshop.
    ///
    /// - Parameters:
    ///   - score: e.g., a piece from the Library. Ties are combined into a long note, fingerings are
    ///     retained; more than two staves are placed in the lower part. Pickups, time signature, key, and
    ///     tempo changes, chord symbols, and repeat signs are included.
    ///   - libraryID: Library entry for a *own* piece – "Save" then overwrites it. Without an ID (or for
    ///     included pieces), a new own piece is created when saving. If the score contains something that the
    ///     editor does not know (e.g., dynamics), the original is never overwritten: Save then creates a new
    ///     version.
    func openEditor(with score: Score, libraryID: String? = nil) {
        guard !isBusy(opening: score.title) else { return }
        analysisError = nil
        var document = WorkshopDocument(score: score)
        var id = libraryID
        var notice: String?
        let lost = WorkshopDocument.unsupportedElements(in: score)
        if !lost.isEmpty {
            id = nil
            if libraryID != nil { document.title += " (edited)" }
            notice = "The editor can't take over everything from this piece (\(lost.joined(separator: ", "))). "
                + "Saving therefore creates a new piece of your own – the original stays unchanged."
        }
        app?.selectedSection = .workshop
        requestOpen(EditorSource(document: document, libraryID: id, notice: notice))
    }

    /// Recognizes an existing recording (audio file, e.g., from “Progress → Recordings”) offline and opens it
    /// as notes in the editor. The file remains unchanged. Switch to the Workshop.
    func openRecording(at url: URL, title: String? = nil) {
        guard !isBusy(opening: title ?? url.deletingPathExtension().lastPathComponent) else { return }
        app?.selectedSection = .workshop
        var settings = recorder.settings
        settings.metronome = false
        let take = WorkshopTake(analysisURL: url, keptRelativePath: nil, duration: 0, beatOne: nil,
                                settings: settings, createdAt: Date())
        Task { await transcribeAndOpen(take, deleteAnalysisFile: false, title: title) }
    }

    /// If a recording or evaluation is currently running, no new piece can be added: switch to the workshop
    /// and explain why there (instead of swallowing the click silently).
    private func isBusy(opening title: String) -> Bool {
        guard stage == .recording || stage == .analyzing || recorder.isActive else { return false }
        app?.selectedSection = .workshop
        busyNotice = stage == .analyzing
            ? "A recording is still being analyzed. After that you can open “\(title)”."
            : "Stop the current recording first – then you can open “\(title)”."
        return true
    }

    // MARK: Werkstatt: Editor

    func newSheet() {
        var d = WorkshopDocument()
        d.title = "New Piece"
        d.minimumMeasures = 8
        requestOpen(EditorSource(document: d))
    }

    func openSample() {
        requestOpen(EditorSource(document: WorkshopEditor.sampleDocument()))
    }

    /// Replaces the open editor - for unsaved changes only after inquiry (`pendingOpen`, dialog in
    /// `WorkshopView`).
    private func requestOpen(_ source: EditorSource) {
        if hasUnsavedChanges {
            pendingOpen = source
            stage = .editor
        } else {
            open(source)
        }
    }

    /// Decision from the dialog: save the open piece (go on only if that worked – otherwise it stays open
    /// with the error message) or discard it, then open the waiting piece.
    func resolvePendingOpen(_ source: EditorSource, saveFirst: Bool) async {
        pendingOpen = nil
        if saveFirst {
            guard await saveToLibrary() else { return }
        }
        open(source)
    }

    /// “Cancel” in the dialog: The open piece remains, the waiting one is not opened.
    func dismissPendingOpen() { pendingOpen = nil }

    private func open(_ source: EditorSource) {
        if recorder.isActive { cancelRecording() }
        setMicStepInput(false)
        editor?.stopPlayback()
        lastTake = source.take
        performedNotes = source.performed
        let e = WorkshopEditor(document: source.document)
        e.previewNote = { [weak self] midi in
            guard let self, !SnapshotRunner.isActive else { return }
            self.playPreview(midi, duration: 0.5)
        }
        e.savedLibraryID = source.libraryID
        e.statusMessage = source.statusMessage
        e.notice = source.notice
        editor = e
        stage = .editor
    }

    /// Plays a tone over the speakers. If the microphone step input is running, it is locked for that
    /// duration so that the own tone is not counted as played.
    func playPreview(_ midi: Int, duration: Double) {
        guard let app, !SnapshotRunner.isActive else { return }
        if micStepInput { stepMuteUntil = max(stepMuteUntil, Date().addingTimeInterval(duration + PianoSound.tailSeconds)) }
        app.audio.playNote(midi, duration: duration)
    }

    func closeEditor() {
        setMicStepInput(false)
        editor?.stopPlayback()
        editor = nil
        pendingOpen = nil
        stage = .start
    }

    // MARK: Step input via microphone

    private(set) var micStepInput = false
    @ObservationIgnored private var stepSubscription: UUID?
    /// Counts on/off: A turn on that was turned off again during the microphone start is counted as no longer
    /// valid.
    @ObservationIgnored private var stepGeneration = 0
    /// It only turns it off again if the step input has turned on listening.
    @ObservationIgnored private var stepStartedListening = false

    /// Listen through the microphone and add recognized strikes to the writing marker.
    ///
    /// Raw messages never count directly: Without expectation, the `ExpectationFilter` only allows certain
    /// tones through (overtones and overlapping parts are filtered out). Its state is preserved across
    /// blocks. What the app itself plays (preview, screen keyboard, playback) blocks input so that it is not
    /// counted as played.
    func setMicStepInput(_ on: Bool) {
        guard let app, on != micStepInput, !SnapshotRunner.isActive else { return }
        stepGeneration += 1
        let generation = stepGeneration
        let audio = app.audio
        if on {
            micStepInput = true
            Task {
                let started = await audio.ensureListening()
                // Turned off again during startup: no error, but turn off listening that turned on
                // automatically again (otherwise the microphone would remain ownerless). Turned on again in
                // the meantime: the new power-on now handles listening.
                guard generation == stepGeneration, micStepInput else {
                    if started {
                        if micStepInput { stepStartedListening = true } else { audio.stopListening() }
                    }
                    return
                }
                guard audio.isListening else {
                    micStepInput = false
                    editor?.statusMessage = audio.lastError ?? "The microphone could not be started."
                    return
                }
                stepStartedListening = stepStartedListening || started
                let box = StepFilterBox(filter: ExpectationFilter(parameters: audio.judgeParameters(level: learnerLevel)))
                stepSubscription = audio.subscribe { [weak self] events in
                    guard let self else { return }
                    let notes = box.filter.accept(events, expected: [], sounding: audio.heardKeys)
                    guard !notes.isEmpty, !self.stepInputMuted(at: Date()) else { return }
                    for midi in notes { self.editor?.stepInput(midi: midi) }
                }
            }
        } else {
            micStepInput = false
            if let s = stepSubscription { audio.unsubscribe(s) }
            stepSubscription = nil
            if stepStartedListening { audio.stopListening() }
            stepStartedListening = false
        }
    }

    /// Microphone tones won't count until then (the app is currently playing a tone itself).
    @ObservationIgnored private var stepMuteUntil = Date.distantPast

    /// Do not treat the app's own tones as input: preview (until `stepMuteUntil`) and playback of the piece
    /// with a short release tail.
    private func stepInputMuted(at now: Date) -> Bool {
        if now < stepMuteUntil { return true }
        guard let editor else { return false }
        return editor.isPlaying || now.timeIntervalSince(editor.playbackStoppedAt) < 0.5
    }

    /// Filter state across the event blocks (reference for the subscription callback).
    private final class StepFilterBox {
        var filter: ExpectationFilter
        init(filter: ExpectationFilter) { self.filter = filter }
    }

    /// Open practice window: Finish step input and playback so that the game doesn't end up as notes in the
    /// editor in the player.
    func prepareForPractice() {
        setMicStepInput(false)
        editor?.stepInputActive = false
        editor?.stopPlayback()
    }

    /// Saves the piece through the storage service of the library (`LibraryStorage`) as a piece of its own
    /// and reloads the library, so that it appears there immediately.
    /// - Returns: `true` on success; otherwise the error is displayed in the editor (`statusMessage`).
    @discardableResult
    func saveToLibrary() async -> Bool {
        guard let editor else { return false }
        guard !editor.document.notes.isEmpty else {
            editor.statusMessage = "Saving failed: the piece has no notes yet."
            return false
        }
        do {
            let id = try await WorkshopFiles.saveToLibrary(editor.exportScore, existingID: editor.savedLibraryID,
                                                           database: app?.data.database, layout: app?.data.layout)
            editor.savedLibraryID = id
            editor.markSaved()
            editor.statusMessage = "Saved in the library"
            await app?.library.load()
            return true
        } catch {
            editor.statusMessage = "Saving failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            return false
        }
    }

    /// Shows the saved piece in the library.
    func showInLibrary() {
        guard let app, let id = editor?.savedLibraryID else { return }
        app.library.tab = .pieces
        app.library.path = [id]
        app.selectedSection = .library
    }

    func export(_ format: WorkshopFiles.ExportFormat) async {
        guard let editor, !editor.document.notes.isEmpty else { return }
        if let message = await WorkshopFiles.export(editor.exportScore, format: format) { editor.statusMessage = message }
    }

    /// Practice request for the player (free practice of their own piece).
    func practiceRequest() -> PracticeRequest? {
        guard let editor, !editor.document.notes.isEmpty else { return nil }
        let score = editor.exportScore
        var r = PracticeRequest(title: score.title, subtitle: "Own piece from the Workshop", score: score)
        r.helpLevel = AppSettings.defaultHelpLevel
        r.context = .free
        return r
    }

    // MARK: Progress: weekly performance

    func startPerformance(pieceTitle: String) {
        guard let app else { return }
        performanceError = nil
        // An entry, a recording: Finish (and analyze) a running workshop recording first.
        if recorder.isActive { finishRecording() }
        let week = Calendar.pianostride().component(.weekOfYear, from: Date())
        let piece = pieceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = "\(DashboardData.performancePrefix) · Week \(week)" + (piece.isEmpty ? "" : " · \(piece)")
        Task {
            await performance.start(audio: app.audio, recordingsDirectory: app.data.layout?.recordingsDirectory,
                                    purpose: .performance(title: title))
        }
    }

    /// Finish the weekly performance and save it under "Recordings".
    /// - Returns: `true` if it was saved. Otherwise the reason is in the recorder (too short) or in
    ///   `performanceError`, and the sheet stays open.
    func finishPerformance() async -> Bool {
        guard let app, case .performance(let title) = performance.purpose else { return false }
        performanceError = nil
        guard let take = performance.stop(audio: app.audio, latencyMs: 0) else { return false }
        guard let relative = take.keptRelativePath, let db = app.data.database else {
            if let relative = take.keptRelativePath, let dir = app.data.layout?.recordingsDirectory {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(relative))
            }
            performance.reset()
            performanceError = "The recording could not be saved: the data folder is not available right now."
            return false
        }
        do {
            _ = try await db.recordings.insert(
                RecordingRecord(filePath: relative, durationSeconds: take.duration, createdAt: take.createdAt, title: title))
        } catch {
            if let dir = app.data.layout?.recordingsDirectory {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(relative))
            }
            performance.reset()
            performanceError = "The recording could not be saved: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            return false
        }
        performance.reset()
        await reloadDashboard()
        return true
    }

    /// Discards a running weekly performance (nothing is saved) and resets notifications.
    func cancelPerformance() {
        guard let app else { return }
        if performance.isActive { performance.cancel(audio: app.audio) }
        performanceError = nil
    }

    func reloadDashboard() async {
        guard !SnapshotRunner.isActive, let app else { return }
        await app.learning.refreshStats()
        await dashboard.load(database: app.data.database, learning: app.learning)
        let d = dashboard.data
        if let week = d.weeks.last {
            health.checkWeeklyLoad(thisWeek: d.minutesThisWeek, lastWeek: d.minutesLastWeek,
                                   weekKey: "\(week.start.timeIntervalSince1970)")
        }
    }

    func recordingURL(_ item: DashboardData.RecordingItem) -> URL? {
        app?.data.layout?.recordingsDirectory.appendingPathComponent(item.relativePath)
    }

    func deleteRecording(_ item: DashboardData.RecordingItem) async {
        guard let app, let db = app.data.database else { return }
        if let url = recordingURL(item) { try? FileManager.default.removeItem(at: url) }
        _ = try? await db.recordings.delete(id: item.id)
        await dashboard.load(database: db, learning: app.learning)
    }
}
