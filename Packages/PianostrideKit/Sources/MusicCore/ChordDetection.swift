import Foundation

/// Time grid for chord recognition in a score.
public enum ChordGranularity: String, Codable, Sendable, CaseIterable {
    /// One chord per measure.
    case measure
    /// One chord per half beat (only with an even number of beats, e.g., 4/4 or 6/8; otherwise per measure).
    case halfMeasure
    /// One chord per beat (`TimeSignature.pulse`).
    case beat
}

/// Recognizes chords from tone classes.
///
/// Procedure: Template comparison with evaluation instead of looking up an exact amount. A pure table search
/// ("{0,4,7} = major") was discarded because it fails with incomplete chords (only root note + third, seventh
/// chords without fifth) and with passing tones in the melody. The evaluation rewards correct chord tones,
/// penalizes missing tones by importance (third > seventh > fifth), and foreign tones, and resolves ties
/// based on the bass note and the frequency of the chord type. The root note must sound—rootless voicings are
/// atypical for beginner literature and would create many misinterpretations.
public enum ChordDetector {
    /// Recognizes a chord from tone classes (0 = C ... 11 = H).
    /// - Parameters:
    ///   - bass: Bass note as a pitch class or MIDI number (taken modulo 12); determines inversion. If it is
    ///     outside the chord, a slash chord is formed ("C/D").
    ///   - key: Key for the spelling of the root note (Ais or B?).
    /// - Returns: `nil` when there are fewer than two tonalities or when no chord fits plausibly.
    public static func detect(pitchClasses: Set<Int>, bass: Int?, key: KeySignature = .cMajor) -> Chord? {
        var weights = [Double](repeating: 0, count: 12)
        for pc in pitchClasses { weights[mod12(pc)] = 1 }
        return detect(weights: weights, bass: bass, key: key, allowSlash: true)
    }

    /// Recognizes a chord from weighted tone classes (e.g., note duration per tone class).
    public static func detect(weights: [Double], bass: Int?, key: KeySignature = .cMajor,
                              allowSlash: Bool = false) -> Chord? {
        guard weights.count == 12 else { return nil }
        let bassPC = bass.map(mod12)
        guard let best = bestCandidate(weights: weights, bass: bassPC) else { return nil }
        let (step, alter) = spellRoot(pc: best.root, quality: best.quality, key: key)
        var chord = Chord(root: step, alter: alter, quality: best.quality)
        if let b = bassPC {
            let tones = best.quality.intervals.map { mod12(best.root + $0) }
            if let idx = tones.firstIndex(of: b) {
                chord.inversion = idx
            } else if allowSlash {
                let spelled = spellBass(pc: b, key: key)
                chord.bass = (spelled.0, spelled.1)
            }
        }
        return chord
    }

    /// Chords of a score in the selected grid.
    ///
    /// Weight is determined by the duration each note sounds in the window (including overplayed and ringing
    /// notes), and the lowest note counts as bass in addition. Windows without a recognizable chord (pauses,
    /// single notes) are not included in the output.
    public static func detectChords(in score: Score, granularity: ChordGranularity = .measure)
        -> [(offset: Fraction, chord: Chord)] {
        detectChords(in: score, granularity: granularity, staffWeight: { _ in 1 })
            .compactMap { w in w.chord.map { (w.start, $0) } }
    }

    // MARK: - Internally (also used by the arrangement)

    struct Window {
        var start: Fraction
        var end: Fraction
        var measureIndex: Int
        var chord: Chord?
    }

