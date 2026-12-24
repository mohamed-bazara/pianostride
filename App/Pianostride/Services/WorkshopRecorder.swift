import AVFoundation
import Foundation
import MusicCore
import Observation
import Recognition
import SoundEngine

/// Settings for a workshop recording.
struct WorkshopRecordingSettings: Hashable, Sendable {
    var tempoBPM: Double = 80
    var time: TimeSignature = .common
    var metronome = true
    var countInBars = 1
}

/// Result of an image capture (before evaluation).
struct WorkshopTake: Sendable {
    /// Loss-free file for offline detection (temporary).
    var analysisURL: URL
    /// Space-saving copy under `Recordings/` (relative path), if created.
    var keptRelativePath: String?
    var duration: Double
    /// Second in the recording, where measure 1, beat 1 is located (metronome); nil = from the first note.
    var beatOne: Double?
    var settings: WorkshopRecordingSettings
    var createdAt: Date
}

/// A live recognized tone (display during recording).
struct WorkshopLiveNote: Identifiable, Hashable {
    let id: Int
    var midi: Int
    var start: Date
    var end: Date?
}

/// Recording in the Workshop (and for the weekly performance): microphone through the AudioService, two
/// recorders in parallel on the same input, optional metronome with count-in.
///
/// Why two files? Offline detection requires lossless audio (CAF, Float); AAC (m4a, about 1 MB/minute instead
/// of ~11 MB) is sufficient for storage. Both recorders are connected to `InputTap` and see exactly the same
/// samples as the live detection.
///
/// Time reference: the metronome runs through the sequencer; its log provides the host time of the first beat
/// of measure 1. Together with the host time of the first recorded sample and the calibrated latency (output
/// → room → microphone) this gives the position of measure 1 in the recording – the zero point for
/// quantizing.
@MainActor
@Observable
final class WorkshopRecorder {
    enum Phase: Equatable {
        case idle, preparing, countIn, recording, finished
        case failed(String)
    }

    enum Purpose: Equatable {
        /// Workshop: Audio → Sheet music.
        case transcription
        /// Weekly pre-play: just record and store.
        case performance(title: String)
    }

    private(set) var phase: Phase = .idle
    private(set) var startedAt: Date?
    private(set) var liveNotes: [WorkshopLiveNote] = []
    private(set) var recognizedCount = 0
    var settings = WorkshopRecordingSettings()

    @ObservationIgnored private var analysisRecorder: Recorder?
    @ObservationIgnored private var keepRecorder: Recorder?
    @ObservationIgnored private var keepRelative: String?
    @ObservationIgnored private var analysisURL: URL?
    @ObservationIgnored private var subscription: UUID?
    @ObservationIgnored private var metronome: PlaybackHandle?
    @ObservationIgnored private var playCalledAt: Date?
    @ObservationIgnored private var countInSeconds: Double = 0
    @ObservationIgnored private var nextLiveID = 0
    @ObservationIgnored private var countInTask: Task<Void, Never>?
    /// Live display with only credible tones: Without expectation (free play), only safe tones count;
    /// overtones of just played tones are excluded. Condition across the blocks.
    @ObservationIgnored private var filter: ExpectationFilter?
    @ObservationIgnored private weak var audio: AudioService?
    /// Counts starts and stops: A start that was stopped during the microphone start is recognized as no
    /// longer valid.
    @ObservationIgnored private var generation = 0
    /// Only those who have turned on the listening function should turn it off again (other areas may stop
    /// listening).
    @ObservationIgnored private var startedListening = false
    private(set) var purpose: Purpose = .transcription

    var isActive: Bool { phase == .preparing || phase == .countIn || phase == .recording }

    func elapsed(at now: Date = Date()) -> Double {
        guard let startedAt else { return 0 }
        return max(0, now.timeIntervalSince(startedAt) - countInSeconds)
    }

