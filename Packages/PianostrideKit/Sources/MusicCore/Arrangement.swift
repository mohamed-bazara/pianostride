import Foundation

/// Simplification levels for beginner arrangements, from "almost nothing" to "almost everything".
public enum SimplificationLevel: String, Codable, Sendable, CaseIterable {
    /// Only the highest voice of the right hand, as single notes.
    case melodyOnly
    /// The right hand completely, without the left hand.
    case rightHandOnly
    /// Melody plus a root note to the left of each chord or half-measure.
    case melodyAndBass
    /// Right hand unchanged, left block chords in a tight position (C3–C4).
    case chordsInsteadOfAccompaniment
    /// Reduce chords of the right hand to the upper voice, summarize repetitions.
    case fewerNotes

    /// Advertisement name by glossary - the only source for players and library.
    public var displayName: String {
        switch self {
        case .melodyOnly: return "Melody Only"
        case .rightHandOnly: return "Right Hand Only"
        case .melodyAndBass: return "Melody and Roots"
        case .chordsInsteadOfAccompaniment: return "Chords Instead of Accompaniment"
        case .fewerNotes: return "Fewer Notes"
        }
    }
}

/// Error from `ScoreTransform` with unusable arguments.
public enum ScoreTransformError: LocalizedError, Equatable, Sendable {
    case staffNotFound(index: Int, staffCount: Int)
    /// Area as 0-based indices in `Score.measures`.
    case invalidMeasureRange(ClosedRange<Int>, measureCount: Int)
    case invalidMeasure(number: Int)
    case invalidTempoFactor(Double)

    public var errorDescription: String? {
        switch self {
        case let .staffNotFound(index, count):
            let has = count == 1 ? "one staff" : "\(count) staves"
            return "There is no staff \(index + 1) – the score has \(has)."
        case let .invalidMeasureRange(range, count):
            if count == 0 { return "The score contains no measures, nothing can be cut out." }
            return "Measures \(range.lowerBound + 1)–\(range.upperBound + 1) are outside the score (\(count) measures)."
        case let .invalidMeasure(number):
            return "Measure \(number) has an invalid length or time signature."
        case let .invalidTempoFactor(f):
            return "Invalid tempo factor \(f) – allowed are values greater than 0."
        }
    }
}

/// Transformations of a score: Transposing, octave shifting, adapting to the keyboard, simplifying, changing
/// tempo, excerpts, separating hands.
///
/// All functions are clean (new score instead of mutation), so the editor and learning path can retain the
/// original and derive variants anew at any time. Event IDs are preserved where an event derives from an
/// original—so progress, markings, and fingerings continue to match; new events receive IDs starting from
/// `Score.nextEventID`. Broken note values/time signatures are skipped instead of crashing (see
/// `ScoreSanity`); what they mean is reported by `ScoreValidator`.
public enum ScoreTransform {

    // MARK: - Transpose

    /// Transposed by half tones with spelling according to the new key.
    ///
    /// Why not `SpelledPitch.transposed(semitones:)`? That always picks either sharps or flats and writes
    /// "C♯" instead of "D♭" in D♭ major. Here every note moves by the same letter distance as the tonic of
    /// the key (C→D: one letter), so notes outside the scale move along logically too (F♯ in C major becomes
    /// G♯ in D major). Only if this would create an unnecessary double accidental is the note respelled for
    /// the new key. Key signatures are normalized to at most six accidentals (D♭ instead of C♯ major); for
    /// F♯/G♭ the direction of the original key decides. Chord symbols are transposed too; unreadable symbols
    /// stay unchanged. Fingerings stay – ask for new suggestions after large transpositions.
    public static func transposed(_ score: Score, semitones: Int) -> Score {
        guard semitones != 0 else { return score }
        var out = score
        var newKeys: [KeySignature] = []
        var shifts: [Int] = []
        for m in score.measures {
            let k = transposedKey(m.key, semitones: semitones)
            newKeys.append(k)
            shifts.append(letterShift(from: m.key, to: k, semitones: semitones))
        }
        for i in out.measures.indices { out.measures[i].key = newKeys[i] }
        let fallbackKey = transposedKey(.cMajor, semitones: semitones)
        let fallbackShift = letterShift(from: .cMajor, to: fallbackKey, semitones: semitones)

        mapEvents(&out) { ev in
            let mi = score.measureIndex(at: ev.offset)
            let key = mi.map { newKeys[$0] } ?? fallbackKey
            let letters = mi.map { shifts[$0] } ?? fallbackShift
            for h in ev.notes.indices {
                ev.notes[h].pitch = transpose(ev.notes[h].pitch, letters: letters, semitones: semitones, key: key)
            }
            if let sym = ev.chordSymbol {
                ev.chordSymbol = transposeSymbol(sym, letters: letters, semitones: semitones, key: key)
            }
        }
        return out
    }

