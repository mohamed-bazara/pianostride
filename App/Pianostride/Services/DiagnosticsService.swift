import AppKit
import Foundation
import MusicCore
import Observation
import Persistence
import Recognition
import SoundEngine
import UniformTypeIdentifiers

/// A step of a recording at your own pace or a tone of the live log - format of `reference.json`
/// (PianostrideKit, `DiagnosticReferenceFile`; tools/diag-eval reads the same).
typealias GuidedStep = DiagnosticReferenceFile.GuidedStep
typealias LiveNote = DiagnosticReferenceFile.LiveNote

/// Test sequence of the diagnostic tool (see the synthetic scenarios in PROTOTYPE-RECOGNITION.md).
///
/// Why different tempos than in the synthetic tests? There, a machine plays 10 notes per second; here, a
/// human plays according to a metronome. The results are the same, with tempos chosen so that even a beginner
/// with some practice can keep up.
struct DiagnosticSequence: Identifiable, Hashable, Sendable {
    struct Step: Hashable, Sendable {
        var notes: [Int]
        /// Duration in beats until the next step.
        var beats: Double
    }

    let id: String
    let name: String
    let detail: String
    let bpm: Double
    let steps: [Step]
    var countInBeats = 4

    var beatSeconds: Double { 60 / bpm }
    var countInSeconds: Double { Double(countInBeats) * beatSeconds }

    /// Onset time of every step from the first played beat (seconds).
    var stepOnsets: [Double] {
        var t = 0.0
        return steps.map { s in defer { t += s.beats * beatSeconds }; return t }
    }

    var playSeconds: Double { steps.reduce(0) { $0 + $1.beats } * beatSeconds }

    /// Reference (key, use from the first strike).
    var reference: [(midi: Int, onset: Double)] {
        zip(steps, stepOnsets).flatMap { s, t in s.notes.map { ($0, t) } }
    }

    /// Tolerance of the evaluation: human play, but never more than half the distance between two steps.
    var tolerance: Double {
        let iois = steps.map { $0.beats * beatSeconds }
        return min(0.15, 0.45 * (iois.min() ?? 1))
    }

    var noteCount: Int { steps.reduce(0) { $0 + $1.notes.count } }

    /// No expected sounds (“noise”): Anything that is recognized as a key is a false alarm.
    var isNoiseCheck: Bool { !steps.isEmpty && steps.allSatisfy(\.notes.isEmpty) }

    /// "Sounds": as long as everyday sounds are made; the recording ends no later than `noiseMaxSeconds`.
    static let noiseTargetSeconds = 30.0
    static let noiseMaxSeconds = 120.0

    static let all: [DiagnosticSequence] = {
        let scaleUp = [60, 62, 64, 65, 67, 69, 71, 72, 74, 76, 77, 79, 81, 83, 84]
        let scale = scaleUp + scaleUp.reversed().dropFirst()
        let triads: [[Int]] = [[60, 64, 67], [65, 69, 72], [67, 71, 74], [57, 60, 64], [62, 65, 69], [64, 67, 71],
                               [48, 52, 55], [55, 59, 62], [53, 57, 60], [60, 63, 67], [72, 76, 79]]
        let progression: [[Int]] = [[36, 48, 60, 64, 67], [43, 55, 59, 62, 67], [45, 57, 60, 64, 69], [41, 53, 60, 65, 69]]
        var repeated: [Step] = []
        for m in [60, 67, 48] {
            repeated += Array(repeating: Step(notes: [m], beats: 0.5), count: 6)
            repeated[repeated.count - 1].beats = 2
        }
        // Ode to Joy (Beethoven, public domain): Melody RH, LH half notes.
        let melody: [(Int, Double)] = [(64, 1), (64, 1), (65, 1), (67, 1), (67, 1), (65, 1), (64, 1), (62, 1),
                                       (60, 1), (60, 1), (62, 1), (64, 1), (64, 1.5), (62, 0.5), (62, 2)]
        let bass = [48, 55, 48, 55, 45, 52, 43, 50]
        var melodySteps: [Step] = []
        var beat = 0.0
        for (m, b) in melody {
            var notes = [m]
            if beat.truncatingRemainder(dividingBy: 2) == 0, Int(beat / 2) < bass.count { notes.insert(bass[Int(beat / 2)], at: 0) }
            melodySteps.append(Step(notes: notes, beats: b))
            beat += b
        }
        return [
            .init(id: "einzeltoene", name: "Single notes C2–C7", detail: "Every third key from bottom to top",
                  bpm: 90, steps: stride(from: 36, through: 96, by: 3).map { Step(notes: [$0], beats: 2) }),
            .init(id: "tiefe-lage", name: "Low Range C2–E3", detail: "All keys of the lowest range, chromatically",
                  bpm: 90, steps: (36...52).map { Step(notes: [$0], beats: 2) }),
            .init(id: "dreiklaenge", name: "Triads", detail: "Eleven triads, both ranges",
                  bpm: 80, steps: triads.map { Step(notes: $0, beats: 2) }),
            .init(id: "akkorde-bass", name: "Chords with Bass", detail: "Left hand octave, right hand triad (I–V–vi–IV, twice)",
                  bpm: 72, steps: (progression + progression).map { Step(notes: $0, beats: 2) }),
            .init(id: "tonleiter-langsam", name: "Scale, Slow", detail: "C major, two octaves up and down, quarter notes",
                  bpm: 60, steps: scale.map { Step(notes: [$0], beats: 1) }),
            .init(id: "tonleiter-mittel", name: "Scale, Medium", detail: "C major, eighth notes",
                  bpm: 72, steps: scale.map { Step(notes: [$0], beats: 0.5) }),
            .init(id: "tonleiter-schnell", name: "Scale, Fast", detail: "C major, eighth notes",
                  bpm: 112, steps: scale.map { Step(notes: [$0], beats: 0.5) }),
            .init(id: "repetitionen", name: "Repeated Notes", detail: "C4, G4, C3 six times each in eighth notes",
                  bpm: 90, steps: repeated),
            .init(id: "melodie-begleitung", name: "Melody + Accompaniment", detail: "Ode to Joy, half notes in the left hand",
                  bpm: 80, steps: melodySteps),
            // Everyday noises must not count as “played” keys in a lesson. This
            // sequence measures how often everyday sounds are recognized as sound—without anyone playing.
            .init(id: "geraeusche", name: "Noises", detail: "About 30 seconds of everyday noise, without playing",
                  bpm: 60, steps: [Step(notes: [], beats: noiseTargetSeconds)]),
        ]
    }()
}

