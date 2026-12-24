import Foundation

/// A played note with times in seconds (e.g., from microphone detection or a MIDI recording without a time
/// signature).
public struct PerformedNote: Hashable, Sendable {
    public var midi: Int
    /// Strike in seconds from the start of recording.
    public var onset: Double
    /// Sound duration in seconds.
    public var duration: Double
    public var velocity: Int

    public init(midi: Int, onset: Double, duration: Double, velocity: Int = 80) {
        self.midi = midi
        self.onset = onset
        self.duration = duration
        self.velocity = velocity
    }
}

/// Settings for the `Quantizer`.
public struct QuantizeOptions: Hashable, Sendable {
    /// Selected scale as a fractional value (1/16 = sixteenth). Must be 1/2ⁿ (1/1 … 1/64); other values are
    /// replaced by 1/16.
    public var grid: Fraction
    /// 0…1, see `effectiveGrid`.
    public var strength: Double
    /// Recording speed (constant; the workshop records with a metronome).
    public var tempo: Tempo
    /// The second that corresponds to the musical position 0 (e.g., the end of the count-in).
    public var startTime: Double
    /// Allow a triplet grid (decided per beat, see `Quantizer`).
    public var allowTriplets: Bool
    /// Minimum duration of each note; shorter notes are extended (not discarded – a strike that the
    /// recognition has reported should not disappear in the notation).
    public var minDuration: Fraction
    /// Strikes at most this far apart (seconds) count as a chord.
    public var chordTolerance: Double

    public init(grid: Fraction = Fraction(1, 16), strength: Double = 1, tempo: Tempo = Tempo(bpm: 80),
                startTime: Double = 0, allowTriplets: Bool = false, minDuration: Fraction = Fraction(1, 16),
                chordTolerance: Double = 0.04) {
        self.grid = grid
        self.strength = strength
        self.tempo = tempo
        self.startTime = startTime
        self.allowTriplets = allowTriplets
        self.minDuration = minDuration
        self.chordTolerance = chordTolerance
    }

    /// Actually used two-grid.
    ///
    /// Thickness semantics: **1.0 (up to 0.75)** = exactly the selected grid; **below 0.75** = half-grid;
    /// **below 0.4** = quarter-grid (never finer than 1/64). A thinner thickness thus provides more rhythmic
    /// detail, rather than drawing notes only "partially" onto the grid.
    ///
    /// Rejected: the DAW-common semantics "Shift position by x % in the direction of the grid." It generates
    /// arbitrary intermediate values (e.g., 0.23 quarter notes) that cannot be written as note values—for a
    /// notation app, the result would be unusable. With a finer grid, every result remains exactly notatable.
    public var effectiveGrid: Fraction {
        var g = QuantizeOptions.sanitizedGrid(grid)
        let s = strength.isFinite ? min(max(strength, 0), 1) : 1
        if s < 0.75 { g = g / 2 }
        if s < 0.4 { g = g / 2 }
        return max(g, Fraction(1, 64))
    }

    static func sanitizedGrid(_ g: Fraction) -> Fraction {
        let allowed = [1, 2, 4, 8, 16, 32, 64]
        guard g.numerator == 1, allowed.contains(g.denominator) else { return Fraction(1, 16) }
        return g
    }
}

