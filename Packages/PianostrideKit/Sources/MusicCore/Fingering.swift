import Foundation

/// Suggests fingering (1 = thumb ... 5 = little finger) for a voice.
///
/// Algorithm: shortest path (Viterbi) over all possible finger assignments for each strike. Each assignment
/// determines a five-finger position (the key under the thumb or little finger of the left hand, counted in
/// root notes). Costs arise from position changes, uncomfortable tension, the same fingers on different keys,
/// and the thumb on black keys. Because the entire section is optimized at once, the algorithm automatically
/// selects the position that fits as many subsequent notes as possible and moves inevitable position changes
/// to where they disturb the least—at pauses and jumps.
///
/// Rejected alternatives:
/// - Greedy note by note (next finger = interval): regularly runs "against the wall" (little finger, but the
///   melody continues to rise) in melodies spanning five or more notes.
/// - Complete ergonomics models (Parncutt with all rules): overly simplified and difficult to justify for
///   beginner literature. Only the tension table (comfortable/possible per finger pair) was adopted as the
///   feasibility limit.
///
/// Fixed rules before the optimization: existing fingerings are never overwritten and are a constraint for
/// their neighbors; recognized scale runs (from one octave) get the standard fingering from
/// `Scale.standardFingering`; triads prefer the shapes used in teaching (right 1-3-5 or 1-2-5, left 5-3-1 or
/// 5-2-1).
public enum FingeringSuggester {

    /// Fingerings for one voice of a staff.
    ///
    /// - Returns: event ID → finger per notehead of the chosen hand, sorted from low to high (same pitch
    ///   twice = same finger). Existing fingerings (1–5) appear unchanged. Rests, events without notes of
    ///   this hand and chords with more than five different notes are missing. Invalid staff/voice → empty.
    ///   Noteheads that explicitly belong to the other hand through `NoteHead.hand` do not count.
    public static func suggest(for score: Score, staff: Int, voice: Int = 0, hand: Hand) -> [Int: [Int]] {
        guard score.staves.indices.contains(staff), score.staves[staff].voices.indices.contains(voice) else { return [:] }
        var slots = collectSlots(score.staves[staff].voices[voice].events, hand: hand)
        guard !slots.isEmpty else { return [:] }
        applyScaleFingerings(&slots, hand: hand)
        let chosen = solve(slots, hand: hand)
        var out: [Int: [Int]] = [:]
        for (slot, fingers) in zip(slots, chosen) {
            out[slot.eventID] = slot.headMap.map { head in head.existing ?? fingers[head.distinct] }
        }
        return out
    }

    /// Write the suggestions in the score - only in noteheads without fingering.
    /// - Parameter hand: The standard is the system's hand.
    public static func applied(to score: Score, staff: Int, voice: Int = 0, hand: Hand? = nil) -> Score {
        guard score.staves.indices.contains(staff), score.staves[staff].voices.indices.contains(voice) else { return score }
        let h = hand ?? score.staves[staff].hand
        let suggestion = suggest(for: score, staff: staff, voice: voice, hand: h)
        var out = score
        for ei in out.staves[staff].voices[voice].events.indices {
            let ev = out.staves[staff].voices[voice].events[ei]
            guard let fingers = suggestion[ev.id] else { continue }
            let order = sortedHeadIndices(ev, hand: h)
            guard order.count == fingers.count else { continue }
            for (k, ni) in order.enumerated() where ev.notes[ni].finger == nil {
                out.staves[staff].voices[voice].events[ei].notes[ni].finger = fingers[k]
            }
        }
        return out
    }

    /// Fingerings for all staves and voices (each with the hand of the staff).
    public static func appliedToAllStaves(_ score: Score) -> Score {
        var out = score
        for si in score.staves.indices {
            for vi in score.staves[si].voices.indices {
                out = applied(to: out, staff: si, voice: vi)
            }
        }
        return out
    }

    // MARK: - Collect strikes

    /// One strike (single note or chord) of the hand.
    struct Slot {
        struct HeadRef {
            /// Index in `distinct` pitch ranges.
            var distinct: Int
            /// Existing valid fingering of this head.
            var existing: Int?
        }

        var eventID: Int
        /// Various pitches, ascending.
        var pitches: [SpelledPitch]
        /// Given finger per pitch (existing or from the scale table).
        var fixed: [Int?]
        /// The pitch is the continuation of a tie (not struck again).
        var tied: [Bool]
        /// Rest, gap or skipped chord before it: the hand can move freely.
        var afterBreak: Bool
        /// Note heads of the hand (low → high) with reference to their pitch.
        var headMap: [HeadRef]

