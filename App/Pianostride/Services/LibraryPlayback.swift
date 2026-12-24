import Foundation
import MusicCore
import Observation
import SoundEngine

/// "Listen" in Library and Import test: whole piece, individual measures, or a hand.
///
/// Why a small object of its own? While listening, the detail view and the correction view show a cursor in
/// the score and exactly one stop button; the shared engine (`AudioService.engine`) does the playback itself.
/// No microphone – listening does not need one.
@MainActor
@Observable
final class LibraryPlayback {
    private(set) var isPlaying = false
    /// Position in whole notes (for the cursor in the score).
    private(set) var position: Double?
    /// What just sounds like ("measure 3", "left hand" ...).
    private(set) var label: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private weak var engine: AudioEngine?

    func play(_ score: Score, hands: HandSelection = .both, measures: ClosedRange<Int>? = nil,
              tempoFactor: Double = 1, label: String, engine: AudioEngine) {
        stop()
        guard !SnapshotRunner.isActive else { return }
        let valid = measures.map { r in
            max(0, r.lowerBound)...min(max(0, score.measures.count - 1), r.upperBound)
        }
        let timeline = Timeline(score: score, hands: hands, measureRange: valid)
        guard !timeline.notes.isEmpty else { return }
        let start = timeline.notes.map(\.onsetSeconds).min() ?? 0
        let end = timeline.notes.map { $0.onsetSeconds + $0.durationSeconds }.max() ?? start
        self.engine = engine
        engine.play(SequencedEvent.events(from: timeline), tempoFactor: tempoFactor, startDelay: 0.2, from: start)
        isPlaying = true
        self.label = label
        let map = TempoMap(timeline.tempos)
        task = Task { @MainActor [weak self] in
            let began = Date()
            while !Task.isCancelled {
                let p = engine.currentPosition
                self?.position = p.map { map.position(atSeconds: $0) }
                if (p == nil && Date().timeIntervalSince(began) > 0.8) || (p ?? 0) >= end + 0.25 { break }
                try? await Task.sleep(for: .milliseconds(33))
            }
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if isPlaying { engine?.stopPlayback() }
        finish()
    }

    private func finish() {
        isPlaying = false
        position = nil
        label = nil
    }
}
