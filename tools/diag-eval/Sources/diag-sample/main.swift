import DiagCore
import Foundation
import Recognition
import SoundEngine

// diag-sample: generates a synthetic diagnostic export in the app's format to check diag-eval.
//
// - Recordings: OfflineRenderer (System Piano) → SignalDegrader profile .keyboardSpeaker → Microphone noise,
//   48 kHz, CAF as calibrationService.writeCAF.
// - The "app" is played back with the real LiveListener (blocks such as InputTap, host times): This results
//   in liveNotes and the times of the steps (recognized/continue) as in DiagnosticsService.
// - Built-in errors, so that the report has something to show: a wrong neighbor key before the right one, a
//   skipped step, a wrong chord tone, in the metronome run a wrong and a missing note.
// - "Sounds": a step without an expected tone with synthetic everyday sounds (chair, backrest, bottle, table,
//   trackpad, clothing, hands; like noise robustness tests) directly at the microphone.
// - liveNotes with the ExpectationFilter evaluation via `DiagnosticLiveLog` (PianostrideKit) as in the app.
// - result.json like DiagnosticsService.evaluate (Basic Pitch offline), sound templates like recordTemplates.

let usage = "Usage: diag-sample <target folder> [--seed <n>] [--no-templates] [--keys <from>-<to>]"

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

struct Config {
    var target = ""
    var seed: UInt64 = 7
    var templates = true
    var keys: ClosedRange<Int> = 36...96
}

func parse(_ args: [String]) -> Config {
    var c = Config()
    var target: String?
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--seed":
            i += 1
            guard i < args.count, let v = UInt64(args[i]) else { fail(usage) }
            c.seed = v
        case "--no-templates": c.templates = false
        case "--keys":
            i += 1
            let parts = i < args.count ? args[i].split(separator: "-").compactMap { Int($0) } : []
            guard parts.count == 2, parts[0] <= parts[1] else { fail(usage) }
            c.keys = max(36, parts[0])...min(96, parts[1])
        default:
            if args[i].hasPrefix("-") || target != nil { fail(usage) }
            target = args[i]
        }
        i += 1
    }
    guard let target else { fail(usage) }
    c.target = target
    return c
}

let config = parse(Array(CommandLine.arguments.dropFirst()))
let rate = 48_000.0
let dir = URL(fileURLWithPath: (config.target as NSString).expandingTildeInPath, isDirectory: true)
var rng = SplitMix64(seed: config.seed)

@MainActor func uniform(_ r: ClosedRange<Double>) -> Double { r.lowerBound + (r.upperBound - r.lowerBound) * Double(rng.next() >> 11) / Double(1 << 53) }

/// Speakers + room + microphone noise as in the recognition tests (GhostNoteTests).
@MainActor func microphone(_ clean: [Float], seed: UInt64) -> [Float] {
    let degraded = SignalDegrader.apply(.keyboardSpeaker, to: DSP.normalized(clean), sampleRate: rate, seed: seed)
    var x = DSP.normalized(degraded, peak: 0.3)
    var noise = SplitMix64(seed: seed &+ 99)
    for i in x.indices { x[i] += Float(noise.nextGaussian()) * 0.0003 }
    return x
}

// MARK: Simulated app (real LiveListener)

struct Batch {
    var arrival: Double
    var events: [NoteEvent]
    var sounding: Set<Int>
}

