import Foundation
import Learning
import Recognition

/// Options for the mistake analysis (`diag-mistakes`).
public struct MistakesOptions: Sendable {
    public var folders: [String]
    public var variants: [LessonVariant]
    /// Distances of the five wrong strikes per octave (seconds).
    public var gaps: [Double] = [0.15, 0.25, 0.4, 0.7]
    /// Distance Neighbor Key → C (seconds).
    public var neighborGaps: [Double] = [0.4, 0.7, 1.0]
    /// Sentences of excerpts (each key a different strike, where applicable).
    public var instances = 3
    public var scenarios = true
    /// In addition to the real sound recording, check for synthetic (everyday sounds).
    public var syntheticNoise = true
    /// Features of all level rises as CSV (check of the strike search).
    public var strikeCSV: String?
    /// sound templates for the comparison results (`StrikeVerdictComputer`): Export, whose subdirectory
    /// "sound templates" provides the samples. nil = the first export with this subdirectory. The templates
    /// apply to all exports (the keyboard always sounds the same).
    public var templatesFrom: String?
    /// false: Chain without verdicts (variations with sound templates are excluded).
    public var useTemplates = true
    /// Correct known errors of the truth (`ReferenceCorrections`). false = without corrections.
    public var corrections = true

    public init(folders: [String], variants: [LessonVariant] = MistakesRun.defaultVariants) {
        self.folders = folders
        self.variants = variants
    }
}

/// Corrections of the truth: Steps in which it has been proven that a different key was pressed than the one
/// displayed.
///
/// Why? The benchmark assumes that the displayed key of each step has been played. In Test 6, repetitions,
/// user C4 played a seventh time when G4 was already displayed: The sound template comparison reported C4
/// there (similarity 0.970, distance 0.169), the app itself reported C4 with confidence 0.94, and counted an
/// uncertain G4 (0.36) as the expected G4. Without correction, a
/// scoring system that correctly recognizes these wrong keys as correct (the target G4 “not found,” the
/// following notes “wrong”) would apply, and the C4 segment would be included in the mixed test sequences as
/// “G4.”
public enum ReferenceCorrections {
    public struct Correction: Sendable {
        public var export: String
        public var sequence: String
        /// Time at which the app logged the step as recognized (±50 ms) – for a safe assignment.
        public var recognized: Double
        public var shown: Int
        public var played: Int
    }

    public static let known = [Correction(export: "Test 6", sequence: "repetitionen", recognized: 10.571, shown: 67, played: 60)]

    /// Corrects the steps of a recording; returns one line for the report per correction.
    public static func apply(export: String, sequence: String, steps: inout [ReferenceFile.GuidedStep]) -> [String] {
        var out: [String] = []
        for c in known where c.export == export && c.sequence == sequence {
            guard let i = steps.firstIndex(where: { $0.notes == [c.shown] && abs(($0.recognized ?? -1) - c.recognized) <= 0.05 }) else { continue }
            steps[i].notes = [c.played]
            out.append("\(export) · \(sequence), step \(i + 1) (\(Fmt.num(c.recognized, 2)) s): shown \(PitchLabel.name(c.shown)), "
                + "played \(PitchLabel.name(c.played))")
        }
        return out
    }
}

/// A prepared recording: events from the live stream and real strikes.
public struct PreparedSequence: Sendable {
    public var export: String
    public var id: String
    public var steps: [ReferenceFile.GuidedStep]
    public var deliveries: [Delivery]
    public var strikes: [Strike]
    public var noiseOnsets: Int
    public var isNoise: Bool
    /// Synthetic noise recording (`SyntheticNoise`): only for strict noise testing.
    public var isSynthetic = false
    public var duration: Double
    public var judge: JudgeParameters
    /// Tracker time minus level hit (seconds) for recognized strikes (calibration of the assignment).
    public var onsetOffsets: [Double]
    /// Examination of the judgments of the sound template comparison with the real strikes of this recording.
    public var verdictCheck = VerdictCheck()
}

