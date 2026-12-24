import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// Sounds in the room must not produce any tones (Earlier versions on the real keyboard: trackpad click, chair,
/// hands, clothing, and a quietly ticking clock each produced 1–80 “pressed keys”).
///
/// The sounds are synthetically reproduced, each in several volumes above a room noise of ≈ −70 dBFS. They
/// are measured with the full chain (streaming + tracker) once without and once with partial checking.
@Suite("Noises produce no notes", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TW_AUDIO_TESTS"] != nil))
struct NoiseRobustnessTests {
    static let sr = BasicPitchModel.sampleRate

    enum Kind: String, CaseIterable {
        case click = "Click"
        case trackpad = "Trackpad"
        case thump = "Chair/table"
        case scratch = "Scratching"
        case rustle = "Rustling"
        case tick = "Clock"
    }

    /// A sound of the type `kind` with peak or effective level `db` (dBFS).
    static func event(_ kind: Kind, db: Double, rng: inout SplitMix64) -> [Float] {
        let a = Float(pow(10, db / 20))
        func noise(_ n: Int) -> [Float] { (0..<n).map { _ in Float(rng.nextGaussian()) } }
        func scaledToPeak(_ x: [Float]) -> [Float] { let p = DSP.peak(x); return p > 0 ? x.map { $0 / p * a } : x }
        func scaledToRMS(_ x: [Float]) -> [Float] {
            let r = DSP.rms(x[...]); return r > 0 ? x.map { $0 / r * a } : x
        }
        switch kind {
        case .click:
            let n = Int(0.004 * sr)
            return scaledToPeak(noise(n).enumerated().map { $0.element * Float(exp(-Double($0.offset) / (0.0006 * sr))) })
        case .trackpad:
            let n = Int(0.03 * sr)
            let x = (0..<n).map { i -> Float in
                let t = Double(i) / sr
                return Float(sin(2 * .pi * 230 * t) * exp(-t / 0.005)) + (i < 40 ? Float(rng.nextGaussian()) * 0.6 : 0)
            }
            return scaledToPeak(x)
        case .thump:
            let n = Int(0.15 * sr)
            return scaledToPeak((0..<n).map { i in let t = Double(i) / sr; return Float(sin(2 * .pi * 70 * t) * exp(-t / 0.025)) })
        case .scratch:
            var x = noise(Int(0.3 * sr))
            var hp = Biquad.highpass(cutoff: 1_000, sampleRate: sr), lp = Biquad.lowpass(cutoff: 5_000, sampleRate: sr)
            hp.process(&x); lp.process(&x)
            for i in x.indices { x[i] *= Float(sin(Double.pi * Double(i) / Double(x.count))) }
            return scaledToRMS(x)
        case .rustle:
            var x = noise(Int(0.6 * sr))
            var lp = Biquad.lowpass(cutoff: 2_000, sampleRate: sr)
            lp.process(&x)
            for i in x.indices { x[i] *= Float(sin(Double.pi * Double(i) / Double(x.count))) * Float(0.5 + 0.5 * sin(Double(i) / sr * 2 * .pi * 7)) }
            return scaledToRMS(x)
        case .tick:
            var x = noise(Int(0.003 * sr))
            var hp = Biquad.highpass(cutoff: 2_500, sampleRate: sr)
            hp.process(&x)
            return scaledToPeak(x.enumerated().map { $0.element * Float(exp(-Double($0.offset) / (0.0005 * sr))) })
        }
    }

    /// Room noise (≈ −70 dBFS) with sounds at the times `times`.
    static func track(seconds: Double, events: [(time: Double, samples: [Float])], seed: UInt64 = 3) -> [Float] {
        var rng = SplitMix64(seed: seed)
        var x = (0..<Int(seconds * sr)).map { _ in Float(rng.nextGaussian()) * 0.0003 }
        for e in events {
            let start = Int(e.time * sr)
            for (i, v) in e.samples.enumerated() where start + i < x.count { x[start + i] += v }
        }
        return x
    }

    /// Full chain blockwise (as in the LiveListener), delivers all note-on events.
    static func onsets(_ audio: [Float], salience: Float?) throws -> [NoteEvent] {
        let st = StreamingTranscriber(model: BasicPitchPrototypeTests.model)
        var params = LiveListenerConfiguration.preset(.microphone).tracker
        params.minSalienceDB = salience
        let tracker = OnlineNoteTracker(parameters: params, noiseFloorDB: -66)
        var out: [NoteEvent] = []
        let padded = audio + [Float](repeating: 0, count: 22_050)
        var i = 0
        while i < padded.count {
            if let pg = try st.process(Array(padded[i..<min(i + 512, padded.count)])) {
                out += tracker.process(pg).filter { $0.kind == .on }
            }
            i += 512
        }
        return out
    }

    static let peakLevels: [Double] = [-40, -30, -20, -10]
    static let rmsLevels: [Double] = [-50, -40, -30, -20]

    @Test func noisesProduceNoNotes() throws {
        var lines: [String] = []
        var total = 0
        for kind in Kind.allCases {
            let levels = (kind == .scratch || kind == .rustle) ? Self.rmsLevels : Self.peakLevels
            var row: [String] = []
            for db in levels {
                var rng = SplitMix64(seed: UInt64(abs(db)) + 17)
                let spacing = kind == .tick ? 1.0 : 0.9
                let events = (0..<6).map { k in (time: 0.5 + Double(k) * spacing, samples: Self.event(kind, db: db, rng: &rng)) }
                let audio = Self.track(seconds: 0.5 + 6 * spacing + 0.5, events: events)
                let before = try Self.onsets(audio, salience: nil)
                let after = try Self.onsets(audio, salience: LiveListenerConfiguration.preset(.microphone).tracker.minSalienceDB)
                total += after.count
                let worst = before.map(\.salience).max() ?? 0
                row.append("\(Int(db)) dB: \(before.count)→\(after.count) (max \(String(format: "%.0f", worst)) dB)")
            }
            lines.append("| \(kind.rawValue) | " + row.joined(separator: " | ") + " |")
        }
        print("RECOGNITION NOISES (6 noises per row; notes without → with partial check, highest salience)\n"
              + "| Noise | quiet | medium | loud | very loud |\n|---|---|---|---|---|\n" + lines.joined(separator: "\n"))
        #expect(total == 0, "\(total) noises were reported as notes")
    }

    /// Real tones must pass the test - even played quietly and with speakers/room.
    @Test func pianoNotesPassSalienceCheck() throws {
        var lines: [String] = []
        for scenario in [Scenario.singleNotes(), Scenario.triads(), Scenario.chordsWithBass(), Scenario.fastScale(noteSeconds: 0.2)] {
            for profile in DegradationProfile.standardSet {
                for peak in [Float(0.5), 0.02] {
                    let a48 = SignalDegrader.apply(profile, to: DSP.normalized(try OfflineRenderer.render(notes: scenario.notes)), sampleRate: 48_000)
                    var audio = DSP.normalized(DSP.resample(a48, from: 48_000, to: Self.sr), peak: peak)
                    var rng = SplitMix64(seed: 9)
                    for i in audio.indices { audio[i] += Float(rng.nextGaussian()) * 0.0003 }
                    let ref = scenario.reference
                    func recall(_ ev: [NoteEvent]) -> Int {
                        ref.filter { r in ev.contains { e in (e.midi == r.midi || e.midi == r.midi + 12) && abs(e.time - r.onset) < 0.1 } }.count
                    }
                    let without = try Self.onsets(audio, salience: nil)
                    let with = try Self.onsets(audio, salience: LiveListenerConfiguration.preset(.microphone).tracker.minSalienceDB)
                    let matched = without.filter { e in ref.contains { r in (e.midi == r.midi || e.midi == r.midi + 12) && abs(e.time - r.onset) < 0.1 } }
                    let sal = matched.map(\.salience).sorted()
                    let p10 = sal.isEmpty ? 0 : sal[sal.count / 10]
                    lines.append("| \(scenario.name) | \(profile.name) | \(peak == 0.5 ? "normal" : "leise (−34 dB)") | \(recall(without))/\(ref.count) | \(recall(with))/\(ref.count) | \(String(format: "%.0f / %.0f", sal.first ?? 0, p10)) |")
                    if profile != .harsh {
                        #expect(recall(with) >= recall(without) - max(1, ref.count / 50), "\(scenario.name) \(profile.name) \(peak)")
                    }
                }
            }
        }
        print("RECOGNITION PARTIAL CHECK\n| Scenario | Profile | Level | Hits without | Hits with | Salience min / 10% |\n|---|---|---|---|---|---|\n"
              + lines.joined(separator: "\n"))
    }
    /// Comparison of different salience measures (window position relative to the strike frame f,
    /// Welch-averaged). Only on demand (TW_SALIENCE_STUDY=1): basis for the choice in `OnlineNoteTracker`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TW_SALIENCE_STUDY"] != nil))
    func salienceVariantStudy() throws {
        let variants: [(name: String, centers: [Int], persistence: Bool)] = [
            ("f+4", [4], false), ("f+2,4,6", [2, 4, 6], false), ("f+4,6,8", [4, 6, 8], false),
            ("f+2,6", [2, 6], false), ("f+3,7", [3, 7], false), ("f+4,8", [4, 8], false),
            ("min f+3,5,7", [3, 5, 7], true), ("f+2..8", [2, 3, 4, 5, 6, 7, 8], false),
        ]
        let analyzer = HarmonicSalience()
        func value(_ audio: [Float], frame f: Int, midi: Int, _ v: (name: String, centers: [Int], persistence: Bool)) -> Float {
            let half = HarmonicSalience.fftSize / 2
            let slices = v.centers.map { d -> ArraySlice<Float> in
                let c = (f + d) * BasicPitchModel.hopSamplesPerFrame
                return audio[max(0, min(audio.count, c - half))..<max(0, min(audio.count, c + half))]
            }
            let key = midi - Posteriorgram.lowestMIDI
            if v.persistence { return slices.map { analyzer.analyze($0)[key] }.min() ?? 0 }
            return analyzer.analyze(windows: slices)[key]
        }
        var noise = [[Float]](repeating: [], count: variants.count)
        var piano = [[Float]](repeating: [], count: variants.count)
        for kind in Kind.allCases {
            for db in (kind == .scratch || kind == .rustle) ? Self.rmsLevels : Self.peakLevels {
                var rng = SplitMix64(seed: UInt64(abs(db)) + 17)
                let events = (0..<6).map { k in (time: 0.5 + Double(k) * 0.9, samples: Self.event(kind, db: db, rng: &rng)) }
                let audio = Self.track(seconds: 6.4, events: events)
                for e in try Self.onsets(audio, salience: nil) {
                    let f = Int((e.time * Posteriorgram.framesPerSecond).rounded())
                    for (i, v) in variants.enumerated() { noise[i].append(value(audio, frame: f, midi: e.midi, v)) }
                }
            }
        }
        for scenario in [Scenario.singleNotes(), Scenario.triads(), Scenario.chordsWithBass(), Scenario.fastScale(noteSeconds: 0.2), Scenario.repeatedNotes()] {
            for profile in DegradationProfile.standardSet {
                for peak in [Float(0.5), 0.02] {
                    let a48 = SignalDegrader.apply(profile, to: DSP.normalized(try OfflineRenderer.render(notes: scenario.notes)), sampleRate: 48_000)
                    var audio = DSP.normalized(DSP.resample(a48, from: 48_000, to: Self.sr), peak: peak)
                    var rng = SplitMix64(seed: 9)
                    for i in audio.indices { audio[i] += Float(rng.nextGaussian()) * 0.0003 }
                    for e in try Self.onsets(audio, salience: nil)
                    where scenario.reference.contains(where: { $0.midi == e.midi && abs(e.time - $0.onset) < 0.1 }) {
                        let f = Int((e.time * Posteriorgram.framesPerSecond).rounded())
                        for (i, v) in variants.enumerated() { piano[i].append(value(audio, frame: f, midi: e.midi, v)) }
                    }
                }
            }
        }
        func q(_ x: [Float], _ p: Double) -> Float { let s = x.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] }
        var lines: [String] = []
        for (i, v) in variants.enumerated() {
            let n = noise[i], p = piano[i]
            let cells = [10, 12, 14, 16, 18].map { t -> String in
                let nf = n.filter { $0 >= Float(t) }.count, pf = p.filter { $0 < Float(t) }.count
                return "\(nf) / \(pf)"
            }
            lines.append("| \(v.name) | \(String(format: "%.1f / %.1f", q(n, 0.99), n.max() ?? 0)) | \(String(format: "%.1f / %.1f / %.1f", p.min() ?? 0, q(p, 0.01), q(p, 0.05))) | " + cells.joined(separator: " | ") + " |")
        }
        print("RECOGNITION SALIENCE STUDY (\(noise[0].count) noise candidates, \(piano[0].count) real onsets)\n"
              + "| Measure | Noise 99% / max | Piano min / 1% / 5% | ≥10: noise / <10: piano | 12 | 14 | 16 | 18 |\n|---|---|---|---|---|---|---|---|\n"
              + lines.joined(separator: "\n"))
    }
}