/// The recording is played through the LiveListener in input-tap-like blocks (≈ 5 ms). Times are relative to
/// the start of the recording; `arrival` = block end + 15 ms (GPU, Main Thread).
@MainActor func appListen(_ audio: [Float], model: BasicPitchModel, noiseFloor: Float) -> [Batch] {
    var c = LiveListenerConfiguration.preset(.microphone)
    c.noiseFloorDB = noiseFloor
    let listener = LiveListener(model: model, configuration: c)
    listener.start()
    let host0 = 5_000.0
    let sizes = [240, 256, 241, 480, 255, 512]
    var batches: [Batch] = []
    var heard: Set<Int> = []
    var i = 0, k = 0
    let input = audio + [Float](repeating: 0, count: Int(0.5 * rate))
    while i < input.count {
        let n = min(sizes[k % sizes.count], input.count - i)
        let outs = listener.processSynchronously(samples: Array(input[i..<(i + n)]), sampleRate: rate, hostTime: host0 + Double(i) / rate)
        i += n
        k += 1
        for o in outs {
            switch o {
            case .notes(let e):
                let shifted = e.map { var x = $0; x.time -= host0; return x }
                batches.append(Batch(arrival: Double(i) / rate + 0.015, events: shifted, sounding: heard))
            case .heard(let h): heard = h.keys
            case .level, .keyLevels, .strikes: break
            }
        }
    }
    listener.stop()
    return batches
}

@MainActor func judgeParameters() -> JudgeParameters {
    var j = LiveListenerConfiguration.preset(.microphone).judge
    j.unexpectedThreshold = max(j.unexpectedThreshold, JudgeParameters.forLevel(0).unexpectedThreshold)
    return j
}

// MARK: Sequences (such as DiagnosticSequence.all)

struct SampleSequence {
    var id: String
    var name: String
    var bpm: Double
    var steps: [[Int]]
    var beats: [Double]
    var guided: Bool

    var beatSeconds: Double { 60 / bpm }
    var tolerance: Double { min(0.15, 0.45 * (beats.min() ?? 1) * beatSeconds) }
}

let triads: [[Int]] = [[60, 64, 67], [65, 69, 72], [67, 71, 74], [57, 60, 64], [62, 65, 69], [64, 67, 71],
                       [48, 52, 55], [55, 59, 62], [53, 57, 60], [60, 63, 67], [72, 76, 79]]
let progression: [[Int]] = [[36, 48, 60, 64, 67], [43, 55, 59, 62, 67], [45, 57, 60, 64, 69], [41, 53, 60, 65, 69]]
let scaleUp = [60, 62, 64, 65, 67, 69, 71, 72, 74, 76, 77, 79, 81, 83, 84]
let scale = scaleUp + scaleUp.reversed().dropFirst()
let sequences: [SampleSequence] = [
    SampleSequence(id: "einzeltoene", name: "Single Notes C2–C7", bpm: 90,
                   steps: stride(from: 36, through: 96, by: 3).map { [$0] }, beats: Array(repeating: 2, count: 21), guided: true),
    SampleSequence(id: "dreiklaenge", name: "Triads", bpm: 80, steps: triads, beats: Array(repeating: 2, count: triads.count), guided: true),
    SampleSequence(id: "akkorde-bass", name: "Chords With Bass", bpm: 72, steps: progression + progression,
                   beats: Array(repeating: 2, count: 8), guided: true),
    SampleSequence(id: "tonleiter-langsam", name: "Scale Slow", bpm: 60, steps: scale.map { [$0] },
                   beats: Array(repeating: 1, count: scale.count), guided: false),
    // Like "Sounds" in the app: a step without an expected sound, ~25 s of everyday sounds, then "Done".
    SampleSequence(id: "geraeusche", name: "Noises", bpm: 60, steps: [[]], beats: [30], guided: true),
]

// MARK: Sounds (such as Noise Robustness Tests, including chair and bottle)

/// Everyday sounds on the keyboard, synthetic. Earlier versions: The chair squeaking and the backrest moving
/// resulted in "played" keys in a lesson; the user also called opening a bottle and tapping it on the table
/// "playing".
enum NoiseKind: String, CaseIterable {
    case chairSqueak = "chair squeaking"
    case leanBack = "leaning back"
    case bottle = "bottle"
    case tableTap = "table"
    case trackpad = "Trackpad"
    case rustle = "clothing"
    case clap = "hands"
}