/// Testing the offline chain with verdicts: Each verdict must carry the time of a note-on (same time axis),
/// and the key of the verdict must match the actual individual connections.
public struct VerdictCheck: Sendable {
    /// Judgments and such ones whose time is exactly that of a note-on.
    public var verdicts = 0
    public var onEventTime = 0
    /// Real strikes with a verdict (±80 ms); of which the correct key; of which the sure one (`isConfident`).
    public var strikes = 0
    public var judged = 0
    public var rightKey = 0
    public var rightConfident = 0
    /// Secure judgment for a different key than the one shown.
    public var wrongConfident: [String] = []
    /// Arrival of the verdict minus strike time (seconds).
    public var delays: [Double] = []
    /// Arrival of a note minus its strike time (seconds).
    public var eventDelays: [Double] = []

    public static func measure(run: ChainRun, strikes: [Strike], label: String) -> VerdictCheck {
        var c = VerdictCheck()
        let onTimes = Set(run.onEvents.map(\.event.time))
        c.eventDelays = run.onEvents.map { $0.arrival - $0.event.time }
        var all: [Recognition.StrikeVerdict] = []
        for d in run.deliveries {
            for v in d.verdicts {
                all.append(v)
                c.verdicts += 1
                if onTimes.contains(v.time) { c.onEventTime += 1 }
                c.delays.append(d.arrival - v.time)
            }
        }
        c.strikes = strikes.count
        for s in strikes {
            guard let v = all.filter({ abs($0.time - s.time) <= 0.08 }).min(by: { abs($0.time - s.time) < abs($1.time - s.time) }) else { continue }
            c.judged += 1
            if v.key == s.midi {
                c.rightKey += 1
                if v.isConfident() { c.rightConfident += 1 }
            } else if v.isConfident() {
                c.wrongConfident.append("\(label) \(Fmt.num(s.time, 2)) s: \(PitchLabel.name(s.midi)) → \(FindKeysLab.describe(v))")
            }
        }
        return c
    }

    public static func + (a: VerdictCheck, b: VerdictCheck) -> VerdictCheck {
        VerdictCheck(verdicts: a.verdicts + b.verdicts, onEventTime: a.onEventTime + b.onEventTime, strikes: a.strikes + b.strikes,
                     judged: a.judged + b.judged, rightKey: a.rightKey + b.rightKey, rightConfident: a.rightConfident + b.rightConfident,
                     wrongConfident: a.wrongConfident + b.wrongConfident, delays: a.delays + b.delays,
                     eventDelays: a.eventDelays + b.eventDelays)
    }
}

/// Measurement values of a variant.
public struct VariantReport: Sendable, Codable {
    public struct Regression: Sendable, Codable {
        /// Correct game (goals = steps): wrong “wrong” and found goals.
        public var fixedWrong: Int
        public var fixedFound: Int
        public var anyOctaveWrong: Int
        public var anyOctaveFound: Int
        public var targets: Int
        /// Sounds: false alarms from the filter (without the expected sound) and as a lesson (“wrong”,
        /// "found").
        public var noiseFilter: Int
        public var noiseLessonWrong: Int
        public var noiseLessonFound: Int
        /// Control: only the Cs, synthetically mixed.
        public var controlWrong: Int
        public var controlFound: Int
        public var controlTargets: Int
    }

    public var variant: LessonVariant
    public var wrongStrikes: [WrongStrikeAnalysis.SequenceResult]
    public var scenarios: [ScenarioResult]
    public var regression: Regression
    /// Strict sound test: 61 fixed targets and 12 sound classes (identifier e) per recording.
    public var noiseRuns: [NoiseRun]
    /// Overall score (benchmark).
    public var score: BenchmarkScore
    /// Beginner rating (`BeginnerWeights`).
    public var beginnerScore: BenchmarkScore
    /// Differences between the reconstructions and the originals (nil = filter not comparable).
    public var filterMismatches: Int?
    public var progressMismatches: Int
    /// App only: Does `FindKeysLab` match `LessonSimulation` (new counting)?
    public var lessonSimulationAgrees: Bool?
    /// Errors in the metrics a and b (correct play as a lesson): goals not found, wrong “wrong”.
    public var regressionCases: [String] = []
}