/// A recording of a test sequence.
struct DiagnosticTake: Identifiable, Hashable, Sendable {
    var id: String { sequence.id }
    var sequence: DiagnosticSequence
    var url: URL
    var sampleRate: Double
    var duration: Double
    /// Time of the first played beat relative to the start of recording.
    var firstBeatOffset: Double
    var recordedAt: Date
    /// Recording at one's own pace: steps with times (nil = recorded with a metronome).
    var guided: [GuidedStep]?
    var liveNotes: [LiveNote]
    /// Reference onsets from the start of recording (metronome) - saved so that a reloaded recording is
    /// properly evaluated even if the sequence changes in a later version.
    var referenceEvents: [DiagnosticReferenceFile.Event]
    var tolerance: Double

    init(sequence: DiagnosticSequence, url: URL, sampleRate: Double, duration: Double, firstBeatOffset: Double,
         recordedAt: Date, guided: [GuidedStep]? = nil, liveNotes: [LiveNote] = [],
         referenceEvents: [DiagnosticReferenceFile.Event]? = nil, tolerance: Double? = nil) {
        self.sequence = sequence
        self.url = url
        self.sampleRate = sampleRate
        self.duration = duration
        self.firstBeatOffset = firstBeatOffset
        self.recordedAt = recordedAt
        self.guided = guided
        self.liveNotes = liveNotes
        self.referenceEvents = referenceEvents
            ?? sequence.reference.map { .init(midi: $0.midi, onset: $0.onset + firstBeatOffset) }
        self.tolerance = tolerance ?? sequence.tolerance
    }

    var reference: [(midi: Int, onset: Double)] { referenceEvents.map { ($0.midi, $0.onset) } }

    var isNoiseCheck: Bool { guided.map { !$0.isEmpty && $0.allSatisfy(\.expectsNothing) } ?? false }

    /// Notes that live detection counted as played during recording but not expected to be played.
    var liveFalseAlarms: [LiveNote] { liveNotes.filter { $0.counted != nil && $0.unexpected == true } }

    /// Entry for reference.json.
    var referenceEntry: DiagnosticReferenceFile.Sequence {
        .init(id: id, name: sequence.name, file: url.lastPathComponent, bpm: sequence.bpm, sampleRate: sampleRate,
              toleranceSeconds: tolerance, firstBeatOffsetSeconds: firstBeatOffset,
              events: guided.map { steps in
                  steps.flatMap { s in s.notes.map { .init(midi: $0, onset: s.recognized ?? s.shown) } }
              } ?? referenceEvents,
              mode: guided == nil ? "metronome" : "guided", guidedSteps: guided, liveNotes: liveNotes)
    }
}

/// Analysis of a recording.
struct DiagnosticResult: Identifiable, Hashable, Sendable, Codable {
    var id: String
    var name: String
    var reference: Int
    var detected: Int
    var matched: Int
    var octaveErrors: Int
    var precision: Double
    var recall: Double
    var f1: Double
    var meanOnsetErrorMs: Double
    var maxOnsetErrorMs: Double
    var toleranceMs: Double
    var latencyMs: Double
    var detectedNotes: [DetectedNote]
    /// "Sounds": no expected tones; precision/recall/F1 are then meaningless.
    var noiseCheck: Bool? = nil
    /// Offline (Basic Pitch) recognized notes in steps without the expected pitch.
    var falseAlarms: Int? = nil
    /// Notes counted as a key during live recording (as in a lesson).
    var liveFalseAlarms: Int? = nil

    var isNoiseCheck: Bool { noiseCheck == true }
}

/// Diagnostic tool: guides through test sequences, records them (CAF), evaluates offline, exports.
///
/// Sessions remain on the board (`Diagnostics/<Datum>`). Earlier versions: After ending and restarting, the
/// session in the app was “gone” and could no longer be exported – that’s why the diagnosis, when opened,
/// reloads the last session and offers earlier ones for loading, exporting, and deleting.
@MainActor
@Observable
final class DiagnosticsService {
    enum Phase: Equatable {
        case idle
        case countIn(Int)
        case playing(step: Int)
        /// Own pace: the app waits for the notes of the step; `heard` = already heard.
        case waiting(step: Int, heard: Set<Int>)
        /// "Sounds": Seconds since start and tones counted as a key so far (MIDI, in order).
        case noise(seconds: Int, alarms: [Int])
        case finishing
    }

    /// Operation at your own pace during recording.
    enum GuidedRequest { case next, finish }

