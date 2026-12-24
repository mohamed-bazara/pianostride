import AVFoundation
import Foundation

// App diagnostic sessions (Settings → Diagnostic Tool).
//
// A session is a folder `Diagnostics/<yyyy-MM-dd_HH-mm-ss>/` with
// - `<sequenz>.caf` per recording (mono, device sample rates),
// - `reference.json` (steps, reference onsets, live log),
// - optional `result.json` (app evaluation) and `Klangvorlagen/` (copied when exporting).
//
// Why in the package? Earlier versions: After finishing and restarting, the recordings in the app were
// “gone,” even though the folder was still on the disk—the app never replayed sessions again. Reloading has
// to deal with older, incomplete, and damaged files; that’s pure file logic, and it’s protected here with
// tests. tools/diag-eval reads the same format.

// MARK: - Reference.json

/// Content of `reference.json`.
///
/// Reading is done with patience: missing fields are assigned default values (older sessions, for example, do
/// not yet know `sustain`, `uncertain`, `mode`, or `counted`), and an unreadable entry in `sequences` costs
/// only that entry. Writing is done with the same keys as before.
public struct DiagnosticReferenceFile: Codable, Sendable, Hashable {
    /// Reference onset (seconds from start of recording).
    public struct Event: Codable, Sendable, Hashable {
        public var midi: Int
        public var onset: Double
        public init(midi: Int, onset: Double) {
            self.midi = midi
            self.onset = onset
        }
    }

    /// A step of a recording at your own pace (seconds from the start of the recording).
    public struct GuidedStep: Codable, Sendable, Hashable {
        /// Expected tones; empty = step without tone (e.g., "Sounds": each counted key is a false alarm).
        public var notes: [Int]
        /// Step shown.
        public var shown: Double
        /// Live recognition has heard all the tones (time of the first); nil = skipped by "Next" or always
        /// nil for a step without a tone.
        public var recognized: Double?
        /// Next step displayed or recording ended.
        public var left: Double

        public init(notes: [Int], shown: Double, recognized: Double?, left: Double) {
            self.notes = notes
            self.shown = shown
            self.recognized = recognized
            self.left = left
        }

        enum CodingKeys: String, CodingKey { case notes, shown, recognized, left }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            notes = try c.decodeIfPresent([Int].self, forKey: .notes) ?? []
            shown = try c.decode(Double.self, forKey: .shown)
            recognized = try c.decodeIfPresent(Double.self, forKey: .recognized)
            left = try c.decodeIfPresent(Double.self, forKey: .left) ?? shown
        }

