import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// Measure how much the recognition suffers when reading closer to the right window edge for lower latency.
@Suite("Streaming latency", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TW_AUDIO_TESTS"] != nil))
struct StreamingTests {
    func streamed(_ audio: [Float], margin: Int, hop: Int) throws -> Posteriorgram {
        var cfg = StreamingTranscriber.Configuration()
        cfg.rightMargin = margin
        cfg.hopSamples = hop
        let st = StreamingTranscriber(model: BasicPitchPrototypeTests.model, configuration: cfg)
        var pg = Posteriorgram.empty
        var i = 0
        // Odd block size like real audio callbacks.
        let block = 441
        while i < audio.count {
            if let out = try st.process(Array(audio[i..<min(i + block, audio.count)])) { pg.append(out) }
            i += block
        }
        _ = try st.process([Float](repeating: 0, count: BasicPitchModel.windowSamples))
        return pg
    }

    @Test func marginSweep() throws {
        var lines: [String] = []
        let scenarios: [Scenario] = [.singleNotes(), .triads(), .fastScale(noteSeconds: 0.1), .melodyWithAccompaniment()]
        var f1AtSix: [Double] = []
        for margin in [0, 2, 4, 6, 9, 15] {
            var f1s: [Double] = []
            for s in scenarios {
                let a48 = SignalDegrader.apply(.livingRoom, to: DSP.normalized(try OfflineRenderer.render(notes: s.notes)), sampleRate: 48_000)
                var a22 = DSP.resample(DSP.normalized(a48), from: 48_000, to: 22_050)
                var rng = SplitMix64(seed: 3)
                for k in a22.indices { a22[k] += Float(rng.nextGaussian()) * 0.0003 }
                let pg = try streamed(a22, margin: margin, hop: 1024)
                let det = NoteExtractor.extract(pg)
                f1s.append(TranscriptionScore.evaluate(reference: s.reference, detected: det).f1)
            }
            if margin == 6 { f1AtSix = f1s }
            let latency = Double(margin) / Posteriorgram.framesPerSecond + 512.0 / 22_050
            lines.append("| \(margin) | \(String(format: "%.0f", latency * 1000)) | " + f1s.map { String(format: "%.2f", $0) }.joined(separator: " | ") + " |")
        }
        print("RECOGNITION STREAMING (living room)\n| Edge (frames) | Latency ms | Single notes | Triads | Scale 100 ms | Melody+acc. |\n|---|---|---|---|---|---|\n" + lines.joined(separator: "\n"))
        #expect((f1AtSix.first ?? 0) > 0.85)
    }
}