    /// Where the opened session comes from.
    enum SessionOrigin: Equatable {
        /// New session (the folder is created with the first recording).
        case fresh
        /// Automatically reloaded when opening the diagnosis.
        case restored
        /// Loaded from the user's list.
        case opened
    }

    /// Record at your own pace (standard): The app shows a step and waits until it hears it. Earlier versions:
    /// With a metronome, a beginner didn't have time to find the keys.
    var guidedMode = true

    weak var coordinator: OnboardingCoordinator?
    var app: AppModel? { coordinator?.app }

    private(set) var recordingID: String?
    private(set) var phase: Phase = .idle
    private(set) var takes: [String: DiagnosticTake] = [:]
    private(set) var results: [String: DiagnosticResult] = [:]
    private(set) var isEvaluating = false
    private(set) var evaluationProgress = 0.0
    private(set) var errorText: String?
    private(set) var exportMessage: String?
    private(set) var sessionDirectory: URL?
    /// For display in the snapshot/report.
    var sessionDate = Date()
    private(set) var sessionOrigin: SessionOrigin = .fresh
    /// Notes about the loaded session (missing or damaged files).
    private(set) var sessionNotes: [String] = []
    /// Saved sessions, newest first.
    private(set) var sessions: [DiagnosticSessionSummary] = []
    private(set) var isLoadingSession = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var guidedRequest: GuidedRequest?
    /// Once per app launch: reload the last session when opening the diagnosis.
    @ObservationIgnored private var didAttemptRestore = false

    var orderedTakes: [DiagnosticTake] { DiagnosticSequence.all.compactMap { takes[$0.id] } }
    var orderedResults: [DiagnosticResult] { DiagnosticSequence.all.compactMap { results[$0.id] } }

    /// Entry of the opened session in `sessions` (nil = new session without folder).
    var currentSession: DiagnosticSessionSummary? {
        guard let dir = sessionDirectory else { return nil }
        return sessions.first { $0.id == dir.lastPathComponent }
    }

    func isCurrent(_ s: DiagnosticSessionSummary) -> Bool { s.id == sessionDirectory?.lastPathComponent }

    // MARK: Sessions

    /// When opening the diagnosis: refresh the list and, once per app start, reload the last session if
    /// nothing has been opened yet. A new session is available only upon request.
    func prepare() async {
        await refreshSessions()
        guard !didAttemptRestore else { return }
        didAttemptRestore = true
        guard sessionDirectory == nil, takes.isEmpty, recordingID == nil, let latest = sessions.first else { return }
        await open(latest, origin: .restored)
    }

    func refreshSessions() async {
        guard let root = try? diagnosticsRoot() else { return }
        sessions = await Task.detached(priority: .userInitiated) { DiagnosticSessionStore.list(in: root) }.value
    }

    /// Loads a saved session (recordings, steps, live log, and, if applicable, the analysis).
    func open(_ summary: DiagnosticSessionSummary, origin: SessionOrigin = .opened) async {
        guard recordingID == nil, !isEvaluating, !isLoadingSession else { return }
        isLoadingSession = true
        defer { isLoadingSession = false }
        let dir = summary.directory
        let contents = await Task.detached(priority: .userInitiated) { DiagnosticSessionStore.load(dir) }.value
        guard recordingID == nil else { return }
        apply(contents, origin: origin)
    }

    private func apply(_ c: DiagnosticSessionContents, origin: SessionOrigin) {
        var restored: [String: DiagnosticTake] = [:]
        var foreign: [String] = []
        for t in c.takes {
            let s = t.sequence
            guard let seq = DiagnosticSequence.all.first(where: { $0.id == s.id }) else { foreign.append(s.name); continue }
            restored[seq.id] = DiagnosticTake(
                sequence: seq, url: t.url, sampleRate: t.sampleRate, duration: t.duration,
                firstBeatOffset: s.firstBeatOffsetSeconds, recordedAt: t.recordedAt ?? c.date,
                guided: s.isGuided ? s.guidedSteps : nil, liveNotes: s.liveNotes,
                referenceEvents: s.isGuided ? nil : s.events, tolerance: s.toleranceSeconds > 0 ? s.toleranceSeconds : nil)
        }
        takes = restored
        results = Self.decodeResults(c.resultData, takes: restored)
        sessionDirectory = c.directory
        sessionDate = c.date
        sessionOrigin = origin
        sessionNotes = Self.notes(for: c, foreign: foreign)
        exportMessage = nil
        errorText = nil
    }

    /// Read result.json carefully; results for recordings that were re-recorded after evaluation (or are
    /// missing) are omitted.
    private static func decodeResults(_ data: Data?, takes: [String: DiagnosticTake]) -> [String: DiagnosticResult] {
        guard let data, let file = try? DiagnosticSessionStore.decoder.decode(LenientResultFile.self, from: data) else { return [:] }
        var out: [String: DiagnosticResult] = [:]
        for r in file.results {
            guard let t = takes[r.id] else { continue }
            if let created = file.createdAt, t.recordedAt > created.addingTimeInterval(1) { continue }
            out[r.id] = r
        }
        return out
    }