    /// New notation after transposition, normalized to −6…+6 fifths.
    static func transposedKey(_ key: KeySignature, semitones: Int) -> KeySignature {
        guard ChordDetector.mod12(semitones) != 0 else { return key }
        var f = ChordDetector.mod12(key.fifths + 7 * semitones)
        if f > 6 { f -= 12 }
        if f == 6 && key.fifths <= 0 { f = -6 }
        return KeySignature(fifths: f, mode: key.mode)
    }

    /// Letter spacing (diatonic) between the old and new key signature in semitones.
    static func letterShift(from old: KeySignature, to new: KeySignature, semitones: Int) -> Int {
        let sm = ChordDetector.mod12(semitones)
        let octaves = (semitones - sm) / 12
        let a = old.tonic
        var b = new.tonic
        // Place the new root note in the octave that corresponds to the semitone interval 0...11.
        b.octave += Int((Double(sm - (b.midi - a.midi)) / 12).rounded())
        return b.diatonicIndex - a.diatonicIndex + 7 * octaves
    }

    static func transpose(_ p: SpelledPitch, letters: Int, semitones: Int, key: KeySignature) -> SpelledPitch {
        let idx = p.diatonicIndex + letters
        let step = Step(rawValue: mod7(idx)) ?? .c
        let octave = floorDiv(idx, 7)
        let target = p.midi + semitones
        let alter = target - SpelledPitch(step, 0, octave: octave).midi
        // Keep double signs only if the original already had one (e.g., Fisis in C minor).
        if abs(alter) <= 1 || (abs(alter) == 2 && abs(p.alter) >= 2) {
            return SpelledPitch(step, alter, octave: octave)
        }
        return spell(midi: target, in: key)
    }

    /// Transposes a single chord symbol, e.g., for editors that hold symbols separately from the notes. The
    /// spelling follows the letter spacing between `old` and `new` – as in `transposed(_:semitones:)`, so
    /// that the symbol and notes match together (C → D♭ results in “Db”, not “C#”). Unreadable symbols remain
    /// unchanged.
    public static func transposedChordSymbol(_ symbol: String, from old: KeySignature, to new: KeySignature,
                                             semitones: Int) -> String {
        guard semitones != 0 else { return symbol }
        let letters = letterShift(from: old, to: new, semitones: semitones)
        return transposeSymbol(symbol, letters: letters, semitones: semitones, key: new)
    }

    static func transposeSymbol(_ symbol: String, letters: Int, semitones: Int, key: KeySignature) -> String {
        guard var chord = Chord(symbol: symbol) else { return symbol }
        func move(_ step: Step, _ alter: Int) -> SpelledPitch {
            var p = transpose(SpelledPitch(step, alter, octave: 4), letters: letters, semitones: semitones, key: key)
            // Chord symbols know only one accidental ("F##" would not be readable).
            if abs(p.alter) > 1 { p = spell(midi: p.midi, in: key) }
            return p
        }
        let root = move(chord.rootStep, chord.rootAlter)
        chord.rootStep = root.step
        chord.rootAlter = root.alter
        if let b = chord.bass {
            let bp = move(b.step, b.alter)
            chord.bass = (bp.step, bp.alter)
        }
        return chord.symbol
    }

    /// Spelling of a MIDI number: leading tone, otherwise according to the sign direction of the key
    /// signature.
    static func spell(midi: Int, in key: KeySignature) -> SpelledPitch {
        let pc = ChordDetector.mod12(midi)
        for step in Step.allCases {
            let a = key.alter(for: step)
            if ChordDetector.mod12(step.semitone + a) == pc { return pitch(step, a, midi: midi) }
        }
        let (s, a) = ChordDetector.defaultSpelling(pc: pc, fifths: key.fifths)
        return pitch(s, a, midi: midi)
    }

    /// Notated pitch with a given letter name/accidental whose octave matches the MIDI number.
    static func pitch(_ step: Step, _ alter: Int, midi: Int) -> SpelledPitch {
        SpelledPitch(step, alter, octave: floorDiv(midi - step.semitone - alter, 12) - 1)
    }

    // MARK: - Octave shift

    /// Shifts all the notes of a system by whole octaves (the notation remains the same).
    public static func octaveShifted(_ score: Score, staff: Int, octaves: Int) throws -> Score {
        guard score.staves.indices.contains(staff) else {
            throw ScoreTransformError.staffNotFound(index: staff, staffCount: score.staves.count)
        }
        guard octaves != 0 else { return score }
        var out = score
        shiftStaff(&out, staff: staff, octaves: octaves)
        return out
    }

    static func shiftStaff(_ score: inout Score, staff si: Int, octaves: Int) {
        for vi in score.staves[si].voices.indices {
            for ei in score.staves[si].voices[vi].events.indices {
                for hi in score.staves[si].voices[vi].events[ei].notes.indices {
                    score.staves[si].voices[vi].events[ei].notes[hi].pitch.octave += octaves
                }
            }
        }
    }