        /// Step without the expected tone.
        public var expectsNothing: Bool { notes.isEmpty }
    }

    /// A note-to-note event of live detection during recording.
    public struct LiveNote: Codable, Sendable, Hashable {
        public var time: Double
        public var midi: Int
        public var confidence: Float
        public var activation: Float
        public var salience: Float
        public var sustain: Float
        /// Marked as partial by the tracker for this key.
        public var ghostOf: Int?
        public var uncertain: Bool
        /// Which Expectation Filter key in the app counted the event; 0 = not counted (or older recording
        /// without this information).
        public var counted: Int?
        /// Counted, but not expected (“wrong”; a false alarm for "sounds"). nil = not counted.
        public var unexpected: Bool?

        public init(time: Double, midi: Int, confidence: Float, activation: Float, salience: Float,
                    sustain: Float = 0, ghostOf: Int? = nil, uncertain: Bool = false,
                    counted: Int? = nil, unexpected: Bool? = nil) {
            self.time = time
            self.midi = midi
            self.confidence = confidence
            self.activation = activation
            self.salience = salience
            self.sustain = sustain
            self.ghostOf = ghostOf
            self.uncertain = uncertain
            self.counted = counted
            self.unexpected = unexpected
        }

        /// Event with time relative to `origin` (host time of recording start).
        public init(_ e: NoteEvent, origin: Double, counted: Int? = nil, unexpected: Bool? = nil) {
            self.init(time: e.time - origin, midi: e.midi, confidence: e.confidence, activation: e.activation,
                      salience: e.salience, sustain: e.sustain, ghostOf: e.ghostOf, uncertain: e.uncertain,
                      counted: counted, unexpected: unexpected)
        }

        enum CodingKeys: String, CodingKey {
            case time, midi, confidence, activation, salience, sustain, ghostOf, uncertain, counted, unexpected
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = try c.decode(Double.self, forKey: .time)
            midi = try c.decode(Int.self, forKey: .midi)
            confidence = try c.decodeIfPresent(Float.self, forKey: .confidence) ?? 0
            activation = try c.decodeIfPresent(Float.self, forKey: .activation) ?? 0
            salience = try c.decodeIfPresent(Float.self, forKey: .salience) ?? 0
            sustain = try c.decodeIfPresent(Float.self, forKey: .sustain) ?? 0
            ghostOf = try c.decodeIfPresent(Int.self, forKey: .ghostOf)
            uncertain = try c.decodeIfPresent(Bool.self, forKey: .uncertain) ?? false
            counted = try c.decodeIfPresent(Int.self, forKey: .counted)
            unexpected = try c.decodeIfPresent(Bool.self, forKey: .unexpected)
        }

        /// Partial or uncertain - never display as a played or wrong key.
        public var isTentative: Bool { ghostOf != nil || uncertain }
    }

    /// A recorded sequence.
    public struct Sequence: Codable, Sendable, Hashable {
        public var id: String
        public var name: String
        /// File name of the recording in the session folder.
        public var file: String
        public var bpm: Double
        public var sampleRate: Double
        public var toleranceSeconds: Double
        public var firstBeatOffsetSeconds: Double
        public var events: [Event]
        /// "guided" (at one's own pace) or "metronome".
        public var mode: String
        public var guidedSteps: [GuidedStep]?
        public var liveNotes: [LiveNote]

        public init(id: String, name: String, file: String, bpm: Double, sampleRate: Double, toleranceSeconds: Double,
                    firstBeatOffsetSeconds: Double, events: [Event], mode: String, guidedSteps: [GuidedStep]?,
                    liveNotes: [LiveNote]) {
            self.id = id
            self.name = name
            self.file = file
            self.bpm = bpm
            self.sampleRate = sampleRate
            self.toleranceSeconds = toleranceSeconds
            self.firstBeatOffsetSeconds = firstBeatOffsetSeconds
            self.events = events
            self.mode = mode
            self.guidedSteps = guidedSteps
            self.liveNotes = liveNotes
        }

        enum CodingKeys: String, CodingKey {
            case id, name, file, bpm, sampleRate, toleranceSeconds, firstBeatOffsetSeconds, events, mode, guidedSteps, liveNotes
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
            file = try c.decodeIfPresent(String.self, forKey: .file) ?? "\(id).caf"
            bpm = try c.decodeIfPresent(Double.self, forKey: .bpm) ?? 0
            sampleRate = try c.decodeIfPresent(Double.self, forKey: .sampleRate) ?? 0
            toleranceSeconds = try c.decodeIfPresent(Double.self, forKey: .toleranceSeconds) ?? 0.15
            firstBeatOffsetSeconds = try c.decodeIfPresent(Double.self, forKey: .firstBeatOffsetSeconds) ?? 0
            events = (try? c.decodeIfPresent([Event].self, forKey: .events)) ?? []
            guidedSteps = try? c.decodeIfPresent([GuidedStep].self, forKey: .guidedSteps)
            mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? (guidedSteps == nil ? "metronome" : "guided")
            // A broken live log costs only the protocol, not the recording.
            liveNotes = (try? c.decodeIfPresent([Lossy<LiveNote>].self, forKey: .liveNotes))?.compactMap(\.value) ?? []
        }

        public var isGuided: Bool { mode == "guided" && guidedSteps != nil }

        /// Sequence without expected sounds (e.g., “noises”): Anything that counts as a key is a false alarm.
        public var isNoiseCheck: Bool {
            guard let steps = guidedSteps, !steps.isEmpty else { return false }
            return steps.allSatisfy(\.expectsNothing)
        }

        /// Events that the app's Expectation Filter has counted as a played but not expected key (“wrong” or
        /// false alarm). Only recordings from version 3.2 and later log this.
        public var liveFalseAlarms: [LiveNote] { liveNotes.filter { $0.counted != nil && $0.unexpected == true } }
    }

    public var app: String
    public var keyboard: String
    public var inputProfile: String
    public var inputDevice: String
    public var createdAt: Date?
    /// Background noise with which live detection ran (dBFS), and measured latency - so that tools/diag-eval
    /// can calculate exactly with these values.
    public var trackerNoiseFloorDB: Double?
    public var latencyMs: Double?
    public var sequences: [Sequence]
    /// Entries in `sequences` that could not be decoded when reading (will not be written).
    public var unreadableSequences = 0

    public init(app: String = "Pianostride", keyboard: String = "Yamaha PSR-F52", inputProfile: String, inputDevice: String,
                createdAt: Date?, trackerNoiseFloorDB: Double? = nil, latencyMs: Double? = nil, sequences: [Sequence]) {
        self.app = app
        self.keyboard = keyboard
        self.inputProfile = inputProfile
        self.inputDevice = inputDevice
        self.createdAt = createdAt
        self.trackerNoiseFloorDB = trackerNoiseFloorDB
        self.latencyMs = latencyMs
        self.sequences = sequences
    }

    enum CodingKeys: String, CodingKey { case app, keyboard, inputProfile, inputDevice, createdAt, trackerNoiseFloorDB, latencyMs, sequences }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? "Tastenweg"
        keyboard = try c.decodeIfPresent(String.self, forKey: .keyboard) ?? ""
        inputProfile = try c.decodeIfPresent(String.self, forKey: .inputProfile) ?? "microphone"
        inputDevice = try c.decodeIfPresent(String.self, forKey: .inputDevice) ?? ""
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        trackerNoiseFloorDB = try? c.decodeIfPresent(Double.self, forKey: .trackerNoiseFloorDB)
        latencyMs = try? c.decodeIfPresent(Double.self, forKey: .latencyMs)
        let list = (try? c.decodeIfPresent([Lossy<Sequence>].self, forKey: .sequences)) ?? []
        sequences = list.compactMap(\.value)
        unreadableSequences = list.count - sequences.count
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(app, forKey: .app)
        try c.encode(keyboard, forKey: .keyboard)
        try c.encode(inputProfile, forKey: .inputProfile)
        try c.encode(inputDevice, forKey: .inputDevice)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(trackerNoiseFloorDB, forKey: .trackerNoiseFloorDB)
        try c.encodeIfPresent(latencyMs, forKey: .latencyMs)
        try c.encode(sequences, forKey: .sequences)
    }
}