    /// Chord window with recognition result (also empty windows, so that arrangements can pause).
    static func detectChords(in score: Score, granularity: ChordGranularity,
                             staffWeight: (Int) -> Double) -> [Window] {
        struct Sounding { var start: Fraction; var end: Fraction; var midi: Int; var weight: Double }
        var notes: [Sounding] = []
        for (si, staff) in score.staves.enumerated() {
            let w = staffWeight(si)
            for voice in staff.voices {
                for ev in voice.events where !ev.isRest {
                    guard let d = ScoreSanity.duration(of: ev.value) else { continue }
                    for head in ev.notes {
                        notes.append(Sounding(start: ev.offset, end: ev.offset + d, midi: head.pitch.midi, weight: w))
                    }
                }
            }
        }
        notes.sort { $0.start < $1.start }

        var out: [Window] = []
        for (mi, m) in score.measures.enumerated() {
            for (s, e) in windows(for: m, granularity: granularity) {
                var weights = [Double](repeating: 0, count: 12)
                var lowest: Int?
                for n in notes {
                    if n.start >= e { break }
                    guard n.end > s else { continue }
                    let overlap = (min(n.end, e) - max(n.start, s)).doubleValue
                    guard overlap > 0 else { continue }
                    weights[mod12(n.midi)] += overlap * n.weight
                    lowest = min(lowest ?? n.midi, n.midi)
                }
                // The bass carries the harmony: praise for its tonal class.
                if let l = lowest { weights[mod12(l)] += (e - s).doubleValue * 0.5 }
                let chord = lowest == nil ? nil : detect(weights: weights, bass: lowest, key: m.key, allowSlash: false)
                out.append(Window(start: s, end: e, measureIndex: mi, chord: chord))
            }
        }
        return out
    }

    /// Window sections of a measure. Invalid measures (broken time signature) do not produce windows.
    static func windows(for m: MeasureInfo, granularity: ChordGranularity) -> [(Fraction, Fraction)] {
        guard let dur = ScoreSanity.duration(of: m) else { return [] }
        let end = m.offset + dur
        let validTime = ScoreSanity.isValid(m.time)
        switch granularity {
        case .measure:
            return [(m.offset, end)]
        case .halfMeasure:
            // Pickup or uneven beats (3/4): Halves would be musically meaningless.
            guard validTime, m.actualDuration == nil || m.actualDuration == m.time.measureDuration,
                  m.time.pulsesPerMeasure >= 2, m.time.pulsesPerMeasure % 2 == 0 else { return [(m.offset, end)] }
            let mid = m.offset + dur / 2
            return [(m.offset, mid), (mid, end)]
        case .beat:
            guard validTime else { return [(m.offset, end)] }
            let pulse = m.time.pulse
            var out: [(Fraction, Fraction)] = []
            var t = m.offset
            while t < end {
                let next = min(t + pulse, end)
                out.append((t, next))
                t = next
            }
            return out
        }
    }

    struct Candidate {
        var root: Int
        var quality: ChordQuality
        var score: Double
    }

    /// Small preference for frequent chord types; only determines intervals (e.g., {C, E}: C major instead of
    /// C augmented with a missing fifth).
    static let prior: [ChordQuality: Double] = [
        .major: 0.30, .minor: 0.28, .dominant7: 0.20, .minor7: 0.18, .power: 0.15,
        .major7: 0.12, .sus4: 0.10, .sus2: 0.08, .diminished: 0.06, .augmented: 0.04,
    ]

    static let qualityOrder: [ChordQuality] = [
        .major, .minor, .dominant7, .minor7, .power, .major7, .sus4, .sus2, .diminished, .augmented,
    ]

