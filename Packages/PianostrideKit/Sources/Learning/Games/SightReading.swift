import Foundation
import MusicCore

/// What the left hand plays at both-handed reading levels.
public enum LeftHandStyle: String, Codable, Sendable {
    /// Own melody (only when `hands == .left`).
    case melody
    /// Long root notes (I/V) - first handiness.
    case longNotes
}

/// Parameters of a reading level.
public struct SightReadingLevel: Codable, Hashable, Sendable {
    public var level: Int
    /// Tone supply of the right/left hand (MIDI, tones of the instrument itself from it).
    public var rightRange: ClosedRange<Int>
    public var leftRange: ClosedRange<Int>
    public var key: KeySignature
    public var time: TimeSignature
    /// Rhythm level (`RhythmPatternGenerator`).
    public var rhythmLevel: Int
    public var allowRests: Bool
    /// Largest jump in steps (2 = third, 4 = fifth).
    public var maxLeap: Int
    public var hands: HandSelection
    public var leftHandStyle: LeftHandStyle
    public var bars: Int
    public var tempo: Double
    /// Enter the fingering in five-octave ranges.
    public var showFingering: Bool

    public static let levels: ClosedRange<Int> = 1...10

    /// Presets 1–10, based on stages 1–7 of the learning path.
    public static func preset(_ n: Int) -> SightReadingLevel {
        let level = min(max(levels.lowerBound, n), levels.upperBound)
        func make(_ rh: ClosedRange<Int>, _ lh: ClosedRange<Int>, _ key: KeySignature, _ time: TimeSignature,
                  rhythm: Int, rests: Bool, leap: Int, hands: HandSelection, style: LeftHandStyle = .longNotes,
                  bars: Int, tempo: Double, fingering: Bool) -> SightReadingLevel {
            SightReadingLevel(level: level, rightRange: rh, leftRange: lh, key: key, time: time, rhythmLevel: rhythm,
                              allowRests: rests, maxLeap: leap, hands: hands, leftHandStyle: style, bars: bars,
                              tempo: tempo, showFingering: fingering)
        }
        let c = KeySignature.cMajor, g = KeySignature(fifths: 1), f = KeySignature(fifths: -1)
        let d = KeySignature(fifths: 2), bb = KeySignature(fifths: -2)
        switch level {
        case 1: return make(60...67, 48...55, c, .common, rhythm: 1, rests: false, leap: 2, hands: .right, bars: 4, tempo: 60, fingering: true)
        case 2: return make(60...67, 48...55, c, .common, rhythm: 1, rests: true, leap: 3, hands: .right, bars: 4, tempo: 66, fingering: true)
        case 3: return make(60...74, 48...55, c, TimeSignature(3, 4), rhythm: 2, rests: true, leap: 4, hands: .right, bars: 4, tempo: 72, fingering: false)
        case 4: return make(60...67, 48...55, c, .common, rhythm: 1, rests: false, leap: 2, hands: .left, style: .melody, bars: 4, tempo: 60, fingering: true)
        case 5: return make(60...67, 48...55, c, .common, rhythm: 1, rests: false, leap: 2, hands: .both, bars: 4, tempo: 60, fingering: true)
        case 6: return make(67...74, 43...50, g, .common, rhythm: 2, rests: true, leap: 3, hands: .both, bars: 4, tempo: 66, fingering: true)
        case 7: return make(65...72, 41...48, f, .common, rhythm: 3, rests: true, leap: 4, hands: .both, bars: 8, tempo: 66, fingering: false)
        case 8: return make(57...84, 43...57, c, .common, rhythm: 3, rests: true, leap: 5, hands: .both, bars: 8, tempo: 72, fingering: false)
        case 9: return make(62...74, 43...55, d, TimeSignature(3, 4), rhythm: 3, rests: true, leap: 4, hands: .both, bars: 8, tempo: 76, fingering: false)
        default: return make(58...77, 41...55, bb, .common, rhythm: 4, rests: true, leap: 5, hands: .both, bars: 8, tempo: 80, fingering: false)
        }
    }
}

/// Game parameters for sight-reading/reading check in the learning path: `{"level": 3, "bars": 4, "hands":
/// "right"}`.
public struct SightReadingParameters: Codable, Hashable, Sendable {
    public var level: Int?
    public var bars: Int?
    public var hands: HandSelection?
    /// Key as a short name ("G", "Dm").
    public var key: String?