/// Reads an array element; if it fails, it is skipped instead of discarding the entire file.
struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

// MARK: - Sessions on disk

/// State of `reference.json` in a session folder.
public enum DiagnosticReferenceState: String, Sendable, Hashable {
    case ok
    case missing
    /// Present, but no valid JSON in this format.
    case unreadable
}

/// Short description of a saved session (for the "Previous Sessions" list).
public struct DiagnosticSessionSummary: Sendable, Hashable, Identifiable {
    public var id: String { directory.lastPathComponent }
    public var directory: URL
    public var date: Date
    /// Sequences according to reference.json, whose recording is available (file order).
    public var sequenceIDs: [String]
    /// Sequences according to reference.json, whose recording is missing or empty.
    public var missingAudio: [String]
    /// Recordings (CAF) in the folder, without sound templates.
    public var audioFileCount: Int
    public var reference: DiagnosticReferenceState
    public var hasResult: Bool
    /// Occupied space in the folder (including sound templates).
    public var byteCount: Int64

    public init(directory: URL, date: Date, sequenceIDs: [String], missingAudio: [String], audioFileCount: Int,
                reference: DiagnosticReferenceState, hasResult: Bool, byteCount: Int64) {
        self.directory = directory
        self.date = date
        self.sequenceIDs = sequenceIDs
        self.missingAudio = missingAudio
        self.audioFileCount = audioFileCount
        self.reference = reference
        self.hasResult = hasResult
        self.byteCount = byteCount
    }