public struct MistakesReport: Sendable, Codable {
    public var exports: [String]
    public var sequences: [String]
    public var strikeStats: [String]
    public var library: [String]
    public var noiseSource: String
    /// Source of the sound templates for the verdicts ("–" = chain without verdicts).
    public var templateSource: String
    /// Corrected steps of the truth (`ReferenceCorrections`).
    public var corrections: [String] = []
    /// Recordings of the strict noise test (real and synthetic).
    public var noiseRecordings: [String]
    public var variants: [VariantReport]
    public var warnings: [String]
}

/// Runs the analysis of wrong keys: recordings through the live chain, mix test sequences, then evaluate
/// every variant (the chain runs only once per recording).
public final class MistakesRun {
    public let options: MistakesOptions
    private let progress: (String) -> Void

    public init(options: MistakesOptions, progress: @escaping (String) -> Void = { _ in }) {
        self.options = options
        self.progress = progress
    }

    /// Variations from the task statement and combinations.
    public static var defaultVariants: [LessonVariant] {
        var list: [LessonVariant] = [.app, .appTemplates, .version5]
        func v(_ name: String, _ change: (inout LessonVariant) -> Void) {
            var x = LessonVariant(name: name)
            change(&x)
            list.append(x)
        }
        v("unexpected 0.6") { $0.unexpectedThreshold = 0.6 }
        v("unexpected 0.5") { $0.unexpectedThreshold = 0.5 }
        v("conf. ≥ 0.45 + sustain ≥ 0.5") { $0.sustainedConfidence = 0.45; $0.sustainedMinimum = 0.5 }
        v("conf. ≥ 0.4 + sustain ≥ 0.6") { $0.sustainedConfidence = 0.4; $0.sustainedMinimum = 0.6 }
        v("uncertain from 0.7") { $0.uncertainFrom = 0.7 }
        v("uncertain from 0.6, sustain ≥ 0.2") { $0.uncertainFrom = 0.6; $0.uncertainMinSustain = 0.2 }
        v("explain only plausibly sounding ones") { $0.credibleHeardOnly = true }
        v("low (< C3) from 0.45") { $0.lowBelow = 48; $0.lowThreshold = 0.45 }
        v("no partial mapping") { $0.noPartialMapping = true }
        v("strikeWindow 0,08") { $0.strikeWindow = 0.08 }
        v("repeatWindow 0,5") { $0.repeatWindow = 0.5 }
        return list
    }

    static func label(for url: URL) -> String {
        let path = url.path
        if let r = path.range(of: #"Test Nr\. \d+"#, options: .regularExpression) {
            return "Test " + (path[r].split(separator: " ").last.map(String.init) ?? "")
        }
        if let r = path.range(of: #"\d{4}-\d{2}-\d{2}_\d{2}-\d{2}"#, options: .regularExpression) {
            let s = String(path[r])
            let p = s.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
            if p.count >= 5 { return "\(p[2]).\(p[1]). \(p[3]):\(p[4])" }
        }
        return url.lastPathComponent
    }

