import Foundation
import MusicCore
import Recognition

/// Where the noise floor for the tracker's level threshold comes from.
public enum NoiseFloorChoice: Sendable, Equatable {
    /// Default input profile (microphone -65 dBFS, cable -85 dBFS) - app without calibration.
    case preset
    /// Estimated from the quiet parts of the recordings (≈ calibrated value of the app).
    case auto
    case value(Float)
}

/// Parameters of the chain that can be overridden (nil = value of the app).
public struct ChainOverrides: Sendable {
    /// `.some(nil)` = partial check off.
    public var minSalienceDB: Float??
    /// `.some(nil)` = partial detection off.
    public var ghostRatio: Float??
    public var minSustain: Float?
    public var gateDB: Float?
    public var subOctaveRatio: Float?
    public var candidateThreshold: Float?
    public var confirmFrames: Int?
    public var unexpectedThreshold: Float?
    public var expectedThreshold: Float?
    /// `.some(nil)` = no check of the level increase for repeated messages.
    public var retriggerRiseDB: Float??
    /// `.some(nil)` = fifth artifact rule of the filter is disabled.
    public var fifthArtifactRatio: Float??
    public init() {}
}

public struct EvalOptions: Sendable {
    public var folder: String
    public var sequence: String?
    public var templates = false
    public var verbose = false
    public var profile: InputProfile?
    public var noiseFloor: NoiseFloorChoice = .auto
    public var overrides = ChainOverrides()
    public var blockSize = 512
    public var arrivalDelayMs = 0.0
    public var latencyMs: Double?
    public var checkListener = false
    public var liveToleranceMs = 50.0
    /// Investigate repeated reports of the same key (release as a strike?).
    public var redetections = false
    /// Examine released keys (`ReleaseAnalysis`).
    public var releases = false
    /// Additionally, mix in metronome clicks at this level (dB relative to the loudest point).
    public var releaseClicksDB: Float?
    public var releaseClicksBPM = 72.0
    /// Output the progress for each strike to stderr.
    public var releaseTrace = false
    /// Error searching: Print frames around (sequence, time, key) to stderr.
    public var probe: (sequence: String, time: Double, midi: Int)?

    public init(folder: String) { self.folder = folder }
}

public struct SettingsReport: Codable, Sendable {
    public var profile: String
    public var noiseFloorDB: Float
    public var noiseFloorSource: String
    public var noiseFloorEstimateDB: Float?
    public var presetNoiseFloorDB: Float
    public var gateDB: Float
    public var minSalienceDB: Float?
    public var ghostRatio: Float?
    public var subOctaveRatio: Float
    public var minSustain: Float
    public var candidateThreshold: Float
    public var confirmFrames: Int
    public var expectedThreshold: Float
    public var unexpectedThreshold: Float
    public var bassOctaveToleranceBelow: Int?
    public var bassHarmonicToleranceBelow: Int?
    public var blockSize: Int
    public var arrivalDelayMs: Double
    public var hopSamples: Int
    public var rightMargin: Int
}

public struct ListenerCheck: Codable, Sendable {
    public var listenerEvents: Int
    public var chainEvents: Int
    /// Events that do not occur in both with the same key, time (±1 ms) and marking.
    public var differences: Int
    public var identical: Bool { differences == 0 && listenerEvents == chainEvents }
}

public struct SequenceReport: Codable, Sendable {
    public var id: String
    public var name: String
    public var file: String
    public var mode: String
    public var sampleRate: Double
    public var duration: Double
    public var noiseFloorEstimateDB: Float?
    public var guided: GuidedReport?
    /// The same recording as a lesson ("find the keys") she would have experienced (immediate step change).
    public var lesson: LessonSimulation.Report?
    /// Repeated reports of the same key with level/activation history (option `--redetections`).
    public var redetections: [RedetectionAnalysis.Row]?
    /// Release held keys (option `--releases`).
    public var releases: ReleaseAnalysis.Report?
    public var metronome: MetronomeReport?
    public var live: LiveComparison?
    public var listenerCheck: ListenerCheck?
    /// Analysis of the app (result.json, Basic Pitch offline), if available.
    public var appResult: ResultFile.Entry?
    public var error: String?
}