    // MARK: - Fit to the keyboard

    /// Bring all the tones to the keyboard and explain each change in a German note.
    ///
    /// Intentional order: First, each system (= each hand) is shifted as a whole by the octave number that
    /// brings the most notes to the keys—so that melodic lines and fingerings remain intact. Only after that
    /// are the remaining stray notes individually "folded" by octave. Rejected: fold everything individually
    /// (breaks runs at the keyboard edge) and delete the stray notes (changes the piece unnoticed). Only what
    /// would be double in the chord after folding or wouldn't fit in any octave (keyboard range below an
    /// octave) is deleted—and that is then indicated in the notes.
    public static func fittedToKeyboard(_ score: Score, range: ClosedRange<Int> = KeyboardRange.range)
        -> (Score, [String]) {
        var out = score
        var hints: [String] = []
        let target = range == KeyboardRange.range
            ? "the 61 keys"
            : "the keyboard (\(MessageText.midiName(range.lowerBound))–\(MessageText.midiName(range.upperBound)))"

        // 1) Whole hands.
        for si in out.staves.indices {
            let midis = out.staves[si].voices.flatMap { $0.events.flatMap { $0.notes.map(\.pitch.midi) } }
            guard let lo = midis.min(), let hi = midis.max(), !(range.contains(lo) && range.contains(hi)) else { continue }
            var bestK = 0
            var bestCount = midis.filter { range.contains($0) }.count
            for step in 1...10 {
                for k in [step, -step] {
                    let count = midis.filter { range.contains($0 + 12 * k) }.count
                    if count > bestCount { bestK = k; bestCount = count }
                }
            }
            guard bestK != 0 else { continue }
            shiftStaff(&out, staff: si, octaves: bestK)
            let all = bestCount == midis.count ? "all notes" : "as many notes as possible"
            hints.append("\(MessageText.staff(si, out.staves[si])): moved \(MessageText.octaves(bestK)) \(bestK > 0 ? "up" : "down") so that \(all) fit \(target).")
        }

        // 2) Fold individual tabs.
        for si in out.staves.indices {
            var foldedCount = 0
            var foldedMeasures = Set<Int>()
            var removed: [String] = []
            for vi in out.staves[si].voices.indices {
                for ei in out.staves[si].voices[vi].events.indices {
                    let ev = out.staves[si].voices[vi].events[ei]
                    guard ev.notes.contains(where: { !range.contains($0.pitch.midi) }) else { continue }
                    let measureName = score.measureIndex(at: ev.offset).map { "Measure \(score.measures[$0].number)" } ?? "Before the first measure"
                    var used = Set(ev.notes.map(\.pitch.midi).filter { range.contains($0) })
                    var kept: [NoteHead] = []
                    for head in ev.notes {
                        guard !range.contains(head.pitch.midi) else { kept.append(head); continue }
                        var h = head
                        while h.pitch.midi < range.lowerBound { h.pitch.octave += 1 }
                        while h.pitch.midi > range.upperBound { h.pitch.octave -= 1 }
                        let original = MessageText.pitch(head.pitch)
                        if !range.contains(h.pitch.midi) {
                            removed.append("\(measureName): \(original) removed – doesn't fit \(target) in any octave.")
                            continue
                        }
                        if used.contains(h.pitch.midi) {
                            removed.append("\(measureName): \(original) removed because \(MessageText.pitch(h.pitch)) is already in the chord.")
                            continue
                        }
                        used.insert(h.pitch.midi)
                        kept.append(h)
                        foldedCount += 1
                        if let mi = score.measureIndex(at: ev.offset) { foldedMeasures.insert(score.measures[mi].number) }
                    }
                    out.staves[si].voices[vi].events[ei].notes = kept
                }
            }
            if foldedCount > 0 {
                let where_ = foldedMeasures.sorted().map(String.init).joined(separator: ", ")
                let what = foldedCount == 1 ? "1 note moved individually by an octave" : "\(foldedCount) notes moved individually by an octave"
                hints.append("\(MessageText.staff(si, out.staves[si])): \(what)\(where_.isEmpty ? "" : " (measure \(where_))") so that everything fits \(target).")
            }
            hints += removed.map { "\(MessageText.staff(si, out.staves[si])): \($0)" }
        }
        return (cleanedTies(out), hints)
    }

    // MARK: - Simplify