/// A sound with peak level (or with click effect effective level) `db` dBFS, 48 kHz.
@MainActor func noiseEvent(_ kind: NoiseKind, db: Double) -> [Float] {
    let a = Float(pow(10, db / 20))
    func noise(_ n: Int) -> [Float] { (0..<n).map { _ in Float(rng.nextGaussian()) } }
    func toPeak(_ x: [Float]) -> [Float] { let p = DSP.peak(x); return p > 0 ? x.map { $0 / p * a } : x }
    func toRMS(_ x: [Float]) -> [Float] { let r = DSP.rms(x[...]); return r > 0 ? x.map { $0 / r * a } : x }
    /// Squeaking/Knocking: Stick-slip with a sliding fundamental frequency, partials 1–6, roughness.
    func squeak(from f0: Double, to f1: Double, seconds: Double, pulses: Double, roughness: Float) -> [Float] {
        let n = Int(seconds * rate)
        var phase = 0.0
        return (0..<n).map { i in
            let t = Double(i) / rate, u = t / seconds
            let f = f0 + (f1 - f0) * u + 6 * sin(2 * .pi * 5.5 * t)
            phase += 2 * .pi * f / rate
            var v = 0.0
            for (k, g) in [1.0, 0.7, 0.45, 0.3, 0.2, 0.12].enumerated() { v += g * sin(Double(k + 1) * phase) }
            let env = sin(.pi * u) * (0.55 + 0.45 * abs(sin(.pi * pulses * u)))
            return Float(v * env) + roughness * Float(rng.nextGaussian()) * Float(env)
        }
    }
    switch kind {
    case .chairSqueak:
        return toPeak(squeak(from: uniform(480...560), to: uniform(700...820), seconds: uniform(0.35...0.6), pulses: 7, roughness: 0.15))
    case .leanBack:
        return toPeak(squeak(from: uniform(170...200), to: uniform(130...150), seconds: uniform(0.5...0.8), pulses: 11, roughness: 0.5))
    case .bottle:
        // Crack of the lid (clicks), then hiss.
        var x = [Float](repeating: 0, count: Int(0.8 * rate))
        for _ in 0..<12 {
            let start = Int(uniform(0...0.4) * rate)
            for (j, v) in noise(Int(0.003 * rate)).enumerated() where start + j < x.count {
                x[start + j] += v * Float(exp(-Double(j) / (0.0005 * rate))) * Float(uniform(0.4...1))
            }
        }
        var hiss = noise(Int(0.35 * rate))
        var hp = Biquad.highpass(cutoff: 2_000, sampleRate: rate), lp = Biquad.lowpass(cutoff: 6_000, sampleRate: rate)
        hp.process(&hiss)
        lp.process(&hiss)
        let hissStart = Int(0.42 * rate)
        for (j, v) in hiss.enumerated() where hissStart + j < x.count {
            x[hissStart + j] += 0.3 * v * Float(exp(-Double(j) / (0.12 * rate)))
        }
        return toPeak(x)
    case .tableTap:
        let n = Int(0.15 * rate)
        return toPeak((0..<n).map { i in
            let t = Double(i) / rate
            return Float(sin(2 * .pi * 70 * t) * exp(-t / 0.025)) + (i < 60 ? Float(rng.nextGaussian()) * 0.5 : 0)
        })
    case .trackpad:
        let n = Int(0.03 * rate)
        return toPeak((0..<n).map { i in
            let t = Double(i) / rate
            return Float(sin(2 * .pi * 230 * t) * exp(-t / 0.005)) + (i < 80 ? Float(rng.nextGaussian()) * 0.6 : 0)
        })
    case .rustle:
        var x = noise(Int(0.6 * rate))
        var lp = Biquad.lowpass(cutoff: 2_000, sampleRate: rate)
        lp.process(&x)
        for i in x.indices { x[i] *= Float(sin(Double.pi * Double(i) / Double(x.count))) * Float(0.5 + 0.5 * sin(Double(i) / rate * 2 * .pi * 7)) }
        return toRMS(x)
    case .clap:
        var x = noise(Int(0.02 * rate))
        var hp = Biquad.highpass(cutoff: 800, sampleRate: rate), lp = Biquad.lowpass(cutoff: 2_500, sampleRate: rate)
        hp.process(&x)
        lp.process(&x)
        return toPeak(x.enumerated().map { $0.element * Float(exp(-Double($0.offset) / (0.005 * rate))) })
    }
}

