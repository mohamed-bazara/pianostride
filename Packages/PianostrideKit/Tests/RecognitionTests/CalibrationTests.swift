import Foundation
import Testing
import SoundEngine
@testable import Recognition

@Suite("Calibration", .serialized)
struct CalibrationTests {
    static let sr = 48_000.0

    static func frequency(_ midi: Int, cents: Double = 0) -> Double {
        440 * pow(2, (Double(midi - 69) + cents / 100) / 12)
    }

    /// Damping tone from partials `partials` (k: amplitude) with low noise.
    static func tone(_ f0: Double, partials: [Int: Double] = [1: 1], seconds: Double = 1.0, seed: UInt64 = 1) -> [Float] {
        var rng = SplitMix64(seed: seed)
        let n = Int(seconds * sr)
        return (0..<n).map { i in
            let t = Double(i) / sr
            var v = 0.0
            for (k, a) in partials { v += a * sin(2 * .pi * f0 * Double(k) * t + Double(k)) }
            let env = min(1, t / 0.005) * exp(-t / 0.8)
            return Float(0.3 * v * env) + Float(rng.nextGaussian()) * 0.0003
        }
    }

    // MARK: Tuning

    @Test(arguments: [(69, -30.0), (69, -10.0), (60, 0.0), (60, 10.0), (72, 30.0), (84, -10.0), (48, 30.0)])
    func sineDetuning(midi: Int, cents: Double) throws {
        let r = try TuningEstimator.estimate(samples: Self.tone(Self.frequency(midi, cents: cents)), sampleRate: Self.sr,
                                             expectedMIDI: midi)
        #expect(r.semitoneOffset == 0)
        #expect(abs(r.cents - cents) < 1.0, "expected \(cents), measured \(r.cents)")
        #expect(abs(r.estimatedA4 - 440 * pow(2, cents / 1200)) < 0.5)
        switch abs(cents) {
        case 0: #expect(r.hint == .inTune)
        case 10: if case .slightlyOff = r.hint {} else { Issue.record("hint \(r.hint)") }
        default: if case .detuned = r.hint {} else { Issue.record("hint \(r.hint)") }
        }
    }

    @Test func missingFundamentalIsNotAnOctaveError() throws {
        // C3 + 20 cents, partials 2–8 without root note (small speaker).
        let f0 = Self.frequency(48, cents: 20)
        var partials: [Int: Double] = [:]
        for k in 2...8 { partials[k] = 1 / Double(k) }
        let r = try TuningEstimator.estimate(samples: Self.tone(f0, partials: partials), sampleRate: Self.sr, expectedMIDI: 48)
        #expect(r.semitoneOffset == 0, "semitone offset \(r.semitoneOffset)")
        #expect(abs(r.cents - 20) < 1.5)
        #expect(r.fundamentalMissing)
        #expect(r.confidence > 0.8)
    }

    @Test func transpositionAndOctaveAreReported() throws {
        let up2 = try TuningEstimator.estimate(samples: Self.tone(Self.frequency(62), partials: [1: 1, 2: 0.5, 3: 0.3]),
                                               sampleRate: Self.sr, expectedMIDI: 60)
        #expect(up2.hint == .transposed(semitones: 2))
        #expect(up2.detectedMIDI == 62)
        #expect(up2.message.contains("Transpose"))
        #expect(up2.message.contains("2 half steps higher"))
        #expect(up2.message.contains("F♯3"))
        let down12 = try TuningEstimator.estimate(samples: Self.tone(Self.frequency(48), partials: [1: 1, 2: 0.6, 3: 0.4, 4: 0.2]),
                                                  sampleRate: Self.sr, expectedMIDI: 60)
        #expect(down12.hint == .octaveShifted(octaves: -1))
        #expect(down12.message.contains("Duo"))
        #expect(down12.message.contains("1 octave lower"))
        #expect(down12.message.contains("middle C"))
    }

    @Test func pianoDetuningMatchesSamplerTuning() throws {
        // Measure tuning relative to the untuned sampler (the samples themselves are not exactly tuned to 440
        // Hz). Included sound and system sound.
        for instrument in [PianoInstrument.bundledPiano, .systemPiano] {
            for midi in [48, 60, 72] {
                func measure(_ cents: Float) throws -> TuningResult {
                    let audio = try OfflineRenderer.render(notes: [RenderNote(midi: midi, start: 0.05, duration: 1.2, velocity: 100)],
                                                           instrument: instrument, sampleRate: Self.sr, tail: 0.2, tuningCents: cents)
                    return try TuningEstimator.estimate(samples: audio, sampleRate: Self.sr, expectedMIDI: midi)
                }
                let base = try measure(0)
                #expect(base.semitoneOffset == 0, "\(instrument) \(midi): \(base.totalCents) Cent")
                for c: Float in [-30, 10, 30] {
                    let r = try measure(c)
                    let delta = r.totalCents - base.totalCents
                    #expect(abs(delta - Double(c)) < 3, "\(instrument) key \(midi), \(c) cents: measured \(delta)")
                }
            }
        }
    }