    /// Nothing in it that is worth downloading or exporting (e.g., interrupted first recording).
    public var isEmpty: Bool { audioFileCount == 0 && sequenceIDs.isEmpty && missingAudio.isEmpty }
}

/// A read session.
public struct DiagnosticSessionContents: Sendable {
    /// A recording with a readable file and entry in reference.json.
    public struct Take: Sendable, Hashable {
        public var sequence: DiagnosticReferenceFile.Sequence
        public var url: URL
        public var duration: Double
        public var sampleRate: Double
        /// File change date (≈ end of recording).
        public var recordedAt: Date?
    }

    public var directory: URL
    public var date: Date
    public var reference: DiagnosticReferenceFile?
    public var referenceState: DiagnosticReferenceState
    public var takes: [Take]
    /// Named in reference.json, recording is missing or unreadable (sequence IDs).
    public var missingAudio: [String]
    /// Recordings in the folder without (readable) entry in reference.json (file names).
    public var unreferencedAudio: [String]
    /// `result.json`, raw (the result type belongs to the app); nil = missing.
    public var resultData: Data?
}

public enum DiagnosticSessionStore {
    /// Subfolder in Application Support/Tastenweg.
    public static let directoryName = "Diagnostics"
    public static let referenceFileName = "reference.json"
    public static let resultFileName = "result.json"
    /// An unreadable reference.json is moved here before the app writes a new one.
    public static let unreadableReferenceFileName = "reference-beschaedigt.json"
    public static let templateFolderName = "Klangvorlagen"
    static let folderDateFormat = "yyyy-MM-dd_HH-mm-ss"

    /// JSON as before (`.prettyPrinted, .sortedKeys`, ISO-8601).
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func formatter(_ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = folderDateFormat
        return f
    }

    /// Folder name of a new session, for example, “2026-10-26_13-45-32” (local time).
    public static func folderName(for date: Date, timeZone: TimeZone = .current) -> String {
        formatter(timeZone).string(from: date)
    }

    /// Date from the folder name (null if the name is not formatted that way).
    public static func date(fromFolderName name: String, timeZone: TimeZone = .current) -> Date? {
        formatter(timeZone).date(from: name)
    }