    public func run() throws -> MistakesReport {
        progress("Lade Basic Pitch …")
        let model = try BasicPitchModel()
        var prepared: [PreparedSequence] = []
        var library: [Int: [(clip: StrikeClip, order: Int)]] = [:]
        var noiseSegment: [Float] = []
        var noiseSource = "–"
        var fallbackNoise: (segment: [Float], source: String, level: Double)?
        var exports: [String] = []
        var warnings: [String] = []
        var corrected: [String] = []
        var scenarioSettings: ChainSettings?
        var csv = ["export;sequence;step;midi;time;rise;peak;modelOnset;modelNote;decay150;decay300;trackerEvent;recognized;strike"]
        defer {
            if let path = options.strikeCSV {
                try? (csv.joined(separator: "\n") + "\n").write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
            }
        }

        let folders = try options.folders.map { try ExportFolder.open($0) }
        // sound templates → Comparison for the judgments (such as `LiveListener.setKeyTemplates` in the app).
        var computer: StrikeVerdictComputer?
        var templateSource = "–"
        if options.useTemplates {
            let source = try options.templatesFrom.map { try ExportFolder.open($0) } ?? folders.first { !$0.templates.isEmpty }
            if let source, !source.templates.isEmpty {
                progress("Sound templates from \(Self.label(for: source.directory)) (\(source.templates.count) keys) …")
                var recordings: [KeyTemplateBank.Recording] = []
                for midi in source.templates.keys.sorted() {
                    guard let url = source.templates[midi], let a = try? AudioFiles.readMono(url), !a.samples.isEmpty else {
                        warnings.append("Sound template \(midi) not readable")
                        continue
                    }
                    recordings.append(StrikeVerdictComputer.recording(midi: midi, samples: a.samples, sampleRate: a.sampleRate))
                }
                computer = StrikeVerdictComputer(recordings: recordings)
                if let computer {
                    templateSource = "\(Self.label(for: source.directory)), \(computer.keys.count) keys (`\(source.templateDirectory?.path ?? source.directory.path)`)"
                } else {
                    warnings.append("The sound templates give no patterns – chain without verdicts")
                }
            } else {
                warnings.append(options.templatesFrom == nil ? "No export with a “Klangvorlagen” subfolder – chain without verdicts"
                    : "\(options.templatesFrom!): no sound templates – chain without verdicts")
            }
        }

        for (order, folder) in folders.enumerated() {
            let path = options.folders[order]
            guard let ref = folder.reference else { warnings.append("\(path): no reference.json"); continue }
            let label = Self.label(for: folder.directory)
            exports.append("\(label): `\(folder.directory.path)`")
            let profile = InputProfile(rawValue: ref.inputProfile) ?? .microphone
            var settings = ChainSettings.app(profile: profile)
            if let floor = ref.trackerNoiseFloorDB { settings.configuration.noiseFloorDB = Float(floor) }
            if scenarioSettings == nil { scenarioSettings = settings }
            let chain = LiveChain(model: model, settings: settings, verdicts: computer)
            for s in ref.sequences {
                guard s.isGuided, var steps = s.guidedSteps else { continue }
                if options.corrections { corrected += ReferenceCorrections.apply(export: label, sequence: s.id, steps: &steps) }
                let single = steps.filter { !$0.notes.isEmpty }.allSatisfy { $0.notes.count == 1 } && steps.contains { !$0.notes.isEmpty }
                guard single || s.isNoiseCheck else { continue }
                let audio: MonoAudio
                do { audio = try AudioFiles.readMono(folder.audioURL(for: s)) } catch {
                    warnings.append("\(label) \(s.id): \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
                    continue
                }
                progress("\(label) · \(s.id) (\(Fmt.num(audio.duration, 1)) s) …")
                let run = try chain.run(audio)
                // Room noise for the test results: the quietest spot of the sound recording, otherwise any
                // other.
                let quiet = ScenarioBuilder.quietestSegment(audio)
                let quietLevel = quiet.isEmpty ? 0 : quiet.map { Double($0 * $0) }.reduce(0, +) / Double(quiet.count)
                if s.isNoiseCheck, noiseSegment.isEmpty {
                    noiseSegment = quiet
                    noiseSource = "\(label) · \(s.id), quietest 1.5 s (\(Fmt.num(10 * log10(max(quietLevel, 1e-14)), 1)) dBFS)"
                } else if !quiet.isEmpty, fallbackNoise == nil || quietLevel < fallbackNoise!.level {
                    fallbackNoise = (quiet, "\(label) · \(s.id), quietest 1.5 s (\(Fmt.num(10 * log10(max(quietLevel, 1e-14)), 1)) dBFS)", quietLevel)
                }
                var strikes: [Strike] = []
                var noise = 0
                var offsets: [Double] = []
                if !s.isNoiseCheck {
                    (strikes, noise) = StrikeFinder.strikes(steps: steps, run: run)
                    if options.strikeCSV != nil {
                        for c in StrikeFinder.candidates(steps: steps, run: run) {
                            let st = c.strike
                            csv.append([label, s.id, "\(st.step)", "\(st.midi)", String(format: "%.3f", st.time), String(format: "%.1f", st.rise),
                                        String(format: "%.1f", st.peak), String(format: "%.2f", st.modelOnset), String(format: "%.2f", c.modelNote),
                                        String(format: "%.1f", c.decay150), String(format: "%.1f", c.decay300), c.trackerEvent ? "1" : "0",
                                        st.recognized ? "1" : "0", StrikeFinder.isStrike(c) ? "1" : "0"].joined(separator: ";"))
                        }
                    }
                    // Calibration: strike time of the tracker (next event of the key/octave) minus the strike
                    // in the level.
                    for st in strikes where st.recognized {
                        let evs = run.onEvents.map(\.event).filter { StrikeFinder.related(st.midi).contains($0.midi) && abs($0.time - st.time) <= 0.1 }
                        if let e = evs.min(by: { abs($0.time - st.time) < abs($1.time - st.time) }) { offsets.append(e.time - st.time) }
                    }
                    let onsets = StrikeFinder.levelOnsets(run.posteriorgram).map { run.posteriorgram.time(ofFrame: $0.frame) }
                    for c in ScenarioBuilder.clips(label: label, sequence: s.id, audio: audio, strikes: strikes, allOnsets: onsets,
                                                   pg: run.posteriorgram) {
                        library[c.midi, default: []].append((c, order))
                    }
                }
                var lessonJudge = settings.judge
                lessonJudge.unexpectedThreshold = max(lessonJudge.unexpectedThreshold, JudgeParameters.forLevel(0).unexpectedThreshold)
                prepared.append(PreparedSequence(export: label, id: s.id, steps: steps, deliveries: run.deliveries, strikes: strikes,
                                                 noiseOnsets: noise, isNoise: s.isNoiseCheck, duration: audio.duration,
                                                 judge: lessonJudge, onsetOffsets: offsets,
                                                 verdictCheck: VerdictCheck.measure(run: run, strikes: strikes, label: "\(label) · \(s.id)")))
            }
        }
        if noiseSegment.isEmpty, let f = fallbackNoise { noiseSegment = f.segment; noiseSource = f.source }

        // Second sound recording for the benchmark: There is only one real one (Test 4). The synthetic one
        // (chair, bottle, table, trackpad, clothing, hands – as in the example folder from `diag-sample`)
        // runs through the same chain with the settings of the first export. Fixed seed: The benchmark must
        // provide the same number from run to run.
        if options.syntheticNoise, let settings = scenarioSettings {
            var rng = SplitMix64(seed: 2026)
            let rec = SyntheticNoise.recording(rng: &rng, backgroundSeed: 2026 &+ 404)
            progress("Synthetic noises (\(Fmt.num(rec.duration, 1)) s) …")
            let run = try LiveChain(model: model, settings: settings, verdicts: computer)
                .run(MonoAudio(samples: rec.audio, sampleRate: rec.sampleRate))
            var lessonJudge = settings.judge
            lessonJudge.unexpectedThreshold = max(lessonJudge.unexpectedThreshold, JudgeParameters.forLevel(0).unexpectedThreshold)
            prepared.append(PreparedSequence(export: "synthetic", id: "geraeusche",
                                             steps: [.init(notes: [], shown: rec.shown, recognized: nil, left: rec.left)],
                                             deliveries: run.deliveries, strikes: [], noiseOnsets: 0, isNoise: true, isSynthetic: true,
                                             duration: rec.duration, judge: lessonJudge, onsetOffsets: []))
        }

        // Excerpts per key: the cleanest first (previous notes at the lowest volume), in case of a tie the
        // export order.
        var clips: [Int: [StrikeClip]] = [:]
        for (m, list) in library {
            clips[m] = list.sorted { a, b in
                let qa = a.clip.preMinusPeakDB < -20, qb = b.clip.preMinusPeakDB < -20
                if qa != qb { return qa }
                return a.order != b.order ? a.order < b.order : a.clip.source < b.clip.source
            }.map(\.clip)
        }
        let libraryLines = clips.keys.sorted().map { m in
            let l = clips[m]!
            return "\(PitchLabel.name(m)): \(l.count) (" + l.prefix(3).map { "\($0.source), before \(Fmt.num($0.preMinusPeakDB, 0)) dB" }.joined(separator: "; ") + ")"
        }

        // Mix test sequences and send them through the live chain.
        var scenarios: [(Scenario, [Delivery])] = []
        if options.scenarios, let settings = scenarioSettings, !clips.isEmpty {
            // The chain with the verdicts runs on mixed audio.
            let chain = LiveChain(model: model, settings: settings, verdicts: computer)
            let sr = clips.values.first?.first?.sampleRate ?? 48_000
            var specs: [(Scenario.Kind, Scenario.Direction, Double, Int)] = []
            for d in Scenario.Direction.allCases {
                for i in 0..<options.instances {
                    for g in options.gaps { specs.append((.fiveWrong, d, g, i)) }
                    for g in options.neighborGaps { specs.append((.neighborD, d, g, i)); specs.append((.neighborB, d, g, i)) }
                    specs.append((.control, d, 0, i))
                }
            }
            for (k, (kind, dir, gap, inst)) in specs.enumerated() {
                guard let sc = ScenarioBuilder.build(kind: kind, direction: dir, gap: gap, instance: inst, library: clips,
                                                     noise: noiseSegment, sampleRate: sr) else {
                    warnings.append("Test sequence \(kind.rawValue) \(dir.rawValue) can't be built (clips are missing)")
                    continue
                }
                progress("Test sequence \(k + 1)/\(specs.count): \(sc.name) (\(Fmt.num(sc.audio.duration, 1)) s) …")
                let run = try chain.run(sc.audio)
                scenarios.append((sc, run.deliveries))
            }
        }

        // Evaluate the variants.
        var reports: [VariantReport] = []
        let singles = prepared.filter { !$0.isNoise }
        let allNoises = prepared.filter(\.isNoise)
        // The existing noise columns of the regression stay with the real recordings (comparable with earlier
        // reports); the synthetic one only counts in the strict check.
        let noises = allNoises.filter { !$0.isSynthetic }
        for v in options.variants {
            if v.usesVerdicts && computer == nil {
                warnings.append("Variant “\(v.name)” is dropped: no sound templates")
                continue
            }
            progress("Variant \(v.name) …")
            var fm: Int? = v.filterMatchesApp ? 0 : nil
            var pm = 0
            func note(_ f: Int?, _ p: Int) { if let f { fm = (fm ?? 0) + f }; pm += p }

            var wrong: [WrongStrikeAnalysis.SequenceResult] = []
            for s in singles {
                let r = WrongStrikeAnalysis.analyze(export: s.export, sequence: s.id, steps: s.steps,
                                                    run: ChainRun(sampleRate: 0, duration: s.duration, deliveries: s.deliveries, heard: [],
                                                                  posteriorgram: .empty),
                                                    judge: s.judge, variant: v, strikes: s.strikes, noiseOnsets: s.noiseOnsets)
                note(r.filterMismatches, r.progressMismatches)
                wrong.append(r)
            }

            var reg = VariantReport.Regression(fixedWrong: 0, fixedFound: 0, anyOctaveWrong: 0, anyOctaveFound: 0, targets: 0,
                                               noiseFilter: 0, noiseLessonWrong: 0, noiseLessonFound: 0,
                                               controlWrong: 0, controlFound: 0, controlTargets: 0)
            var agrees: Bool? = v == .app ? true : nil
            var cases: [String] = []
            for s in singles {
                let playable = s.steps.filter { !$0.notes.isEmpty }
                let targets = playable.map { $0.notes[0] }
                let start = playable.first?.shown ?? 0
                for anyOctave in [false, true] {
                    let step = FindKeysStep(title: "", instruction: "", targets: targets, ordered: true, anyOctave: anyOctave)
                    let r = FindKeysLab.simulate(step: step, deliveries: s.deliveries, judge: s.judge, variant: v, start: start)
                    note(r.filterMismatches, r.progressMismatches)
                    if anyOctave { reg.anyOctaveWrong += r.committed.count; reg.anyOctaveFound += r.found.count }
                    else { reg.fixedWrong += r.committed.count; reg.fixedFound += r.found.count; reg.targets += targets.count }
                    let mode = "\(s.export) · \(s.id), \(anyOctave ? "every octave counts" : "fixed keys")"
                    if r.found.count < targets.count {
                        let k = r.found.count
                        let at = playable[k].recognized ?? playable[k].shown
                        cases.append("a · \(mode): \(r.found.count)/\(targets.count) found, stuck at target \(k + 1) "
                            + "(\(PitchLabel.name(targets[k])), \(playable[k].recognized == nil ? "shown" : "recognized by the app") at \(Fmt.num(at, 2)) s)"
                            + (r.verdictText(near: at, window: 0.15).map { " · " + $0 } ?? ""))
                    }
                    for w in r.committed {
                        cases.append("b · \(mode): “missed” \(PitchLabel.name(w.midi)) at \(Fmt.num(w.time, 2)) s"
                            + (w.target.map { " (target \(PitchLabel.name($0)))" } ?? "")
                            + (r.verdictText(near: w.time).map { " · " + $0 } ?? ""))
                    }
                }
                if v == .app {
                    // Counter-experiment with the existing lesson simulation (new counting method).
                    let run = ChainRun(sampleRate: 0, duration: s.duration, deliveries: s.deliveries, heard: [], posteriorgram: .empty)
                    if let l = LessonSimulation.run(steps: s.steps, run: run, judge: s.judge) {
                        let mine = [false, true].map { anyOctave -> (Int, Int) in
                            let step = FindKeysStep(title: "", instruction: "", targets: targets, ordered: true, anyOctave: anyOctave)
                            let r = FindKeysLab.simulate(step: step, deliveries: s.deliveries, judge: s.judge, variant: v, start: start)
                            return (r.found.count, r.committed.count)
                        }
                        let theirs = l.variants.filter { $0.name.hasPrefix("new") }.map { ($0.found, $0.wrong.count) }
                        if theirs.count != 2 || theirs[0] != mine[0] || theirs[1] != mine[1] { agrees = false }
                    }
                }
            }
            for s in noises {
                if v.usesVerdicts {
                    // False alarms of the real filter with judgments (without expected sound).
                    var filter = VerifiedExpectationFilter(parameters: v.judge(from: s.judge).forFindKeys(partialMatches: true),
                                                           usesVerdicts: true, verification: v.verification)
                    for d in s.deliveries {
                        let decisions = filter.ingest(d.events, expected: [], sounding: d.sounding) + filter.resolve(d.verdicts)
                            + filter.flush(now: d.arrival)
                        reg.noiseFilter += decisions.filter { $0.counted != nil }.count
                    }
                    reg.noiseFilter += filter.flush(now: .infinity).filter { $0.counted != nil }.count
                } else {
                    var lab = FilterLab(parameters: v.judge(from: s.judge), variant: v)
                    for d in s.deliveries {
                        reg.noiseFilter += lab.evaluate(d.events, expected: [], heard: d.sounding, ringing: []).filter { $0.counted != nil }.count
                    }
                }
                let step = FindKeysStep(title: "", instruction: "", targets: [WrongStrikeAnalysis.neverPlayedTarget(played: [], judge: s.judge)])
                let r = FindKeysLab.simulate(step: step, deliveries: s.deliveries, judge: s.judge, variant: v, start: s.steps.first?.shown ?? 0)
                note(r.filterMismatches, r.progressMismatches)
                reg.noiseLessonWrong += r.committed.count
                reg.noiseLessonFound += r.found.count
            }
            var noiseRuns: [NoiseRun] = []
            for s in allNoises {
                let r = NoiseCheck.run(recording: "\(s.export) · \(s.id)", deliveries: s.deliveries, judge: s.judge, variant: v,
                                       start: s.steps.first?.shown ?? 0)
                note(r.filterMismatches, r.progressMismatches)
                noiseRuns += r.runs
            }

            var scen: [ScenarioResult] = []
            for (sc, deliveries) in scenarios {
                let run = ChainRun(sampleRate: sc.audio.sampleRate, duration: sc.audio.duration, deliveries: deliveries, heard: [],
                                   posteriorgram: .empty)
                let judge = singles.first?.judge ?? JudgeParameters.forLevel(0)
                let r = ScenarioResult.evaluate(sc, run: run, judge: judge, variant: v)
                note(r.filterMismatches, r.progressMismatches)
                if sc.kind == .control {
                    reg.controlWrong += r.verdicts.reduce(0) { $0 + $1.committed } + r.unassigned
                    reg.controlFound += r.found
                    reg.controlTargets += r.targets
                }
                scen.append(r)
            }
            let score = BenchmarkScore.compute(regression: reg, wrongStrikes: wrong, scenarios: scen, noise: noiseRuns)
            let beginnerScore = BenchmarkScore.computeBeginner(regression: reg, wrongStrikes: wrong, scenarios: scen, noise: noiseRuns)
            reports.append(VariantReport(variant: v, wrongStrikes: wrong, scenarios: scen, regression: reg, noiseRuns: noiseRuns, score: score,
                                         beginnerScore: beginnerScore,
                                         filterMismatches: fm, progressMismatches: pm, lessonSimulationAgrees: agrees,
                                         regressionCases: cases))
        }

        let seqLines = prepared.map { p in
            p.isNoise ? "\(p.export) · \(p.id): noises\(p.isSynthetic ? " (synthetic, fixed seed)" : ""), \(Fmt.secs(p.duration))"
                : "\(p.export) · \(p.id): \(p.steps.count) steps, \(p.strikes.count) strikes (\(p.strikes.filter(\.recognized).count) of them recognized by the app), \(p.noiseOnsets) level rises without a tone"
        }
        let allOffsets = prepared.flatMap(\.onsetOffsets).sorted()
        var stats: [String] = []
        if !allOffsets.isEmpty {
            func q(_ p: Double) -> Double { allOffsets[min(allOffsets.count - 1, Int(Double(allOffsets.count) * p))] }
            stats.append("Tracker strike time minus level strike (recognized strikes, n = \(allOffsets.count)): "
                + "5% \(Fmt.ms(q(0.05) * 1000)) · median \(Fmt.ms(q(0.5) * 1000)) · 95% \(Fmt.ms(q(0.95) * 1000))")
        }
        let recognizedSteps = prepared.filter { !$0.isNoise }.reduce(0) { $0 + $1.steps.filter { $0.recognized != nil }.count }
        let recognizedCovered = prepared.filter { !$0.isNoise }.reduce(0) { acc, p in
            acc + p.steps.filter { st in st.recognized.map { r in p.strikes.contains { abs($0.time - r) <= 0.08 } } ?? false }.count
        }
        stats.append("Steps recognized by the app with a level strike (±80 ms): \(recognizedCovered)/\(recognizedSteps)")
        if computer != nil {
            let c = prepared.filter { !$0.isNoise }.map(\.verdictCheck).reduce(VerdictCheck(), +)
            let n = prepared.map(\.verdictCheck).reduce(VerdictCheck(), +)
            let delays = n.delays.sorted()
            let eventDelays = n.eventDelays.sorted()
            func quantile(_ a: [Double], _ p: Double) -> String { a.isEmpty ? "–" : Fmt.num(a[min(a.count - 1, Int(Double(a.count) * p))], 2) }
            func q(_ p: Double) -> String { quantile(delays, p) }
            stats.append("Verdicts of the sound template matching (all recordings): \(n.verdicts), of these at the time of a note-on: \(n.onEventTime) · "
                + "arrival minus strike: median \(q(0.5)) s, 95% \(q(0.95)) s, max \(q(1)) s · for comparison note-on: median "
                + "\(quantile(eventDelays, 0.5)) s, 5 % \(quantile(eventDelays, 0.05)) s, 95 % \(quantile(eventDelays, 0.95)) s")
            stats.append("Verdicts at the real single strikes: \(c.judged)/\(c.strikes) with a verdict (±80 ms) · right key \(c.rightKey) · "
                + "of these confident \(c.rightConfident) · confident for another key: \(c.wrongConfident.count)"
                + (c.wrongConfident.isEmpty ? "" : " (" + c.wrongConfident.joined(separator: "; ") + ")"))
        }
        return MistakesReport(exports: exports, sequences: seqLines, strikeStats: stats, library: libraryLines, noiseSource: noiseSource,
                              templateSource: templateSource, corrections: corrected,
                              noiseRecordings: allNoises.map { "\($0.export) · \($0.id)" }, variants: reports, warnings: warnings)
    }
}