    private static func notes(for c: DiagnosticSessionContents, foreign: [String]) -> [String] {
        var notes: [String] = []
        let audio = c.unreferencedAudio.count
        switch c.referenceState {
        case .ok: break
        case .missing where audio > 0:
            notes.append("This session has no reference.json file. \(count(audio, "recording is", "recordings are")) still in the folder and can be exported, but not analyzed in the app.")
        case .unreadable:
            notes.append("The reference.json file of this session is damaged. "
                + (audio > 0 ? "\(count(audio, "recording is", "recordings are")) still in the folder and can be exported, but not analyzed in the app. " : "")
                + "With the next recording it will be kept as “reference-beschaedigt.json”.")
        case .missing: break
        }
        if !c.missingAudio.isEmpty {
            let names = c.missingAudio.map { id in DiagnosticSequence.all.first { $0.id == id }?.name ?? id }
            notes.append(c.missingAudio.count == 1
                ? "One recording is missing from the folder or damaged and was skipped: \(names[0])."
                : "\(c.missingAudio.count) recordings are missing from the folder or damaged and were skipped: \(names.joined(separator: ", ")).")
        }
        if let unreadable = c.reference?.unreadableSequences, unreadable > 0 {
            notes.append("\(count(unreadable, "entry", "entries")) in reference.json \(unreadable == 1 ? "is" : "are") unreadable and \(unreadable == 1 ? "was" : "were") skipped.")
        }
        if !foreign.isEmpty {
            notes.append("\(count(foreign.count, "recording comes", "recordings come")) from a different app version (\(foreign.joined(separator: ", "))) and \(foreign.count == 1 ? "is" : "are") not shown here; \(foreign.count == 1 ? "it stays" : "they stay") in the folder and in the export.")
        }
        return notes
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String {
        n == 1 ? "1 \(one)" : "\(n) \(many)"
    }

    /// New session (new folder with the first recording); previous sessions remain on the disk.
    func newSession() {
        guard recordingID == nil, !isEvaluating, !isLoadingSession else { return }
        takes = [:]
        results = [:]
        sessionDirectory = nil
        sessionDate = Date()
        sessionOrigin = .fresh
        sessionNotes = []
        exportMessage = nil
        errorText = nil
        didAttemptRestore = true
    }

    /// Delete a saved session (trash can if possible). If it's open, a new one starts.
    func delete(_ s: DiagnosticSessionSummary) async {
        guard recordingID == nil, !isEvaluating else { return }
        let fm = FileManager.default
        do {
            do { try fm.trashItem(at: s.directory, resultingItemURL: nil) } catch { try fm.removeItem(at: s.directory) }
            if isCurrent(s) { newSession() }
            exportMessage = nil
        } catch {
            errorText = "Deleting failed: \(error.localizedDescription)"
        }
        await refreshSessions()
    }

    private func diagnosticsRoot() throws -> URL {
        // Diagnosis belongs to the device, not the profile: always in the app's data folder.
        let layout = try app?.data.rootLayout ?? StorageLayout.standard()
        return layout.rootDirectory.appendingPathComponent(DiagnosticSessionStore.directoryName, isDirectory: true)
    }

    private func ensureSessionDirectory() throws -> URL {
        if let d = sessionDirectory {
            // The folder may have been deleted in the Finder in the meantime - then create a new one instead
            // of failing when saving.
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            return d
        }
        sessionDate = Date()
        let dir = try diagnosticsRoot()
            .appendingPathComponent(DiagnosticSessionStore.folderName(for: sessionDate), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sessionDirectory = dir
        return dir
    }

    // MARK: Recording

    func record(_ sequence: DiagnosticSequence) {
        guard recordingID == nil, !isLoadingSession, let calibration = coordinator?.calibration else { return }
        errorText = nil
        exportMessage = nil
        recordingID = sequence.id
        task = Task { @MainActor in
            do {
                try await calibration.ensureListening()
                if sequence.isNoiseCheck {
                    try await runNoiseRecording(sequence)
                } else if guidedMode {
                    try await runGuidedRecording(sequence)
                } else {
                    try await runRecording(sequence)
                }
            } catch is CancellationError {
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            app?.audio.engine.stopPlayback()
            recordingID = nil
            phase = .idle
            task = nil
            await refreshSessions()
        }
    }

    func cancelRecording() { task?.cancel() }

    /// Own pace: skip the current step.
    func nextGuidedStep() { guidedRequest = .next }
    /// Your own pace or "sounds": End and save the recording here.
    func finishGuided() { guidedRequest = .finish }

    private func runGuidedRecording(_ seq: DiagnosticSequence) async throws {
        guard let audio = app?.audio else { throw MeasurementError.noAudio }
        let engine = audio.engine
        let dir = try ensureSessionDirectory()
        let collector = InputCollector()
        let token = engine.input.addConsumer { collector.append($0) }
        defer { engine.input.removeConsumer(token) }
        try await Task.sleep(for: .milliseconds(300))
        guard collector.count > 0, let recordingStart = collector.firstHostTime else { throw MeasurementError.noAudio }

        // Evaluate raw events only through the Expectation Filter (DiagnosticLiveLog); partials and uncertain
        // events are never counted as played keys there.
        var log = DiagnosticLiveLog(parameters: audio.judgeParameters(level: 0), origin: recordingStart)
        var steps: [GuidedStep] = []
        var index = 0
        var heard: [Int: Double] = [:]
        let sub = audio.subscribe { events in
            let expected: Set<Int>? = index < seq.steps.count ? Set(seq.steps[index].notes) : nil
            let decisions = log.record(events, expected: expected, sounding: audio.heardKeys)
            guard let expected else { return }
            for m in decisions.compactMap(\.counted) where expected.contains(m) && heard[m] == nil {
                heard[m] = events.first { $0.kind == .on && ($0.midi == m || $0.midi == m + 12) }?.time ?? HostClock.now()
            }
        }
        defer { audio.unsubscribe(sub) }

        guidedRequest = nil
        var shown = HostClock.now()
        while index < seq.steps.count {
            phase = .waiting(step: index, heard: Set(heard.keys))
            try await Task.sleep(for: .milliseconds(40))
            if guidedRequest == .finish { break }
            // Hidden bass notes (`JudgeParameters.maskedBassNotes`) are considered heard as soon as their
            // partials 2–4 are heard – Earlier versions: F2 F3 C4 F4 A4 hung twice (F2 sounds on the microphone
            // only over F3, C4, F4).
            let notes = Set(seq.steps[index].notes)
            let masked = audio.judgeParameters(level: 0).maskedBassNotes(in: notes).filter { m in
                JudgeParameters.maskingPartials.allSatisfy { heard[m + $0] != nil }
            }
            let complete = notes.subtracting(masked).isSubset(of: heard.keys)
            guard complete || guidedRequest == .next else { continue }
            guidedRequest = nil
            if complete {
                phase = .waiting(step: index, heard: Set(heard.keys))
                try await Task.sleep(for: .milliseconds(600))
            }
            let now = HostClock.now()
            steps.append(GuidedStep(notes: seq.steps[index].notes, shown: shown - recordingStart,
                                    recognized: complete ? heard.values.min().map { $0 - recordingStart } : nil,
                                    left: now - recordingStart))
            index += 1
            heard = [:]
            shown = now
        }
        guidedRequest = nil
        phase = .finishing
        try await Task.sleep(for: .milliseconds(1_200))
        guard !steps.isEmpty else { return }
        try await store(seq, collector: collector, dir: dir, guided: steps, liveNotes: log.notes)
    }

    /// "Sounds": a step without the expected tone. Live detection works like a lesson; everything the
    /// Expectation Filter counts as a key is a false alarm. "Done" ends it.
    private func runNoiseRecording(_ seq: DiagnosticSequence) async throws {
        guard let audio = app?.audio else { throw MeasurementError.noAudio }
        let engine = audio.engine
        let dir = try ensureSessionDirectory()
        let collector = InputCollector()
        let token = engine.input.addConsumer { collector.append($0) }
        defer { engine.input.removeConsumer(token) }
        try await Task.sleep(for: .milliseconds(300))
        guard collector.count > 0, let recordingStart = collector.firstHostTime else { throw MeasurementError.noAudio }

        var log = DiagnosticLiveLog(parameters: audio.judgeParameters(level: 0), origin: recordingStart)
        var active = true
        let sub = audio.subscribe { events in
            log.record(events, expected: active ? [] : nil, sounding: audio.heardKeys)
        }
        defer { audio.unsubscribe(sub) }

        guidedRequest = nil
        let shown = HostClock.now()
        var elapsed = 0.0
        while guidedRequest != .finish, elapsed < DiagnosticSequence.noiseMaxSeconds {
            phase = .noise(seconds: Int(elapsed), alarms: log.falseAlarms.map(\.midi))
            try await Task.sleep(for: .milliseconds(100))
            elapsed = HostClock.now() - shown
        }
        guidedRequest = nil
        let left = HostClock.now()
        // As diag-eval: What arrives after "done" is no longer part of the step.
        active = false
        phase = .finishing
        try await Task.sleep(for: .milliseconds(1_200))
        let step = GuidedStep(notes: [], shown: shown - recordingStart, recognized: nil, left: left - recordingStart)
        try await store(seq, collector: collector, dir: dir, guided: [step], liveNotes: log.notes)
    }

    /// Write the capture (CAF) and update reference.json/result.json.
    private func store(_ seq: DiagnosticSequence, collector: InputCollector, dir: URL, guided: [GuidedStep],
                       liveNotes: [LiveNote]) async throws {
        let url = dir.appendingPathComponent("\(seq.id).caf")
        let samples = collector.samples
        let rate = collector.sampleRate
        try await Task.detached(priority: .userInitiated) {
            try CalibrationService.writeCAF(samples, sampleRate: rate, to: url)
        }.value
        takes[seq.id] = DiagnosticTake(sequence: seq, url: url, sampleRate: rate,
                                       duration: Double(samples.count) / max(rate, 1),
                                       firstBeatOffset: 0, recordedAt: Date(), guided: guided, liveNotes: liveNotes)
        results[seq.id] = nil
        try writeReference()
        try writeResults()
    }

    private func runRecording(_ seq: DiagnosticSequence) async throws {
        guard let engine = app?.audio.engine else { throw MeasurementError.noAudio }
        let dir = try ensureSessionDirectory()
        let collector = InputCollector()
        let token = engine.input.addConsumer { collector.append($0) }
        defer { engine.input.removeConsumer(token) }
        try await Task.sleep(for: .milliseconds(300))
        guard collector.count > 0 else { throw MeasurementError.noAudio }

        // Metronome: count-in + one click per beat, emphasis on each "one".
        let lead = 0.3
        let beats = seq.countInBeats + Int(ceil(seq.playSeconds / seq.beatSeconds))
        let clicks = (0..<beats).map { i in
            SequencedEvent.click(at: lead + Double(i) * seq.beatSeconds, accent: i % 4 == 0, tag: i)
        }
        let playHost = HostClock.now()
        let handle = engine.play(clicks)
        let start = Date()
        let total = lead + seq.countInSeconds + seq.playSeconds + 1.5
        let onsets = seq.stepOnsets
        while Date().timeIntervalSince(start) < total {
            try await Task.sleep(for: .milliseconds(30))
            let t = Date().timeIntervalSince(start) - lead
            if t < seq.countInSeconds {
                phase = .countIn(max(1, seq.countInBeats - Int(max(0, t) / seq.beatSeconds)))
            } else if t < seq.countInSeconds + seq.playSeconds {
                let p = t - seq.countInSeconds
                phase = .playing(step: max(0, (onsets.lastIndex { $0 <= p + 0.05 }) ?? 0))
            } else {
                phase = .finishing
            }
        }
        handle.stop()

        // Time reference: first click according to playback protocol (including reported output latency).
        let firstClick = engine.playedLog
            .filter { $0.playbackID == handle.id && $0.event.isClick && $0.hostTimeValid }
            .min { $0.event.tag < $1.event.tag }
        let firstClickHost: Double
        if let c = firstClick {
            firstClickHost = c.hostTime - Double(c.event.tag) * seq.beatSeconds
        } else {
            firstClickHost = playHost + lead
        }
        let recordingStart = collector.firstHostTime ?? playHost
        let offset = firstClickHost - recordingStart + seq.countInSeconds

        let url = dir.appendingPathComponent("\(seq.id).caf")
        let samples = collector.samples
        let rate = collector.sampleRate
        try await Task.detached(priority: .userInitiated) {
            try CalibrationService.writeCAF(samples, sampleRate: rate, to: url)
        }.value
        takes[seq.id] = DiagnosticTake(sequence: seq, url: url, sampleRate: rate,
                                       duration: Double(samples.count) / max(rate, 1),
                                       firstBeatOffset: offset, recordedAt: Date())
        results[seq.id] = nil
        try writeReference()
        try writeResults()
    }

    // MARK: Evaluation

    /// Offline: 22.05 kHz → Basic Pitch → Note extraction → Comparison with the reference (latency
    /// compensation from the active calibration).
    func evaluate() {
        guard !isEvaluating, !takes.isEmpty, !isLoadingSession else { return }
        isEvaluating = true
        evaluationProgress = 0
        errorText = nil
        let latencyMs = coordinator?.calibration.activeProfile?.latencyMs
            ?? coordinator?.calibration.latency?.medianMs ?? 0
        let list = orderedTakes
        Task { @MainActor in
            do {
                let model = try await Task.detached(priority: .userInitiated) { try BasicPitchModel() }.value
                for (i, take) in list.enumerated() {
                    let r = try await Task.detached(priority: .userInitiated) {
                        try Self.evaluate(take, latencyMs: latencyMs, model: model)
                    }.value
                    results[take.id] = r
                    evaluationProgress = Double(i + 1) / Double(list.count)
                }
                try writeResults()
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isEvaluating = false
            await refreshSessions()
        }
    }

    nonisolated static func evaluate(_ take: DiagnosticTake, latencyMs: Double, model: BasicPitchModel) throws -> DiagnosticResult {
        let audio = try CalibrationService.readMono(take.url)
        let x22 = DSP.resample(audio.samples, from: audio.sampleRate, to: BasicPitchModel.sampleRate)
        let pg = try model.transcribeOffline(x22)
        let notes = NoteExtractor.extract(pg)
        if let steps = take.guided { return evaluateGuided(take, steps: steps, notes: notes, latencyMs: latencyMs) }
        let tolerance = take.tolerance
        let score = TranscriptionScore.evaluate(reference: take.reference, detected: notes,
                                                tolerance: tolerance, latency: latencyMs / 1000)
        return DiagnosticResult(id: take.id, name: take.sequence.name, reference: score.reference,
                                detected: score.detected, matched: score.matched, octaveErrors: score.octaveErrors,
                                precision: score.precision, recall: score.recall, f1: score.f1,
                                meanOnsetErrorMs: score.meanOnsetError * 1000, maxOnsetErrorMs: score.maxOnsetError * 1000,
                                toleranceMs: tolerance * 1000, latencyMs: latencyMs, detectedNotes: notes)
    }

    /// Own pace: `DiagnosticScoring.guided` (hits per step without timing; in steps without expected tone,
    /// every recognized tone counts as a false alarm).
    nonisolated static func evaluateGuided(_ take: DiagnosticTake, steps: [GuidedStep], notes: [DetectedNote],
                                           latencyMs: Double) -> DiagnosticResult {
        let s = DiagnosticScoring.guided(steps: steps, notes: notes, latency: latencyMs / 1000)
        let noise = take.isNoiseCheck
        return DiagnosticResult(id: take.id, name: take.sequence.name, reference: s.reference, detected: s.detected,
                                matched: s.matched, octaveErrors: s.octaveErrors, precision: s.precision, recall: s.recall,
                                f1: s.f1, meanOnsetErrorMs: 0, maxOnsetErrorMs: 0, toleranceMs: 0, latencyMs: latencyMs,
                                detectedNotes: notes, noiseCheck: noise ? true : nil,
                                falseAlarms: steps.contains(where: \.expectsNothing) ? s.falseAlarms : nil,
                                liveFalseAlarms: noise ? take.liveFalseAlarms.count : nil)
    }

    // MARK: Files and export

    private struct ResultFile: Encodable {
        var createdAt: Date
        var note = "Onset matching with a tolerance per sequence; times in seconds from the start of the recording, latency subtracted. "
            + "“Noises”: falseAlarms = notes recognized offline, liveFalseAlarms = counted as a key by live recognition."
        var results: [DiagnosticResult]
    }

    /// result.json lenient: An unreadable entry costs only that entry.
    private struct LenientResultFile: Decodable {
        private struct Entry: Decodable {
            var value: DiagnosticResult?
            init(from decoder: Decoder) throws { value = try? DiagnosticResult(from: decoder) }
        }

        var createdAt: Date?
        var results: [DiagnosticResult]

        enum CodingKeys: String, CodingKey { case createdAt, results }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
            results = ((try? c.decodeIfPresent([Entry].self, forKey: .results)) ?? []).compactMap(\.value)
        }
    }

    /// reference.json of the opened session. Entries from the existing file that does not know this version
    /// are retained; an unreadable file is saved aside beforehand instead of being overwritten.
    ///
    /// Device, noise floor, and latency as the app actually ran: a stable device name (not the per-process
    /// aggregate “CADefaultDeviceAggregate-…”), the noise floor that the Live Tracker accounts for
    /// (AudioService), and the latency of the active profile, which also subtracts from Rhythm and Tempo
    /// modes. In earlier versions, an outdated profile value was shown, even though the Tracker had
    /// long since been running with a newer measurement.
    private func writeReference() throws {
        guard let dir = sessionDirectory else { return }
        let file = DiagnosticReferenceFile(
            inputProfile: app?.audio.inputProfile.rawValue ?? "microphone",
            inputDevice: app?.audio.engine.currentInputDevice?.name ?? "",
            createdAt: sessionDate,
            trackerNoiseFloorDB: app.map { Double($0.audio.trackerNoiseFloorDB) },
            latencyMs: coordinator?.calibration.activeProfile?.latencyMs,
            sequences: orderedTakes.map(\.referenceEntry))
        try DiagnosticSessionStore.setAsideUnreadableReference(in: dir)
        let merged = DiagnosticSessionStore.merged(file, keeping: DiagnosticSessionStore.readReference(in: dir).0)
        try DiagnosticSessionStore.encoder.encode(merged)
            .write(to: dir.appendingPathComponent(DiagnosticSessionStore.referenceFileName), options: .atomic)
    }

    private func writeResults() throws {
        guard let dir = sessionDirectory else { return }
        let url = dir.appendingPathComponent(DiagnosticSessionStore.resultFileName)
        guard !orderedResults.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try DiagnosticSessionStore.encoder.encode(ResultFile(createdAt: Date(), results: orderedResults)).write(to: url, options: .atomic)
    }

    /// Export as a folder (copy) or ZIP file via the backup dialog. Do not specify the opened session. Also
    /// contains the sound templates for the 61-key calibration (subfolder "sound templates"), if available –
    /// actual recordings of each key are the best basis for calibrating recognition to your own keyboard.
    func export(_ session: DiagnosticSessionSummary? = nil, asZip: Bool) {
        let dir: URL
        if let session, !isCurrent(session) {
            dir = session.directory
        } else {
            guard hasExportableData, let d = try? ensureSessionDirectory() else { return }
            dir = d
        }
        // An earlier session retains its sound templates (as of its export date); only the one that is opened
        // gets the current one.
        copyTemplates(into: dir, replacing: dir == sessionDirectory)
        exportMessage = nil
        let panel = NSSavePanel()
        panel.title = "Export Diagnostics"
        panel.message = "Recordings (CAF), reference.json, result.json and – if available – the sound templates of the 61 keys"
        panel.nameFieldStringValue = "Pianostride-Diagnostics-\(dir.lastPathComponent)" + (asZip ? ".zip" : "")
        panel.canCreateDirectories = true
        if asZip { panel.allowedContentTypes = [.zip] }
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            if asZip {
                try Self.zip(directory: dir, to: target)
            } else {
                try fm.copyItem(at: dir, to: target)
            }
            exportMessage = "Exported: \(target.lastPathComponent)"
        } catch {
            errorText = "Export failed: \(error.localizedDescription)"
        }
        Task { await refreshSessions() }
    }

    /// Is there anything to export (recordings of this session or sound templates)?
    var hasExportableData: Bool {
        sessionDirectory != nil || !(coordinator?.calibration.templateDone.isEmpty ?? true)
    }

    private func copyTemplates(into dir: URL, replacing: Bool) {
        guard let source = try? coordinator?.calibration.templateDirectory(),
              FileManager.default.fileExists(atPath: source.path) else { return }
        let target = dir.appendingPathComponent(DiagnosticSessionStore.templateFolderName, isDirectory: true)
        if FileManager.default.fileExists(atPath: target.path) {
            guard replacing else { return }
            try? FileManager.default.removeItem(at: target)
        }
        try? FileManager.default.copyItem(at: source, to: target)
    }

    /// ZIP without external library: `NSFileCoordinator` with `.forUploading` creates a ZIP of the directory.
    nonisolated static func zip(directory: URL, to target: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &coordinationError) { zipURL in
            do { try FileManager.default.copyItem(at: zipURL, to: target) } catch { copyError = error }
        }
        if let e = coordinationError { throw e }
        if let e = copyError { throw e }
    }

    func revealInFinder(_ session: DiagnosticSessionSummary? = nil) {
        guard let dir = session?.directory ?? sessionDirectory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    // MARK: Sample data (Snapshots)

    private static let sampleDate = Calendar(identifier: .gregorian)
        .date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 13, minute: 45, second: 32)) ?? Date()