    /// Start listening, recorder and (optional) metronome.
    /// - Parameter level: learner's stage (stricter threshold for unexpected things from stage 2).
    func start(audio: AudioService, recordingsDirectory: URL?, purpose: Purpose = .transcription, level: Int = 0) async {
        guard !isActive, !SnapshotRunner.isActive else { return }
        generation += 1
        let token = generation
        self.purpose = purpose
        self.audio = audio
        phase = .preparing
        liveNotes = []
        recognizedCount = 0
        filter = nil
        startedListening = false
        let started = await audio.ensureListening()
        // Cancelled while the microphone was starting (Cancel, "Something hurts," exit area): stop playing
        // anything and turn off listening that was started by you - unless a new start is now running: it
        // will take over listening (and turn it off later).
        guard token == generation, phase == .preparing else {
            if started {
                if isActive { startedListening = true } else { audio.stopListening() }
            }
            return
        }
        guard audio.isListening else {
            phase = .failed(audio.lastError ?? "The microphone could not be started.")
            return
        }
        startedListening = startedListening || started
        let engine = audio.engine
        let stamp = Self.fileStamp(Date())
        do {
            if purpose == .transcription {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("werkstatt-\(stamp).caf")
                let r = Recorder()
                try r.start(from: engine, url: url, format: .caf)
                analysisRecorder = r
                analysisURL = url
            }
            if let dir = recordingsDirectory {
                let sub = purpose == .transcription ? "Werkstatt" : "Vorspiel"
                let folder = dir.appendingPathComponent(sub, isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = "\(sub.lowercased())-\(stamp).m4a"
                let k = Recorder()
                do {
                    try k.start(from: engine, url: folder.appendingPathComponent(name), format: .m4a)
                    keepRecorder = k
                    keepRelative = "\(sub)/\(name)"
                } catch {
                    // e.g., sampling rate > 48 kHz: then only the CAF remains (see `finish`).
                    keepRecorder = nil
                    keepRelative = nil
                }
            }
            if purpose != .transcription && keepRecorder == nil {
                throw SoundEngineError.recorderFailed("The recording can't be saved.")
            }
        } catch {
            cleanUp(audio: audio)
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }

        filter = ExpectationFilter(parameters: audio.judgeParameters(level: level))
        subscription = audio.subscribe { [weak self] events in self?.handle(events) }
        startedAt = Date()

        if purpose == .transcription && settings.metronome {
            // Tempo counts in quarters; the metronome clicks in the pulse of the time signature (6/8: dotted
            // quarters).
            let pulses = max(1, settings.time.pulsesPerMeasure)
            let pulseBPM = settings.tempoBPM * 0.25 / max(0.0625, settings.time.pulse.doubleValue)
            let countIn = Metronome.countIn(beats: pulses * max(0, settings.countInBars), bpm: pulseBPM)
            let clicks = Metronome.clicks(bpm: pulseBPM, beatsPerMeasure: pulses, measures: 400)
            countInSeconds = countIn.duration
            playCalledAt = Date()
            metronome = engine.play(clicks, countIn: countIn)
            phase = settings.countInBars > 0 ? .countIn : .recording
            if settings.countInBars > 0 {
                let wait = countIn.duration
                countInTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard let self, self.phase == .countIn else { return }
                    self.phase = .recording
                }
            }
        } else {
            countInSeconds = 0
            phase = .recording
        }
    }

    /// Raw messages never count directly: Only what the `ExpectationFilter` assumes (without expectation,
    /// i.e., only certain tones) appears as a new tone. An "out" only ends already assumed tones.
    private func handle(_ events: [NoteEvent]) {
        guard isActive, var f = filter else { return }
        let now = Date()
        let accepted = f.accept(events, expected: [], sounding: audio?.heardKeys ?? [])
        filter = f
        for midi in accepted {
            liveNotes.append(WorkshopLiveNote(id: nextLiveID, midi: midi, start: now))
            nextLiveID += 1
            recognizedCount += 1
        }
        for e in events where e.kind == .off {
            if let i = liveNotes.lastIndex(where: { $0.midi == e.midi && $0.end == nil }) { liveNotes[i].end = now }
        }
        // Safety net: without an “off” report, a note ends in the display after 6 s at the latest.
        for i in liveNotes.indices where liveNotes[i].end == nil && now.timeIntervalSince(liveNotes[i].start) > 6 {
            liveNotes[i].end = now
        }
        if liveNotes.count > 400 { liveNotes.removeFirst(liveNotes.count - 400) }
    }

