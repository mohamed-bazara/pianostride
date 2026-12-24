import Content
import MusicCore
import MusicIO
import SwiftUI

/// Block gallery for snapshot view inspection (not in navigation).
struct DevGallery: View {
    var score: Score? {
        let url = ContentBundle.piecesDirectory.appendingPathComponent("ode-an-die-freude.beidhaendig.tnt")
        return (try? String(contentsOf: url, encoding: .utf8)).flatMap { try? TNT.parse($0) }
    }

    var body: some View {
        Page(title: "Building Blocks", subtitle: "Keyboard, notation, level") {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                PianoKeyboardView(marks: [60: .next(.right), 64: .correct, 62: .wrong, 48: .next(.left), 67: .heard, 55: .heard],
                                  fingerings: [60: 1, 48: 5])
                    .frame(height: 110)
                    .card(padding: Theme.Space.s)
                if let score {
                    NotationView(score: score, highlights: [1: .correct, 2: .correct, 3: .current], cursor: 0.5)
                        .frame(height: 470)
                        .card()
                }
                LevelMeter(level: nil).frame(width: 300)
            }
        }
    }
}
