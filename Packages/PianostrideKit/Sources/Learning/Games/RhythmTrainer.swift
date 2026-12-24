import Foundation
import MusicCore

/// An event of a rhythm pattern (tone on a key or pause).
public struct RhythmEvent: Codable, Hashable, Sendable {
    /// Start time from the beginning of the pattern in whole notes.
    public var offset: Fraction
    public var value: NoteValue
    public var isRest: Bool
    /// Continuation of the previous tone over a Tie: continues, but is not replayed.
    public var tied: Bool

    public init(offset: Fraction, value: NoteValue, isRest: Bool = false, tied: Bool = false) {
        self.offset = offset
        self.value = value
        self.isRest = isRest
        self.tied = tied && !isRest
    }

    public var end: Fraction { offset + value.duration }

    /// Will this event be hit (sound, no tie-in continuation)?
    public var isOnset: Bool { !isRest && !tied }

    private enum CodingKeys: String, CodingKey { case offset, value, isRest, tied }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offset = try c.decode(Fraction.self, forKey: .offset)
        value = try c.decode(NoteValue.self, forKey: .value)
        isRest = try c.decodeIfPresent(Bool.self, forKey: .isRest) ?? false
        tied = try c.decodeIfPresent(Bool.self, forKey: .tied) ?? false
    }
}

/// A rhythm pattern of whole measures.
public struct RhythmPattern: Codable, Hashable, Sendable {
    public var level: Int
    public var time: TimeSignature
    public var bars: Int
    public var events: [RhythmEvent]

    public init(level: Int, time: TimeSignature, bars: Int, events: [RhythmEvent]) {
        self.level = level
        self.time = time
        self.bars = bars
        self.events = events
    }

    /// Pattern from the first voice of the first note line of a score (note pitches do not matter). An event
    /// whose notes all come from the previous one in terms of pitch is considered a continuation (`tied`).
    public init?(score: Score, level: Int) {
        guard let voice = score.staves.first?.voices.first, !voice.events.isEmpty else { return nil }
        let events = voice.events.map { e in
            RhythmEvent(offset: e.offset, value: e.value, isRest: e.notes.isEmpty,
                        tied: !e.notes.isEmpty && e.notes.allSatisfy(\.tieStop))
        }
        self.init(level: level, time: score.initialTime, bars: max(1, score.measures.count), events: events)
    }

    public var duration: Fraction { time.measureDuration * bars }

    /// Sum of the note values per measure (for tests and validation).
    public var barSums: [Fraction] {
        (0..<bars).map { bar in
            let start = time.measureDuration * bar
            let end = start + time.measureDuration
            return events.filter { $0.offset >= start && $0.offset < end }
                .reduce(Fraction.zero) { $0 + $1.value.duration }
        }
    }

    /// Every measure is exactly filled, no event exceeds a bar line, no gaps.
    public var isValid: Bool {
        guard bars > 0, !events.isEmpty else { return false }
        var expected = Fraction.zero
        for e in events {
            guard e.offset == expected else { return false }
            let position = e.offset / time.measureDuration
            let barStart = time.measureDuration * position.numerator.quotientFloor(position.denominator)
            guard e.end <= barStart + time.measureDuration else { return false }
            expected = e.end
        }
        return expected == duration && barSums.allSatisfy { $0 == time.measureDuration }
    }

    /// Strike times (seconds from the start of the pattern) of the sounding events.
    public func onsetTimes(tempo: Tempo) -> [Double] {
        events.filter(\.isOnset).map { tempo.seconds($0.offset) }
    }

    /// As a score on a single key (one-line system display, notation rendered automatically).
    public func score(pitch: SpelledPitch = SpelledPitch(.c, octave: 4), tempo: Tempo = Tempo(bpm: 80),
                      title: String = "Rhythm") -> Score {
        var measures: [MeasureInfo] = []
        for bar in 0..<bars {
            measures.append(MeasureInfo(number: bar + 1, offset: time.measureDuration * bar, time: time, key: .cMajor))
        }
        let voiceEvents = events.enumerated().map { i, e in
            // Draw a tie: Start when the next event is a continuation; end at the continuation.
            let startsTie = !e.isRest && events.indices.contains(i + 1) && events[i + 1].tied
            return VoiceEvent(id: i + 1, offset: e.offset, value: e.value,
                              notes: e.isRest ? [] : [NoteHead(pitch, tieStart: startsTie, tieStop: e.tied)])
        }
        let staff = Staff(clef: .treble, hand: .right, voices: [Voice(events: voiceEvents)])
        return Score(title: title, measures: measures, staves: [staff], tempos: [TempoChange(offset: .zero, tempo: tempo)])
    }
}