        var midis: [Int] { pitches.map(\.midi) }
        var isSingle: Bool { pitches.count == 1 }
    }

    static func belongs(_ head: NoteHead, to hand: Hand) -> Bool { head.hand == nil || head.hand == hand }

    /// Indices of the noteheads of the hand, sorted from low to high (stable).
    static func sortedHeadIndices(_ ev: VoiceEvent, hand: Hand) -> [Int] {
        ev.notes.indices.filter { belongs(ev.notes[$0], to: hand) }.sorted { a, b in
            let pa = ev.notes[a].pitch, pb = ev.notes[b].pitch
            if pa.midi != pb.midi { return pa.midi < pb.midi }
            if pa.diatonicIndex != pb.diatonicIndex { return pa.diatonicIndex < pb.diatonicIndex }
            return a < b
        }
    }

    static func collectSlots(_ events: [VoiceEvent], hand: Hand) -> [Slot] {
        var slots: [Slot] = []
        var pendingBreak = false
        var previousEnd: Fraction?
        for ev in ScoreSanity.sorted(events) {
            let order = sortedHeadIndices(ev, hand: hand)
            let duration = ScoreSanity.duration(of: ev.value)
            defer { previousEnd = duration.map { ev.offset + $0 } }
            guard !order.isEmpty else { pendingBreak = true; continue }
            if let pe = previousEnd, ev.offset > pe { pendingBreak = true }

            var pitches: [SpelledPitch] = []
            var fixed: [Int?] = []
            var tied: [Bool] = []
            var map: [Slot.HeadRef] = []
            for ni in order {
                let head = ev.notes[ni]
                let existing = head.finger.flatMap { (1...5).contains($0) ? $0 : nil }
                if let last = pitches.last, last.midi == head.pitch.midi {
                    let d = pitches.count - 1
                    if fixed[d] == nil { fixed[d] = existing }
                    tied[d] = tied[d] || head.tieStop
                    map.append(Slot.HeadRef(distinct: d, existing: existing))
                } else {
                    pitches.append(head.pitch)
                    fixed.append(existing)
                    tied.append(head.tieStop)
                    map.append(Slot.HeadRef(distinct: pitches.count - 1, existing: existing))
                }
            }
            // More than five different tones are not reachable with one hand.
            guard pitches.count <= 5 else { pendingBreak = true; continue }
            slots.append(Slot(eventID: ev.id, pitches: pitches, fixed: fixed, tied: tied,
                              afterBreak: pendingBreak, headMap: map))
            pendingBreak = false
        }
        return slots
    }

    // MARK: - Scale runs

    /// Sets the standard fingering as a constraint for recognized scale runs (at least one octave, single
    /// notes, legato, constant direction) – unless an existing fingering in the run contradicts it; then the
    /// run is left to the optimization.
    static func applyScaleFingerings(_ slots: inout [Slot], hand: Hand) {
        let n = slots.count
        guard n >= 8 else { return }
        func single(_ i: Int) -> Bool { slots[i].isSingle && !slots[i].tied[0] }

        // Monotone sequences (1–3 half tones, including the excessive second in harmonic minor).
        var runs: [(range: ClosedRange<Int>, direction: Int)] = []
        var start = 0
        var direction = 0
        for j in 1..<n {
            var step = 0
            if single(j - 1), single(j), !slots[j].afterBreak {
                let d = slots[j].midis[0] - slots[j - 1].midis[0]
                if (1...3).contains(abs(d)) { step = d.signum() }
            }
            if step != 0 && (direction == 0 || step == direction) {
                direction = step
                continue
            }
            if direction != 0 { runs.append((start...(j - 1), direction)) }
            // Change of direction: The turning tone belongs to both runs.
            if step != 0 { start = j - 1; direction = step } else { start = j; direction = 0 }
        }
        if direction != 0 { runs.append((start...(n - 1), direction)) }

        let types: [ScaleType] = [.major, .naturalMinor, .harmonicMinor]
        for run in runs where run.range.count >= 8 {
            var s = run.range.lowerBound
            scan: while s + 7 <= run.range.upperBound {
                let maxK = (run.range.upperBound - s) / 7
                for k in stride(from: maxK, through: 1, by: -1) {
                    let actual = (s...(s + 7 * k)).map { slots[$0].midis[0] }
                    let first = slots[s].pitches[0]
                    let tonic = run.direction > 0 ? first : SpelledPitch(first.step, first.alter, octave: first.octave - k)
                    for type in types {
                        let scale = Scale(tonic: tonic, type: type)
                        let dir: Scale.Direction = run.direction > 0 ? .ascending : .descending
                        guard scale.notes(octaves: k, direction: dir).map(\.midi) == actual,
                              let fingers = scale.standardFingering(hand: hand, octaves: k, direction: dir),
                              fingers.count == actual.count else { continue }
                        let conflict = fingers.enumerated().contains { i, f in
                            slots[s + i].fixed[0].map { $0 != f } ?? false
                        }
                        guard !conflict else { continue }
                        for (i, f) in fingers.enumerated() { slots[s + i].fixed[0] = f }
                        s += 7 * k
                        continue scan
                    }
                }
                s += 1
            }
        }
    }