    private static func sampleSummary(minutesAgo: Double, ids: [String], bytes: Int64, result: Bool,
                                      missing: [String] = [], reference: DiagnosticReferenceState = .ok) -> DiagnosticSessionSummary {
        let date = sampleDate.addingTimeInterval(-minutesAgo * 60)
        return DiagnosticSessionSummary(
            directory: URL(fileURLWithPath: "/tmp/Diagnostics/\(DiagnosticSessionStore.folderName(for: date))"),
            date: date, sequenceIDs: ids, missingAudio: missing, audioFileCount: ids.count, reference: reference,
            hasResult: result, byteCount: bytes)
    }

    private static var sampleSessions: [DiagnosticSessionSummary] {
        let all = DiagnosticSequence.all.map(\.id)
        return [
            sampleSummary(minutesAgo: 0, ids: Array(all.prefix(5)) + ["repetitionen", "melodie-begleitung", "geraeusche"],
                          bytes: 78_400_000, result: false, missing: ["tonleiter-mittel"]),
            sampleSummary(minutesAgo: 44, ids: Array(all.prefix(6)) + ["repetitionen", "melodie-begleitung"],
                          bytes: 93_600_000, result: false),
            sampleSummary(minutesAgo: 26 * 60 + 5, ids: ["einzeltoene", "tiefe-lage", "dreiklaenge"],
                          bytes: 31_200_000, result: true),
            DiagnosticSessionSummary(directory: URL(fileURLWithPath: "/tmp/Diagnostics/2026-10-22_19-12-04"),
                                     date: sampleDate.addingTimeInterval(-4 * 86_400 + 3_600), sequenceIDs: [], missingAudio: [],
                                     audioFileCount: 2, reference: .unreadable, hasResult: false, byteCount: 9_800_000),
        ]
    }

