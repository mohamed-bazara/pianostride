import Foundation
import MusicCore

/// Sound templates for the 61-key calibration under `StorageLayout.calibrationDirectory`: a subdirectory for
/// each input device, containing `<midi>.caf` for each key.
public enum CalibrationTemplateFolders {
    /// What `adoptAggregateFolders` did.
    public enum Adoption: Equatable, Sendable {
        /// Copies missing templates into the device's folder (nothing overwritten, source remains).
        case copied(from: String, templates: Int)
    }

    /// Keys with sound template in `directory` (files `<midi>.caf`, MIDI 36…96).
    public static func templateKeys(in directory: URL, fileManager: FileManager = .default) -> Set<Int> {
        guard let files = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        return Set(files.compactMap { $0.hasSuffix(".caf") ? Int($0.dropLast(4)) : nil }.filter(KeyboardRange.contains))
    }

    /// Copies sound templates from folders of per-process aggregates into the device's `folderName` folder.
    ///
    /// Why? The sound calibration is always recorded while listening; until Earlier versions, the folder was
    /// then named after the engine's aggregate ("CADefaultDeviceAggregate-<PID>-0"), so it was different with
    /// every start. After restarting, the app no longer saw the recordings ("0 of 61 keys").
    ///
    /// If the folder of the device has fewer templates than the most complete aggregate folder (on a tie, the
    /// one with the latest recording), the missing keys are copied from there into the folder of the device
    /// (created if needed); existing recordings are not touched.
    ///
    /// Copy instead of move, as with the profiles (`CalibrationRepository.activeAdoptingAggregateProfiles`):
    /// If the app starts with a different input device (headset) after the update, this device would
    /// otherwise receive the recordings, and the correct device would no longer find anything later (Review
    /// Round 9). Nothing is deleted. A second call for the same device does not change anything.
    @discardableResult
    public static func adoptAggregateFolders(in calibrationDirectory: URL, into folderName: String,
                                             fileManager: FileManager = .default) throws -> Adoption? {
        guard !CalibrationRepository.isProcessAggregate(uid: folderName) else { return nil }
        try StorageLayout.validateRelativePath(folderName)
        let names = (try? fileManager.contentsOfDirectory(atPath: calibrationDirectory.path)) ?? []
        var best: (name: String, keys: Set<Int>, newest: Date)?
        for name in names.sorted() where CalibrationRepository.isProcessAggregate(uid: name) {
            let dir = calibrationDirectory.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let keys = templateKeys(in: dir, fileManager: fileManager)
            guard !keys.isEmpty else { continue }
            let newest = keys.compactMap { key in
                (try? fileManager.attributesOfItem(atPath: dir.appendingPathComponent("\(key).caf").path))?[.modificationDate] as? Date
            }.max() ?? .distantPast
            if let b = best, keys.count < b.keys.count || (keys.count == b.keys.count && newest <= b.newest) { continue }
            best = (name, keys, newest)
        }
        guard let best else { return nil }
        let target = calibrationDirectory.appendingPathComponent(folderName, isDirectory: true)
        let existing = templateKeys(in: target, fileManager: fileManager)
        guard best.keys.count > existing.count else { return nil }
        let source = calibrationDirectory.appendingPathComponent(best.name, isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        let missing = best.keys.subtracting(existing).sorted()
        for key in missing {
            try fileManager.copyItem(at: source.appendingPathComponent("\(key).caf"),
                                     to: target.appendingPathComponent("\(key).caf"))
        }
        return .copied(from: best.name, templates: missing.count)
    }
}
