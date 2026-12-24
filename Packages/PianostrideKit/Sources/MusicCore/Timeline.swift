import Foundation

/// A note to be played in the timeline (ties are already summarized).
public struct TimelineNote: Hashable, Codable, Sendable, Identifiable {
    public var id: Int
    public var midi: Int
    public var pitch: SpelledPitch
    /// Start and duration in whole notes (exact).
    public var onset: Fraction
    public var duration: Fraction
    /// Start and duration in seconds at original tempo.
    public var onsetSeconds: Double
    public var durationSeconds: Double
    public var hand: Hand
    public var finger: Int?
    public var staff: Int
    public var voice: Int
    public var eventID: Int
    public var measureIndex: Int
    public var velocity: Int
}

/// At the same time, striking notes (waiting mode waits for a complete step).
public struct TimelineStep: Hashable, Codable, Sendable, Identifiable {
    public var id: Int
    public var onset: Fraction
    public var onsetSeconds: Double
    public var notes: [TimelineNote]
    public var measureIndex: Int

    public var midiSet: Set<Int> { Set(notes.map(\.midi)) }
}

/// Filters, which hands are practiced.
public enum HandSelection: String, Codable, Sendable, CaseIterable {
    case right, left, both

    public func includes(_ hand: Hand) -> Bool {
        switch self {
        case .both: return true
        case .right: return hand == .right
        case .left: return hand == .left
        }
    }

    public var displayName: String {
        switch self {
        case .right: return "Right Hand"
        case .left: return "Left Hand"
        case .both: return "Both Hands"
        }
    }
}

/// The playable and evaluable timeline of a score.
public struct Timeline: Sendable {
    public let notes: [TimelineNote]
    public let steps: [TimelineStep]
    public let tempos: [TempoChange]
    public let measures: [MeasureInfo]
    public let totalSeconds: Double

    public init(score: Score, hands: HandSelection = .both, measureRange: ClosedRange<Int>? = nil) {
        tempos = score.tempos.isEmpty ? [TempoChange(offset: .zero, tempo: Tempo(bpm: 80))] : score.tempos
        measures = score.measures
        let tempoMap = TempoMap(tempos)

        var collected: [TimelineNote] = []
        var nextID = 0
        for (si, staff) in score.staves.enumerated() {
            for (vi, voice) in staff.voices.enumerated() {
                // Open ties per pitch: Index in `collected`.
                var openTies: [Int: Int] = [:]
                var currentDynamic: Dynamic = .mf
                for ev in voice.events {
                    if let d = ev.dynamic { currentDynamic = d }
                    for head in ev.notes {
                        let midi = head.pitch.midi
                        if head.tieStop, let idx = openTies[midi] {
                            // tie: Extend the duration instead of starting anew.
                            collected[idx].duration += ev.duration
                            if !head.tieStart { openTies[midi] = nil }
                            continue
                        }
                        let hand = head.hand ?? staff.hand
                        let note = TimelineNote(
                            id: nextID, midi: midi, pitch: head.pitch, onset: ev.offset, duration: ev.duration,
                            onsetSeconds: 0, durationSeconds: 0, hand: hand, finger: head.finger,
                            staff: si, voice: vi, eventID: ev.id,
                            measureIndex: score.measureIndex(at: ev.offset) ?? 0, velocity: currentDynamic.velocity)
                        nextID += 1
                        collected.append(note)
                        if head.tieStart { openTies[midi] = collected.count - 1 }
                    }
                }
            }
        }

        var filtered = collected.filter { hands.includes($0.hand) }
        if let r = measureRange { filtered = filtered.filter { r.contains($0.measureIndex) } }
        for i in filtered.indices {
            filtered[i].onsetSeconds = tempoMap.seconds(at: filtered[i].onset)
            filtered[i].durationSeconds = tempoMap.seconds(at: filtered[i].onset + filtered[i].duration) - filtered[i].onsetSeconds
        }
        filtered.sort { ($0.onset, $0.midi) < ($1.onset, $1.midi) }
        notes = filtered

        var steps: [TimelineStep] = []
        for n in filtered {
            if let last = steps.last, last.onset == n.onset {
                steps[steps.count - 1].notes.append(n)
            } else {
                steps.append(TimelineStep(id: steps.count, onset: n.onset, onsetSeconds: n.onsetSeconds,
                                          notes: [n], measureIndex: n.measureIndex))
            }
        }
        self.steps = steps
        totalSeconds = tempoMap.seconds(at: score.duration)
    }

    public func seconds(at offset: Fraction) -> Double { TempoMap(tempos).seconds(at: offset) }
}

/// Conversion of musical time ↔ seconds at piecewise constant tempo.
public struct TempoMap: Sendable {
    let changes: [TempoChange]

    public init(_ changes: [TempoChange]) {
        self.changes = changes.isEmpty ? [TempoChange(offset: .zero, tempo: Tempo(bpm: 80))]
                                       : changes.sorted { $0.offset < $1.offset }
    }

    public func seconds(at offset: Fraction) -> Double {
        var t = 0.0
        for (i, c) in changes.enumerated() {
            let segEnd = i + 1 < changes.count ? changes[i + 1].offset : offset
            if offset <= c.offset { break }
            let end = min(segEnd, offset)
            t += c.tempo.seconds(end - c.offset)
            if end == offset { break }
        }
        return t
    }

    /// Musical position (in whole notes, as a double) for a time in seconds.
    public func position(atSeconds s: Double) -> Double {
        var elapsed = 0.0
        for (i, c) in changes.enumerated() {
            let segDur: Double = i + 1 < changes.count
                ? c.tempo.seconds(changes[i + 1].offset - c.offset) : .infinity
            if s <= elapsed + segDur {
                return c.offset.doubleValue + (s - elapsed) / c.tempo.secondsPerWhole
            }
            elapsed += segDur
        }
        return changes.last!.offset.doubleValue
    }
}
