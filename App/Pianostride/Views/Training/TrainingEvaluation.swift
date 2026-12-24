import Learning
import MusicCore
import Recognition
import SoundEngine

/// Lightweight tempo evaluation for Sight-Reading and the Accompaniment Builder.
///
/// Why not `PracticeSession`? The games only need to know "tone struck? how exactly in time?" after a single
/// run-through, without a waiting mode, loops, or aids. The matching looks for the nearest matching strike in
/// the time window (`TimingWindows`) for the expected note – a missed tone does not shift all subsequent
/// ones.
enum TempoMatcher {
    struct Expected {
        var midi: Int
        var time: Double
        var eventID: Int?
        var measureIndex: Int?
        var hand: Hand?
    }

    /// - Parameters:
    ///   - pitchClassOnly: Octave doesn't matter (accompaniment: "correct range of notes").
    static func match(expected: [Expected], played: [(midi: Int, time: Double)], windows: TimingWindows,
                      pitchClassOnly: Bool = false, parameters: JudgeParameters = JudgeParameters()) -> [NoteOutcome] {
        func pc(_ m: Int) -> Int { ((m % 12) + 12) % 12 }
        func fits(_ p: Int, _ e: Int) -> Bool {
            if pitchClassOnly { return pc(p) == pc(e) }
            return p == e || parameters.mapToExpected(p, expected: [e]) == e
        }
        var used = Array(repeating: false, count: played.count)
        var out: [NoteOutcome] = []
        for e in expected.sorted(by: { $0.time < $1.time }) {
            var best: Int?
            var bestDistance = Double.infinity
            for (i, p) in played.enumerated() where !used[i] && fits(p.midi, e.midi) {
                let d = p.time - e.time
                guard d >= -windows.early && d <= windows.late else { continue }
                if abs(d) < bestDistance { bestDistance = abs(d); best = i }
            }
            if let i = best {
                used[i] = true
                let d = played[i].time - e.time
                let result: NoteResult = abs(d) <= windows.good ? .hit : (d < 0 ? .early : .late)
                out.append(NoteOutcome(expectedMIDI: e.midi, playedMIDI: played[i].midi, result: result, deviation: d,
                                       measureIndex: e.measureIndex, hand: e.hand, eventID: e.eventID, time: e.time))
            } else {
                out.append(NoteOutcome(expectedMIDI: e.midi, playedMIDI: nil, result: .missed,
                                       measureIndex: e.measureIndex, hand: e.hand, eventID: e.eventID, time: e.time))
            }
        }
        for (i, p) in played.enumerated() where !used[i] {
            let near = expected.min { abs($0.time - p.time) < abs($1.time - p.time) }
            let known = near.flatMap { abs($0.time - p.time) <= 0.5 ? $0 : nil }
            out.append(NoteOutcome(expectedMIDI: known?.midi, playedMIDI: p.midi, result: .wrong,
                                   measureIndex: known?.measureIndex, hand: known?.hand, time: p.time))
        }
        return out
    }

    /// Highlighting per event: all notes hit → correct, one missed → incorrect, otherwise inaccurate.
    static func eventRoles(_ outcomes: [NoteOutcome]) -> [Int: (missed: Bool, offBeat: Bool)] {
        var roles: [Int: (missed: Bool, offBeat: Bool)] = [:]
        for o in outcomes {
            guard let id = o.eventID else { continue }
            var r = roles[id] ?? (false, false)
            if o.result == .missed { r.missed = true }
            if o.result == .early || o.result == .late { r.offBeat = true }
            roles[id] = r
        }
        return roles
    }
}

extension AudioEngine {
    /// Host time of position 0 of a playback – from the log of the actually issued events (including
    /// issuance latency). nil, as long as nothing has been played yet.
    func zeroHostTime(of handle: PlaybackHandle?) -> Double? {
        guard let id = handle?.id else { return nil }
        let offsets = playedLog.filter { $0.playbackID == id && $0.hostTimeValid }
            .map { $0.hostTime - $0.event.time }
            .sorted()
        return offsets.isEmpty ? nil : offsets[offsets.count / 2]
    }
}
