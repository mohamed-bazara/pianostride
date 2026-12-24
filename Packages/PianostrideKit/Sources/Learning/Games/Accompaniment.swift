import Foundation
import MusicCore

/// Companion pattern for the left hand (FEATURE-SPEC §8.8).
public enum AccompanimentPattern: String, Codable, Sendable, CaseIterable {
    /// Chord as a whole note (or for a beat).
    case wholeBlock
    /// Chord in halves.
    case halfBlock
    /// Chord in quarters.
    case quarterBlock
    /// Root note, then chord.
    case rootPlusChord
    /// Broken chord in quarters (low-middle-high-middle).
    case broken
    /// Pop beat: chord in 3-3-2 rhythm (accented quarter, accented quarter, quarter).
    case popPulse
    /// Waltz 3/4: root note – chord – chord.
    case waltz
    /// Arpeggio in eighths: bass note, then chord tones up and down.
    case arpeggio

    /// Advertisement name according to the glossary (the only source for blocks and lessons).
    public var displayName: String {
        switch self {
        case .wholeBlock: return "Block Chord (Whole Notes)"
        case .halfBlock: return "Block Chord (Half Notes)"
        case .quarterBlock: return "Block Chord (Quarter Notes)"
        case .rootPlusChord: return "Root + Chord"
        case .broken: return "Broken Chord"
        case .popPulse: return "Pop Beat"
        case .waltz: return "Waltz (3/4 Time)"
        case .arpeggio: return "Arpeggio"
        }
    }

    /// Time signature, in which the pattern is intended (waltz 3/4, otherwise 4/4).
    public var defaultTime: TimeSignature { self == .waltz ? TimeSignature(3, 4) : .common }

    /// Does the pattern need a separate bass tone under the chord?
    var usesSeparateBass: Bool { [.rootPlusChord, .waltz, .arpeggio].contains(self) }
}

/// Error creating a companion.
public enum AccompanimentError: LocalizedError, Hashable, Sendable {
    case emptyProgression
    case unknownChord(String)
    case unknownKey(String)
    case invalidBars(Int)
    case unsupportedTime(TimeSignature)

    public var errorDescription: String? {
        switch self {
        case .emptyProgression: return "The chord progression is empty."
        case .unknownChord(let s): return "“\(s)” is neither a chord symbol nor a scale degree (e.g. “Am” or “vi”)."
        case .unknownKey(let s): return "The key “\(s)” is unknown (e.g. “C”, “Am”, “Bb”)."
        case .invalidBars(let n): return "\(n) measures are not possible (1 to 64)."
        case .unsupportedTime(let t): return "The time signature \(t) is not supported for accompaniment patterns (2/4, 3/4, 4/4, 6/8)."
        }
    }
}

/// Generates a accompaniment (left hand) as sheet music.
///
/// Fingering: The first chord is in root position around C3; each subsequent one chooses, among all
/// inversions and octave positions in the C2–C4 range, the narrow position with the smallest overall
/// movement. Why not always root position? Parallel leaps (C → F → G in root position) are tiring for
/// beginners and sound wooden; the nearest inversion is also the one you can play with little hand
/// movement—that's exactly what stage 4/5 teaches.
public enum AccompanimentGenerator {
    /// Tone range of the left hand: C2–C4.
    public static let range: ClosedRange<Int> = 36...60

    public static func score(progression: [String], key keyName: String, pattern: AccompanimentPattern,
                             bars: Int, tempo: Double = 80, time: TimeSignature? = nil) throws -> Score {
        guard let key = TheoryNames.keySignature(keyName) else { throw AccompanimentError.unknownKey(keyName) }
        let tokens = progression.flatMap { TheoryNames.progressionTokens($0) }
        var chords: [Chord] = []
        for t in tokens {
            guard let c = TheoryNames.progressionChord(t, in: key) else { throw AccompanimentError.unknownChord(t) }
            chords.append(c)
        }
        return try score(chords: chords, key: key, pattern: pattern, bars: bars, tempo: tempo, time: time)
    }

    /// One chord per measure; the sequence repeats until `bars` measures are filled.
    public static func score(chords: [Chord], key: KeySignature, pattern: AccompanimentPattern, bars: Int,
                             tempo: Double = 80, time: TimeSignature? = nil) throws -> Score {
        guard !chords.isEmpty else { throw AccompanimentError.emptyProgression }
        guard (1...64).contains(bars) else { throw AccompanimentError.invalidBars(bars) }
        let time = pattern == .waltz ? TimeSignature(3, 4) : (time ?? pattern.defaultTime)
        guard [TimeSignature(2, 4), TimeSignature(3, 4), TimeSignature(4, 4), TimeSignature(6, 8)].contains(time) else {
            throw AccompanimentError.unsupportedTime(time)
        }

        var measures: [MeasureInfo] = []
        var events: [VoiceEvent] = []
        var nextID = 1
        var previous: [SpelledPitch]?
        var previousBass: SpelledPitch?
        for bar in 0..<bars {
            let chord = chords[bar % chords.count]
            let start = time.measureDuration * bar
            measures.append(MeasureInfo(number: bar + 1, offset: start, time: time, key: key,
                                        barlineEnd: bar == bars - 1 ? .final : .regular))
            let voicing = bestVoicing(chord, previous: previous, separateBass: pattern.usesSeparateBass)
            let bass = bassNote(chord, below: voicing, previous: previousBass)
            previous = voicing
            previousBass = bass
            var first = true
            for (offset, value, notes) in figure(pattern, time: time, voicing: voicing, bass: bass) {
                events.append(VoiceEvent(id: nextID, offset: start + offset, value: value,
                                         notes: notes.map { NoteHead($0, hand: .left) },
                                         chordSymbol: first ? chord.symbol : nil))
                nextID += 1
                first = false
            }
        }
        let staff = Staff(clef: .bass, hand: .left, voices: [Voice(events: events)])
        return Score(title: "Accompaniment", measures: measures, staves: [staff],
                     tempos: [TempoChange(offset: .zero, tempo: Tempo(bpm: tempo))])
    }

