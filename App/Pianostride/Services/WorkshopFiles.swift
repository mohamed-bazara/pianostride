import AppKit
import Foundation
import MusicCore
import Persistence

/// Save and export from the Workshop - via the Library's storage service.
///
/// Why not have your own storage path? The Library (`LibraryStorage`) already saves pieces as MusicXML with
/// checksums and knows export dialogs and formats. The workshop uses exactly this service so that a piece in
/// the Library can appear like any import, allowing it to be practiced, simplified, exported, and deleted.
enum WorkshopFiles {
    typealias ExportFormat = LibraryStorage.ExportFormat

    /// Keyword by which the Library recognizes its own pieces from the workshop.
    static let libraryTag = "werkstatt"

    /// Ask for the target (Save dialog) and write the file. Provide a message.
    @MainActor
    static func export(_ score: Score, format: ExportFormat) async -> String? {
        await LibraryStorage.export(score, format: format, suggestedName: score.title)
    }

    /// Stores the piece as its own piece in the Library (new or overwriting).
    ///
    /// - Parameter existingID: entry to be replaced (an own piece that was saved before or opened from the
    ///   library). Origin, license and tags of the entry are kept.
    /// - Returns: the library ID.
    @MainActor
    static func saveToLibrary(_ score: Score, existingID: String?, database: AppDatabase?, layout: StorageLayout?) async throws -> String {
        guard let database, let layout else { throw LibraryStorage.Failure.noStorage }
        var existing: LibraryItemRecord?
        if let existingID { existing = try? await database.library.fetch(existingID) }
        // Only your own entries are overwritten; the pieces supplied remain unchanged.
        if existing?.userImported == false { existing = nil }
        let id = existing?.id ?? UUID().uuidString.lowercased()
        let (filePath, hash) = try LibraryStorage.write(score, id: id, layout: layout)
        let report = ScoreValidator.validate(score)
        var record = existing ?? LibraryItemRecord(
            id: id, title: score.title, composer: score.composer, license: "Own Piece",
            verified: false, difficulty: 1, filePath: filePath, fileHash: hash,
            userImported: true, addedAt: Date(), tags: [libraryTag])
        if existing != nil, let old = existing?.filePath, old != filePath {
            LibraryStorage.remove(relativePath: old, layout: layout)
        }
        record.title = score.title
        record.composer = score.composer ?? record.composer
        record.verified = report.isAutomaticallyVerified
        record.verifiedNote = existing == nil ? "Written in the Workshop" : "Edited in the Workshop"
        record.difficulty = LibraryStorage.estimatedDifficulty(score)
        record.keyName = score.initialKey.displayName
        record.tempo = score.initialTempo.bpm
        record.filePath = filePath
        record.fileHash = hash
        if !record.tags.contains(libraryTag) { record.tags.append(libraryTag) }
        try await database.library.save(record)
        return id
    }
}