    /// Easier version of a piece for beginners. Measures, keys and tempo remain the same.
    ///
    /// Harmony for root notes and block chords: existing chord symbols take precedence (they are the
    /// arranger's intention); otherwise, `ChordDetector` recognizes the chords in each half-measure from all
    /// notes, with the left hand weighted more heavily. If a chord remains the same across both halves, it is
    /// set as a single note/finger placement per measure—fewer strikes are more important for beginners than
    /// a uniform grid.
    public static func simplified(_ score: Score, level: SimplificationLevel) -> Score {
        var ids = IDGenerator(next: score.nextEventID)
        var out = score
        switch level {
        case .rightHandOnly:
            return handsSeparated(score, hand: .right)
        case .melodyOnly:
            out.staves = [melodyStaff(score, ids: &ids)]
        case .melodyAndBass:
            out.staves = [melodyStaff(score, ids: &ids), bassStaff(score, ids: &ids)]
        case .chordsInsteadOfAccompaniment:
            let right = handsSeparated(score, hand: .right).staves.filter { $0.hand == .right }
            out.staves = (right.isEmpty ? [melodyStaff(score, ids: &ids)] : right) + [chordStaff(score, ids: &ids)]
        case .fewerNotes:
            var rh = melodyStaff(score, ids: &ids)
            rh.voices = rh.voices.map { Voice(events: mergedRepetitions($0.events, score: score)) }
            // Only take over the left hand if the original has one - otherwise `handsSeparated` would create
            // an empty replacement system and a unanimous piece would suddenly get a second system.
            let hasLeft = score.staves.contains { staff in
                staff.hand == .left || staff.voices.contains { $0.events.contains { $0.notes.contains { $0.hand == .left } } }
            }
            let left = hasLeft ? handsSeparated(score, hand: .left).staves.filter { $0.hand == .left } : []
            out.staves = [rh] + left.map { staff in
                var s = staff
                s.voices = staff.voices.map { Voice(events: mergedRepetitions($0.events, score: score)) }
                return s
            }
        }
        return finalized(out, ids: &ids)
    }

    /// Melody = highest voice of the right hand as single notes.
    ///
    /// The melody voice is the voice of the RH staff with the highest mean position of its top notes –
    /// usually voice 1, but imported files sometimes swap voices. Of a chord, the highest note stays; ties
    /// move along.
    static func melodyStaff(_ score: Score, ids: inout IDGenerator) -> Staff {
        var staff = Staff(clef: .treble, hand: .right)
        guard let si = score.staves.firstIndex(where: { $0.hand == .right }) ?? (score.staves.isEmpty ? nil : 0) else {
            staff.voices = [Voice(events: filledWithRests([], score: score, ids: &ids))]
            return staff
        }
        let source = score.staves[si]
        staff.clefs = source.clefs
        func own(_ ev: VoiceEvent) -> [NoteHead] { ev.notes.filter { ($0.hand ?? source.hand) == .right } }
        var best: (index: Int, mean: Double)?
        for (vi, v) in source.voices.enumerated() {
            let tops = v.events.compactMap { own($0).map(\.pitch.midi).max() }
            guard !tops.isEmpty else { continue }
            let mean = Double(tops.reduce(0, +)) / Double(tops.count)
            if best.map({ mean > $0.mean }) ?? true { best = (vi, mean) }
        }
        guard let mv = best?.index else {
            staff.voices = [Voice(events: filledWithRests([], score: score, ids: &ids))]
            return staff
        }
        let events = ScoreSanity.sorted(source.voices[mv].events).map { ev -> VoiceEvent in
            var e = ev
            e.invisible = false
            let top = own(ev).max { ($0.pitch.midi, $0.pitch.diatonicIndex) < ($1.pitch.midi, $1.pitch.diatonicIndex) }
            e.notes = top.map { [$0] } ?? []
            return e
        }
        staff.voices = [Voice(events: filledWithRests(events, score: score, ids: &ids))]
        return staff
    }

    /// Range of the root notes in `.melodyAndBass` (F2–E3): deep enough for a bass, high enough to stand in
    /// the bass clef without many ledger lines.
    static let bassRange = 41...52
    /// Area of block chords with `.chordsInsteadOfAccompaniment` (C3–C4).
    static let chordRange = 48...60

    static func bassStaff(_ score: Score, ids: inout IDGenerator) -> Staff {
        var staff = Staff(clef: .bass, hand: .left)
        let left = Set(score.staves.indices.filter { score.staves[$0].hand == .left })
        var events: [VoiceEvent] = []
        for w in harmonyWindows(score, leftStaves: left) {
            let pitch: SpelledPitch?
            if let c = w.chord {
                pitch = place(SpelledPitch(c.rootStep, c.rootAlter, octave: 3), in: bassRange)
            } else {
                pitch = lowestNote(score, staves: left, from: w.start, to: w.end).map { place($0, in: bassRange) }
            }
            if let p = pitch {
                events += noteEvents(from: w.start, duration: w.end - w.start, notes: [NoteHead(p)], ids: &ids)
            } else {
                events += restEvents(from: w.start, duration: w.end - w.start, ids: &ids)
            }
        }
        staff.voices = [Voice(events: filledWithRests(events, score: score, ids: &ids))]
        return staff
    }

