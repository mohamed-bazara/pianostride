import Testing
import Foundation
@testable import MusicCore
@testable import MusicIO

func fr(_ n: Int, _ d: Int = 1) -> Fraction { Fraction(n, d) }

enum Fixture {
    static func url(_ name: String) throws -> URL {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        guard let url = Bundle.module.url(forResource: parts[0], withExtension: parts.count > 1 ? parts[1] : nil,
                                          subdirectory: "Fixtures") else {
            throw MusicIOError.unreadableFile("Fixture \(name) is missing")
        }
        return url
    }

    static func data(_ name: String) throws -> Data { try Data(contentsOf: url(name)) }
}

/// Sounding note for comparisons (ties summarized).
struct Sounding: Hashable, CustomStringConvertible {
    var midi: Int
    var onset: Fraction
    var duration: Fraction
    var hand: Hand
    var finger: Int?
    var description: String { "\(midi)@\(onset)+\(duration)\(hand == .left ? "L" : "R")\(finger.map { ":\($0)" } ?? "")" }
}

func sounding(_ score: Score) -> [Sounding] {
    Timeline(score: score).notes
        .map { Sounding(midi: $0.midi, onset: $0.onset, duration: $0.duration, hand: $0.hand, finger: $0.finger) }
        .sorted { ($0.onset, $0.midi, $0.hand.rawValue) < ($1.onset, $1.midi, $1.hand.rawValue) }
}

func chordSymbols(_ score: Score) -> [String] {
    score.staves.flatMap { $0.voices.flatMap { $0.events } }
        .filter { $0.chordSymbol != nil }
        .sorted { $0.offset < $1.offset }
        .compactMap(\.chordSymbol)
}

/// Structural invariants of each imported score.
func checkInvariants(_ score: Score, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(!score.measures.isEmpty, "no measures", sourceLocation: sourceLocation)
    var offset = Fraction.zero
    for m in score.measures {
        #expect(m.offset == offset, "Measure \(m.number) starts at \(m.offset) instead of \(offset)", sourceLocation: sourceLocation)
        offset = m.end
    }
    var ids = Set<Int>()
    for (si, staff) in score.staves.enumerated() {
        #expect(!staff.voices.isEmpty, "Staff \(si) without a voice", sourceLocation: sourceLocation)
        for (vi, voice) in staff.voices.enumerated() {
            var pos = Fraction.zero
            for ev in voice.events {
                #expect(ev.offset == pos, "Staff \(si) voice \(vi): event at \(ev.offset) instead of \(pos)",
                        sourceLocation: sourceLocation)
                #expect(ids.insert(ev.id).inserted, "duplicate ID \(ev.id)", sourceLocation: sourceLocation)
                pos = ev.end
            }
            #expect(pos == score.duration, "Staff \(si) voice \(vi) ends at \(pos) instead of \(score.duration)",
                    sourceLocation: sourceLocation)
        }
    }
}
