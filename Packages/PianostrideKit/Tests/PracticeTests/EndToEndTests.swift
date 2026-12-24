import Foundation
import Learning
import MusicCore
import Recognition
import SoundEngine
import Testing
@testable import Practice

/// End to end without hardware: rendered piano notes (OfflineRenderer) → real recognition (LiveListener with
/// Basic Pitch) → PracticeSession. The clock is simulated; the audio is fed in blocks in time with this
/// clock, so the recognition delay is real.
@MainActor
@Suite("End to end: sound → recognition → session", .serialized)
struct EndToEndTests {
    static let model: BasicPitchModel? = try? BasicPitchModel()

    /// Audio is fed in in blocks as soon as the simulated clock reaches the end of the block.
    final class AudioFeed {
        let listener: LiveListener
        let audio: [Float]
        let sampleRate: Double
        let hostStart: Double
        let input: FakeInput
        private var position = 0
        private let block = 512

        init(listener: LiveListener, audio: [Float], sampleRate: Double, hostStart: Double, input: FakeInput) {
            self.listener = listener
            self.audio = audio
            self.sampleRate = sampleRate
            self.hostStart = hostStart
            self.input = input
        }

        var endHost: Double { hostStart + Double(audio.count) / sampleRate }

        func feed(until now: Double) {
            while position < audio.count {
                let end = min(audio.count, position + block)
                guard hostStart + Double(end) / sampleRate <= now else { break }
                let outputs = listener.processSynchronously(samples: Array(audio[position..<end]), sampleRate: sampleRate,
                                                            hostTime: hostStart + Double(position) / sampleRate)
                position = end
                for o in outputs { input.send(o) }
            }
        }
    }

    /// Piano sound recording with slight microphone noise (there is no digital silence in the room).
    func render(_ notes: [RenderNote], sampleRate: Double = 48_000) throws -> [Float] {
        var audio = DSP.normalized(try OfflineRenderer.render(notes: notes, sampleRate: sampleRate, tail: 1.0), peak: 0.5)
        var state: UInt64 = 0x5EED
        for i in audio.indices {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            audio[i] += (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.0006
        }
        return audio
    }

    func makeRig(_ config: PracticeConfiguration) throws -> (Rig, LiveListener) {
        let model = try #require(Self.model, "Basic Pitch model can't be loaded")
        let rig = try Rig(config)
        let listener = LiveListener(model: model, configuration: .preset(config.inputProfile))
        listener.start()
        return (rig, listener)
    }

    @Test func waitModeWithRealRecognition() throws {
        let config = PracticeConfiguration(score: Scores.melody([60, 62, 64, 65, 67]), mode: .wait, hands: .right)
        let (rig, listener) = try makeRig(config)
        rig.session.start()
        let start = rig.clock.time
        // The user plays at their own pace, unevenly.
        let times = [0.6, 1.3, 2.1, 2.7, 3.5]
        let notes = zip([60, 62, 64, 65, 67], times).map { RenderNote(midi: $0.0, start: $0.1, duration: 0.4, velocity: 95) }
        let feed = AudioFeed(listener: listener, audio: try render(notes), sampleRate: 48_000, hostStart: start, input: rig.input)
        rig.onStep = { feed.feed(until: $0) }
        rig.advance(to: feed.endHost + 0.5)

        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("Wait mode not finished: \(rig.session.phase), step \(String(describing: rig.session.currentStepIndex))")
            return
        }
        print("E2E wait mode: \(attempt.firstTryCorrect ?? 0)/\(attempt.steps ?? 0) on the first try, wrong \(attempt.wrongCount)")
        #expect(attempt.steps == 5)
        #expect((attempt.firstTryCorrect ?? 0) >= 4)
        #expect(attempt.wrongCount <= 1)
        #expect(rig.session.lastSummary?.stars ?? 0 >= ((attempt.firstTryCorrect ?? 0) == 5 ? 1 : 0))
    }

    @Test func tempoModeWithRealRecognition() throws {
        var config = PracticeConfiguration(score: Scores.twoBars(leftHand: false), mode: .tempo, hands: .right,
                                           countInBars: 1, level: 0)
        config.metronome = true
        let (rig, listener) = try makeRig(config)
        rig.session.start()
        let start = rig.clock.time
        let s = try #require(rig.output.lastStartHost) - start // // Usage relative to the audio start
        // Light human fluctuations (±50 ms) around the target times.
        let plan: [(Int, Double, Double)] = [(60, 0, 0.03), (62, 0.5, -0.05), (64, 1.0, 0), (65, 1.5, 0.04),
                                             (67, 2.0, -0.02), (67, 3.0, 0.02)]
        let notes = plan.map { RenderNote(midi: $0.0, start: s + $0.1 + $0.2, duration: $0.1 >= 2 ? 0.9 : 0.4, velocity: 95) }
        let feed = AudioFeed(listener: listener, audio: try render(notes), sampleRate: 48_000, hostStart: start, input: rig.input)
        rig.onStep = { feed.feed(until: $0) }
        rig.advance(to: max(feed.endHost, start + s + 4.8) + 0.5)

        guard case .finished(let attempt) = rig.session.phase else {
            Issue.record("Tempo mode not finished: \(rig.session.phase)")
            return
        }
        let deviations = attempt.outcomes.compactMap(\.deviation)
        let mean = deviations.isEmpty ? 0 : deviations.reduce(0, +) / Double(deviations.count)
        print("E2E tempo mode: hits \(attempt.hitCount)/\(attempt.expectedCount), in time \(attempt.onTimeCount), wrong \(attempt.wrongCount), avg. deviation \(String(format: "%.0f", mean * 1000)) ms, stars \(rig.session.lastSummary?.stars ?? -1)")
        #expect(attempt.expectedCount == 6)
        #expect(attempt.hitCount >= 5)
        #expect(attempt.onTimeCount >= 4)
        #expect(attempt.wrongCount <= 1)
        #expect(abs(mean) < 0.08)
    }
}