    static func chordStaff(_ score: Score, ids: inout IDGenerator) -> Staff {
        var staff = Staff(clef: .bass, hand: .left)
        let left = Set(score.staves.indices.filter { score.staves[$0].hand == .left })
        var events: [VoiceEvent] = []
        var previous: [Int]?
        for w in harmonyWindows(score, leftStaves: left) {
            let duration = w.end - w.start
            if let c = w.chord {
                let voicing = closeVoicing(c, range: chordRange, previous: previous)
                previous = voicing.map(\.midi)
                var display = c
                display.inversion = 0
                display.bass = nil
                events += noteEvents(from: w.start, duration: duration, notes: voicing.map { NoteHead($0) },
                                     ids: &ids, chordSymbol: display.symbol)
            } else if let low = lowestNote(score, staves: left, from: w.start, to: w.end) {
                // No chord recognizable (e.g., single-note accompaniment): keep the root note.
                events += noteEvents(from: w.start, duration: duration,
                                     notes: [NoteHead(place(low, in: 48...59))], ids: &ids)
            } else {
                events += restEvents(from: w.start, duration: duration, ids: &ids)
            }
        }
        staff.voices = [Voice(events: filledWithRests(events, score: score, ids: &ids))]
        return staff
    }

    /// Chord window for each half of the beat; the same chords within a measure are combined.
    static func harmonyWindows(_ score: Score, leftStaves: Set<Int>) -> [ChordDetector.Window] {
        var windows = ChordDetector.detectChords(in: score, granularity: .halfMeasure,
                                                 staffWeight: { leftStaves.contains($0) ? 1.5 : 1 })
        // Existing chord symbols: one symbol in the window applies, otherwise the last one continues to
        // sound.
        var symbols: [(offset: Fraction, chord: Chord)] = []
        for staff in score.staves {
            for voice in staff.voices {
                for ev in voice.events {
                    if let s = ev.chordSymbol, let c = Chord(symbol: s) { symbols.append((ev.offset, c)) }
                }
            }
        }
        symbols.sort { $0.offset < $1.offset }
        if !symbols.isEmpty {
            for i in windows.indices {
                let w = windows[i]
                if let inside = symbols.first(where: { $0.offset >= w.start && $0.offset < w.end }) {
                    windows[i].chord = inside.chord
                } else if let before = symbols.last(where: { $0.offset < w.start }) {
                    windows[i].chord = before.chord
                }
            }
        }
        var merged: [ChordDetector.Window] = []
        for w in windows {
            if let last = merged.last, last.measureIndex == w.measureIndex, last.end == w.start,
               let a = last.chord, let b = w.chord, a == b {
                merged[merged.count - 1].end = w.end
            } else {
                merged.append(w)
            }
        }
        return merged
    }

    /// Close position within `range` with the smallest possible movement from the previous chord.
    ///
    /// Why lead-in instead of always in root position? C–F–G in root position requires three hand jumps; with
    /// the nearest inversions (C-E-G, C-F-A, D-G-H) the hand stays in place—this is how beginners actually
    /// learn accompaniment. The first chord is in root position when it fits the range.
    static func closeVoicing(_ chord: Chord, range: ClosedRange<Int>, previous: [Int]?) -> [SpelledPitch] {
        var base = chord
        base.bass = nil
        base.inversion = 0
        let n = base.quality.intervals.count
        var options: [(inversion: Int, pitches: [SpelledPitch])] = []
        for inv in 0..<n {
            for oct in 0...8 {
                var c = base
                c.inversion = inv
                let v = c.voicing(octave: oct)
                if v.allSatisfy({ range.contains($0.midi) }) { options.append((inv, v)) }
            }
        }
        let center = Double(range.lowerBound + range.upperBound) / 2
        func mean(_ m: [Int]) -> Double { m.isEmpty ? center : Double(m.reduce(0, +)) / Double(m.count) }
        func cost(_ o: (inversion: Int, pitches: [SpelledPitch])) -> Double {
            let m = o.pitches.map(\.midi)
            if let p = previous, !p.isEmpty {
                let tie = Double(o.inversion) * 0.01
                if p.count == m.count { return Double(zip(m, p).reduce(0) { $0 + abs($1.0 - $1.1) }) + tie }
                return abs(mean(m) - mean(p)) * Double(m.count) + tie
            }
            return Double(o.inversion) * 100 + abs(mean(m) - center)
        }
        guard let best = options.min(by: { cost($0) < cost($1) }) else {
            // Range narrower than the chord: Place the root as close to the range as possible.
            return base.voicing(octave: max(0, range.lowerBound / 12 - 1))
        }
        return best.pitches
    }