extension Int {
    /// Integer division with rounding (also for negative values).
    func quotientFloor(_ d: Int) -> Int {
        let q = self / d
        return (self % d != 0 && (self < 0) != (d < 0)) ? q - 1 : q
    }
}

/// Generates rhythm patterns per stage (FEATURE-SPEC §8.3): 1 quarter/half/whole · 2 + eighth · 3 + dotted ·
/// 4 + syncopations · 5 + triplets · 6 6/8 · 7 + sixteenth.
///
/// Why from “cells” (beat groups) instead of from individual note values? Randomly arranged note values do
/// produce correct meter totals, but they result in illegible rhythms (eighth notes hanging over the beat,
/// dotted quarter notes on “2+”). Cells start on beats and form the groups that are recognized as units when
/// reading—that is exactly what needs to be trained.
public struct RhythmPatternGenerator: Sendable {
    public static let levels: ClosedRange<Int> = 1...7

    /// A beat group; `beatAligned` = may start on any beat (otherwise only at the start of the beat or on the
    /// half beats in 4/4 only on 1 and 3).
    struct Cell: Hashable, Sendable {
        var items: [(NoteValue, Bool)]
        var level: Int
        var duration: Fraction { items.reduce(.zero) { $0 + $1.0.duration } }

        static func == (l: Cell, r: Cell) -> Bool {
            l.level == r.level && l.items.map(\.0) == r.items.map(\.0) && l.items.map(\.1) == r.items.map(\.1)
        }
        func hash(into h: inout Hasher) {
            h.combine(level)
            for (v, rest) in items { h.combine(v); h.combine(rest) }
        }
    }

    public let level: Int
    public var allowRests: Bool
    private var rng: SeededRandom

    public init(level: Int, seed: UInt64, allowRests: Bool = true) {
        self.level = min(max(RhythmPatternGenerator.levels.lowerBound, level), RhythmPatternGenerator.levels.upperBound)
        self.allowRests = allowRests
        self.rng = SeededRandom(seed: seed)
    }

    /// Standard tempo of the stage.
    public static func defaultTime(level: Int) -> TimeSignature { level == 6 ? TimeSignature(6, 8) : .common }

    private static let q = NoteValue.quarter, h = NoteValue.half, w = NoteValue.whole, e = NoteValue.eighth
    private static let s = NoteValue.sixteenth
    private static let dq = NoteValue(.quarter, dots: 1), dh = NoteValue(.half, dots: 1)
    private static let de = NoteValue(.eighth, dots: 1)
    private static let te = NoteValue(.eighth, tuplet: .triplet)

    /// Cells for simple time signatures (beat = quarter).
    static func simpleCells(level: Int, allowRests: Bool) -> [Cell] {
        var cells: [Cell] = [
            Cell(items: [(q, false)], level: 1), Cell(items: [(h, false)], level: 1), Cell(items: [(w, false)], level: 1),
        ]
        if allowRests { cells.append(Cell(items: [(q, true)], level: 1)) }
        if level >= 2 { cells.append(Cell(items: [(e, false), (e, false)], level: 2)) }
        if level >= 3 {
            cells.append(Cell(items: [(dq, false), (e, false)], level: 3))
            cells.append(Cell(items: [(dh, false)], level: 3))
        }
        if level >= 4 {
            cells.append(Cell(items: [(e, false), (q, false), (e, false)], level: 4))
            if allowRests { cells.append(Cell(items: [(e, true), (e, false)], level: 4)) }
        }
        if level >= 5 { cells.append(Cell(items: [(te, false), (te, false), (te, false)], level: 5)) }
        if level >= 7 {
            cells.append(Cell(items: [(s, false), (s, false), (s, false), (s, false)], level: 7))
            cells.append(Cell(items: [(e, false), (s, false), (s, false)], level: 7))
            cells.append(Cell(items: [(s, false), (s, false), (e, false)], level: 7))
            cells.append(Cell(items: [(de, false), (s, false)], level: 7))
        }
        // Stage 6 (6/8) has its own cells; in simple time signatures, the cells apply up to stage 5.
        return cells
    }