    // MARK: - Optimization

    /// Comfortable and possible tensions per finger pair (right hand, semitones from the lower to the higher
    /// finger; negative = down/up). Values according to Parncutt et al. (1997).
    struct SpanLimits {
        var minPractical: Int, minComfortable: Int, maxComfortable: Int, maxPractical: Int
    }

    static let spanTable: [Int: SpanLimits] = [
        12: SpanLimits(minPractical: -5, minComfortable: -3, maxComfortable: 8, maxPractical: 10),
        13: SpanLimits(minPractical: -4, minComfortable: -2, maxComfortable: 10, maxPractical: 12),
        14: SpanLimits(minPractical: -3, minComfortable: -1, maxComfortable: 12, maxPractical: 14),
        15: SpanLimits(minPractical: -1, minComfortable: 1, maxComfortable: 13, maxPractical: 15),
        23: SpanLimits(minPractical: 1, minComfortable: 1, maxComfortable: 3, maxPractical: 5),
        24: SpanLimits(minPractical: 1, minComfortable: 1, maxComfortable: 5, maxPractical: 7),
        25: SpanLimits(minPractical: 2, minComfortable: 2, maxComfortable: 8, maxPractical: 10),
        34: SpanLimits(minPractical: 1, minComfortable: 1, maxComfortable: 2, maxPractical: 4),
        35: SpanLimits(minPractical: 1, minComfortable: 1, maxComfortable: 5, maxPractical: 7),
        45: SpanLimits(minPractical: 1, minComfortable: 1, maxComfortable: 3, maxPractical: 5),
    ]

    /// Cost of a span between two different fingers; `nil` = not reachable. The left hand is a mirror image
    /// (thumb on the right), hence the opposite sign.
    static func spanCost(_ a: (finger: Int, midi: Int), _ b: (finger: Int, midi: Int), hand: Hand) -> Double? {
        let (lo, hi) = a.finger < b.finger ? (a, b) : (b, a)
        guard let limits = spanTable[lo.finger * 10 + hi.finger] else { return nil }
        var d = hi.midi - lo.midi
        if hand == .left { d = -d }
        guard d >= limits.minPractical, d <= limits.maxPractical else { return nil }
        let beyond = d < limits.minComfortable ? limits.minComfortable - d
            : (d > limits.maxComfortable ? d - limits.maxComfortable : 0)
        return Double(beyond) * 1.5
    }

    /// All finger assignments for `count` notes (low → high): right-ascending, left-descending finger
    /// numbers, as specified. If the specifications contradict each other (e.g., finger 3 under finger 1 in
    /// the chord), they apply only to the output.
    static func candidates(for slot: Slot, hand: Hand) -> [[Int]] {
        var combos: [[Int]] = []
        func build(_ from: Int, _ current: [Int]) {
            if current.count == slot.pitches.count { combos.append(current); return }
            guard from <= 5 else { return }
            for f in from...5 { build(f + 1, current + [f]) }
        }
        build(1, [])
        let ordered = hand == .right ? combos : combos.map { Array($0.reversed()) }
        let fitting = ordered.filter { c in zip(c, slot.fixed).allSatisfy { f, fix in fix.map { $0 == f } ?? true } }
        return fitting.isEmpty ? ordered : fitting
    }

    /// Five-finger position of an assignment: letter-name position of the thumb (right) or the little finger
    /// (left), averaged over the notes of a chord.
    static func position(_ slot: Slot, _ fingers: [Int], hand: Hand) -> Int {
        let values = zip(slot.pitches, fingers).map { p, f in
            Double(p.diatonicIndex - (hand == .right ? f - 1 : 5 - f))
        }
        return Int((values.reduce(0, +) / Double(max(values.count, 1))).rounded())
    }