/// Converts freely played notes (seconds) into raw notes on a notational grid, which are then set to a score
/// by the `ScoreBuilder`.
///
/// Flow:
/// 1. **Chords:** strikes within `chordTolerance` (≈ 40 ms) form a group and retain their average start time
///    – this ensures that slightly “blurry” chords land on the same grid point. Rejected: rounding each note
///    individually; if strikes are close to the grid center, chord notes would fall on different points and
///    appear as arpeggios.
/// 2. **Grid selection per beat:** With `allowTriplets`, for each window (a quarter note, or two grid steps
///    for coarse grids), it is checked whether the triplet grid hits the strikes significantly better (error
///    < 60% of the two-note grid). Only *one* grid applies per window so that the `ScoreBuilder` can cleanly
///    set the group as a triplet or a straight division. Preferring the two-note grid prevents imprecise play
///    from resulting in phantom triplets.
/// 3. **Ends:** rounded to the grid of the window; at least one grid step and `minDuration`. If there is at
///    most one grid step missing until the next strike or the next quarter, it is extended until then (legato
///    compensation): beginners often release the keys a little too early, and mini-pauses make the score look
///    jittery.
///
/// Notes before `startTime` (more than half a grid step), invalid values (NaN, MIDI outside 0–127, duration ≤
/// 0) are discarded.
public enum Quantizer {
    public static func quantize(_ notes: [PerformedNote], options: QuantizeOptions) -> [BuilderNote] {
        let spw = options.tempo.secondsPerWhole
        guard spw.isFinite, spw > 0 else { return [] }
        let grid = options.effectiveGrid
        let tripletUnit = grid * Fraction(2, 3)
        let window = max(Fraction(1, 4), grid * 2)
        let windowD = window.doubleValue
        let tolerance = options.chordTolerance.isFinite ? max(0, options.chordTolerance) : 0.04

        // Valid notes, positions in whole notes (double).
        struct Raw { var midi: Int; var on: Double; var off: Double; var velocity: Int; var group = 0 }
        var raws: [Raw] = notes.compactMap { n in
            guard (0...127).contains(n.midi), n.onset.isFinite, n.duration.isFinite, n.duration > 0 else { return nil }
            let on = (n.onset - options.startTime) / spw
            let off = (n.onset + n.duration - options.startTime) / spw
            // More than 100,000 whole (hours of music) are measurement errors; protects the integer
            // conversion.
            guard on.isFinite, off.isFinite, abs(on) < 100_000, abs(off) < 100_000 else { return nil }
            return Raw(midi: n.midi, on: on, off: off, velocity: min(max(n.velocity, 1), 127))
        }
        guard !raws.isEmpty else { return [] }
        raws.sort { $0.on < $1.on }

        // 1. Chord groups (tolerance in seconds, measured from the first note of the group).
        var groupPositions: [Double] = []
        var groupFirst = -Double.infinity
        var groupSum = 0.0
        var groupCount = 0
        for i in raws.indices {
            let seconds = raws[i].on * spw
            if groupCount == 0 || seconds - groupFirst > tolerance {
                if groupCount > 0 { groupPositions.append(groupSum / Double(groupCount)) }
                groupFirst = seconds
                groupSum = 0
                groupCount = 0
            }
            groupSum += raws[i].on
            groupCount += 1
            raws[i].group = groupPositions.count
        }
        groupPositions.append(groupSum / Double(groupCount))

        // 2. Choose grid per window.
        var tripletWindows = Set<Int>()
        if options.allowTriplets {
            var byWindow: [Int: [Double]] = [:]
            for x in groupPositions { byWindow[Int((x / windowD).rounded(.down)), default: []].append(x) }
            for (w, xs) in byWindow {
                let errD = xs.reduce(0) { $0 + abs($1 - snap($1, grid).doubleValue) }
                let errT = xs.reduce(0) { $0 + abs($1 - snap($1, tripletUnit).doubleValue) }
                if errT < errD * 0.6 { tripletWindows.insert(w) }
            }
        }
        func unit(containing x: Double) -> Fraction {
            tripletWindows.contains(Int((x / windowD).rounded(.down))) ? tripletUnit : grid
        }

        let quantizedOnsets: [Fraction?] = groupPositions.map { x in
            let u = unit(containing: x)
            let q = snap(x, u)
            if q < .zero { return x >= -u.doubleValue / 2 ? .zero : nil }
            return q
        }
        let sortedOnsets = Array(Set(quantizedOnsets.compactMap { $0 })).sorted()
        let beat = Fraction(1, 4)
        let minimum = ceilToMultiple(max(options.minDuration, .zero), of: grid)

        // 3. Ends and result.
        var out: [BuilderNote] = []
        out.reserveCapacity(raws.count)
        for r in raws {
            guard let on = quantizedOnsets[r.group] else { continue }
            // End in the window in which the note ends (measured just before the end).
            let endUnit = unit(containing: max(r.off - 1e-9, 0))
            var end = snap(r.off, endUnit)
            let onUnit = unit(containing: on.doubleValue)
            if end <= on { end = on + onUnit }
            // Legato compensation.
            let nextOnset = sortedOnsets.first { $0 >= end }
            let nextBeat = beat * (floorDiv(end / beat) + (isMultiple(end, of: beat) ? 0 : 1))
            let target = nextOnset.map { min($0, nextBeat) } ?? nextBeat
            if target > end && target - end <= max(endUnit, onUnit) { end = target }
            if end - on < minimum { end = on + minimum }
            out.append(BuilderNote(midi: r.midi, onset: on, duration: end - on, velocity: r.velocity))
        }
        out.sort { $0.onset != $1.onset ? $0.onset < $1.onset : $0.midi < $1.midi }
        return out
    }

    // MARK: - Helpers

    /// Next multiple of `unit` (exactly as a fraction).
    static func snap(_ x: Double, _ unit: Fraction) -> Fraction {
        let steps = (x / unit.doubleValue).rounded()
        guard steps.isFinite, abs(steps) < 1e12 else { return .zero }
        return unit * Int(steps)
    }

    static func isMultiple(_ x: Fraction, of u: Fraction) -> Bool { (x / u).denominator == 1 }

    static func floorDiv(_ q: Fraction) -> Int {
        let n = q.numerator, d = q.denominator
        return n >= 0 ? n / d : -((-n + d - 1) / d)
    }

    static func ceilToMultiple(_ x: Fraction, of u: Fraction) -> Fraction {
        let k = floorDiv(x / u)
        return isMultiple(x, of: u) ? x : u * (k + 1)
    }
}