/// Sound recording plan: a step without sound from 0.3 s, "Finished" after ~25 s; along with the sounds.
@MainActor func planNoise() -> (plan: GuidedPlan, audio: [Float], events: [(time: Double, kind: NoiseKind)]) {
    var p = GuidedPlan()
    p.shown = [0.3]
    var t = 1.0
    var events: [(time: Double, kind: NoiseKind)] = []
    var audio = [Float](repeating: 0, count: Int(45 * rate))
    // Each type twice, once quieter, once louder; 1.5–2.5 seconds of rest in between.
    for kind in NoiseKind.allCases + NoiseKind.allCases.reversed() {
        let loud = events.contains { $0.kind == kind }
        let db = kind == .rustle ? (loud ? -32.0 : -40) : (loud ? -10.0 : -20)
        let x = noiseEvent(kind, db: db)
        let start = Int(t * rate)
        for (j, v) in x.enumerated() where start + j < audio.count { audio[start + j] += v }
        events.append((t, kind))
        t += Double(x.count) / rate + uniform(1.2...2.2)
    }
    p.left = [t + 0.4]
    p.duration = t + 0.4 + 1.2 // // "Done," then the app takes another 1.2 seconds to record.
    var noise = SplitMix64(seed: config.seed &+ 404)
    audio = Array(audio.prefix(Int(p.duration * rate)))
    audio += [Float](repeating: 0, count: max(0, Int(p.duration * rate) - audio.count))
    for i in audio.indices { audio[i] += Float(noise.nextGaussian()) * 0.0003 }
    return (p, audio, events)
}

/// Planned recording at your own pace: displayed/continued and played tones.
struct GuidedPlan {
    var shown: [Double] = []
    var left: [Double] = []
    var notes: [RenderNote] = []
    var duration = 0.0
}

@MainActor func planGuided(_ s: SampleSequence) -> GuidedPlan {
    var p = GuidedPlan()
    var t = 0.3 // // The app shows the first step after a 300 ms buffer
    for (i, step) in s.steps.enumerated() {
        p.shown.append(t)
        if s.id == "einzeltoene" && i == 9 {
            // The user doesn't find the key and presses Next.
            t += 4.0
            p.left.append(t)
            continue
        }
        var onset = t + uniform(0.9...1.8)
        let velocity = Int(uniform(72...100))
        if s.id == "einzeltoene" && i == 5 {
            // First the neighbor key, then the right one.
            p.notes.append(RenderNote(midi: step[0] + 1, start: onset, duration: 0.5, velocity: velocity))
            onset += 1.0
        }
        var played = step
        if s.id == "dreiklaenge" && i == 2, let third = played.dropFirst().first {
            // Incorrect chord tone (a half step too low), corrected after one second.
            let wrong = played.map { $0 == third ? third - 1 : $0 }
            for (k, m) in wrong.enumerated() {
                p.notes.append(RenderNote(midi: m, start: onset + Double(k) * 0.012, duration: 0.6, velocity: velocity))
            }
            onset += 1.2
            played = step
        }
        for (k, m) in played.enumerated() {
            p.notes.append(RenderNote(midi: m, start: onset + Double(k) * uniform(0.0...0.012), duration: uniform(0.7...1.0),
                                      velocity: max(50, velocity - Int(uniform(0...12)))))
        }
        // Recognition ≈ 0.2 s after the strike, then 600 ms display "belongs", query every 40 ms.
        t = onset + 0.25 + 0.6 + uniform(0...0.04)
        p.left.append(t)
    }
    p.duration = t + 1.2 // // "finishing": the app takes another 1.2 s to load
    return p
}

