import Content
import Foundation
import Learning
import MusicCore
import Observation
import os
import Persistence
import Practice
import SwiftUI

/// State and flows for: library, import (files, PDF/image OMR), own pieces (library area).
///
/// Sources: included catalog (`ContentLibrary.pieceCatalog`) and own entries (`LibraryRepository`, files
/// under `Library/`). Progress (medals, best scores, repertoire) comes from `PieceProgressRepository`; it is
/// recorded by the player via the `PracticeCoordinator`. The Library only adds the repertoire (Gold →
/// refreshment).
@MainActor
@Observable
final class LibraryCoordinator {
    weak var app: AppModel?

    enum Tab: String, CaseIterable, Identifiable {
        case pieces, popular
        var id: String { rawValue }
        var title: String { self == .pieces ? "Pieces" : "Popular Songs" }
    }

    private(set) var entries: [LibraryEntry] = []
    private(set) var progress: [String: LibraryProgress] = [:]
    private(set) var isLoaded = false
    private(set) var loadError: String?
    @ObservationIgnored private let log = Logger(subsystem: "de.tastenweg", category: "Library")

    var tab: Tab = .pieces
    var filter = LibraryFilter()
    /// Navigation path (piece IDs) of the library.
    var path: [String] = []
    /// Selected version per piece.
    var selectedVariant: [String: String] = [:]
    var importSession: LibraryImportSession?
    /// Short feedback (export, save, error).
    var message: String?
    let playback = LibraryPlayback()

    @ObservationIgnored private var records: [LibraryItemRecord] = []
    @ObservationIgnored private var scoreCache: [String: Score] = [:]
    @ObservationIgnored private var activeGuided: (entryID: String, variantID: String, stage: Int)?

    init() {
        if SnapshotRunner.isActive { loadSnapshotSample() }
    }

    // MARK: Laden

    func load() async {
        guard !SnapshotRunner.isActive else { return }
        let catalog: PieceCatalog?
        do {
            catalog = try ContentLibrary.bundled.pieceCatalog()
            loadError = nil
        } catch {
            catalog = nil
            loadError = (error as? LocalizedError)?.errorDescription ?? "The piece catalog could not be loaded."
        }
        if let db = app?.data.database {
            do {
                records = try await db.library.fetchAll()
            } catch {
                records = []
                log.error("Own imports not readable: \(error.localizedDescription, privacy: .public)")
                if loadError == nil { loadError = "Your own imports could not be loaded right now." }
            }
        }
        entries = Self.makeEntries(catalog: catalog, records: records)
        // Files may have been changed (for example, backed up again in the workshop).
        scoreCache.removeAll()
        await refreshProgress()
        isLoaded = true
    }

    func refreshProgress() async {
        guard let db = app?.data.database else { return }
        let all: [PieceProgressRecord]
        do {
            all = try await db.pieces.fetchAll()
        } catch {
            log.error("Practice progress not readable: \(error.localizedDescription, privacy: .public)")
            return
        }
        var map: [String: LibraryProgress] = [:]
        for r in all { map[r.pieceID, default: LibraryProgress()].records.append(r) }
        progress = map
        // Gold pieces come into the repertoire (FEATURE-SPEC §7) - first refreshment after a week.
        for r in all where r.medal == .gold && !r.inRepertoire {
            _ = try? await db.pieces.setRepertoire(pieceID: r.pieceID, variant: r.variant, inRepertoire: true,
                                                   nextReviewAt: Date().addingTimeInterval(7 * 86_400))
        }
        if all.contains(where: { $0.medal == .gold && !$0.inRepertoire }), let again = try? await db.pieces.fetchAll() {
            var m: [String: LibraryProgress] = [:]
            for r in again { m[r.pieceID, default: LibraryProgress()].records.append(r) }
            progress = m
        }
    }