    private static func sampleTake(_ seq: DiagnosticSequence, liveAlarms: [Int] = []) -> DiagnosticTake {
        var live: [LiveNote] = []
        for (i, m) in liveAlarms.enumerated() {
            live.append(LiveNote(time: 2 + Double(i) * 3.1, midi: m, confidence: 0.82, activation: 0.6, salience: 31,
                                 sustain: 0.55, counted: m, unexpected: true))
        }
        let noise = seq.isNoiseCheck
        return DiagnosticTake(sequence: seq, url: URL(fileURLWithPath: "/tmp/\(seq.id).caf"), sampleRate: 48_000,
                              duration: noise ? 31.4 : seq.playSeconds + seq.countInSeconds + 1.8, firstBeatOffset: 3,
                              recordedAt: sampleDate,
                              guided: noise ? [GuidedStep(notes: [], shown: 0.3, recognized: nil, left: 30.1)] : nil,
                              liveNotes: live)
    }

    static func sample() -> DiagnosticsService {
        let s = DiagnosticsService()
        let values: [(String, Double, Double, Double, Int)] = [
            ("einzeltoene", 0.95, 1.00, 22, 0), ("tiefe-lage", 0.89, 0.94, 31, 1), ("dreiklaenge", 0.91, 0.88, 27, 1),
            ("akkorde-bass", 0.71, 0.66, 35, 4), ("tonleiter-langsam", 0.97, 1.00, 18, 0),
            ("tonleiter-mittel", 0.93, 0.97, 24, 0), ("tonleiter-schnell", 0.86, 0.90, 29, 0),
            ("repetitionen", 0.92, 0.89, 21, 0), ("melodie-begleitung", 0.84, 0.87, 33, 2),
        ]
        for (id, p, r, t, oct) in values {
            guard let seq = DiagnosticSequence.all.first(where: { $0.id == id }) else { continue }
            let ref = seq.noteCount
            let matched = Int((Double(ref) * r).rounded())
            let detected = Int((Double(matched) / p).rounded())
            s.takes[id] = sampleTake(seq)
            s.results[id] = DiagnosticResult(id: id, name: seq.name, reference: ref, detected: detected, matched: matched,
                                             octaveErrors: oct, precision: p, recall: r, f1: 2 * p * r / (p + r),
                                             meanOnsetErrorMs: t, maxOnsetErrorMs: t * 2.6,
                                             toleranceMs: seq.tolerance * 1000, latencyMs: 38, detectedNotes: [])
        }
        if let noise = DiagnosticSequence.all.first(where: \.isNoiseCheck) {
            s.takes[noise.id] = sampleTake(noise, liveAlarms: [54, 61, 54])
            s.results[noise.id] = DiagnosticResult(id: noise.id, name: noise.name, reference: 0, detected: 7, matched: 0,
                                                   octaveErrors: 0, precision: 0, recall: 0, f1: 0, meanOnsetErrorMs: 0,
                                                   maxOnsetErrorMs: 0, toleranceMs: 0, latencyMs: 38, detectedNotes: [],
                                                   noiseCheck: true, falseAlarms: 7, liveFalseAlarms: 3)
        }
        s.sessions = sampleSessions
        s.sessionDirectory = sampleSessions[0].directory
        s.sessionDate = sampleDate
        s.sessionOrigin = .opened
        return s
    }

    /// Session reloaded when opened (not yet evaluated, a recording is missing in the folder).
    static func sampleRestored() -> DiagnosticsService {
        let s = DiagnosticsService()
        let ids = Set(sampleSessions[0].sequenceIDs)
        for seq in DiagnosticSequence.all where ids.contains(seq.id) {
            s.takes[seq.id] = sampleTake(seq, liveAlarms: seq.isNoiseCheck ? [54, 61, 54] : [])
        }
        s.sessions = sampleSessions
        s.sessionDirectory = sampleSessions[0].directory
        s.sessionDate = sampleDate
        s.sessionOrigin = .restored
        s.sessionNotes = ["One recording is missing from the folder or damaged and was skipped: Scale, Medium."]
        return s
    }

    /// "Sounds" runs: 14 s, three tones incorrectly recognized.
    static func sampleNoiseRecording() -> DiagnosticsService {
        let s = sampleRestored()
        s.takes["geraeusche"] = nil
        s.recordingID = "geraeusche"
        s.phase = .noise(seconds: 14, alarms: [54, 61, 54])
        return s
    }
}