    static func bestCandidate(weights raw: [Double], bass: Int?) -> Candidate? {
        let present = (0..<12).filter { raw[$0] > 1e-9 }
        guard present.count >= 2 else { return nil }
        // Normalize to "sum = number of pitch classes": unweighted input then has weight 1 per note.
        let total = present.reduce(0) { $0 + raw[$1] }
        let w = raw.map { $0 * Double(present.count) / total }
        let presentSet = Set(present)

        // Order of the root notes: bass first, so that it wins the cadences (C+, E+, D+).
        var roots = present
        if let b = bass, let i = roots.firstIndex(of: b) { roots.remove(at: i); roots.insert(b, at: 0) }

        var best: Candidate?
        for root in roots {
            for q in qualityOrder {
                let tones = q.intervals.map { mod12(root + $0) }
                var matched = 0.0, matchedCount = 0, penalty = 0.0
                for (i, t) in tones.enumerated() {
                    if presentSet.contains(t) {
                        matched += w[t]; matchedCount += 1
                    } else {
                        // Role of the missing tone: Index 1 = third (or sus-tone/fifth in power chord), 2 =
                        // fifth, 3 = seventh.
                        penalty += i == 1 ? 3.0 : (i == 2 ? 1.0 : 2.0)
                    }
                }
                guard matchedCount >= 2 else { continue }
                let toneSet = Set(tones)
                let extra = present.filter { !toneSet.contains($0) }.reduce(0) { $0 + w[$1] }
                // Out-of-key tones may weigh no more than half as much as the chord tones. A looser limit
                // ("no more foreign than appropriate") has proved to be too generous: an entire scale would
                // then produce "Cmaj7," a cluster C–Cis–D–Dis "Csus2." Passing tones of the melody remain
                // below this threshold because they sound shorter than the accompaniment.
                guard extra * 2 <= matched + 1e-9 else { continue }
                var score = 3 * matched - penalty - 1.5 * extra + (prior[q] ?? 0)
                if bass == root { score += 0.8 }
                if score > (best?.score ?? -Double.infinity) + 1e-9 {
                    best = Candidate(root: root, quality: q, score: score)
                }
            }
        }
        return best
    }

    /// Spelling of the root: first by the scale, in minor also the raised 6th/7th degree, otherwise by the
    /// direction of the key signature.
    static func spellRoot(pc: Int, quality: ChordQuality, key: KeySignature) -> (Step, Int) {
        for step in Step.allCases {
            let alter = key.alter(for: step)
            if mod12(step.semitone + alter) == pc { return (step, alter) }
        }
        if key.mode == .minor {
            let t = key.tonic
            let tonicPC = mod12(t.step.semitone + t.alter)
            if pc == mod12(tonicPC + 11) {
                // Leading tone (in minor): the letter below the tonic.
                let s = Step(rawValue: (t.step.rawValue + 6) % 7) ?? .c
                return (s, alter(of: pc, on: s))
            }
            if pc == mod12(tonicPC + 9) {
                // Raised 6th degree (F♯ in A minor, melodic).
                let s = Step(rawValue: (t.step.rawValue + 5) % 7) ?? .c
                return (s, alter(of: pc, on: s))
            }
        }
        return defaultSpelling(pc: pc, fifths: key.fifths)
    }

    static func spellBass(pc: Int, key: KeySignature) -> (Step, Int) {
        for step in Step.allCases {
            let alter = key.alter(for: step)
            if mod12(step.semitone + alter) == pc { return (step, alter) }
        }
        return defaultSpelling(pc: pc, fifths: key.fifths)
    }

    /// Without key reference: in C major the most common chord root notes (D, E, B as minor variant
    /// borrowings, C/F as intermediate dominant leading tones).
    static func defaultSpelling(pc: Int, fifths: Int) -> (Step, Int) {
        let sharp: [(Step, Int)] = [(.c, 0), (.c, 1), (.d, 0), (.d, 1), (.e, 0), (.f, 0),
                                    (.f, 1), (.g, 0), (.g, 1), (.a, 0), (.a, 1), (.b, 0)]
        let flat: [(Step, Int)] = [(.c, 0), (.d, -1), (.d, 0), (.e, -1), (.e, 0), (.f, 0),
                                   (.g, -1), (.g, 0), (.a, -1), (.a, 0), (.b, -1), (.b, 0)]
        let neutral: [(Step, Int)] = [(.c, 0), (.c, 1), (.d, 0), (.e, -1), (.e, 0), (.f, 0),
                                      (.f, 1), (.g, 0), (.a, -1), (.a, 0), (.b, -1), (.b, 0)]
        let table = fifths > 0 ? sharp : (fifths < 0 ? flat : neutral)
        return table[mod12(pc)]
    }

    /// Accidental with which the letter name `step` gives the pitch class `pc` (−6…+5).
    static func alter(of pc: Int, on step: Step) -> Int {
        let d = mod12(pc - step.semitone)
        return d > 6 ? d - 12 : d
    }

    static func mod12(_ x: Int) -> Int { ((x % 12) + 12) % 12 }
}