    /// All sessions in `root` (the "Diagnostics" folder), newest first. Empty folders and loose files are
    /// ignored; a missing `root` results in an empty list.
    public static func list(in root: URL, fileManager fm: FileManager = .default) -> [DiagnosticSessionSummary] {
        let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles])) ?? []
        let sessions = children.compactMap { dir -> DiagnosticSessionSummary? in
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let s = summary(of: dir, fileManager: fm)
            return s.isEmpty ? nil : s
        }
        return sessions.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Short description of a session directory (reads reference.json, only checks if the files are there).
    public static func summary(of dir: URL, fileManager fm: FileManager = .default) -> DiagnosticSessionSummary {
        let (reference, state) = readReference(in: dir, fileManager: fm)
        var present: [String] = [], missing: [String] = []
        for s in reference?.sequences ?? [] {
            if fileSize(dir.appendingPathComponent(s.file), fm) > 0 { present.append(s.id) } else { missing.append(s.id) }
        }
        return DiagnosticSessionSummary(
            directory: dir, date: sessionDate(dir, reference: reference, fileManager: fm),
            sequenceIDs: present, missingAudio: missing, audioFileCount: audioFiles(in: dir, fileManager: fm).count,
            reference: state, hasResult: fm.fileExists(atPath: dir.appendingPathComponent(resultFileName).path),
            byteCount: directorySize(dir, fileManager: fm))
    }

    /// Reads a session. Never throws: Missing or broken files are in the results.
    public static func load(_ dir: URL, fileManager fm: FileManager = .default) -> DiagnosticSessionContents {
        let (reference, state) = readReference(in: dir, fileManager: fm)
        var takes: [DiagnosticSessionContents.Take] = []
        var missing: [String] = []
        var referenced = Set<String>()
        for s in reference?.sequences ?? [] {
            let url = dir.appendingPathComponent(s.file)
            referenced.insert(s.file)
            guard let info = audioInfo(url) else { missing.append(s.id); continue }
            // Each sequence appears only once in the file; for duplicate entries, the last readable one
            // applies.
            takes.removeAll { $0.sequence.id == s.id }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            takes.append(.init(sequence: s, url: url, duration: info.duration, sampleRate: info.sampleRate, recordedAt: modified))
        }
        missing.removeAll { id in takes.contains { $0.sequence.id == id } }
        let unreferenced = audioFiles(in: dir, fileManager: fm).map(\.lastPathComponent).filter { !referenced.contains($0) }.sorted()
        let resultURL = dir.appendingPathComponent(resultFileName)
        return DiagnosticSessionContents(
            directory: dir, date: sessionDate(dir, reference: reference, fileManager: fm), reference: reference,
            referenceState: state, takes: takes, missingAudio: missing, unreferencedAudio: unreferenced,
            resultData: fm.fileExists(atPath: resultURL.path) ? try? Data(contentsOf: resultURL) : nil)
    }

    public static func readReference(in dir: URL, fileManager fm: FileManager = .default) -> (DiagnosticReferenceFile?, DiagnosticReferenceState) {
        let url = dir.appendingPathComponent(referenceFileName)
        guard fm.fileExists(atPath: url.path) else { return (nil, .missing) }
        guard let data = try? Data(contentsOf: url), let r = try? decoder.decode(DiagnosticReferenceFile.self, from: data) else {
            return (nil, .unreadable)
        }
        return (r, .ok)
    }

    /// New reference.json for a folder that already had one: Entries from the old file that do not include
    /// the new one (e.g., sequences that this app version does not know) are retained.
    public static func merged(_ new: DiagnosticReferenceFile, keeping old: DiagnosticReferenceFile?) -> DiagnosticReferenceFile {
        guard let old else { return new }
        var out = new
        let ids = Set(new.sequences.map(\.id))
        out.sequences += old.sequences.filter { !ids.contains($0.id) }
        return out
    }

    /// Moves an unreadable reference.json file to `reference-beschaedigt.json` (an existing backup is
    /// retained) so that the app can write a new one without overwriting data. Returns the backup; nil if
    /// there was nothing to back up.
    @discardableResult
    public static func setAsideUnreadableReference(in dir: URL, fileManager fm: FileManager = .default) throws -> URL? {
        guard readReference(in: dir, fileManager: fm).1 == .unreadable else { return nil }
        let source = dir.appendingPathComponent(referenceFileName)
        var target = dir.appendingPathComponent(unreadableReferenceFileName)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("reference-beschaedigt-\(n).json")
            n += 1
        }
        try fm.moveItem(at: source, to: target)
        return target
    }

    /// Length and sample rate of a recording; nil if the file is missing, empty or unreadable.
    public static func audioInfo(_ url: URL) -> (duration: Double, sampleRate: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.fileFormat.sampleRate
        guard rate > 0, file.length > 0 else { return nil }
        return (Double(file.length) / rate, rate)
    }

    /// Recordings (CAF) directly in the session folder.
    static func audioFiles(in dir: URL, fileManager fm: FileManager) -> [URL] {
        ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "caf" }
    }

    static func fileSize(_ url: URL, _ fm: FileManager) -> Int64 {
        ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func directorySize(_ dir: URL, fileManager fm: FileManager) -> Int64 {
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    /// Date from the folder name, otherwise `createdAt`, otherwise the date the folder was created.
    static func sessionDate(_ dir: URL, reference: DiagnosticReferenceFile?, fileManager fm: FileManager) -> Date {
        if let d = date(fromFolderName: dir.lastPathComponent) { return d }
        if let d = reference?.createdAt { return d }
        let attrs = try? fm.attributesOfItem(atPath: dir.path)
        return (attrs?[.creationDate] as? Date) ?? (attrs?[.modificationDate] as? Date) ?? .distantPast
    }
}

// MARK: - Live recording during recording

/// Logs a diagnostic recording like the app: each note-on event as a `LiveNote`, with the evaluation of the
/// Expectation Filter (stage-0 thresholds). The app evaluates raw events only through this method; partials
/// and uncertain events are never counted as pressed or incorrect keys.
public struct DiagnosticLiveLog: Sendable {
    public private(set) var notes: [DiagnosticReferenceFile.LiveNote] = []
    private var filter: ExpectationFilter
    /// Host time of recording start (times in the log relative to this).
    public let origin: Double

    public init(parameters: JudgeParameters, origin: Double) {
        filter = ExpectationFilter(parameters: parameters)
        self.origin = origin
    }

    /// Logs a block. `expected == nil`: no step active – only log, do not evaluate. An empty set (step
    /// without a note, “noises”) is evaluated: every counted key is a false alarm.
    @discardableResult
    public mutating func record(_ events: [NoteEvent], expected: Set<Int>?, sounding: Set<Int>) -> [ExpectationFilter.Decision] {
        let decisions = expected.map { filter.evaluate(events, expected: $0, sounding: sounding) } ?? []
        for e in events.filter({ $0.kind == .on }).sorted(by: { ($0.time, $0.midi) < ($1.time, $1.midi) }) {
            let d = decisions.first { $0.event == e }
            notes.append(.init(e, origin: origin, counted: d?.counted, unexpected: d?.counted == nil ? nil : d?.unexpected))
        }
        return decisions
    }

    /// Counted events that were not expected (false alarms or wrong keys).
    public var falseAlarms: [DiagnosticReferenceFile.LiveNote] { notes.filter { $0.counted != nil && $0.unexpected == true } }
}

// MARK: - Analysis at your own pace

/// Result of offline analysis of a recording at your own pace.
public struct GuidedDiagnosticScore: Sendable, Hashable {
    public var reference = 0
    public var detected = 0
    public var matched = 0
    public var octaveErrors = 0
    /// Recognized tones in steps without the expected tone (e.g., "sounds") - each a false alarm.
    public var falseAlarms = 0

    public init() {}

    public var precision: Double { detected > 0 ? Double(matched) / Double(detected) : 0 }
    public var recall: Double { reference > 0 ? Double(matched) / Double(reference) : 0 }
    public var f1: Double { precision + recall > 0 ? 2 * precision * recall / (precision + recall) : 0 }
}

public enum DiagnosticScoring {
    /// Every step counts, which expected tones between the display and the next step were detected and which
    /// other tones appear there (once per pitch, so that a repeated attempt does not count as a false alarm).
    /// In steps without the expected tone, *every* detected tone counts. Timing is not evaluated. `latency`
    /// (s) is subtracted from the onsets.
    public static func guided(steps: [DiagnosticReferenceFile.GuidedStep], notes: [DetectedNote], latency: Double) -> GuidedDiagnosticScore {
        var s = GuidedDiagnosticScore()
        for step in steps {
            let window = notes.filter { $0.onset - latency >= step.shown - 0.1 && $0.onset - latency < step.left }
            if step.expectsNothing {
                s.detected += window.count
                s.falseAlarms += window.count
                continue
            }
            let inWindow = Set(window.map(\.midi))
            let expected = Set(step.notes)
            s.reference += expected.count
            let found = expected.filter { e in inWindow.contains(e) || (e < 48 && inWindow.contains(e + 12)) }
            s.matched += found.count
            let explained = Set(found.flatMap { [$0, $0 + 12] })
            let others = inWindow.subtracting(explained)
            s.detected += found.count + others.count
            s.octaveErrors += others.filter { d in expected.contains { abs($0 - d) == 12 } }.count
        }
        return s
    }
}