    static func makeEntries(catalog: PieceCatalog?, records: [LibraryItemRecord]) -> [LibraryEntry] {
        var result: [LibraryEntry] = []
        let templatePrefix = "vorlage:"
        for p in catalog?.pieces ?? [] {
            var variants = p.variants.map {
                LibraryVariant(id: $0.id, name: $0.name, stage: $0.stage, difficulty: $0.difficulty,
                               source: .bundled(pieceID: p.id, variantID: $0.id))
            }
            for r in records where r.tags.contains(templatePrefix + p.id) {
                variants.append(LibraryVariant(id: r.id, name: r.variantName ?? r.title, stage: r.stage, difficulty: r.difficulty,
                                               source: .file(recordID: r.id, relativePath: r.filePath), isOwnSimplification: true))
            }
            result.append(LibraryEntry(id: p.id, title: p.title, composer: p.composer, kind: .piece, variants: variants,
                                       verification: p.verification == .verified ? .verified : .unverified,
                                       source: p.sourceURL, license: p.license, year: p.year))
        }
        let own = records.filter { r in r.userImported && !r.tags.contains { $0.hasPrefix(templatePrefix) } }
        let ids = Set(own.map(\.id))
        for r in own where r.variantOf == nil || !ids.contains(r.variantOf ?? "") {
            var variants = [LibraryVariant(id: "original", name: "Original", stage: r.stage, difficulty: r.difficulty,
                                           source: .file(recordID: r.id, relativePath: r.filePath))]
            for v in own where v.variantOf == r.id {
                variants.append(LibraryVariant(id: v.id, name: v.variantName ?? "Arrangement", stage: v.stage,
                                               difficulty: v.difficulty, source: .file(recordID: v.id, relativePath: v.filePath),
                                               isOwnSimplification: true))
            }
            let recognized = r.tags.contains("omr")
            let verification: LibraryVerification = recognized ? (r.verified ? .userChecked : .recognized)
                : (r.verified ? .automatic : .needsReview)
            result.append(LibraryEntry(id: r.id, title: r.title, composer: r.composer, kind: .imported, variants: variants,
                                       verification: verification, source: r.sourceURL, license: r.license, year: nil,
                                       addedAt: r.addedAt, tags: r.tags.filter { $0 != "import" && $0 != "omr" }))
        }
        return result
    }

    // MARK: Queries

    func entry(_ id: String) -> LibraryEntry? { entries.first { $0.id == id } }
    func progress(for entry: LibraryEntry) -> LibraryProgress { progress[entry.id] ?? LibraryProgress() }

    func record(for entry: LibraryEntry) -> LibraryItemRecord? { records.first { $0.id == entry.id } }

    var filteredEntries: [LibraryEntry] {
        entries.filter { filter.matches($0, progress: progress(for: $0)) }
    }

    var pieces: [LibraryEntry] { filteredEntries.filter { $0.kind == .piece } }
    var imports: [LibraryEntry] {
        filteredEntries.filter { $0.kind == .imported }.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
    }

    /// Repertoire (gold or recorded), due refreshes first.
    var repertoire: [LibraryEntry] {
        let now = Date()
        return entries.filter { progress(for: $0).status == .repertoire }.sorted {
            let a = progress(for: $0), b = progress(for: $1)
            if a.isDue(at: now) != b.isDue(at: now) { return a.isDue(at: now) }
            return (a.nextReview ?? .distantFuture) < (b.nextReview ?? .distantFuture)
        }
    }

    var availableStages: [Int] { Array(Set(entries.flatMap { $0.variants.compactMap(\.stage) })).sorted() }

    func variant(for entry: LibraryEntry) -> LibraryVariant? { entry.variant(id: selectedVariant[entry.id]) }

    /// Score of a version (included: from the catalog; own: MusicXML from `Library/`).
    func score(for entry: LibraryEntry, variant: LibraryVariant) throws -> Score {
        let key = "\(entry.id)#\(variant.id)"
        if let s = scoreCache[key] { return s }
        let s: Score
        switch variant.source {
        case .bundled(let pieceID, let variantID):
            s = try ContentLibrary.bundled.score(pieceID: pieceID, variantID: variantID)
        case .file(_, let path):
            guard let layout = app?.data.layout else { throw LibraryStorage.Failure.noStorage }
            s = try LibraryStorage.load(relativePath: path, layout: layout)
        }
        scoreCache[key] = s
        return s
    }