    /// Combine the same repetitions: two sixteenths → eighths, two eighths → quarters.
    ///
    /// Only pairs that start on a suitable beat (counted from the end of the measure for pickups), so that
    /// the score stays regular; triplets, dotted notes, ties and chord changes are never merged.
    static func mergedRepetitions(_ events: [VoiceEvent], score: Score) -> [VoiceEvent] {
        var current = ScoreSanity.sorted(events)
        for (small, big) in [(BaseValue.sixteenth, BaseValue.eighth), (.eighth, .quarter)] {
            var out: [VoiceEvent] = []
            var i = 0
            while i < current.count {
                let a = current[i]
                if i + 1 < current.count, canMerge(a, current[i + 1], value: NoteValue(small), score: score) {
                    var m = a
                    m.value = NoteValue(big)
                    if m.dynamic == nil { m.dynamic = current[i + 1].dynamic }
                    if m.chordSymbol == nil { m.chordSymbol = current[i + 1].chordSymbol }
                    out.append(m)
                    i += 2
                } else {
                    out.append(a)
                    i += 1
                }
            }
            current = out
        }
        return current
    }

    static func canMerge(_ a: VoiceEvent, _ b: VoiceEvent, value v: NoteValue, score: Score) -> Bool {
        guard a.value == v, b.value == v, !a.isRest, !b.isRest, !a.invisible, !b.invisible,
              a.offset + v.duration == b.offset,
              Set(a.notes.map(\.pitch.midi)) == Set(b.notes.map(\.pitch.midi)),
              !a.notes.contains(where: { $0.tieStart || $0.tieStop }),
              !b.notes.contains(where: { $0.tieStart || $0.tieStop }),
              b.chordSymbol == nil || b.chordSymbol == a.chordSymbol, b.annotation == nil,
              let mi = score.measureIndex(at: a.offset), score.measureIndex(at: b.offset) == mi,
              let origin = beatOrigin(score, measure: mi) else { return false }
        return ((a.offset - origin) / (v.duration * 2)).denominator == 1
    }

    /// Reference point for the beats of a measure: at a pickup, the intended start of the beat before the
    /// pickup.
    static func beatOrigin(_ score: Score, measure mi: Int) -> Fraction? {
        let m = score.measures[mi]
        guard let d = ScoreSanity.duration(of: m) else { return nil }
        if mi == 0, m.actualDuration != nil, ScoreSanity.isValid(m.time), d < m.time.measureDuration {
            return m.offset + d - m.time.measureDuration
        }
        return m.offset
    }

    // MARK: - Tempo, neckline, hands

    /// Scales all speed settings (0.5 = half as fast). Without a speed setting, 80 is used as the default.
    public static func tempoScaled(_ score: Score, factor: Double) throws -> Score {
        guard factor.isFinite, factor > 0 else { throw ScoreTransformError.invalidTempoFactor(factor) }
        var out = score
        if out.tempos.isEmpty { out.tempos = [TempoChange(offset: .zero, tempo: score.initialTempo)] }
        for i in out.tempos.indices { out.tempos[i].tempo.bpm *= factor }
        return out
    }

    /// Slices measures (`range` = 0-based indices in `Score.measures`).
    ///
    /// The excerpt begins at position 0, but retains the original measure numbers – when practicing "measure
    /// 9–12," "measure 9" should also appear. The tempo, key, and dynamics that apply at the beginning of the
    /// excerpt are carried over at the start. Ties, whose partner is out of range, are omitted (the note is
    /// then struck).
    public static func extractedMeasures(_ score: Score, range: ClosedRange<Int>) throws -> Score {
        guard range.lowerBound >= 0, range.upperBound < score.measures.count else {
            throw ScoreTransformError.invalidMeasureRange(range, measureCount: score.measures.count)
        }
        for m in score.measures[range] where ScoreSanity.duration(of: m) == nil {
            throw ScoreTransformError.invalidMeasure(number: m.number)
        }
        let start = score.measures[range.lowerBound].offset
        guard let end = ScoreSanity.end(of: score.measures[range.upperBound]) else {
            throw ScoreTransformError.invalidMeasure(number: score.measures[range.upperBound].number)
        }
        var out = score
        out.measures = score.measures[range].map { m in
            var c = m
            c.offset = m.offset - start
            return c
        }
        let sortedTempos = score.tempos.sorted { $0.offset < $1.offset }
        let active = sortedTempos.last(where: { $0.offset <= start })?.tempo ?? score.initialTempo
        out.tempos = [TempoChange(offset: .zero, tempo: active)]
            + sortedTempos.filter { $0.offset > start && $0.offset < end }
                .map { TempoChange(offset: $0.offset - start, tempo: $0.tempo) }
        out.staves = score.staves.map { staff in
            var s = staff
            s.clefs = [ClefChange(offset: .zero, clef: staff.clef(at: start))]
                + staff.clefs.filter { $0.offset > start && $0.offset < end }
                    .map { ClefChange(offset: $0.offset - start, clef: $0.clef) }
            s.voices = staff.voices.map { voice in
                let sorted = ScoreSanity.sorted(voice.events)
                let dynamic = sorted.last(where: { $0.offset < start && $0.dynamic != nil })?.dynamic
                var events = sorted.filter { $0.offset >= start && $0.offset < end }.map { ev -> VoiceEvent in
                    var e = ev
                    e.offset = ev.offset - start
                    return e
                }
                if let d = dynamic, let i = events.firstIndex(where: { !$0.isRest || $0.dynamic != nil }),
                   events[i].dynamic == nil {
                    events[i].dynamic = d
                }
                return Voice(events: events)
            }
            return s
        }
        return cleanedTies(out)
    }