/// Evaluate the simulated live detection like `DiagnosticsService.runGuidedRecording` or `runNoiseRecording`
/// - with the same live log (`DiagnosticLiveLog`, PianostrideKit).
@MainActor func simulateGuided(_ s: SampleSequence, plan: GuidedPlan, batches: [Batch]) -> ([ReferenceFile.GuidedStep], [ReferenceFile.LiveNote]) {
    var log = DiagnosticLiveLog(parameters: judgeParameters(), origin: 0)
    var heard: [[Int: Double]] = Array(repeating: [:], count: s.steps.count)
    for b in batches {
        let active = plan.left.last.map { b.arrival < $0 } ?? false
        let idx = active ? (plan.shown.lastIndex { $0 <= b.arrival } ?? 0) : nil
        let expected = idx.map { Set(s.steps[$0]) }
        let decisions = log.record(b.events, expected: expected, sounding: b.sounding)
        guard let idx, let expected else { continue }
        for m in decisions.compactMap(\.counted) where expected.contains(m) && heard[idx][m] == nil {
            heard[idx][m] = b.events.first { $0.kind == .on && ($0.midi == m || $0.midi == m + 12) }?.time ?? b.arrival
        }
    }
    let live = log.notes.map { n in
        ReferenceFile.LiveNote(time: n.time, midi: n.midi, confidence: n.confidence, activation: n.activation, salience: n.salience,
                               sustain: n.sustain, ghostOf: n.ghostOf, uncertain: n.uncertain, counted: n.counted, unexpected: n.unexpected)
    }
    let steps = s.steps.indices.map { i -> ReferenceFile.GuidedStep in
        let complete = Set(s.steps[i]).isSubset(of: heard[i].keys)
        return ReferenceFile.GuidedStep(notes: s.steps[i], shown: plan.shown[i],
                                        recognized: complete ? heard[i].values.min() : nil, left: plan.left[i])
    }
    return (steps, live)
}

// MARK: Analysis like the app (result.json)

@MainActor func appEvaluate(_ audio: [Float], model: BasicPitchModel) throws -> [DetectedNote] {
    let x22 = DSP.resample(audio, from: rate, to: BasicPitchModel.sampleRate)
    return NoteExtractor.extract(try model.transcribeOffline(x22))
}

/// Like `DiagnosticsService.evaluateGuided` (DiagnosticScoring.guided from PianostrideKit).
@MainActor func appEvaluateGuided(id: String, name: String, steps: [ReferenceFile.GuidedStep], notes: [DetectedNote],
                                  live: [ReferenceFile.LiveNote]) -> ResultFile.Entry {
    let s = DiagnosticScoring.guided(steps: steps.map { .init(notes: $0.notes, shown: $0.shown, recognized: $0.recognized, left: $0.left) },
                                     notes: notes, latency: 0)
    let noise = !steps.isEmpty && steps.allSatisfy(\.expectsNothing)
    return ResultFile.Entry(id: id, name: name, reference: s.reference, detected: s.detected, matched: s.matched,
                            octaveErrors: s.octaveErrors, precision: s.precision, recall: s.recall, f1: s.f1, meanOnsetErrorMs: 0,
                            maxOnsetErrorMs: 0, toleranceMs: 0, latencyMs: 0, detectedNotes: notes, noiseCheck: noise ? true : nil,
                            falseAlarms: steps.contains(where: \.expectsNothing) ? s.falseAlarms : nil,
                            liveFalseAlarms: noise ? live.filter { $0.counted != nil && $0.unexpected == true }.count : nil)
}

// MARK: Flow