    private enum CodingKeys: String, CodingKey, CaseIterable { case level, bars, hands, key }

    public init(level: Int? = nil, bars: Int? = nil, hands: HandSelection? = nil, key: String? = nil) {
        self.level = level
        self.bars = bars
        self.hands = hands
        self.key = key
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: Set(CodingKeys.allCases.map(\.stringValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decodeIfPresent(Int.self, forKey: .level)
        bars = try c.decodeIfPresent(Int.self, forKey: .bars)
        hands = try c.decodeIfPresent(HandSelection.self, forKey: .hands)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        if let l = level, !SightReadingLevel.levels.contains(l) {
            throw CurriculumError(.invalidValue(field: "level", reason: "\(l) – reading levels range from 1 to \(SightReadingLevel.levels.upperBound)."))
        }
        if let b = bars, !(1...32).contains(b) {
            throw CurriculumError(.invalidValue(field: "bars", reason: "\(b) – allowed are 1 to 32 measures."))
        }
        if let k = key, TheoryNames.keySignature(k) == nil {
            throw CurriculumError(.invalidValue(field: "key", reason: "“\(k)” is not a key like “G” or “Dm”."))
        }
    }

    /// Reading level with the headings of these parameters.
    public func resolved(default fallback: Int = 1) -> SightReadingLevel {
        var l = SightReadingLevel.preset(level ?? fallback)
        if let bars { l.bars = bars }
        if let hands { l.hands = hands }
        if let key, let k = TheoryNames.keySignature(key) { l.key = k }
        return l
    }
}

/// Generates unknown reading exercises as sheet music (FEATURE-SPEC §8.5).
///
/// Musical plausibility: Steps preferred (60%), tone repetition rare, jumps up to `maxLeap` and then
/// countermovement; beat beginnings with both hands on chord tones (I/V); the second-to-last note gradually
/// moves to the root note, ending long on the root note. Why not Markov chains based on real melodies?
/// Without a corpus (copyright, offline), they would not be trainable; simple rules are sufficient for
/// reading exercises and remain predictable.
public struct SightReadingGenerator: Sendable {
    public let level: SightReadingLevel
    private var rng: SeededRandom

    public init(level: SightReadingLevel, seed: UInt64) {
        self.level = level
        self.rng = SeededRandom(seed: seed)
    }

    /// Scale notes of a range (ascending), limited to C2–C7.
    public static func scaleTones(in range: ClosedRange<Int>, key: KeySignature) -> [SpelledPitch] {
        let lo = max(range.lowerBound, KeyboardRange.lowest), hi = min(range.upperBound, KeyboardRange.highest)
        guard lo <= hi else { return [] }
        let tonicPC = (key.tonic.step.semitone + key.tonic.alter + 12) % 12
        let intervals = key.mode == .major ? ScaleType.major.intervals : ScaleType.naturalMinor.intervals
        let pcs = Set(intervals.map { (tonicPC + $0) % 12 })
        return (lo...hi).filter { pcs.contains($0 % 12) }.map { TheoryNames.spelling(midi: $0, key: key) }
    }

    public mutating func makeScore(title: String? = nil) -> Score {
        let l = level
        let time = l.time
        var rhythmGen = RhythmPatternGenerator(level: l.rhythmLevel, seed: rng.next(), allowRests: l.allowRests)
        let rhythm = rhythmGen.pattern(bars: l.bars, time: time, endWithLongNote: true)

        var measures: [MeasureInfo] = []
        for bar in 0..<l.bars {
            measures.append(MeasureInfo(number: bar + 1, offset: time.measureDuration * bar, time: time, key: l.key,
                                        barlineEnd: bar == l.bars - 1 ? .final : .regular))
        }
        // Harmony in each measure (for versatility): I … V in the second-to-last measure, I'm done.
        let harmony: [Int] = (0..<l.bars).map { bar in
            if bar == l.bars - 1 || bar == 0 { return 1 }
            if bar == l.bars - 2 { return 5 }
            return rng.chance(0.5) ? 1 : 5
        }

        var staves: [Staff] = []
        var nextID = 1
        let melodyHand: Hand = l.hands == .left ? .left : .right
        let melodyRange = melodyHand == .left ? l.leftRange : l.rightRange
        let melodyEvents = melody(rhythm: rhythm, range: melodyRange, hand: melodyHand, harmony: harmony, nextID: &nextID)
        switch l.hands {
        case .right:
            staves = [Staff(clef: .treble, hand: .right, voices: [Voice(events: melodyEvents)])]
        case .left:
            staves = [Staff(clef: .bass, hand: .left, voices: [Voice(events: melodyEvents)])]
        case .both:
            let bass = longNotes(harmony: harmony, range: l.leftRange, nextID: &nextID)
            staves = [Staff(clef: .treble, hand: .right, voices: [Voice(events: melodyEvents)]),
                      Staff(clef: .bass, hand: .left, voices: [Voice(events: bass)])]
        }
        return Score(title: title ?? "Sight-Reading – Level \(l.level)", measures: measures, staves: staves,
                     tempos: [TempoChange(offset: .zero, tempo: Tempo(bpm: l.tempo))])
    }

    private func chordTones(degree: Int, in tones: [SpelledPitch]) -> [Int] {
        // Determine the leading-tone index (0 = root note) of each note above the pitch class.
        let key = level.key
        let tonicPC = (key.tonic.step.semitone + key.tonic.alter + 12) % 12
        let intervals = key.mode == .major ? ScaleType.major.intervals : ScaleType.naturalMinor.intervals
        let wanted = Set([0, 2, 4].map { intervals[(degree - 1 + $0) % 7] }.map { (tonicPC + $0) % 12 })
        return tones.indices.filter { wanted.contains(tones[$0].midi % 12) }
    }

    private mutating func melody(rhythm: RhythmPattern, range: ClosedRange<Int>, hand: Hand, harmony: [Int],
                                 nextID: inout Int) -> [VoiceEvent] {
        let tones = SightReadingGenerator.scaleTones(in: range, key: level.key)
        guard !tones.isEmpty else {
            return rhythm.events.map { e in defer { nextID += 1 }; return VoiceEvent(id: nextID, offset: e.offset, value: e.value) }
        }
        let tonicIndices = chordTones(degree: 1, in: tones).filter { tones[$0].step == level.key.tonic.step }
        let sounding = rhythm.events.indices.filter { !rhythm.events[$0].isRest }
        var indices: [Int] = []
        var current = tonicIndices.first ?? 0
        var lastLeap = 0
        for (n, eventIndex) in sounding.enumerated() {
            if n > 0 {
                var delta: Int
                if abs(lastLeap) > 2 {
                    delta = lastLeap > 0 ? -1 : 1  // // Countermovement after a jump
                } else {
                    let r = rng.nextDouble()
                    let size = r < 0.1 ? 0 : r < 0.7 ? 1 : r < 0.9 ? min(2, level.maxLeap) : rng.nextInt(in: min(2, level.maxLeap)...max(2, level.maxLeap))
                    delta = rng.chance(0.5) ? size : -size
                }
                if current + delta < 0 || current + delta >= tones.count { delta = -delta }
                current = min(max(0, current + delta), tones.count - 1)
                lastLeap = delta
            }
            // Both hands: Draw tactual beginnings to a nearby chord tone of the harmony.
            if level.hands == .both {
                let bar = (rhythm.events[eventIndex].offset / level.time.measureDuration).numerator
                    .quotientFloor((rhythm.events[eventIndex].offset / level.time.measureDuration).denominator)
                let barStart = level.time.measureDuration * bar
                if rhythm.events[eventIndex].offset == barStart, harmony.indices.contains(bar) {
                    let options = chordTones(degree: harmony[bar], in: tones)
                    if let near = options.min(by: { abs($0 - current) < abs($1 - current) }), abs(near - current) <= 2 {
                        current = near
                    }
                }
            }
            indices.append(current)
        }
        // Conclusion: root note, with gradual approximation before that.
        if let lastPos = indices.indices.last, !tonicIndices.isEmpty {
            let before = indices.count >= 2 ? indices[lastPos - 1] : indices[lastPos]
            let tonic = tonicIndices.min { abs($0 - before) < abs($1 - before) } ?? tonicIndices[0]
            indices[lastPos] = tonic
            if indices.count >= 3 {
                let anchor = indices[lastPos - 2]
                let approaches = [tonic - 1, tonic + 1].filter { tones.indices.contains($0) }
                if let a = approaches.min(by: { abs($0 - anchor) < abs($1 - anchor) }) { indices[lastPos - 1] = a }
            }
        }
        var out: [VoiceEvent] = []
        var k = 0
        for e in rhythm.events {
            var notes: [NoteHead] = []
            if !e.isRest {
                let i = indices[k]
                k += 1
                notes = [NoteHead(tones[i], finger: finger(for: i, of: tones, hand: hand), hand: nil)]
            }
            out.append(VoiceEvent(id: nextID, offset: e.offset, value: e.value, notes: notes))
            nextID += 1
        }
        return out
    }

    /// Fingering in a five-note position (RH: lowest note = 1; LH: lowest note = 5).
    private func finger(for index: Int, of tones: [SpelledPitch], hand: Hand) -> Int? {
        guard level.showFingering, tones.count <= 5 else { return nil }
        return hand == .right ? index + 1 : 5 - index
    }

    private mutating func longNotes(harmony: [Int], range: ClosedRange<Int>, nextID: inout Int) -> [VoiceEvent] {
        let tones = SightReadingGenerator.scaleTones(in: range, key: level.key)
        let time = level.time
        var out: [VoiceEvent] = []
        var previous: Int?
        for (bar, degree) in harmony.enumerated() {
            let start = time.measureDuration * bar
            let roots = chordTones(degree: degree, in: tones).filter {
                let intervals = level.key.mode == .major ? ScaleType.major.intervals : ScaleType.naturalMinor.intervals
                let tonicPC = (level.key.tonic.step.semitone + level.key.tonic.alter + 12) % 12
                return tones[$0].midi % 12 == (tonicPC + intervals[degree - 1]) % 12
            }
            let values = NoteValue.decompose(time.measureDuration)
            if let r = roots.min(by: { abs($0 - (previous ?? roots[0])) < abs($1 - (previous ?? roots[0])) }) {
                previous = r
                var pos = Fraction.zero
                for (vi, v) in values.enumerated() {
                    // Connect multi-part values (e.g. 5/4) with a tie.
                    let head = NoteHead(tones[r], tieStart: vi < values.count - 1, tieStop: vi > 0,
                                        finger: level.showFingering && tones.count <= 5 ? 5 - r : nil)
                    out.append(VoiceEvent(id: nextID, offset: start + pos, value: v, notes: [head]))
                    nextID += 1
                    pos += v.duration
                }
            } else {
                var pos = Fraction.zero
                for v in values {
                    out.append(VoiceEvent(id: nextID, offset: start + pos, value: v))
                    nextID += 1
                    pos += v.duration
                }
            }
        }
        return out
    }
}

// MARK: - Weekly check (SASR principle)

/// Adaptive reading check: from 80% it becomes one stage harder, after 3 failed attempts it's over; the
/// result is the highest passed reading level.
///
/// After a failed attempt, the stage remains the same (new exercise of the same stage) – a slip should not be
/// downgraded immediately. Stages below the starting stage are considered passed, so that the check does not
/// have to start at 1 every week.
public struct SightReadingCheck: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        public var level: Int
        public var score: Double
        public var passed: Bool
    }