public struct DiagReport: Codable, Sendable {
    public var tool = "diag-eval"
    public var folder: String
    public var createdAt: Date?
    public var inputProfile: String
    public var inputDevice: String
    public var keyboard: String
    public var settings: SettingsReport
    public var sequences: [SequenceReport]
    public var templates: TemplateReport?
    public var warnings: [String]
}

/// Carries out the entire analysis of an export folder.
public final class Evaluator {
    public let options: EvalOptions
    private let progress: (String) -> Void

    public init(options: EvalOptions, progress: @escaping (String) -> Void = { _ in }) {
        self.options = options
        self.progress = progress
    }

    public func run() throws -> DiagReport {
        let folder = try ExportFolder.open(options.folder)
        var warnings: [String] = []
        guard folder.reference != nil || !folder.templates.isEmpty else {
            throw DiagError.notFound("neither reference.json nor sound templates in \(folder.directory.path)")
        }
        let ref = folder.reference
        if ref == nil { warnings.append("No reference.json – only the sound templates were evaluated.") }

        var sequences = ref?.sequences ?? []
        if let id = options.sequence {
            sequences = sequences.filter { $0.id == id }
            if sequences.isEmpty {
                throw DiagError.usage("Sequence “\(id)” is not in the export. Available: \((ref?.sequences ?? []).map(\.id).joined(separator: ", "))")
            }
        }
        let doTemplates = options.templates || (ref == nil)
        if options.templates && folder.templates.isEmpty { warnings.append("No sound templates in the export (subfolder “Klangvorlagen” is missing).") }

        let profile = options.profile ?? InputProfile(rawValue: ref?.inputProfile ?? "") ?? .microphone
        var settings = ChainSettings.app(profile: profile)
        let presetFloor = settings.configuration.noiseFloorDB
        apply(options.overrides, to: &settings)
        settings.blockSize = options.blockSize
        settings.arrivalDelay = options.arrivalDelayMs / 1000

        // Load recordings, estimate noise floor - for all export recordings, even if only one sequence is
        // evaluated: The app has a single (calibrated) value for all.
        var audios: [String: MonoAudio] = [:]
        var loadErrors: [String: String] = [:]
        var estimates: [String: Float] = [:]
        var allLevels: [Float] = []
        let selected = Set(sequences.map(\.id))
        for s in ref?.sequences ?? [] {
            do {
                let a = try AudioFiles.readMono(folder.audioURL(for: s))
                if selected.contains(s.id) { audios[s.id] = a }
                let levels = NoiseFloorGuess.windowLevels(a)
                allLevels += levels
                if let e = NoiseFloorGuess.estimate(levels: levels) { estimates[s.id] = e }
            } catch {
                loadErrors[s.id] = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
        let estimate = NoiseFloorGuess.estimate(levels: allLevels)
        let floorSource: String
        switch options.noiseFloor {
        case .preset:
            floorSource = "Preset \(profile.rawValue)"
        case .value(let v):
            settings.configuration.noiseFloorDB = v
            floorSource = "Option --noise-floor"
        case .auto:
            if let calibrated = ref?.trackerNoiseFloorDB {
                settings.configuration.noiseFloorDB = Float(calibrated)
                floorSource = "from the calibration of the app"
            } else if let estimate {
                settings.configuration.noiseFloorDB = estimate
                floorSource = "estimated from the quietest 20% of the recordings"
            } else {
                floorSource = "Preset \(profile.rawValue) (no recordings to estimate from)"
            }
        }

        progress("Lade Basic Pitch …")
        let model = try BasicPitchModel()
        let chain = LiveChain(model: model, settings: settings)
        let results = Dictionary((folder.result?.results ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var reports: [SequenceReport] = []
        for s in sequences {
            var r = SequenceReport(id: s.id, name: s.name, file: s.file, mode: s.mode, sampleRate: s.sampleRate, duration: 0,
                                   noiseFloorEstimateDB: estimates[s.id], appResult: results[s.id])
            guard let audio = audios[s.id] else {
                r.error = loadErrors[s.id] ?? "Recording is missing"
                reports.append(r)
                continue
            }
            r.sampleRate = audio.sampleRate
            r.duration = audio.duration
            progress("Sequence \(s.id) (\(Fmt.num(audio.duration, 1)) s) …")
            let run = try chain.run(audio)
            let ons = run.onEvents.map(\.event)
            if s.isGuided, let steps = s.guidedSteps {
                r.guided = GuidedAnalyzer.analyze(steps: steps, run: run, judge: settings.judge, live: s.liveNotes)
                var lessonJudge = settings.judge
                lessonJudge.unexpectedThreshold = max(lessonJudge.unexpectedThreshold, JudgeParameters.forLevel(0).unexpectedThreshold)
                r.lesson = LessonSimulation.run(steps: steps, run: run, judge: lessonJudge)
            } else {
                let latency = options.latencyMs ?? ref?.latencyMs ?? results[s.id]?.latencyMs ?? 0
                r.metronome = MetronomeAnalyzer.analyze(sequence: s, run: run, judge: settings.judge, latencyMs: latency)
            }
            if options.redetections { r.redetections = RedetectionAnalysis.analyze(run) }
            if options.releases {
                var clickRun: ChainRun?
                var clickTimes: [Double] = []
                if let db = options.releaseClicksDB {
                    progress("  with metronome clicks (\(Fmt.num(db, 0)) dB, \(Fmt.num(options.releaseClicksBPM, 0)) bpm) …")
                    let mixed = ReleaseAnalysis.withClicks(audio, bpm: options.releaseClicksBPM, levelDB: db)
                    clickRun = try chain.run(mixed.audio)
                    clickTimes = mixed.times
                }
                let trace: ((String) -> Void)? = options.releaseTrace
                    ? { FileHandle.standardError.write(Data(($0 + "\n").utf8)) } : nil
                r.releases = ReleaseAnalysis.analyze(audio: audio, run: run, clickRun: clickRun, clickTimes: clickTimes,
                                                     clickLevelDB: options.releaseClicksDB,
                                                     clickBPM: clickRun == nil ? nil : options.releaseClicksBPM, trace: trace)
            }
            if let p = options.probe, p.sequence == s.id {
                let pg = run.posteriorgram
                let f0 = Int((p.time - pg.startTime) * Posteriorgram.framesPerSecond)
                let k = p.midi - Posteriorgram.lowestMIDI
                let floors = run.heard.filter { abs($0.time - p.time) < 0.3 }.map { Fmt.num($0.floorDB, 1) }
                var lines = ["Probe \(s.id) \(PitchLabel.name(p.midi)) around \(p.time) s (frame \(f0)), noise floor \(floors.joined(separator: " "))",
                             "frame time onset note level salience"]
                for f in max(0, f0 - 8)...min(pg.frameCount - 1, f0 + 10) {
                    let sal = f < pg.salience.count ? pg.salience[f][k] : -1
                    lines.append("\(f) \(Fmt.num(pg.time(ofFrame: f), 3)) \(Fmt.num(pg.onset[f][k], 2)) \(Fmt.num(pg.note[f][k], 2)) \(Fmt.num(pg.levelDB[f], 1)) \(Fmt.num(sal, 1))")
                }
                FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
            }
            if !s.liveNotes.isEmpty {
                r.live = LiveComparison.compare(live: s.liveNotes, offline: ons, duration: audio.duration,
                                                tolerance: options.liveToleranceMs / 1000)
            }
            if options.checkListener {
                progress("  Cross-check with LiveListener …")
                r.listenerCheck = Self.check(chain: ons, listener: chain.listenerEvents(audio))
            }
            reports.append(r)
        }

        var templateReport: TemplateReport?
        if doTemplates, !folder.templates.isEmpty {
            var keys: [TemplateKeyReport] = []
            for midi in KeyboardRange.range {
                guard let url = folder.templates[midi] else { keys.append(TemplateAnalyzer.missing(midi)); continue }
                progress("Sound template \(PitchLabel.name(midi)) …")
                do {
                    let audio = try AudioFiles.readMono(url)
                    let run = try chain.run(Self.fadedTemplate(audio))
                    keys.append(TemplateAnalyzer.analyze(midi: midi, audio: audio, run: run, judge: settings.judge))
                } catch {
                    warnings.append("Sound template \(url.lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
                    keys.append(TemplateAnalyzer.missing(midi))
                }
            }
            let extra = folder.templates.keys.filter { !KeyboardRange.contains($0) }
            if !extra.isEmpty { warnings.append("Sound templates outside C2–C7 ignored: \(extra.sorted())") }
            templateReport = TemplateReport(keys: keys, summary: TemplateAnalyzer.summarize(keys))
        }

        let c = settings.configuration, j = settings.judge
        let settingsReport = SettingsReport(
            profile: profile.rawValue, noiseFloorDB: c.noiseFloorDB, noiseFloorSource: floorSource, noiseFloorEstimateDB: estimate,
            presetNoiseFloorDB: presetFloor, gateDB: c.tracker.gateDB, minSalienceDB: c.tracker.minSalienceDB,
            ghostRatio: c.tracker.ghostRatio, subOctaveRatio: c.tracker.subOctaveRatio, minSustain: c.tracker.minSustain,
            candidateThreshold: c.tracker.candidateThreshold, confirmFrames: c.tracker.confirmFrames,
            expectedThreshold: j.expectedThreshold, unexpectedThreshold: j.unexpectedThreshold,
            bassOctaveToleranceBelow: j.bassOctaveToleranceBelow, bassHarmonicToleranceBelow: j.bassHarmonicToleranceBelow,
            blockSize: settings.blockSize, arrivalDelayMs: options.arrivalDelayMs,
            hopSamples: c.streaming.hopSamples, rightMargin: c.streaming.rightMargin)
        return DiagReport(folder: folder.directory.path, createdAt: ref?.createdAt, inputProfile: ref?.inputProfile ?? profile.rawValue,
                          inputDevice: ref?.inputDevice ?? "", keyboard: ref?.keyboard ?? "", settings: settingsReport,
                          sequences: reports, templates: templateReport, warnings: warnings)
    }

    func apply(_ o: ChainOverrides, to s: inout ChainSettings) {
        if let v = o.minSalienceDB { s.configuration.tracker.minSalienceDB = v }
        if let v = o.ghostRatio { s.configuration.tracker.ghostRatio = v }
        if let v = o.retriggerRiseDB { s.configuration.tracker.minRetriggerRiseDB = v }
        if let v = o.fifthArtifactRatio { s.judge.fifthArtifactRatio = v; s.configuration.judge.fifthArtifactRatio = v }
        if let v = o.minSustain { s.configuration.tracker.minSustain = v }
        if let v = o.gateDB { s.configuration.tracker.gateDB = v }
        if let v = o.subOctaveRatio { s.configuration.tracker.subOctaveRatio = v }
        if let v = o.candidateThreshold { s.configuration.tracker.candidateThreshold = v }
        if let v = o.confirmFrames { s.configuration.tracker.confirmFrames = v }
        if let v = o.unexpectedThreshold { s.judge.unexpectedThreshold = v }
        if let v = o.expectedThreshold { s.judge.expectedThreshold = v }
    }

    /// Sound templates end abruptly after ~1 s; a short fade prevents the cut itself from appearing as a
    /// sound/attack (in the app, the sound continues to sound).
    static func fadedTemplate(_ a: MonoAudio) -> MonoAudio {
        var x = a.samples
        let n = min(x.count, Int(0.02 * a.sampleRate))
        for i in 0..<n { x[x.count - 1 - i] *= Float(i) / Float(max(1, n)) }
        return MonoAudio(samples: x, sampleRate: a.sampleRate)
    }

    static func check(chain: [NoteEvent], listener: [NoteEvent]) -> ListenerCheck {
        var rest = listener
        var diff = 0
        for e in chain {
            if let i = rest.firstIndex(where: { $0.midi == e.midi && abs($0.time - e.time) < 0.001
                && $0.ghostOf == e.ghostOf && $0.uncertain == e.uncertain }) {
                rest.remove(at: i)
            } else {
                diff += 1
            }
        }
        return ListenerCheck(listenerEvents: listener.count, chainEvents: chain.count, differences: diff + rest.count)
    }
}