do {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    log("Lade Basic Pitch …")
    let model = try BasicPitchModel()
    var refSequences: [ReferenceFile.Sequence] = []
    var results: [ResultFile.Entry] = []
    var calibratedFloor: Float?

    for s in sequences {
        if s.guided {
            let isNoise = s.steps.allSatisfy(\.isEmpty)
            let plan: GuidedPlan
            let audio: [Float]
            if isNoise {
                // Room sounds directly at the microphone (not through the keyboard speaker).
                let n = planNoise()
                plan = n.plan
                audio = n.audio
                log("\(s.id): \(n.events.count) noises without a tone (\(Set(n.events.map(\.kind.rawValue)).sorted().joined(separator: ", "))), "
                    + "\(String(format: "%.1f", plan.duration)) s …")
            } else {
                plan = planGuided(s)
                log("\(s.id): rendering \(s.steps.count) steps, \(String(format: "%.1f", plan.duration)) s …")
                var clean = try OfflineRenderer.render(notes: plan.notes, sampleRate: rate, tail: 0)
                clean += [Float](repeating: 0, count: max(0, Int(plan.duration * rate) - clean.count))
                audio = Array(microphone(clean, seed: config.seed &+ UInt64(s.id.count)).prefix(Int(plan.duration * rate)))
            }
            if calibratedFloor == nil {
                // “Calibration”: measure the silence before the first strike (like the noise measurement of
                // the app).
                var est = NoiseFloorEstimator(sampleRate: rate)
                est.add(Array(audio.prefix(Int(1.1 * rate))))
                calibratedFloor = try est.result().recommendedTrackerFloorDB
                log("Noise floor (simulated calibration): \(String(format: "%.1f", calibratedFloor!)) dBFS")
            }
            let batches = appListen(audio, model: model, noiseFloor: calibratedFloor ?? -65)
            let (steps, live) = simulateGuided(s, plan: plan, batches: batches)
            log(isNoise ? "  app: \(live.filter { $0.unexpected == true }.count) false alarms, liveNotes \(live.count)"
                        : "  app recognized: \(steps.filter { $0.recognized != nil }.count)/\(steps.count), liveNotes \(live.count)")
            try AudioFiles.writeCAF(audio, sampleRate: rate, to: dir.appendingPathComponent("\(s.id).caf"))
            refSequences.append(.init(id: s.id, name: s.name, file: "\(s.id).caf", bpm: s.bpm, sampleRate: rate,
                                      toleranceSeconds: s.tolerance, firstBeatOffsetSeconds: 0,
                                      events: steps.flatMap { st in st.notes.map { .init(midi: $0, onset: st.recognized ?? st.shown) } },
                                      mode: "guided", guidedSteps: steps, liveNotes: live))
            results.append(appEvaluateGuided(id: s.id, name: s.name, steps: steps, notes: try appEvaluate(audio, model: model), live: live))
        } else {
            // Metronome: 300 ms pre-run, clicks from 0.3 s after start (+ 12 ms output latency), four beats
            // count-in.
            let firstClick = 0.3 + 0.3 + 0.012
            let countIn = 4
            let offset = firstClick + Double(countIn) * s.beatSeconds
            var onsets: [Double] = []
            var t = 0.0
            for b in s.beats { onsets.append(t + offset); t += b * s.beatSeconds }
            let playSeconds = t
            var notes: [RenderNote] = []
            for (i, (step, onset)) in zip(s.steps, onsets).enumerated() {
                if i == 17 { continue } // // A note omitted
                let midi = i == 10 ? step[0] + 1 : step[0] // // A neighbor key “wrong”
                notes.append(RenderNote(midi: midi, start: onset + uniform(-0.02...0.05), duration: 0.8 * s.beatSeconds,
                                        velocity: Int(uniform(70...95))))
            }
            let duration = 0.3 + 0.3 + Double(countIn) * s.beatSeconds + playSeconds + 1.5
            log("\(s.id): metronome, rendering \(String(format: "%.1f", duration)) s …")
            var clean = try OfflineRenderer.render(notes: notes, sampleRate: rate, tail: 0)
            clean += [Float](repeating: 0, count: max(0, Int(duration * rate) - clean.count))
            var audio = Array(microphone(clean, seed: config.seed &+ 31).prefix(Int(duration * rate)))
            // Clicks from the Mac speakers (app sound), quieter than the keyboard.
            let beats = countIn + Int(ceil(playSeconds / s.beatSeconds))
            for k in 0..<beats {
                let click = Metronome.clickSamples(accent: k % 4 == 0, sampleRate: rate)
                let start = Int((firstClick + Double(k) * s.beatSeconds) * rate)
                for (j, v) in click.enumerated() where start + j < audio.count { audio[start + j] += 0.05 * v }
            }
            try AudioFiles.writeCAF(audio, sampleRate: rate, to: dir.appendingPathComponent("\(s.id).caf"))
            let reference = zip(s.steps, onsets).map { ReferenceFile.Event(midi: $0.0[0], onset: $0.1) }
            refSequences.append(.init(id: s.id, name: s.name, file: "\(s.id).caf", bpm: s.bpm, sampleRate: rate,
                                      toleranceSeconds: s.tolerance, firstBeatOffsetSeconds: offset, events: reference,
                                      mode: "metronome", guidedSteps: nil, liveNotes: []))
            let detected = try appEvaluate(audio, model: model)
            let score = TranscriptionScore.evaluate(reference: reference.map { ($0.midi, $0.onset) }, detected: detected,
                                                    tolerance: s.tolerance, latency: 0)
            results.append(ResultFile.Entry(id: s.id, name: s.name, reference: score.reference, detected: score.detected,
                                            matched: score.matched, octaveErrors: score.octaveErrors, precision: score.precision,
                                            recall: score.recall, f1: score.f1, meanOnsetErrorMs: score.meanOnsetError * 1000,
                                            maxOnsetErrorMs: score.maxOnsetError * 1000, toleranceMs: s.tolerance * 1000,
                                            latencyMs: 0, detectedNotes: detected))
        }
    }

    let reference = ReferenceFile(inputProfile: "microphone", inputDevice: "MacBook Pro Microphone (synthetic)", createdAt: Date(),
                                  sequences: refSequences)
    try ExportJSON.encoder.encode(reference).write(to: dir.appendingPathComponent("reference.json"))
    let note = "Onset comparison with a tolerance per sequence; times in seconds from the start of the recording, latency subtracted."
    try ExportJSON.encoder.encode(ResultFile(createdAt: Date(), note: note, results: results))
        .write(to: dir.appendingPathComponent("result.json"))

    if config.templates {
        // Sound templates like CalibrationService.recordTemplates: recording from the strike confirmed by
        // live detection − 50 ms, 1 s long.
        let tdir = dir.appendingPathComponent(ExportFolder.templateFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: tdir, withIntermediateDirectories: true)
        let parameters = judgeParameters()
        var fallback: [Int] = []
        for midi in config.keys {
            let start = 0.6
            let clean = try OfflineRenderer.render(notes: [RenderNote(midi: midi, start: start, duration: 0.9, velocity: Int(uniform(78...96)))],
                                                   sampleRate: rate, tail: 0.8)
            let audio = microphone(clean, seed: UInt64(midi) &* 7919 &+ config.seed)
            var filter = ExpectationFilter(parameters: parameters)
            var onset: Double?
            for b in appListen(audio, model: model, noiseFloor: calibratedFloor ?? -65) where onset == nil {
                for m in filter.accept(b.events, expected: [midi], sounding: b.sounding) where m == midi {
                    onset = b.events.filter { $0.kind == .on }.first { e in
                        e.midi == m || parameters.mapToExpected(e.midi, expected: [m]) == m
                    }?.time
                    break
                }
            }
            if onset == nil { fallback.append(midi) }
            let from = max(0, Int(((onset ?? start) - 0.05) * rate))
            let to = min(audio.count, from + Int(1.05 * rate))
            try AudioFiles.writeCAF(Array(audio[from..<to]), sampleRate: rate, to: tdir.appendingPathComponent("\(midi).caf"))
        }
        log("Sound templates: \(config.keys.count) written" + (fallback.isEmpty ? "" :
            " – not recognized by the simulated app (cut at the rendered strike): \(fallback.map { PitchLabel.name($0) }.joined(separator: " "))"))
    }
    log("Done: \(dir.path)")
} catch {
    fail("Error: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
}