    func open(_ entry: LibraryEntry, variant: String? = nil) {
        if let variant { selectedVariant[entry.id] = variant }
        tab = .pieces
        path = [entry.id]
    }

    // MARK: Practice

    func practice(_ entry: LibraryEntry, variant: LibraryVariant, mode: Learning.PracticeMode = .wait, hands: HandSelection = .both,
                  measures: ClosedRange<Int>? = nil, tempoPercent: Double = 100, note: String? = nil) {
        playback.stop()
        do {
            let score = try score(for: entry, variant: variant)
            let level = variant.stage ?? max(1, min(8, (variant.difficulty + 1) / 2))
            var r = PracticeRequest(title: entry.title,
                                    subtitle: ([entry.composer, variant.name, note].compactMap { $0 }).joined(separator: " · "),
                                    score: score)
            r.mode = mode
            r.hands = hands
            r.measures = measures
            r.tempoPercent = tempoPercent
            r.targetTempoPercent = 100
            r.level = level
            r.helpLevel = PracticeConfiguration.defaultHelpLevel(level: level)
            r.countInBars = PracticeConfiguration.defaultCountInBars(level: level)
            r.context = .piece(pieceID: entry.id, variant: variant.id)
            r.allowsCustomization = true
            activeGuided = nil
            // In the entire window over the model - regardless of whether the overview, the piece detail or
            // the import is currently open (previously the sheet was attached to the overview: "Practice" in
            // detail did nothing).
            app?.startPractice(r) { [weak self] outcome in self?.finishPractice(outcome, request: r) }
        } catch {
            message = "The sheet music could not be loaded: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    /// After the player: reload progress, check off guided stage, refresh repertoire.
    func finishPractice(_ outcome: PracticeOutcome, request: PracticeRequest) {
        let guided = activeGuided
        activeGuided = nil
        guard !outcome.cancelled, case .piece(let pieceID, let variant) = request.context else { return }
        if let guided, let result = outcome.result, let entry = entry(guided.entryID),
           let v = entry.variants.first(where: { $0.id == guided.variantID }),
           let plan = guidedPlan(for: entry, variant: v), plan.stages.indices.contains(guided.stage),
           plan.stages[guided.stage].isPassed(by: result) {
            markGuidedPassed(entryID: entry.id, variantID: v.id, stage: guided.stage)
        }
        Task { [weak self] in
            // The PracticeCoordinator stores in a queue - read only when it is empty.
            await Task.yield()
            await self?.app?.practice.flush()
            guard let self, let db = self.app?.data.database else { return }
            if let record = try? await db.pieces.fetch(pieceID: pieceID, variant: variant), record.inRepertoire,
               let accuracy = outcome.result?.accuracy {
                let days: Double = accuracy >= 0.96 ? 21 : (accuracy >= 0.9 ? 10 : 3)
                _ = try? await db.pieces.scheduleReview(pieceID: pieceID, variant: variant,
                                                        at: Date().addingTimeInterval(days * 86_400))
            }
            await self.refreshProgress()
        }
    }

    // MARK: Guided practice

    func guidedPlan(for entry: LibraryEntry, variant: LibraryVariant) -> GuidedPlan? {
        guard let s = try? score(for: entry, variant: variant), !s.measures.isEmpty else { return nil }
        return SectionPlanner.guidedPlan(for: s)
    }

    /// Belongs to the profile (`ProfileSession.perProfilePrefixes`).
    private func guidedKey(_ entryID: String, _ variantID: String) -> String {
        ProfileSession.key("library.guided.\(entryID).\(variantID)")
    }

    func guidedPassed(entryID: String, variantID: String) -> Set<Int> {
        Set(UserDefaults.standard.array(forKey: guidedKey(entryID, variantID)) as? [Int] ?? [])
    }

    private func markGuidedPassed(entryID: String, variantID: String, stage: Int) {
        guard !SnapshotRunner.isActive else { return }
        var s = guidedPassed(entryID: entryID, variantID: variantID)
        s.insert(stage)
        UserDefaults.standard.set(Array(s).sorted(), forKey: guidedKey(entryID, variantID))
        guidedRevision += 1
    }

    /// Changes when a step of the guided practice was completed (for the display).
    private(set) var guidedRevision = 0

    func resetGuided(entryID: String, variantID: String) {
        UserDefaults.standard.removeObject(forKey: guidedKey(entryID, variantID))
        guidedRevision += 1
    }

    func startGuided(_ entry: LibraryEntry, variant: LibraryVariant, stage index: Int) {
        guard let plan = guidedPlan(for: entry, variant: variant), plan.stages.indices.contains(index) else { return }
        let stage = plan.stages[index]
        practice(entry, variant: variant, mode: stage.mode, hands: stage.hands, measures: stage.measures,
                 tempoPercent: stage.tempoPercent,
                 note: LibraryText.guidedStageTitle(stage, score: try? score(for: entry, variant: variant)))
        activeGuided = (entry.id, variant.id, index)
    }

    // MARK: Listen to

    func listen(_ entry: LibraryEntry, variant: LibraryVariant, hands: HandSelection = .both) {
        if playback.isPlaying { playback.stop(); return }
        guard let app, let s = try? score(for: entry, variant: variant) else { return }
        playback.play(s, hands: hands, label: hands == .both ? "Whole Piece" : LibraryText.handName(hands), engine: app.audio.engine)
    }

    // MARK: Simplify

    /// Creates a simplified version (fitted to 61 keys, with suggested fingerings) and saves it as a variant
    /// of its own.
    func simplify(_ entry: LibraryEntry, variant: LibraryVariant, level: SimplificationLevel) async {
        let name = variant.isOwnSimplification || variant.id == "original" ? LibraryText.simplificationName(level)
            : "\(LibraryText.simplificationName(level)) (from “\(variant.name)”)"
        await saveDerived(entry, from: variant, name: name, note: "Simplified from “\(variant.name)”", tag: "vereinfacht") { base in
            let s = ScoreTransform.fittedToKeyboard(ScoreTransform.simplified(base, level: level)).0
            return FingeringSuggester.appliedToAllStaves(s)
        }
    }

    /// Octave a version to the 61 keys of the PSR-F52 and save it as a new version.
    func adaptToKeyboard(_ entry: LibraryEntry, variant: LibraryVariant) async {
        await saveDerived(entry, from: variant, name: "61 keys (from “\(variant.name)”)",
                          note: "Adapted to 61 keys", tag: "61-tasten") { ScoreTransform.fittedToKeyboard($0).0 }
    }

    /// Stores a derived version as its own library entry (MusicXML file).
    private func saveDerived(_ entry: LibraryEntry, from variant: LibraryVariant, name: String, note: String, tag: String,
                             transform: (Score) -> Score) async {
        guard let db = app?.data.database, let layout = app?.data.layout else {
            message = LibraryStorage.Failure.noStorage.errorDescription
            return
        }
        do {
            var s = transform(try score(for: entry, variant: variant))
            s.title = entry.title
            let id = UUID().uuidString.lowercased()
            let (filePath, hash) = try LibraryStorage.write(s, id: id, layout: layout)
            let report = ScoreValidator.validate(s)
            let record = LibraryItemRecord(
                id: id, title: entry.title, composer: entry.composer, sourceURL: entry.source, license: entry.license,
                verified: report.isAutomaticallyVerified, verifiedNote: note,
                difficulty: max(1, min(variant.difficulty, LibraryStorage.estimatedDifficulty(s))),
                stage: variant.stage, keyName: LibraryText.keyName(s.initialKey), tempo: s.initialTempo.bpm,
                filePath: filePath, fileHash: hash, variantOf: entry.kind == .imported ? entry.id : nil,
                variantName: name, userImported: true, addedAt: Date(),
                tags: entry.kind == .piece ? ["vorlage:\(entry.id)", tag] : [tag])
            try await db.library.save(record)
            await load()
            selectedVariant[entry.id] = id
            message = "New version “\(name)” saved."
        } catch {
            message = "Saving the version failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    // MARK: Export

    func export(_ entry: LibraryEntry, variant: LibraryVariant, format: LibraryStorage.ExportFormat) async {
        do {
            let s = try score(for: entry, variant: variant)
            let suffix = entry.variants.count > 1 ? " – \(variant.name)" : ""
            if let text = await LibraryStorage.export(s, format: format, suggestedName: entry.title + suffix) { message = text }
        } catch {
            message = "Export failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    // MARK: Delete

    /// Removes a personal import along with its own simplifications (files and entries). The practice
    /// progress remains preserved in the statistics.
    func delete(_ entry: LibraryEntry) async {
        guard entry.kind == .imported, let db = app?.data.database else { return }
        let layout = app?.data.layout
        var failed = false
        for v in entry.variants {
            guard case .file(let id, let path) = v.source else { continue }
            do {
                try await db.library.delete(id)
                // Only delete the file when the entry is safely gone - otherwise, an entry will remain
                // without a file.
                if let layout { LibraryStorage.remove(relativePath: path, layout: layout) }
            } catch {
                failed = true
                log.error("Import not deleted: \(error.localizedDescription, privacy: .public)")
            }
        }
        if !failed { path = [] }
        await load()
        message = failed ? "“\(entry.title)” could not be removed completely. Please try again."
                         : "“\(entry.title)” was removed from the library."
    }

    /// Removes an automatically generated simplification.
    func deleteVariant(_ entry: LibraryEntry, variant: LibraryVariant) async {
        guard variant.isOwnSimplification, case .file(let id, let path) = variant.source,
              let db = app?.data.database else { return }
        do {
            try await db.library.delete(id)
        } catch {
            log.error("Simplification not deleted: \(error.localizedDescription, privacy: .public)")
            message = "The simplification could not be removed. Please try again."
            return
        }
        if let layout = app?.data.layout { LibraryStorage.remove(relativePath: path, layout: layout) }
        selectedVariant[entry.id] = nil
        scoreCache["\(entry.id)#\(variant.id)"] = nil
        await load()
    }

    // MARK: Import

    func beginImport(prefillTitle: String? = nil) {
        playback.stop()
        importSession = makeSession(prefillTitle: prefillTitle)
    }

    func beginImport(urls: [URL]) {
        let session = makeSession()
        importSession = session
        session.load(urls: urls)
    }

    func beginPasteImport() {
        let session = makeSession()
        importSession = session
        session.loadPasteboard()
    }

    /// New import session. Each loaded source (file selection, saving, temporary storage – also in the import
    /// dialog itself) triggers the duplicate check.
    private func makeSession(prefillTitle: String? = nil) -> LibraryImportSession {
        let session = LibraryImportSession(prefillTitle: prefillTitle)
        session.onSourceLoaded = { [weak self] s in self?.checkDuplicate(s) }
        return session
    }

    /// Check in the background whether the same file has already been imported (source checksum).
    func checkDuplicate(_ session: LibraryImportSession) {
        let hash = session.sourceHash
        guard !hash.isEmpty else { return }
        Task { [weak self] in
            guard let db = self?.app?.data.database,
                  let existing = try? await db.library.item(withFileHash: hash),
                  session.sourceHash == hash else { return }
            session.duplicateTitle = existing.title
        }
    }

    /// The validated piece takes over: MusicXML from `Library/<uuid>.musicxml` + library entry.
    @discardableResult
    func saveImport(_ session: LibraryImportSession) async -> Bool {
        guard let db = app?.data.database, let layout = app?.data.layout else {
            session.fail(LibraryStorage.Failure.noStorage.errorDescription ?? "")
            return false
        }
        guard let s = session.finalScore() else { return false }
        session.playback.stop()
        session.phase = .saving
        do {
            let id = UUID().uuidString.lowercased()
            let (filePath, fileHash) = try LibraryStorage.write(s, id: id, layout: layout)
            let report = ScoreValidator.validate(s)
            let recognized = session.origin.isRecognized
            let verified = recognized ? session.userChecked : report.isAutomaticallyVerified
            let note = recognized ? (session.userChecked ? "checked by me" : "recognized from image – unchecked") : LibraryText.reportSummary(report)
            func clean(_ t: String) -> String? {
                let v = t.trimmingCharacters(in: .whitespacesAndNewlines)
                return v.isEmpty ? nil : v
            }
            let record = LibraryItemRecord(
                id: id, title: s.title, composer: s.composer, sourceURL: clean(session.sourceText),
                license: clean(session.rightsNote), verified: verified, verifiedNote: note,
                difficulty: LibraryStorage.estimatedDifficulty(s), stage: nil,
                keyName: LibraryText.keyName(s.initialKey), tempo: s.initialTempo.bpm, filePath: filePath,
                fileHash: session.sourceHash.isEmpty ? fileHash : session.sourceHash,
                userImported: true, addedAt: Date(), tags: recognized ? ["import", "omr"] : ["import"])
            try await db.library.save(record)
            await load()
            importSession = nil
            tab = .pieces
            path = [id]
            message = "“\(s.title)” is now in your library."
            return true
        } catch {
            session.fail("Saving failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            return false
        }
    }

    // MARK: Sample state (Snapshots)

    private func loadSnapshotSample() {
        let catalog = try? ContentLibrary.bundled.pieceCatalog()
        let now = Date()
        func rec(_ id: String, _ title: String, composer: String?, omr: Bool, verified: Bool, days: Double,
                 difficulty: Int) -> LibraryItemRecord {
            LibraryItemRecord(id: id, title: title, composer: composer, sourceURL: omr ? "Photo from the music book" : "musescore.com (bought)",
                              license: omr ? "own music book" : "bought", verified: verified,
                              verifiedNote: omr ? (verified ? "checked by me" : "recognized from image – unchecked") : "checked automatically",
                              difficulty: difficulty, stage: nil, keyName: "C major", tempo: 90,
                              filePath: "\(id).musicxml", fileHash: id, userImported: true,
                              addedAt: now.addingTimeInterval(-days * 86_400), tags: omr ? ["import", "omr"] : ["import"])
        }
        records = [
            rec("sample-comptine", "Comptine d'un autre été (Beginning)", composer: "Yann Tiersen", omr: true, verified: false,
                days: 1, difficulty: 5),
            rec("sample-river", "River Flows in You (easy)", composer: "Yiruma", omr: false, verified: true, days: 6,
                difficulty: 4),
            rec("sample-scan", "Étude No. 3 (Scan)", composer: nil, omr: true, verified: true, days: 12, difficulty: 3),
        ]
        entries = Self.makeEntries(catalog: catalog, records: records)
        // Your own imports show known notes in the snapshot (no files needed).
        if let menuett = try? ContentLibrary.bundled.score(pieceID: "menuett-g") {
            for r in records { scoreCache["\(r.id)#original"] = menuett }
        }
        func p(_ id: String, _ variant: String, _ medal: Medal, _ acc: Double, _ tempo: Int, repertoire: Bool = false,
               last: Double? = 2, next: Double? = nil) -> PieceProgressRecord {
            PieceProgressRecord(pieceID: id, variant: variant, medal: medal, bestAccuracy: acc, bestTiming: acc - 0.06,
                                bestTempoPercent: tempo, inRepertoire: repertoire,
                                lastPracticedAt: last.map { now.addingTimeInterval(-$0 * 86_400) },
                                nextReviewAt: next.map { now.addingTimeInterval($0 * 86_400) })
        }
        let sample = [
            p("ode-an-die-freude", "rh-einfach", .gold, 0.98, 100, repertoire: true, last: 9, next: -1),
            p("ode-an-die-freude", "beidhaendig", .bronze, 0.88, 80),
            p("hot-cross-buns", "c", .gold, 0.99, 100, repertoire: true, last: 4, next: 6),
            p("haenschen-klein", "rh", .silver, 0.93, 100, last: 1),
            p("mary-lamm", "rh", .noMedal, 0.71, 70, last: 3),
            p("sample-river", "original", .bronze, 0.84, 75, last: 1),
        ]
        for r in sample { progress[r.pieceID, default: LibraryProgress()].records.append(r) }
        selectedVariant["ode-an-die-freude"] = "beidhaendig"
        isLoaded = true
    }
}
