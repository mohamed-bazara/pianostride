import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// Phase-1 prototype: How well does Basic Pitch recognize synthetic, unfamiliar piano recordings? The tests
/// produce a table (for docs/PROTOTYPE-RECOGNITION.md) and only check minimum values so that regressions are
/// detected.
@Suite("Basic Pitch prototype", .serialized)
struct BasicPitchPrototypeTests {
    static let model = try! BasicPitchModel()

    func run(_ s: Scenario, _ profile: DegradationProfile, params: ExtractionParameters = .init()) throws -> TranscriptionScore {
        let audio48 = try OfflineRenderer.render(notes: s.notes)
        let degraded = SignalDegrader.apply(profile, to: DSP.normalized(audio48), sampleRate: 48_000)
        var audio22 = DSP.resample(DSP.normalized(degraded), from: 48_000, to: BasicPitchModel.sampleRate)
        // Microphone self-noise (-70 dBFS), also in the "clean" profile.
        var rng = SplitMix64(seed: 3)
        for i in audio22.indices { audio22[i] += Float(rng.nextGaussian()) * 0.0003 }
        let pg = try Self.model.transcribeOffline(audio22)
        let detected = NoteExtractor.extract(pg, parameters: params)
        return TranscriptionScore.evaluate(reference: s.reference, detected: detected)
    }

    @Test func modelLoadsOnGPU() throws {
        // Quiet room noise (−60 dBFS) instead of digital silence.
        var rng = SplitMix64(seed: 7)
        let noise = (0..<BasicPitchModel.windowSamples).map { _ in Float(rng.nextGaussian()) * 0.001 }
        let r = try noise.withUnsafeBufferPointer { try Self.model.predictWindow($0) }
        #expect(r.note.count == BasicPitchModel.framesPerWindow)
        #expect(r.note[0].count == 88)
        let pg = Posteriorgram(note: r.note, onset: r.onset, levelDB: BasicPitchModel.frameLevels(noise, frames: r.note.count), startTime: 0)
        var params = ExtractionParameters()
        params.noiseFloorDB = -60
        #expect(NoteExtractor.extract(pg, parameters: params).isEmpty)
    }

    @Test func scenarioMatrix() throws {
        var lines: [String] = []
        var clean: [String: TranscriptionScore] = [:]
        for s in Scenario.all {
            for p in DegradationProfile.standardSet {
                let score = try run(s, p)
                if p == .clean { clean[s.name] = score }
                lines.append("| \(s.name) | \(p.name) | \(String(format: "%.2f", score.precision)) | \(String(format: "%.2f", score.recall)) | \(String(format: "%.2f", score.f1)) | \(score.octaveErrors) | \(String(format: "%.0f", score.meanOnsetError * 1000)) |")
            }
        }
        print("RECOGNITION MATRIX\n| Scenario | Profile | Precision | Recall | F1 | Octave errors | avg. Δt ms |\n|---|---|---|---|---|---|---|\n" + lines.joined(separator: "\n"))
        #expect((clean["Single notes C2–C7"]?.f1 ?? 0) > 0.9)
    }
}