    /// Sounds that are currently playing and accepted (for the keyboard in the live display).
    var soundingKeys: Set<Int> { Set(liveNotes.filter { $0.end == nil }.map(\.midi)) }

    /// Ends the recording. Provides the recording for analysis or the saved path.
    func stop(audio: AudioService, latencyMs: Double) -> WorkshopTake? {
        guard isActive else { return nil }
        // No recording yet (microphone hasn't started yet): how to stop without an error message.
        guard phase != .preparing else {
            cancel(audio: audio)
            return nil
        }
        generation += 1
        countInTask?.cancel()
        let engine = audio.engine
        let analysis = analysisRecorder?.stop()
        let kept = keepRecorder?.stop()
        var beatOne: Double?
        if let handle = metronome {
            beatOne = Self.beatOne(log: engine.playedLog, playbackID: handle.id,
                                   recordingStartHost: analysis?.startHostTime ?? kept?.startHostTime,
                                   latency: latencyMs / 1000)
            if beatOne == nil, let called = playCalledAt, let started = startedAt {
                // Without valid host times: Estimate based on the clock (approximate, but useful).
                beatOne = max(0, called.timeIntervalSince(started) + countInSeconds + latencyMs / 1000)
            }
            handle.stop()
        }
        cleanUp(audio: audio)
        let recording = analysis ?? kept
        guard let recording, recording.duration > 0.3 else {
            // Nothing usable: Do not leave any orphaned files (no entry under Recordings).
            for url in [analysis?.url, kept?.url].compactMap({ $0 }) { try? FileManager.default.removeItem(at: url) }
            phase = .failed("The recording is too short or empty. Check under “Setup” whether the app can hear you.")
            return nil
        }
        phase = .finished
        return WorkshopTake(analysisURL: analysis?.url ?? recording.url,
                            keptRelativePath: kept != nil ? keepRelative : nil,
                            duration: recording.duration, beatOne: beatOne, settings: settings, createdAt: startedAt ?? Date())
    }

    func cancel(audio: AudioService) {
        generation += 1
        countInTask?.cancel()
        if let analysis = analysisRecorder?.stop() { try? FileManager.default.removeItem(at: analysis.url) }
        if let kept = keepRecorder?.stop() { try? FileManager.default.removeItem(at: kept.url) }
        metronome?.stop()
        cleanUp(audio: audio)
        phase = .idle
    }

    func reset() {
        phase = .idle
        liveNotes = []
        startedAt = nil
    }

    private func cleanUp(audio: AudioService) {
        if let s = subscription { audio.unsubscribe(s) }
        subscription = nil
        filter = nil
        metronome = nil
        analysisRecorder = nil
        keepRecorder = nil
        if startedListening { audio.stopListening() }
        startedListening = false
    }

    /// Measure 1 in seconds of the recording from the playback protocol.
    nonisolated static func beatOne(log: [PlayedEvent], playbackID: Int, recordingStartHost: Double?, latency: Double) -> Double? {
        guard let start = recordingStartHost else { return nil }
        let clicks = log.filter { $0.playbackID == playbackID && $0.event.isClick && $0.hostTimeValid }
        guard let first = clicks.min(by: { abs($0.event.time) < abs($1.event.time) }), abs(first.event.time) < 0.001 else {
            return nil
        }
        let t = first.hostTime - start + latency
        return t.isFinite ? max(0, t) : nil
    }

    nonisolated static func fileStamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }

    // MARK: Snapshot

    func showSample(phase: Phase, notes: [(Int, Double, Double?)], elapsedSeconds: Double) {
        self.phase = phase
        let now = Date()
        startedAt = now.addingTimeInterval(-elapsedSeconds)
        liveNotes = notes.enumerated().map { i, n in
            WorkshopLiveNote(id: i, midi: n.0, start: now.addingTimeInterval(-n.1), end: n.2.map { now.addingTimeInterval(-$0) })
        }
        recognizedCount = notes.count
    }
}