    /// Cells for 6/8 (beat = dotted quarter).
    static func compoundCells(allowRests: Bool) -> [Cell] {
        var cells = [
            Cell(items: [(dq, false)], level: 6), Cell(items: [(q, false), (e, false)], level: 6),
            Cell(items: [(e, false), (e, false), (e, false)], level: 6), Cell(items: [(dh, false)], level: 6),
            Cell(items: [(e, false), (q, false)], level: 6),
        ]
        if allowRests { cells.append(Cell(items: [(q, false), (e, true)], level: 6)) }
        return cells
    }

    private static func isCompound(_ time: TimeSignature) -> Bool { time.pulse == Fraction(3, 8) }

    /// May the cell stand at `position` (from the start of the measure)?
    private static func fits(_ cell: Cell, at position: Fraction, remaining: Fraction, time: TimeSignature) -> Bool {
        let d = cell.duration
        guard d <= remaining else { return false }
        if d == time.measureDuration { return position == .zero }
        if isCompound(time) { return true }  // // 6/8: all cells are beat-on or beat-off
        if d >= Fraction(3, 4) { return position == .zero }
        if d == Fraction(1, 2) && time.beats % 2 == 0 && cell.items.count == 1 {
            // Half in straight time signatures only on 1 and 3 (otherwise syncopation without warning).
            return (position / Fraction(1, 2)).denominator == 1
        }
        return true
    }

    /// Generates a pattern. `endWithLongNote`: the last measure ends with a long note (end).
    public mutating func pattern(bars: Int = 2, time: TimeSignature? = nil, endWithLongNote: Bool = false) -> RhythmPattern {
        let time = time ?? RhythmPatternGenerator.defaultTime(level: level)
        let bars = max(1, bars)
        let cells = RhythmPatternGenerator.isCompound(time)
            ? RhythmPatternGenerator.compoundCells(allowRests: allowRests)
            : RhythmPatternGenerator.simpleCells(level: min(level == 6 ? 5 : level, 7), allowRests: allowRests)
        let newest = cells.map(\.level).max() ?? 1
        var best: RhythmPattern?
        // Up to 12 attempts, so that the new stage appears at least once.
        for _ in 0..<12 {
            var events: [RhythmEvent] = []
            var usesNew = newest == 1
            for bar in 0..<bars {
                let barStart = time.measureDuration * bar
                let ending = endWithLongNote && bar == bars - 1
                let filled = fillBar(start: barStart, time: time, cells: cells, newest: newest, ending: ending)
                events += filled.events
                usesNew = usesNew || filled.usedNewest
            }
            best = RhythmPattern(level: level, time: time, bars: bars, events: events)
            if usesNew { break }
        }
        return best ?? RhythmPattern(level: level, time: time, bars: bars, events: [])
    }

    private mutating func fillBar(start: Fraction, time: TimeSignature, cells: [Cell], newest: Int,
                                  ending: Bool) -> (events: [RhythmEvent], usedNewest: Bool) {
        var position = Fraction.zero
        var out: [RhythmEvent] = []
        var usedNewest = false
        // Conclusion: the last beats (half or quarter/eighth note) as a long tone.
        let tail: NoteValue? = {
            guard ending else { return nil }
            if RhythmPatternGenerator.isCompound(time) { return RhythmPatternGenerator.dq }
            if time.measureDuration >= Fraction(1, 2) { return RhythmPatternGenerator.h }
            return RhythmPatternGenerator.q
        }()
        let fillEnd = time.measureDuration - (tail?.duration ?? .zero)
        while position < fillEnd {
            let remaining = fillEnd - position
            let fitting = cells.filter { RhythmPatternGenerator.fits($0, at: position, remaining: remaining, time: time) }
            // Recurrence, if nothing fits (exotic time signature): fill in with the highest possible values.
            guard !fitting.isEmpty else {
                for v in NoteValue.decompose(remaining) {
                    out.append(RhythmEvent(offset: start + position, value: v))
                    position += v.duration
                }
                break
            }
            let cell = rng.pickWeighted(fitting) { c in
                (c.level == newest ? 2.5 : 1.0) * (c.items.count == 1 && c.items[0].1 ? 0.5 : 1)
            } ?? fitting[0]
            usedNewest = usedNewest || cell.level == newest
            for (value, isRest) in cell.items {
                out.append(RhythmEvent(offset: start + position, value: value, isRest: isRest))
                position += value.duration
            }
        }
        if let tail {
            out.append(RhythmEvent(offset: start + position, value: tail))
        }
        // A measure made up only of pauses is not a rhythm - the first pause becomes the tone.
        if out.allSatisfy(\.isRest), !out.isEmpty { out[0].isRest = false }
        return (out, usedNewest)
    }
}

