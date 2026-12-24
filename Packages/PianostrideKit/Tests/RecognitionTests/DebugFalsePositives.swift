import Foundation
import Testing
@testable import SoundEngine
@testable import Recognition

@Suite("Debug", .serialized, .disabled(if: ProcessInfo.processInfo.environment["TW_DEBUG"] == nil))
struct DebugFalsePositives {
    @Test func dump() throws {
        let model = BasicPitchPrototypeTests.model
        let silence = [Float](repeating: 0, count: BasicPitchModel.windowSamples)
        let r = try silence.withUnsafeBufferPointer { try model.predictWindow($0) }
        var maxBins: [(Int, Float)] = []
        for b in 0..<88 { maxBins.append((b + 21, r.note.map { $0[b] }.max()!)) }
        print("SILENCE note max:", maxBins.filter { $0.1 > 0.1 }.map { "\($0.0):\(String(format: "%.2f", $0.1))" })
        for s in [Scenario.singleNotes(), Scenario.triads(), Scenario.repeatedNotes()] {
            let audio = DSP.resample(DSP.normalized(try OfflineRenderer.render(notes: s.notes)), from: 48_000, to: 22_050)
            let pg = try model.transcribeOffline(audio)
            let det = NoteExtractor.extract(pg)
            print("== \(s.name)")
            for d in det {
                let match = s.notes.contains { $0.midi == d.midi && abs($0.start - d.onset) < 0.05 }
                if !match {
                    let near = s.notes.filter { abs($0.start - d.onset) < 0.1 || (d.onset > $0.start && d.onset < $0.start + $0.duration) }.map(\.midi)
                    print(String(format: "FP midi %d t %.3f dur %.3f conf %.2f  sounding/near: %@", d.midi, d.onset, d.duration, d.confidence, near.description))
                }
            }
        }
    }
}

@Suite("Debug wait mode", .serialized, .disabled(if: ProcessInfo.processInfo.environment["TW_DEBUG"] == nil))
struct DebugWaitMode {
    /// Events and verdicts of the failure simulation (living room) with times.
    @Test func trace() throws {
        let withErrors = ProcessInfo.processInfo.environment["TW_TRACE_ERRORS"] != nil
        let (attempts, map) = JudgeSimulationTests.performance(withErrors: withErrors)
        let profile = ProcessInfo.processInfo.environment["TW_TRACE_HARSH"] != nil ? DegradationProfile.harsh : .livingRoom
        let audio = try JudgeSimulationTests.render(attempts, profile: profile)
        let from = Double(ProcessInfo.processInfo.environment["TW_TRACE_FROM"] ?? "0") ?? 0
        let to = Double(ProcessInfo.processInfo.environment["TW_TRACE_TO"] ?? "16") ?? 16
        for (a, s) in zip(attempts, map) where a.time >= from - 1 && a.time <= to {
            print(String(format: "ATTEMPT t=%.2f step %d plays %@ (expected %@)", a.time, s, a.midis.description, JudgeSimulationTests.steps[s].sorted().description))
        }
        let st = StreamingTranscriber(model: BasicPitchPrototypeTests.model)
        let tracker = OnlineNoteTracker(noiseFloorDB: -66)
        var i = 0
        let padded = audio + [Float](repeating: 0, count: 22_050)
        while i < padded.count, i < Int((to + 1) * 22_050) {
            if let pg = try st.process(Array(padded[i..<min(i + 512, padded.count)])) {
                let now = pg.time(ofFrame: pg.frameCount - 1)
                for e in tracker.process(pg) where e.time >= from {
                    print(String(format: "  @%.3f %@ %d t=%.3f conf %.2f act %.2f sus %.2f sal %.1f%@%@", now, e.kind == .on ? "AN " : "OFF", e.midi, e.time, e.confidence, e.activation, e.sustain, e.salience,
                                 e.ghostOf.map { " GHOST→\($0)" } ?? "", e.uncertain ? " UNSICHER" : ""))
                }
            }
            i += 512
        }
    }