extension AudioService {
    /// Turn on listening if necessary, and report whether *this* call has turned it on. Only then may the
    /// caller turn it off again later – otherwise, for example, another area or the "Listening" notification
    /// will also be enabled. If another area is just starting to activate the microphone, its activation is
    /// waited for instead of reporting an error immediately.
    func ensureListening() async -> Bool {
        if isListening { return false }
        if isPreparing {
            while isPreparing && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
            return false
        }
        await startListening()
        return isListening
    }
}

/// Offline recognition of the entire recording (full window, better quality than live).
enum WorkshopTranscriber {
    /// Reads the file, converts it to 22.05 kHz, Basic Pitch → note extraction.
    nonisolated static func transcribe(url: URL, model: BasicPitchModel, noiseFloorDB: Float?) throws -> [PerformedNote] {
        let audio = try CalibrationService.readMono(url)
        let x22 = DSP.resample(audio.samples, from: audio.sampleRate, to: BasicPitchModel.sampleRate)
        let pg = try model.transcribeOffline(x22)
        var p = ExtractionParameters()
        if let noiseFloorDB { p.noiseFloorDB = noiseFloorDB }
        return NoteExtractor.extract(pg, parameters: p).map {
            PerformedNote(midi: $0.midi, onset: $0.onset, duration: max(0.03, $0.duration),
                          velocity: Int(50 + 50 * min(1, max(0, $0.confidence))))
        }
    }

    /// Estimate the tempo (quarter notes per minute) from your own playing without a metronome.
    ///
    /// Consecutive strikes (chords) count as one; the median of the distances is considered a beat. Beginners
    /// play more slowly, so the range of 50…120 BPM is folded (doubled/halved). Too few notes → `fallback`.
    nonisolated static func estimateTempo(_ notes: [PerformedNote], fallback: Double) -> Double {
        var onsets: [Double] = []
        for t in notes.map(\.onset).sorted() where onsets.last.map({ t - $0 > 0.06 }) ?? true { onsets.append(t) }
        let gaps = zip(onsets.dropFirst(), onsets).map { $0 - $1 }.filter { $0 >= 0.12 && $0 <= 2.0 }.sorted()
        guard gaps.count >= 3 else { return fallback }
        let median = gaps[gaps.count / 2]
        var bpm = 60 / median
        while bpm < 50 { bpm *= 2 }
        while bpm > 120 { bpm /= 2 }
        return min(160, max(40, bpm.rounded()))
    }

    /// Quantize → Editor notes.
    nonisolated static func quantize(_ performed: [PerformedNote], take: WorkshopTake, options q: WorkshopQuantizeSettings) -> [WorkshopEditNote] {
        guard !performed.isEmpty else { return [] }
        let firstOnset = performed.map(\.onset).min() ?? 0
        // Without a metronome, the piece begins with the first note.
        let start = take.beatOne ?? max(0, firstOnset - 0.02)
        let options = QuantizeOptions(grid: q.grid, strength: q.strength, tempo: Tempo(bpm: take.settings.tempoBPM),
                                      startTime: start, allowTriplets: q.triplets, minDuration: q.grid)
        return Quantizer.quantize(performed, options: options).enumerated().map { i, n in
            WorkshopEditNote(id: i + 1, midi: n.midi, onset: n.onset, duration: n.duration, staff: nil)
        }
    }
}

/// Workshop quantization settings.
struct WorkshopQuantizeSettings: Hashable, Sendable {
    enum Grid: Int, CaseIterable, Identifiable {
        case quarter = 4, eighth = 8, sixteenth = 16
        var id: Int { rawValue }
        var title: String { "1/\(rawValue)" }
        var fraction: Fraction { Fraction(1, rawValue) }
    }

    var gridChoice: Grid = .eighth
    var triplets = false
    /// 1 = exactly that grid; smaller = finer grid (more rhythmic detail).
    var strength: Double = 1
    var splitPoint = 60

    var grid: Fraction { gridChoice.fraction }
}
