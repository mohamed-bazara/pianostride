import Foundation
import SoundEngine
@testable import Recognition

/// Synthetic test scenarios for note recognition.
struct Scenario {
    var name: String
    var notes: [RenderNote]

    var reference: [(midi: Int, onset: Double)] { notes.map { ($0.midi, $0.start) } }

    static func singleNotes() -> Scenario {
        var t = 0.3, n: [RenderNote] = []
        for midi in stride(from: 36, through: 96, by: 3) {
            n.append(RenderNote(midi: midi, start: t, duration: 0.45, velocity: 90))
            t += 0.6
        }
        return Scenario(name: "Single notes C2–C7", notes: n)
    }

    static func lowRegister() -> Scenario {
        var t = 0.3, n: [RenderNote] = []
        for midi in 36...52 {
            n.append(RenderNote(midi: midi, start: t, duration: 0.5, velocity: 95))
            t += 0.7
        }
        return Scenario(name: "Low Range C2–E3", notes: n)
    }

    static func triads() -> Scenario {
        let chords: [[Int]] = [[60, 64, 67], [65, 69, 72], [67, 71, 74], [57, 60, 64], [62, 65, 69], [64, 67, 71],
                               [48, 52, 55], [55, 59, 62], [53, 57, 60], [60, 63, 67], [72, 76, 79]]
        var t = 0.3, n: [RenderNote] = []
        for c in chords {
            for m in c { n.append(RenderNote(midi: m, start: t, duration: 0.8, velocity: 85)) }
            t += 1.1
        }
        return Scenario(name: "Triads", notes: n)
    }

    static func chordsWithBass() -> Scenario {
        // Left hand root note/octave + right hand triad (I–V–vi–IV in C).
        let prog: [(bass: [Int], triad: [Int])] = [([36, 48], [60, 64, 67]), ([43, 55], [59, 62, 67]),
                                                    ([45, 57], [60, 64, 69]), ([41, 53], [60, 65, 69])]
        var t = 0.3, n: [RenderNote] = []
        for _ in 0..<2 {
            for p in prog {
                for m in p.bass + p.triad { n.append(RenderNote(midi: m, start: t, duration: 0.9, velocity: 85)) }
                t += 1.0
            }
        }
        return Scenario(name: "Chords with bass", notes: n)
    }

    static func fastScale(noteSeconds: Double = 0.15) -> Scenario {
        let up = [60, 62, 64, 65, 67, 69, 71, 72, 74, 76, 77, 79, 81, 83, 84]
        let seq = up + up.reversed().dropFirst()
        var t = 0.3, n: [RenderNote] = []
        for m in seq {
            n.append(RenderNote(midi: m, start: t, duration: noteSeconds * 1.05, velocity: 80))
            t += noteSeconds
        }
        return Scenario(name: String(format: "Scale %.0f ms/note", noteSeconds * 1000), notes: n)
    }

    static func repeatedNotes() -> Scenario {
        var t = 0.3, n: [RenderNote] = []
        for m in [60, 67, 48] {
            for _ in 0..<6 {
                n.append(RenderNote(midi: m, start: t, duration: 0.17, velocity: 85))
                t += 0.22
            }
            t += 0.3
        }
        return Scenario(name: "Repeated notes 220 ms", notes: n)
    }

    static func melodyWithAccompaniment() -> Scenario {
        // Ode to Joy (Beethoven, public domain) RH + LH Half accompaniment, 100 bpm.
        let melody: [(Int, Double)] = [(64, 1), (64, 1), (65, 1), (67, 1), (67, 1), (65, 1), (64, 1), (62, 1),
                                       (60, 1), (60, 1), (62, 1), (64, 1), (64, 1.5), (62, 0.5), (62, 2)]
        let beat = 0.6
        var t = 0.3, n: [RenderNote] = []
        for (m, b) in melody {
            n.append(RenderNote(midi: m, start: t, duration: b * beat * 0.95, velocity: 90))
            t += b * beat
        }
        let lh: [Int] = [48, 55, 48, 55, 45, 52, 43, 50]
        for (i, m) in lh.enumerated() {
            n.append(RenderNote(midi: m, start: 0.3 + Double(i) * 2 * beat, duration: 2 * beat * 0.95, velocity: 70))
        }
        return Scenario(name: "Melody + accompaniment", notes: n.sorted { $0.start < $1.start })
    }

    static let all: [Scenario] = [.singleNotes(), .lowRegister(), .triads(), .chordsWithBass(),
                                  .fastScale(), .fastScale(noteSeconds: 0.1), .repeatedNotes(), .melodyWithAccompaniment()]
}