    /// Comparison: old chain (immediate, without partial test) against variants of the new one.
    @Test func variants() throws {
        let (attempts, map) = JudgeSimulationTests.performance(withErrors: true)
        for profile in [DegradationProfile.clean, .livingRoom] {
            let audio = try JudgeSimulationTests.render(attempts, profile: profile)
            for (confirm, sal) in [(0, Float?.none), (6, Float?.none), (0, Float?(15.5)), (6, Float?(15.5))] {
                var p = OnlineNoteTracker.Parameters()
                p.confirmFrames = confirm
                p.minSalienceDB = sal
                let per = try JudgeSimulationTests.runWaitMode(audio, attempts: attempts, stepForAttempt: map, tracker: p)
                let wrongOnes = zip(attempts, per).filter { !$0.0.shouldBeCorrect }
                let line = wrongOnes.map { "\($0.0.midis)→" + $0.1.map(JudgeSimulationTests.describe).joined(separator: ",") }.joined(separator: " ")
                print("VARIANTE \(profile.name) confirm \(confirm) sal \(sal.map { "\($0)" } ?? "-"): \(line)")
            }
        }
    }

    @Test func judgeLog() throws {
        let (attempts, map) = JudgeSimulationTests.performance(withErrors: false)
        let audio = try JudgeSimulationTests.render(attempts, profile: .clean)
        _ = try JudgeSimulationTests.runWaitMode(audio, attempts: attempts, stepForAttempt: map, log: true)
    }
}

@Suite("Debug timbre", .serialized, .disabled(if: ProcessInfo.processInfo.environment["TW_DEBUG"] == nil))
struct DebugTimbre {
    /// Energy per octave band (relative to the strongest) of a rendered tone - piano brightness.
    static func bands(_ x: [Float], sr: Double) -> [Int] {
        let n = 8192
        let edges: [Double] = [60, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
        var sums = [Double](repeating: 0, count: edges.count - 1)
        var i = Int(0.05 * sr)
        while i + n <= x.count {
            let seg = Array(x[i..<i + n])
            var re = [Double](repeating: 0, count: n / 2)
            for k in stride(from: 1, to: n / 2, by: 1) {
                let f = Double(k) * sr / Double(n)
                guard let b = edges.indices.dropLast().first(where: { f >= edges[$0] && f < edges[$0 + 1] }) else { continue }
                _ = b; re[k] = f
            }
            // Goertzel at band center would be inaccurate - simple DFT over a selection of frequencies.
            for (bi, lo) in edges.dropLast().enumerated() {
                let hi = edges[bi + 1]
                var e = 0.0
                var f = lo
                while f < hi {
                    let w = 2 * Double.pi * f / sr, c = 2 * cos(w)
                    var s1 = 0.0, s2 = 0.0
                    for (j, v) in seg.enumerated() { let h = 0.5 - 0.5 * cos(2 * .pi * Double(j) / Double(n)); let s0 = Double(v) * h + c * s1 - s2; s2 = s1; s1 = s0 }
                    e += s1 * s1 + s2 * s2 - c * s1 * s2
                    f *= 1.06
                }
                sums[bi] += e
            }
            i += n
        }
        let m = sums.max() ?? 1
        return sums.map { Int((10 * log10($0 / m + 1e-12)).rounded()) }
    }

    /// Maximum `AudioEngine.maxBrightnessDB` (9 dB) - larger values limit the engine.
    @Test func engineBrightness() throws {
        for (freq, gain) in [(Float(2_000), Float(0)), (4_000, AudioEngine.defaultBrightnessDB), (3_000, 6), (4_000, 9)] {
            let e = AudioEngine(mode: .offline(sampleRate: 48_000, maximumFrameCount: 1_024))
            try e.loadInstrument(.bundledPiano)
            e.pianoBrightnessFrequency = freq
            e.pianoBrightnessDB = gain
            e.playNote(midi: 67, velocity: 90, duration: 0.8)
            let x = try e.renderOfflineMono(seconds: 1.0)
            print("SOUND Engine Grand \(Int(freq)) Hz +\(Int(gain)) dB: \(Self.bands(x, sr: 48_000)) dB (60…16000 Hz)")
        }
    }

    @Test func pianoBrightness() throws {
        for (label, inst) in [("SF2 Pianostride Grand", PianoInstrument.bundledPiano), ("System-GM", .systemPiano)] {
            for vel in [60, 90, 127] {
                let x = try OfflineRenderer.render(notes: [RenderNote(midi: 67, start: 0.05, duration: 0.8, velocity: vel)], instrument: inst)
                print("SOUND \(label) G4 v\(vel): \(Self.bands(x, sr: 48_000)) dB (60…16000 Hz)")
            }
        }
    }
}