    public static let passThreshold = 0.8
    public static let maxFailures = 3

    public private(set) var startLevel: Int
    public private(set) var currentLevel: Int
    public private(set) var highestPassed: Int
    public private(set) var failures = 0
    public private(set) var history: [Entry] = []

    public init(startLevel: Int = 1) {
        let s = min(max(SightReadingLevel.levels.lowerBound, startLevel), SightReadingLevel.levels.upperBound)
        self.startLevel = s
        self.currentLevel = s
        self.highestPassed = s - 1
    }

    public var isFinished: Bool {
        failures >= SightReadingCheck.maxFailures || highestPassed >= SightReadingLevel.levels.upperBound
    }

    /// Result (0 = no reading level yet).
    public var readingLevel: Int { highestPassed }

    /// Report the result (0…1) of the current exercise. No effect after completion.
    public mutating func record(score: Double) {
        guard !isFinished else { return }
        let s = score.isFinite ? min(1, max(0, score)) : 0
        let passed = s + 1e-9 >= SightReadingCheck.passThreshold
        history.append(Entry(level: currentLevel, score: s, passed: passed))
        if passed {
            highestPassed = max(highestPassed, currentLevel)
            currentLevel = min(currentLevel + 1, SightReadingLevel.levels.upperBound)
        } else {
            failures += 1
        }
    }
}