    /// Preferred teaching shape for a triad in close position (low → high), otherwise `nil`. The fourth of an
    /// inversion lies between 2 and 5 (1st inversion) or 1 and 3 in the right hand, and between 3 and 1 (1st
    /// inversion) or 5 and 2 (2nd inversion) in the left.
    static func preferredTriad(_ midis: [Int], hand: Hand) -> [Int]? {
        guard midis.count == 3 else { return nil }
        let g1 = midis[1] - midis[0], g2 = midis[2] - midis[1]
        guard g1 + g2 <= 12, g1 >= 2, g2 >= 2 else { return nil }
        if hand == .right { return g2 >= 5 && g1 <= 4 ? [1, 2, 5] : [1, 3, 5] }
        return g1 >= 5 && g2 <= 4 ? [5, 2, 1] : [5, 3, 1]
    }

    static func staticCost(_ slot: Slot, _ fingers: [Int], hand: Hand) -> Double {
        var cost = 0.0
        let midis = slot.midis
        for (m, f) in zip(midis, fingers) {
            if f == 1 && KeyboardRange.isBlackKey(m) { cost += 3 }
            // A slight preference for the base (right thumb at the bottom, left little finger at the bottom);
            // only determines equal lengths, e.g., for short motifs.
            cost += 0.05 * Double(hand == .right ? f - 1 : 5 - f)
        }
        guard midis.count >= 2 else { return cost }
        for i in 1..<midis.count {
            cost += spanCost((fingers[i - 1], midis[i - 1]), (fingers[i], midis[i]), hand: hand) ?? 50
        }
        if let preferred = preferredTriad(midis, hand: hand), preferred != fingers { cost += 3 }
        if midis.count == 2, midis[1] - midis[0] >= 10, Set(fingers) != [1, 5] { cost += 1 }
        return cost
    }

    static func transitionCost(_ p: Slot, _ pf: [Int], _ c: Slot, _ cf: [Int], hand: Hand) -> Double {
        var cost = 0.0
        // Tie: the held key keeps its finger.
        for (i, isTied) in c.tied.enumerated() where isTied {
            if let j = p.midis.firstIndex(of: c.midis[i]), pf[j] != cf[i] { cost += 100 }
        }
        let meanP = Double(p.midis.reduce(0, +)) / Double(p.midis.count)
        let meanC = Double(c.midis.reduce(0, +)) / Double(c.midis.count)
        let isLeap = abs(meanC - meanP) >= 5
        let jump = c.afterBreak ? 0.5 : (isLeap ? 1.5 : 4)

        if p.isSingle && c.isSingle {
            let a = (finger: pf[0], midi: p.midis[0]), b = (finger: cf[0], midi: c.midis[0])
            if a.midi == b.midi {
                if a.finger != b.finger { cost += 1 }
            } else if a.finger == b.finger {
                cost += jump
            } else if let s = spanCost(a, b, hand: hand) {
                cost += c.afterBreak ? s * 0.2 : s
            } else {
                cost += jump
            }
        }

        let shift = abs(position(c, cf, hand: hand) - position(p, pf, hand: hand))
        if shift > 0 {
            if c.afterBreak {
                cost += 0.3 + 0.05 * Double(shift)
            } else if isLeap {
                cost += 1.0 + 0.1 * Double(shift)
            } else {
                cost += 2.0 + 0.5 * Double(shift - 1)
            }
        }
        return cost
    }

    /// Viterbi over all strikes; delivers the fingers in different pitches.
    static func solve(_ slots: [Slot], hand: Hand) -> [[Int]] {
        let options = slots.map { candidates(for: $0, hand: hand) }
        var cost: [[Double]] = []
        var back: [[Int]] = []
        for (i, slot) in slots.enumerated() {
            var row: [Double] = []
            var from: [Int] = []
            for cand in options[i] {
                let own = staticCost(slot, cand, hand: hand)
                guard i > 0 else { row.append(own); from.append(-1); continue }
                var best = Double.infinity
                var bestIndex = 0
                for (pi, prev) in options[i - 1].enumerated() {
                    let v = cost[i - 1][pi] + transitionCost(slots[i - 1], prev, slot, cand, hand: hand)
                    if v < best - 1e-9 { best = v; bestIndex = pi }
                }
                row.append(best + own)
                from.append(bestIndex)
            }
            cost.append(row)
            back.append(from)
        }
        guard let lastRow = cost.last, var k = lastRow.indices.min(by: { lastRow[$0] < lastRow[$1] }) else { return [] }
        var result = [[Int]](repeating: [], count: slots.count)
        for i in stride(from: slots.count - 1, through: 0, by: -1) {
            result[i] = options[i][k]
            if i > 0 { k = back[i][k] }
        }
        return result
    }
}