    /// Only the tones of one hand (for separate practice, expression of one hand).
    ///
    /// The hand is decisive for each note head (`NoteHead.hand`, otherwise the system's), not the system: If
    /// the left hand reaches into the upper system, the note belongs to the left hand. The systems of the
    /// other hand disappear unless there are notes from the desired hand in them; removed notes are turned
    /// into pauses, and entire pause measures are combined. If nothing remains, an empty system of the
    /// desired hand is created.
    public static func handsSeparated(_ score: Score, hand: Hand) -> Score {
        var ids = IDGenerator(next: score.nextEventID)
        var out = score
        var staves: [Staff] = []
        for staff in score.staves {
            var s = staff
            var hasNotes = false
            s.voices = staff.voices.enumerated().compactMap { vi, voice -> Voice? in
                let events = voice.events.map { ev -> VoiceEvent in
                    guard !ev.isRest else { return ev }
                    var e = ev
                    e.notes = ev.notes.filter { ($0.hand ?? staff.hand) == hand }
                    if e.notes.isEmpty && vi > 0 { e.invisible = true }
                    return e
                }
                let any = events.contains { !$0.isRest }
                if any { hasNotes = true }
                if vi > 0 && !any { return nil }
                return Voice(events: events)
            }
            if staff.hand == hand || hasNotes { staves.append(s) }
        }
        if staves.isEmpty {
            var s = Staff(clef: hand == .right ? .treble : .bass, hand: hand)
            s.voices = [Voice(events: filledWithRests([], score: score, ids: &ids))]
            staves = [s]
        }
        out.staves = staves
        return finalized(out, ids: &ids)
    }

    // MARK: - Internal building blocks

    /// Continuing IDs for newly created events.
    struct IDGenerator {
        var next: Int
        mutating func make() -> Int {
            defer { next += 1 }
            return next
        }
    }

    static func mapEvents(_ score: inout Score, _ f: (inout VoiceEvent) -> Void) {
        for si in score.staves.indices {
            for vi in score.staves[si].voices.indices {
                for ei in score.staves[si].voices[vi].events.indices {
                    f(&score.staves[si].voices[vi].events[ei])
                }
            }
        }
    }

    /// Time limits or `nil` if a measure has no computable length.
    static func measureBounds(_ score: Score) -> [(start: Fraction, end: Fraction)]? {
        var out: [(Fraction, Fraction)] = []
        for m in score.measures {
            guard let e = ScoreSanity.end(of: m) else { return nil }
            out.append((m.offset, e))
        }
        return out
    }

    /// Note values for a duration: an exact value, otherwise the breakdown (largest first).
    static func values(for duration: Fraction) -> [NoteValue] {
        guard duration > .zero else { return [] }
        if let v = NoteValue.exact(duration) { return [v] }
        return NoteValue.decompose(duration)
    }

    static func restEvents(from start: Fraction, duration: Fraction, ids: inout IDGenerator,
                           invisible: Bool = false) -> [VoiceEvent] {
        var t = start
        return values(for: duration).map { v in
            defer { t += v.duration }
            return VoiceEvent(id: ids.make(), offset: t, value: v, invisible: invisible)
        }
    }

    /// Notes over a duration; durations that cannot be written as one value are tied.
    static func noteEvents(from start: Fraction, duration: Fraction, notes: [NoteHead], ids: inout IDGenerator,
                           chordSymbol: String? = nil) -> [VoiceEvent] {
        let vals = values(for: duration)
        var t = start
        return vals.enumerated().map { i, v in
            defer { t += v.duration }
            let heads = notes.map { h -> NoteHead in
                var c = h
                c.tieStart = i < vals.count - 1
                c.tieStop = i > 0
                return c
            }
            return VoiceEvent(id: ids.make(), offset: t, value: v, notes: heads, chordSymbol: i == 0 ? chordSymbol : nil)
        }
    }

    /// Fill the gaps in a voice in measures with pauses (voices must fill the measures without gaps).
    static func filledWithRests(_ events: [VoiceEvent], score: Score, ids: inout IDGenerator) -> [VoiceEvent] {
        guard let bounds = measureBounds(score) else { return events }
        var out: [VoiceEvent] = []
        var cursor = bounds.first?.start ?? .zero
        func fill(to t: Fraction, _ ids: inout IDGenerator) {
            while cursor < t {
                guard let b = bounds.first(where: { $0.end > cursor }) else { return }
                let segEnd = min(t, b.end)
                out += restEvents(from: cursor, duration: segEnd - cursor, ids: &ids)
                cursor = segEnd
            }
        }
        for ev in ScoreSanity.sorted(events) {
            guard let d = ScoreSanity.duration(of: ev.value) else { out.append(ev); continue }
            if ev.offset > cursor { fill(to: ev.offset, &ids) }
            out.append(ev)
            cursor = max(cursor, ev.offset + d)
        }
        if let end = bounds.last?.end { fill(to: end, &ids) }
        return out
    }