    @Test func pianoThroughSmallSpeakerKeepsOctave() throws {
        // Deep tones over a high pass (≈ small keyboard speaker): root note almost gone.
        for midi in [36, 41, 45] {
            var audio = try OfflineRenderer.render(notes: [RenderNote(midi: midi, start: 0.05, duration: 1.2, velocity: 100)],
                                                   instrument: .bundledPiano, sampleRate: Self.sr, tail: 0.2)
            var hp1 = Biquad.highpass(cutoff: 180, sampleRate: Self.sr)
            var hp2 = Biquad.highpass(cutoff: 180, sampleRate: Self.sr)
            hp1.process(&audio)
            hp2.process(&audio)
            let r = try TuningEstimator.estimate(samples: audio, sampleRate: Self.sr, expectedMIDI: midi)
            #expect(r.semitoneOffset == 0, "Key \(midi): \(r.totalCents) cents, fundamental missing: \(r.fundamentalMissing)")
        }
    }

    @Test func tuningErrors() {
        #expect(throws: CalibrationError.self) { try TuningEstimator.estimate(samples: [], sampleRate: Self.sr, expectedMIDI: 60) }
        #expect(throws: CalibrationError.noSignal) {
            try TuningEstimator.estimate(samples: [Float](repeating: 0, count: 48_000), sampleRate: Self.sr, expectedMIDI: 60)
        }
        #expect(throws: CalibrationError.invalidNote(200)) {
            try TuningEstimator.estimate(samples: Self.tone(440), sampleRate: Self.sr, expectedMIDI: 200)
        }
        #expect(throws: CalibrationError.invalidSampleRate(0)) {
            try TuningEstimator.estimate(samples: Self.tone(440), sampleRate: 0, expectedMIDI: 69)
        }
    }

    // MARK: Noise and level

    func noise(rms: Float, seconds: Double, seed: UInt64 = 5) -> [Float] {
        var rng = SplitMix64(seed: seed)
        return (0..<Int(seconds * Self.sr)).map { _ in Float(rng.nextGaussian()) * rms }
    }

    @Test func noiseFloorFromSilence() throws {
        var est = NoiseFloorEstimator(sampleRate: Self.sr)
        // Feed in in odd blocks as from the entrance.
        let x = noise(rms: 0.0005, seconds: 2)
        var i = 0
        while i < x.count { let n = min(777, x.count - i); est.add(Array(x[i..<(i + n)])); i += n }
        let r = try est.result()
        #expect(abs(r.floorDB - (-66)) < 1, "noise floor \(r.floorDB)")
        #expect(r.verdict == .quiet)
        #expect(!r.isFluctuating)
        #expect(r.recommendedTrackerFloorDB >= r.floorDB)

        var loud = NoiseFloorEstimator(sampleRate: Self.sr)
        loud.add(noise(rms: 0.006, seconds: 1.5))
        #expect(try loud.result().verdict == .noisy)

        var dead = NoiseFloorEstimator(sampleRate: Self.sr)
        dead.add([Float](repeating: 0, count: 96_000))
        #expect(try dead.result().verdict == .silentInput)
        // Digital silence is neither applied nor stored.
        #expect(r.isUsable)
        #expect(try dead.result().isUsable == false)

        var short = NoiseFloorEstimator(sampleRate: Self.sr)
        short.add(noise(rms: 0.001, seconds: 0.3))
        #expect(throws: CalibrationError.self) { try short.result() }
    }

    @Test func levelCheckVerdicts() throws {
        func check(_ amplitude: Double) throws -> LevelCheckResult {
            var lc = LevelCheck(sampleRate: Self.sr, noiseFloorDB: -66)
            let x = noise(rms: 0.0005, seconds: 1).enumerated().map { i, n in
                n + Float(amplitude * sin(2 * .pi * 440 * Double(i) / Self.sr))
            }
            lc.add(x)
            return try lc.result()
        }
        #expect(try check(0.2).verdict == .ok)
        #expect(try check(1.2).verdict == .tooLoud)
        #expect(try check(0.003).verdict == .tooQuiet)
        #expect(try check(0).verdict == .noSignal)
        #expect(try check(0.2).isUsable && check(0.003).isUsable)
        #expect(try check(0).isUsable == false)
    }

    /// Earlier versions: Baseline noise measurement with median −69 dBFS. For detection, the median is used
    /// plus 3 dB, up to 10 dB above the 10% percentile – i.e., −66 dBFS for quiet, uniform noise (instead of
    /// the previously stored −52 dBFS from 10/26.).
    @Test func trackerFloorFromMedianMinus69() throws {
        let rms = Float(pow(10, -69.0 / 20))
        var steady = NoiseFloorEstimator(sampleRate: Self.sr)
        steady.add(noise(rms: rms, seconds: 5))
        let r = try steady.result()
        #expect(abs(r.floorDB - (-69)) < 0.5, "Median \(r.floorDB)")
        #expect(abs(r.recommendedTrackerFloorDB - (r.floorDB + 3)) < 0.001)
        #expect(Int(r.recommendedTrackerFloorDB.rounded()) == -66)
        #expect(r.verdict == .quiet && r.isUsable)

        // If the quietest windows are much lower (p10 −80 dBFS), p10 + 10 dB is the limit: −70 dBFS.
        let quietRMS = Float(pow(10, -80.0 / 20))
        var uneven = NoiseFloorEstimator(sampleRate: Self.sr)
        uneven.add(noise(rms: quietRMS, seconds: 2, seed: 7))
        uneven.add(noise(rms: rms, seconds: 3, seed: 8))
        let u = try uneven.result()
        #expect(abs(u.floorDB - (-69)) < 0.5, "Median \(u.floorDB)")
        #expect(abs(u.p10DB - (-80)) < 0.5, "p10 \(u.p10DB)")
        #expect(abs(u.recommendedTrackerFloorDB - (u.p10DB + 10)) < 0.001)
    }

    @Test func onlyReliableOrApproximateLatencyIsStored() {
        func result(_ values: [Double], spread: Double, reliable: Bool) -> LatencyResult {
            LatencyResult(measurementsMs: values, failed: 0, medianMs: values.isEmpty ? nil : 48, spreadMs: spread,
                          isReliable: reliable, message: "")
        }
        #expect(result([47, 48, 49], spread: 1, reliable: true).storableMs(allowApproximate: false) == 48)
        // Fluctuating click measurement: not saved automatically ...
        #expect(result([30, 48, 70], spread: 18, reliable: false).storableMs(allowApproximate: false) == nil)
        // ... the play-along test (cable) is always approximate and is still saved.
        #expect(result([30, 48, 70], spread: 18, reliable: false).storableMs(allowApproximate: true) == 48)
        #expect(result([], spread: 0, reliable: false).storableMs(allowApproximate: true) == nil)
    }

    // MARK: Latency

    @Test func latencyFromDelayedClicks() throws {
        let delay = 0.0375
        let hostStart = 1_000.0
        let seconds = 4.0
        var rec = noise(rms: 0.001, seconds: seconds)
        let click = Metronome.clickSamples(accent: false, sampleRate: Self.sr)
        var m = LatencyMeasurer(sampleRate: Self.sr)
        let emissions = [0.3, 0.9, 1.5, 2.1, 2.7, 3.3]
        for (k, e) in emissions.enumerated() {
            m.addEmission(hostTime: hostStart + e)
            if k == 3 { continue } // // This click "goes lost in space"
            let start = Int(((e + delay) * Self.sr).rounded())
            for (j, v) in click.enumerated() where start + j < rec.count { rec[start + j] += 0.3 * v }
        }
        var i = 0, b = 0
        while i < rec.count {
            let n = min([480, 1_001, 256][b % 3], rec.count - i)
            m.addRecording(Array(rec[i..<(i + n)]), hostTime: hostStart + Double(i) / Self.sr)
            i += n
            b += 1
        }
        let r = m.measure()
        #expect(r.failed == 1)
        #expect(r.measurementsMs.count == 5)
        #expect(abs((r.medianMs ?? 0) - delay * 1000) < 1, "Median \(r.medianMs ?? -1) ms")
        #expect(r.isReliable)
    }

    /// Interaction with the real engine: render clicks offline, playback protocol as send times, recording
    /// artificially delayed by 23 ms.
    @Test func latencyWithEngineLog() throws {
        let engine = AudioEngine(mode: .offlineDefault)
        try engine.loadInstrument(.systemPiano)
        engine.metronomeVolume = 1
        engine.play(Metronome.clicks(bpm: 120, beatsPerMeasure: 4, measures: 1, startingAt: 0.2))
        let audio = try engine.renderOfflineMono(seconds: 2.2)
        let delayed = [Float](repeating: 0, count: Int(0.023 * Self.sr)) + audio
        var m = LatencyMeasurer(sampleRate: Self.sr)
        for p in engine.playedLog { m.addEmission(hostTime: p.hostTime) }
        let noisy = zip(delayed, noise(rms: 0.0005, seconds: Double(delayed.count) / Self.sr + 0.1)).map { $0 + $1 }
        m.addRecording(noisy, hostTime: 0)
        let r = m.measure()
        #expect(r.measurementsMs.count == 4)
        #expect(abs((r.medianMs ?? 0) - 23) < 1, "Median \(r.medianMs ?? -1) ms")
    }

    @Test func latencyWithoutData() {
        let r = LatencyMeasurer(sampleRate: Self.sr).measure()
        #expect(r.medianMs == nil)
        #expect(!r.isReliable)
    }
}