// MARK: - Evaluation

/// Result of a single expected strike.
public struct RhythmBeatResult: Codable, Hashable, Sendable {
    /// Expected time (s from the start of the sample).
    public var expected: Double
    /// Assigned strike (nil = missed).
    public var played: Double?
    /// Holding of the note (only long notes, see `RhythmHoldRule`); nil = not evaluated.
    public var hold: RhythmHold?
    /// For `.releasedEarly`: held for as long as (s from strike). For `.held`: had to be held up to this
    /// point (s from strike).
    public var holdSeconds: Double?
    /// played − expected (s), < 0 = too early.
    public var deviation: Double? { played.map { $0 - expected } }

    public init(expected: Double, played: Double?, hold: RhythmHold? = nil, holdSeconds: Double? = nil) {
        self.expected = expected
        self.played = played
        self.hold = hold
        self.holdSeconds = holdSeconds
    }
}

/// Was a long note (half note, whole note, etc.) held long enough?
public enum RhythmHold: String, Codable, Hashable, Sendable {
    /// No release is detectable until the required time - even if the tone has faded before.
    case held
    /// Released significantly too early, while the tone was still clearly audible.
    case releasedEarly
}

/// Which notes must be maintained and for how long.
///
/// Earlier versions: In Rhythm, a short tap at the correct time for full value was sufficient for a Whole Note.
/// Now, it is evaluated whether notes are held for two beats or more—generously: Only letting go before "note
/// value minus one beat" (at least half the value) is considered too early. This ensures that there is a full
/// beat before the next note to release the key and strike it again.
public struct RhythmHoldRule: Sendable, Hashable {
    /// Holding is evaluated from so many beats (pulses of the time signature).
    public var minimumBeats: Double = 2

    public init(minimumBeats: Double = 2) { self.minimumBeats = minimumBeats }

    /// Until when (after the strike) the key must be held down; nil = note too short, will not be evaluated.
    public func requiredHold(duration: Double, beat: Double) -> Double? {
        guard beat > 0, duration >= minimumBeats * beat - 1e-6 else { return nil }
        return max(0.5 * duration, duration - beat)
    }
}

public extension RhythmPattern {
    /// Sound duration per strike in seconds (order like `onsetTimes`), with bound continuations (ties).
    func soundingDurations(tempo: Tempo) -> [Double] {
        var out: [Double] = []
        var current: Fraction?
        for e in events {
            if e.isOnset {
                if let c = current { out.append(tempo.seconds(c)) }
                current = e.value.duration
            } else if e.tied && !e.isRest, let c = current {
                current = c + e.value.duration
            } else {
                if let c = current { out.append(tempo.seconds(c)) }
                current = nil
            }
        }
        if let c = current { out.append(tempo.seconds(c)) }
        return out
    }
}

/// Evaluation of a replayed rhythm.
public struct RhythmEvaluation: Hashable, Sendable {
    public var beats: [RhythmBeatResult]
    /// Strikes that could not be assigned to any expected note.
    public var extraTaps: Int
    /// Percentage of successful strikes (0...1).
    public var hitRatio: Double
    /// Mean absolute deviation of the hits (s); nil without hits.
    public var meanAbsoluteDeviation: Double?
    /// Moderate sign-bearing deviation (tendency early/late).
    public var meanDeviation: Double?
    /// Consistency 0…1 (1 = deviations are not scattered). A constant shift (e.g., always 30 ms late) does
    /// not lower it – it measures the retention of the pulse.
    public var evenness: Double
    /// Overall value 0…1.
    public var score: Double
    public var passed: Bool

