import AVFoundation
import Foundation
import Observation

/// Plays own recordings (Progress → Recordings, weekly performance). Only one at a time.
@MainActor
@Observable
final class DashboardAudioPlayer {
    private(set) var playingID: Int64?
    private(set) var error: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var watcher: Task<Void, Never>?

    func toggle(id: Int64, url: URL?) {
        if playingID == id { stop(); return }
        stop()
        guard let url else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.prepareToPlay()
            p.play()
            player = p
            playingID = id
            error = nil
            watcher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, let player = self.player else { return }
                    if !player.isPlaying { self.stop(); return }
                }
            }
        } catch {
            self.error = "The recording can't be played (file is missing or damaged)."
        }
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        player?.stop()
        player = nil
        playingID = nil
    }
}