    /// Tight position (root chord without slash bass) with the smallest movement to the previous one.
    static func bestVoicing(_ chord: Chord, previous: [SpelledPitch]?, separateBass: Bool) -> [SpelledPitch] {
        var base = chord
        base.bass = nil
        // With a separate bass tone, the chord starts from C3, so there is room for the bass underneath.
        let lowest = separateBass ? 48 : range.lowerBound + 5
        var candidates: [[SpelledPitch]] = []
        for inversion in 0..<base.quality.intervals.count {
            for octave in 1...4 {
                var c = base
                c.inversion = inversion
                let tones = c.voicing(octave: octave)
                guard let lo = tones.first?.midi, let hi = tones.last?.midi,
                      lo >= lowest, hi <= range.upperBound, hi - lo <= 12 else { continue }
                candidates.append(tones)
            }
        }
        guard !candidates.isEmpty else {
            // Recurrence (should not occur in the C2–C4 range): Basic position from octave 3.
            return base.voicing(octave: 3)
        }
        if let previous {
            let prev = previous.map(\.midi)
            func movement(_ tones: [SpelledPitch]) -> Int {
                let m = tones.map(\.midi)
                // Every note to the nearest previous note (chords can be of different sizes).
                return m.map { t in prev.map { abs($0 - t) }.min() ?? 0 }.reduce(0, +)
                    + prev.map { p in m.map { abs($0 - p) }.min() ?? 0 }.reduce(0, +)
            }
            return candidates.min { movement($0) != movement($1) ? movement($0) < movement($1)
                : ($0.first?.midi ?? 0) < ($1.first?.midi ?? 0) } ?? candidates[0]
        }
        // First chord: Basic position, lowest note as close to C3 (48) as possible.
        let rootPosition = candidates.filter { $0.first?.step == base.rootStep && $0.first?.alter == base.rootAlter }
        let pool = rootPosition.isEmpty ? candidates : rootPosition
        return pool.min { abs(($0.first?.midi ?? 0) - 50) < abs(($1.first?.midi ?? 0) - 50) } ?? pool[0]
    }

    /// Base tone (root note or Slash bass) under the chord, in the range C2–C4, close to the previous one.
    static func bassNote(_ chord: Chord, below voicing: [SpelledPitch], previous: SpelledPitch?) -> SpelledPitch {
        let (step, alter) = chord.bass ?? (chord.rootStep, chord.rootAlter)
        let ceiling = (voicing.first?.midi ?? 60) - 1
        var options: [SpelledPitch] = []
        for octave in 1...4 {
            let p = SpelledPitch(step, alter, octave: octave)
            if p.midi >= range.lowerBound && p.midi <= min(ceiling, range.upperBound) { options.append(p) }
        }
        guard !options.isEmpty else { return SpelledPitch(step, alter, octave: 2) }
        let target = previous?.midi ?? 43
        return options.min { abs($0.midi - target) < abs($1.midi - target) } ?? options[0]
    }

    /// Rhythmic figure of a measure: (offset in time, note value, notes).
    static func figure(_ pattern: AccompanimentPattern, time: TimeSignature, voicing v: [SpelledPitch],
                       bass: SpelledPitch) -> [(Fraction, NoteValue, [SpelledPitch])] {
        let bar = time.measureDuration
        let low = v.first ?? bass, high = v.last ?? bass
        let mid = v.count > 2 ? v[1] : (v.last ?? bass)
        var out: [(Fraction, NoteValue, [SpelledPitch])] = []
        var pos = Fraction.zero
        func add(_ value: NoteValue, _ tones: [SpelledPitch]) {
            out.append((pos, value, tones))
            pos += value.duration
        }
        func fill(_ tones: [SpelledPitch]) {
            for value in NoteValue.decompose(bar - pos) { add(value, tones) }
        }
        let beat = time.pulse == Fraction(3, 8) ? NoteValue(.quarter, dots: 1) : NoteValue(.quarter)
        let beats = time.pulsesPerMeasure

        switch pattern {
        case .wholeBlock:
            fill(v)
        case .halfBlock:
            if time.beats == 4 { add(.half, v); add(.half, v) } else { add(beat, v); fill(v) }
        case .quarterBlock:
            for _ in 0..<beats { add(beat, v) }
        case .rootPlusChord:
            if time.beats == 4 { add(.half, [bass]); add(.half, v) } else { add(beat, [bass]); fill(v) }
        case .broken:
            let order = [low, mid, high, mid]
            for i in 0..<beats { add(beat, [order[i % order.count]]) }
        case .popPulse:
            if time.beats == 4 {
                let dq = NoteValue(.quarter, dots: 1)
                add(dq, v); add(dq, v); add(.quarter, v)
            } else {
                for _ in 0..<beats { add(beat, v) }
            }
        case .waltz:
            add(.quarter, [bass])
            while pos < bar { add(.quarter, v) }
        case .arpeggio:
            let line = [bass] + v + v.dropFirst().dropLast().reversed()
            let eighths = (bar / Fraction(1, 8)).numerator
            for i in 0..<eighths { add(.eighth, [line[i % line.count]]) }
        }
        return out
    }
}