    /// Combines measures that consist only of (similar) pauses into a beat pause.
    static func consolidatedRests(_ events: [VoiceEvent], score: Score, ids: inout IDGenerator) -> [VoiceEvent] {
        guard let bounds = measureBounds(score) else { return events }
        let sorted = ScoreSanity.sorted(events)
        var out: [VoiceEvent] = []
        var idx = 0
        for b in bounds {
            var group: [VoiceEvent] = []
            while idx < sorted.count && sorted[idx].offset < b.end {
                if sorted[idx].offset < b.start { out.append(sorted[idx]) } else { group.append(sorted[idx]) }
                idx += 1
            }
            let length = b.end - b.start
            let total = group.reduce(Fraction.zero) { $0 + (ScoreSanity.duration(of: $1.value) ?? length) }
            let plain = group.allSatisfy {
                $0.isRest && $0.chordSymbol == nil && $0.annotation == nil && $0.dynamic == nil
                    && $0.invisible == group.first?.invisible
            }
            if group.count >= 2, plain, total == length, let first = group.first {
                var rests = restEvents(from: b.start, duration: length, ids: &ids, invisible: first.invisible)
                if !rests.isEmpty { rests[0].id = first.id }
                out += rests
            } else {
                out += group
            }
        }
        if idx < sorted.count { out += sorted[idx...] }
        return out
    }

    /// Removes starts of ties without a matching end and vice versa (after shortening, folding, cutting).
    static func cleanedTies(_ score: Score) -> Score {
        var out = score
        for si in out.staves.indices {
            for vi in out.staves[si].voices.indices {
                let events = out.staves[si].voices[vi].events
                var stopsAt: [Fraction: Set<Int>] = [:]
                var startsEndingAt: [Fraction: Set<Int>] = [:]
                for ev in events {
                    for h in ev.notes where h.tieStop { stopsAt[ev.offset, default: []].insert(h.pitch.midi) }
                    if let d = ScoreSanity.duration(of: ev.value) {
                        for h in ev.notes where h.tieStart { startsEndingAt[ev.offset + d, default: []].insert(h.pitch.midi) }
                    }
                }
                for ei in events.indices {
                    let ev = events[ei]
                    let d = ScoreSanity.duration(of: ev.value)
                    for hi in ev.notes.indices {
                        let m = ev.notes[hi].pitch.midi
                        if ev.notes[hi].tieStart, let d, !(stopsAt[ev.offset + d]?.contains(m) ?? false) {
                            out.staves[si].voices[vi].events[ei].notes[hi].tieStart = false
                        }
                        if ev.notes[hi].tieStop, !(startsEndingAt[ev.offset]?.contains(m) ?? false) {
                            out.staves[si].voices[vi].events[ei].notes[hi].tieStop = false
                        }
                    }
                }
            }
        }
        return out
    }

    /// Conclusion of each transformation: Clean the arcs, combine the pause measures.
    static func finalized(_ score: Score, ids: inout IDGenerator) -> Score {
        var out = cleanedTies(score)
        for si in out.staves.indices {
            for vi in out.staves[si].voices.indices {
                out.staves[si].voices[vi].events = consolidatedRests(out.staves[si].voices[vi].events,
                                                                     score: out, ids: &ids)
            }
        }
        return out
    }

    /// Lowest tone of the specified systems that sounds in the time window.
    static func lowestNote(_ score: Score, staves: Set<Int>, from start: Fraction, to end: Fraction) -> SpelledPitch? {
        var best: SpelledPitch?
        for si in staves.sorted() where score.staves.indices.contains(si) {
            for voice in score.staves[si].voices {
                for ev in voice.events where !ev.isRest {
                    guard let d = ScoreSanity.duration(of: ev.value), ev.offset < end, ev.offset + d > start else { continue }
                    for h in ev.notes where best.map({ h.pitch.midi < $0.midi }) ?? true { best = h.pitch }
                }
            }
        }
        return best
    }

    /// Shifts a tone by an octave into a range (range at least one octave wide).
    static func place(_ pitch: SpelledPitch, in range: ClosedRange<Int>) -> SpelledPitch {
        var p = pitch
        while p.midi < range.lowerBound { p.octave += 1 }
        while p.midi > range.upperBound { p.octave -= 1 }
        return p
    }

    static func mod7(_ x: Int) -> Int { ((x % 7) + 7) % 7 }
    static func floorDiv(_ a: Int, _ b: Int) -> Int { Int((Double(a) / Double(b)).rounded(.down)) }
}