    /// Long notes that were released too early.
    public var earlyReleases: Int { beats.filter { $0.hold == .releasedEarly }.count }
    /// Long notes, the holding of which was evaluated.
    public var holdsJudged: Int { beats.filter { $0.hold != nil }.count }

    /// Records the hold rating (`holds`: Beat index → result and seconds, see
    /// `RhythmBeatResult.holdSeconds`). Any note released too early costs half of its share of the rating; a
    /// hit remains a hit.
    public func applyingHolds(_ holds: [Int: (hold: RhythmHold, seconds: Double?)],
                              passThreshold: Double = 0.8) -> RhythmEvaluation {
        var out = self
        for (i, h) in holds where out.beats.indices.contains(i) && out.beats[i].played != nil {
            out.beats[i].hold = h.hold
            out.beats[i].holdSeconds = h.seconds
        }
        guard !out.beats.isEmpty else { return out }
        out.score = max(0, min(1, score - 0.5 * Double(out.earlyReleases) / Double(out.beats.count)))
        out.passed = out.score + 1e-9 >= passThreshold
        return out
    }
}

/// Compares strike times with a pattern.
///
/// Why association through the nearest available beat pair instead of “n-th strike ↔ n-th note”? A missed or
/// double strike would otherwise shift all subsequent notes and mark the rest as incorrect—unfair and
/// unusable for feedback (“Hit 3 too late”).
public struct RhythmEvaluator: Sendable {
    /// Largest hit window (s); for fast patterns it is reduced to 45% of the shortest distance, so that
    /// neighboring tones are not confused.
    public var window: Double
    /// Known input latency (s) is subtracted from all strikes.
    public var latency: Double
    public var passThreshold: Double

    public init(window: Double = 0.15, latency: Double = 0, passThreshold: Double = 0.8) {
        self.window = window
        self.latency = latency
        self.passThreshold = passThreshold
    }

    public func evaluate(_ pattern: RhythmPattern, tempo: Tempo, taps: [Double]) -> RhythmEvaluation {
        evaluate(expected: pattern.onsetTimes(tempo: tempo), taps: taps)
    }

    public func evaluate(expected: [Double], taps rawTaps: [Double]) -> RhythmEvaluation {
        let taps = rawTaps.filter(\.isFinite).map { $0 - latency }.sorted()
        let gaps = zip(expected.dropFirst(), expected).map { $0 - $1 }.filter { $0 > 0 }
        let effectiveWindow = min(window, 0.45 * (gaps.min() ?? .infinity))
        var used = Array(repeating: false, count: taps.count)
        var beats: [RhythmBeatResult] = []
        for t in expected {
            var bestIndex: Int?
            var bestDistance = Double.infinity
            for (i, tap) in taps.enumerated() where !used[i] {
                let d = abs(tap - t)
                if d <= effectiveWindow && d < bestDistance { bestDistance = d; bestIndex = i }
            }
            if let i = bestIndex {
                used[i] = true
                beats.append(RhythmBeatResult(expected: t, played: taps[i]))
            } else {
                beats.append(RhythmBeatResult(expected: t, played: nil))
            }
        }
        let extra = used.filter { !$0 }.count
        let deviations = beats.compactMap(\.deviation)
        let hitRatio = expected.isEmpty ? 0 : Double(deviations.count) / Double(expected.count)
        let meanAbs = deviations.isEmpty ? nil : deviations.map(abs).reduce(0, +) / Double(deviations.count)
        let mean = deviations.isEmpty ? nil : deviations.reduce(0, +) / Double(deviations.count)
        var evenness = 0.0
        if let mean, effectiveWindow > 0 {
            let variance = deviations.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(deviations.count)
            evenness = max(0, min(1, 1 - variance.squareRoot() / effectiveWindow))
        }
        let timingQuality = meanAbs.map { max(0, 1 - $0 / max(effectiveWindow, 1e-6)) } ?? 0
        let penalty = expected.isEmpty ? 0 : 0.5 * Double(extra) / Double(expected.count)
        let score = max(0, min(1, hitRatio * (0.6 + 0.4 * timingQuality) - penalty))
        return RhythmEvaluation(beats: beats, extraTaps: extra, hitRatio: hitRatio, meanAbsoluteDeviation: meanAbs,
                                meanDeviation: mean, evenness: evenness, score: score,
                                passed: !expected.isEmpty && score + 1e-9 >= passThreshold)
    }
}
