import Foundation

// MARK: - Input

/// A note as raw material for the `ScoreBuilder` - typically from a MIDI file or from the `Quantizer`
/// (microphone recording in the workshop).
///
/// Why a separate type instead of using `VoiceEvent` directly? Raw notes know neither measures nor voices nor
/// note values, only strikes and duration. Only the builder decides how to turn this into readable notation
/// (chords, second voice, ties over bar lines, rests, notation).
public struct BuilderNote: Hashable, Sendable {
    /// Desired spelling; `nil` = derive from `midi` suitable for the key.
    public var pitch: SpelledPitch?
    public var midi: Int
    /// Start and duration in whole notes from the beginning of the piece (the pickup starts at 0).
    public var onset: Fraction
    public var duration: Fraction
    /// 0 = upper system (right hand), 1 = lower system; `nil` = by split point.
    public var staff: Int?
    /// Fingering 1–5.
    public var finger: Int?
    /// Attack strength 1–127. The builder deliberately does not add dynamic markings from this: the PSR-F52
    /// is not attack-dynamic, and the dynamics generated from velocity fluctuations appear as noise in the
    /// score. The value is retained for performers.
    public var velocity: Int

    public init(pitch: SpelledPitch, onset: Fraction, duration: Fraction, staff: Int? = nil,
                finger: Int? = nil, velocity: Int = 80) {
        self.pitch = pitch
        self.midi = pitch.midi
        self.onset = onset
        self.duration = duration
        self.staff = staff
        self.finger = finger
        self.velocity = velocity
    }

    public init(midi: Int, onset: Fraction, duration: Fraction, staff: Int? = nil,
                finger: Int? = nil, velocity: Int = 80) {
        self.pitch = nil
        self.midi = midi
        self.onset = onset
        self.duration = duration
        self.staff = staff
        self.finger = finger
        self.velocity = velocity
    }

    public var end: Fraction { onset + duration }
}

// MARK: - Builder

/// Generates a complete, notated score from raw notes.
///
/// Flow:
/// 1. **Clearing:** Duration ≤ 0, negative starts and MIDI outside 0–127 are discarded. Times that do not lie
///    on either the 1/64 or triplet grid (1/96) are rounded to the nearest grid, so that each result remains
///    representable with standard note values.
/// 2. **System:** `staff` of the note, otherwise split point (`midi >= splitPoint` → top).
/// 3. **Chords:** the same onsets *and* the same durations become an event. The same pitch levels that
///    overlap (a second strike before releasing) are shortened at the new strike.
/// 4. **Voices (greedy, max. 2 per staff):** an event goes into voice 1 if it is free, otherwise into voice
///    2. If both are occupied, it is merged with a chord that starts at the same time, or the voice that ends
///    earlier is shortened at the new strike. “Any number of voices” was rejected: for beginners, more than
///    one secondary voice per staff is unreadable, and strikes (which are what the evaluation checks) are
///    always preserved this way.
/// 5. **measures:** Notes over a bar line are divided into grouped notes, and gaps are filled with rests.
///    Within a measure, values are broken down so that beats remain visible (rests are strict, notes use the
///    usual syncopations “q h q” and “e q e”). Triplets are detected per beat (or per two beats for quarter
///    triplets).
/// 6. **Spelling:** notes of the scale by key, in minor the raised 6th/7th degree, otherwise sharp keys → ♯,
///    flat keys → ♭ (see `spelling(forMIDI:in:)`).
///
/// In voice 2, pauses are only visible in measures in which the voice has notes; otherwise, they are
/// invisible placeholders (as in the usual piano score).
public enum ScoreBuilder {

    /// Measure or key change. It takes effect from the first bar line at or after `offset`.
    public struct MeterChange: Hashable, Sendable {
        public var offset: Fraction
        public var time: TimeSignature?
        public var key: KeySignature?

        public init(offset: Fraction, time: TimeSignature? = nil, key: KeySignature? = nil) {
            self.offset = offset
            self.time = time
            self.key = key
        }
    }

    /// Builds a score. `pickup` is the length of the pickup (e.g., 1/4); it must be shorter than a full
    /// measure, otherwise it will be ignored. Chord symbols are attached to the events of System 1/Voice 1;
    /// if a symbol is located in the middle of a note, the note is split and tied there so that the symbol is
    /// exactly above its timing.
    public static func build(
        title: String,
        notes: [BuilderNote],
        time: TimeSignature = .common,
        key: KeySignature = .cMajor,
        tempo: Tempo = Tempo(bpm: 80),
        pickup: Fraction? = nil,
        splitPoint: Int = 60,
        grandStaff: Bool = true,
        chordSymbols: [(Fraction, String)] = [],
        meterChanges: [MeterChange] = [],
        tempoChanges: [TempoChange] = []
    ) -> Score {
        // 1. Clean up
        var cleaned: [BuilderNote] = []
        cleaned.reserveCapacity(notes.count)
        for var n in notes {
            if let p = n.pitch { n.midi = p.midi }
            guard (0...127).contains(n.midi), n.duration > .zero, n.onset >= .zero else { continue }
            let on = Grid.normalize(n.onset)
            var end = Grid.normalize(n.onset + n.duration)
            if end <= on { end = on + Grid.unit(at: on) }
            n.onset = on
            n.duration = end - on
            if let f = n.finger, !(1...5).contains(f) { n.finger = nil }
            cleaned.append(n)
        }
        let symbols: [(Fraction, String)] = chordSymbols.compactMap { offset, text in
            let t = text.trimmingCharacters(in: .whitespaces)
            guard offset >= .zero, !t.isEmpty else { return nil }
            return (Grid.normalize(offset), t)
        }

        // 2. Measures
        var end = cleaned.map(\.end).max() ?? .zero
        if let lastSymbol = symbols.map(\.0).max(), lastSymbol >= end { end = lastSymbol + Grid.dyadic }
        let changes = meterChanges.filter { $0.offset >= .zero }.sorted { $0.offset < $1.offset }
        var timeAtStart = sanitized(time)
        for c in changes where c.offset == .zero { if let t = c.time { timeAtStart = sanitized(t) } }
        let pickupLength: Fraction? = pickup.flatMap { p in
            let q = Grid.nearestMultiple(p, of: Grid.dyadic)
            return (q > .zero && q < timeAtStart.measureDuration) ? q : nil
        }
        let measures = makeMeasures(until: end, time: sanitized(time), key: key, pickup: pickupLength, changes: changes)
        let hasPickup = pickupLength != nil

        // 3. Systems
        let staffCount = grandStaff ? 2 : 1
        var perStaff: [[BuilderNote]] = Array(repeating: [], count: staffCount)
        for n in cleaned {
            let s = grandStaff ? (n.staff.map { min(max($0, 0), 1) } ?? (n.midi >= splitPoint ? 0 : 1)) : 0
            perStaff[s].append(n)
        }

        var staves: [Staff] = []
        for si in 0..<staffCount {
            let clef: Clef
            let hand: Hand
            if grandStaff {
                clef = si == 0 ? .treble : .bass
                hand = si == 0 ? .right : .left
            } else {
                let sortedMIDI = perStaff[0].map(\.midi).sorted()
                let median = sortedMIDI.isEmpty ? 60 : sortedMIDI[sortedMIDI.count / 2]
                clef = median < splitPoint ? .bass : .treble
                hand = clef == .bass ? .left : .right
            }
            let chordals = makeChordals(perStaff[si], measures: measures)
            let voiceSegments = assignVoices(chordals)
            var voices: [Voice] = []
            for (vi, segments) in voiceSegments.enumerated() {
                if vi > 0 && segments.isEmpty { continue }
                let cuts = (si == 0 && vi == 0) ? symbols.map(\.0) : []
                let busy = measuresWithNotes(segments, measures: measures)
                var events = render(segments: segments, measures: measures, hasPickup: hasPickup, cuts: cuts,
                                    restVisible: { vi == 0 || busy.contains($0) })
                if si == 0 && vi == 0 {
                    for (offset, text) in symbols {
                        if let idx = events.lastIndex(where: { $0.offset <= offset }) { events[idx].chordSymbol = text }
                    }
                }
                var voice = Voice(events: events)
                repairTies(&voice)
                voices.append(voice)
            }
            staves.append(Staff(clef: clef, hand: hand, voices: voices))
        }

        // 4. Tempo
        var tempos = [TempoChange(offset: .zero, tempo: tempo)]
        for c in tempoChanges.sorted(by: { $0.offset < $1.offset }) where c.offset >= .zero {
            let last = tempos.count - 1
            if tempos[last].offset == c.offset {
                tempos[last] = c
            } else if tempos[last].tempo != c.tempo {
                tempos.append(c)
            }
        }

        var score = Score(title: title, measures: measures, staves: staves, tempos: tempos)
        assignEventIDs(&score)
        return score
    }

    // MARK: Public help functions (also for MusicIO)

    /// Number all events consecutively starting from 1 (system → voice → time). Importers use this so that
    /// IDs are unique and stable for the same score (round‑trip tests, hit testing).
    public static func assignEventIDs(_ score: inout Score) {
        var next = 1
        for s in score.staves.indices {
            for v in score.staves[s].voices.indices {
                for e in score.staves[s].voices[v].events.indices {
                    score.staves[s].voices[v].events[e].id = next
                    next += 1
                }
            }
        }
    }

    /// Removes halves of ties without a counterpart (start without an equal following note, or end without a
    /// matching start). Otherwise the timeline would swallow a note or strike it twice.
    public static func repairTies(_ voice: inout Voice) {
        let events = voice.events
        guard !events.isEmpty else { return }
        for i in events.indices {
            for h in voice.events[i].notes.indices where voice.events[i].notes[h].tieStart {
                let midi = voice.events[i].notes[h].pitch.midi
                let ok = i + 1 < events.count && events[i + 1].offset == events[i].end
                    && events[i + 1].notes.contains { $0.pitch.midi == midi }
                if !ok { voice.events[i].notes[h].tieStart = false }
            }
        }
        for i in events.indices {
            for h in voice.events[i].notes.indices where voice.events[i].notes[h].tieStop {
                let midi = voice.events[i].notes[h].pitch.midi
                let ok = i > 0 && voice.events[i - 1].notes.contains { $0.pitch.midi == midi && $0.tieStart }
                if !ok { voice.events[i].notes[h].tieStop = false }
            }
        }
        // Complete the start of a tie whose following note does not carry an end (the following note exists,
        // see above).
        for i in events.indices where i + 1 < voice.events.count {
            for h in voice.events[i].notes.indices where voice.events[i].notes[h].tieStart {
                let midi = voice.events[i].notes[h].pitch.midi
                if let j = voice.events[i + 1].notes.firstIndex(where: { $0.pitch.midi == midi }) {
                    voice.events[i + 1].notes[j].tieStop = true
                }
            }
        }
    }

    /// Spelling of a MIDI number appropriate to the key signature.
    ///
    /// Order: (1) note of the key signature's scale, (2) in minor the raised 6th and 7th degree (G♯ in A
    /// minor, C♯ in D minor – otherwise D minor would show a D♭ as its leading tone), (3) otherwise sharp
    /// keys and C major → ♯, flat keys → ♭.
    public static func spelling(forMIDI midi: Int, in key: KeySignature) -> SpelledPitch {
        let pc = mod(midi, 12)
        for step in Step.allCases {
            let alter = key.alter(for: step)
            if mod(step.semitone + alter, 12) == pc { return pitch(step, alter, midi: midi) }
        }
        if key.mode == .minor {
            let tonic = key.tonic
            let tonicPC = mod(tonic.step.semitone + tonic.alter, 12)
            for (interval, degree) in [(9, 5), (11, 6)] where mod(tonicPC + interval, 12) == pc {
                guard let step = Step(rawValue: (tonic.step.rawValue + degree) % 7) else { continue }
                var alter = mod(pc - step.semitone, 12)
                if alter > 6 { alter -= 12 }
                if (-2...2).contains(alter) { return pitch(step, alter, midi: midi) }
            }
        }
        return .spelling(forMIDI: midi, preferFlats: key.prefersFlats)
    }

    /// Notable values for a range within a measure, with the same counting time rules as the builder. If the
    /// range does not lie on the 1/64 grid, it is broken down exactly with a matching tuple (e.g., quintal
    /// gaps from MusicXML) instead of rounding – callers thus fill gaps that must be exact.
    ///
    /// - Parameters:
    ///   - offset: absolute start; `offset + duration` should be in time (overshoot is broken down without
    ///     counting time rules).
    ///   - isPickup: measure is a pickup (beats then count from the start of the beat).
    public static func notatedValues(for duration: Fraction, at offset: Fraction, in measure: MeasureInfo,
                                     isPickup: Bool = false, rest: Bool) -> [NoteValue] {
        guard duration > .zero else { return [] }
        let frame = Frame(measure, isPickup: isPickup)
        let inside = min(duration, max(.zero, frame.end - offset))
        var values: [NoteValue] = []
        if inside > .zero {
            let rel = offset - frame.start
            if Grid.isMultiple(rel, of: Grid.dyadic) && Grid.isMultiple(inside, of: Grid.dyadic) && offset >= frame.start {
                values = dyadicValues(start: offset, length: inside, frame: frame, rest: rest)
            } else {
                values = tupletValues(inside)
            }
        }
        if duration > inside { values += tupletValues(duration - inside) }
        return values
    }

    /// Break events (ID 0) for the gap `[start, end)`, divided by bar lines.
    public static func restEvents(from start: Fraction, to end: Fraction, measures: [MeasureInfo],
                                  invisible: Bool) -> [VoiceEvent] {
        guard end > start else { return [] }
        var out: [VoiceEvent] = []
        var pos = start
        let pickup = isPickupLayout(measures)
        while pos < end {
            let mi = measureIndex(at: pos, in: measures)
            let segEnd: Fraction
            let values: [NoteValue]
            if let mi, measures[mi].end > pos {
                segEnd = min(end, measures[mi].end)
                values = notatedValues(for: segEnd - pos, at: pos, in: measures[mi], isPickup: pickup && mi == 0, rest: true)
            } else {
                segEnd = end
                values = tupletValues(end - pos)
            }
            var p = pos
            for v in values {
                out.append(VoiceEvent(id: 0, offset: p, value: v, invisible: invisible))
                p += v.duration
            }
            if p != segEnd { break } // // Undescribable remainder: better a gap than an overlap
            pos = segEnd
        }
        return out
    }

    // MARK: - Internal: measures and voices

    static func sanitized(_ t: TimeSignature) -> TimeSignature {
        let beats = max(1, min(t.beats, 64))
        let beatType = [1, 2, 4, 8, 16, 32, 64].contains(t.beatType) ? t.beatType : 4
        return TimeSignature(beats, beatType)
    }

    static func makeMeasures(until end: Fraction, time: TimeSignature, key: KeySignature, pickup: Fraction?,
                             changes: [MeterChange]) -> [MeasureInfo] {
        var result: [MeasureInfo] = []
        var offset = Fraction.zero
        var currentTime = time
        var currentKey = key
        var ci = 0
        let minimum = pickup != nil ? 2 : 1
        while offset < end || result.count < minimum {
            while ci < changes.count && changes[ci].offset <= offset {
                if let t = changes[ci].time { currentTime = sanitized(t) }
                if let k = changes[ci].key { currentKey = k }
                ci += 1
            }
            let isPickup = result.isEmpty && pickup != nil
            let number = pickup != nil ? result.count : result.count + 1
            var info = MeasureInfo(number: number, offset: offset, time: currentTime, key: currentKey)
            if isPickup { info.actualDuration = pickup }
            result.append(info)
            offset += info.duration
            if result.count >= 20_000 { break } // // Protection against ridiculously long inputs
        }
        result[result.count - 1].barlineEnd = .final
        return result
    }

    struct Segment {
        var start: Fraction
        var end: Fraction
        var heads: [NoteHead]
        var topMIDI: Int { heads.map(\.pitch.midi).max() ?? 0 }
    }

    /// Bundles the same onsets + durations to chords and cleans up duplications.
    static func makeChordals(_ notes: [BuilderNote], measures: [MeasureInfo]) -> [Segment] {
        var kept: [BuilderNote] = []
        for (_, list) in Dictionary(grouping: notes, by: \.midi) {
            let sorted = list.sorted { $0.onset != $1.onset ? $0.onset < $1.onset : $0.duration > $1.duration }
            var line: [BuilderNote] = []
            for n in sorted {
                if var last = line.last {
                    if last.onset == n.onset { continue } // // Duplication: the longer one remains
                    if n.onset < last.end {
                        last.duration = n.onset - last.onset
                        line[line.count - 1] = last
                    }
                }
                line.append(n)
            }
            kept += line
        }
        struct Key: Hashable { var start: Fraction; var end: Fraction }
        var groups: [Key: [BuilderNote]] = [:]
        for n in kept { groups[Key(start: n.onset, end: n.end), default: []].append(n) }
        var result: [Segment] = []
        for (k, list) in groups {
            let key = measures[measureIndex(at: k.start, in: measures) ?? 0].key
            let heads = list.sorted { $0.midi < $1.midi }.map { n in
                NoteHead(n.pitch ?? spelling(forMIDI: n.midi, in: key), finger: n.finger)
            }
            result.append(Segment(start: k.start, end: k.end, heads: heads))
        }
        result.sort { $0.start != $1.start ? $0.start < $1.start : $0.topMIDI > $1.topMIDI }
        return result
    }

    /// Greedy distribution to at most two voices (see the documentation of the type).
    static func assignVoices(_ events: [Segment]) -> [[Segment]] {
        var voices: [[Segment]] = [[], []]
        var ends: [Fraction] = [.zero, .zero]
        for e in events {
            if ends[0] <= e.start {
                voices[0].append(e)
                ends[0] = e.end
                continue
            }
            if ends[1] <= e.start {
                voices[1].append(e)
                ends[1] = e.end
                continue
            }
            // Both voices are still sounding.
            let sameOnset = (0..<2).filter { voices[$0].last?.start == e.start }
            if let v = sameOnset.min(by: {
                distance(voices[$0].last?.end ?? .zero, e.end) < distance(voices[$1].last?.end ?? .zero, e.end)
            }), var last = voices[v].last {
                for h in e.heads where !last.heads.contains(where: { $0.pitch.midi == h.pitch.midi }) {
                    last.heads.append(h)
                }
                last.heads.sort { $0.pitch.midi < $1.pitch.midi }
                voices[v][voices[v].count - 1] = last
                continue
            }
            let v = ends[0] <= ends[1] ? 0 : 1
            if var last = voices[v].last, last.start < e.start {
                last.end = e.start
                voices[v][voices[v].count - 1] = last
            }
            voices[v].append(e)
            ends[v] = e.end
        }
        return voices
    }

    static func measuresWithNotes(_ segments: [Segment], measures: [MeasureInfo]) -> Set<Int> {
        var set = Set<Int>()
        for s in segments {
            guard var mi = measureIndex(at: s.start, in: measures) else { continue }
            while mi < measures.count && measures[mi].offset < s.end {
                set.insert(mi)
                mi += 1
            }
        }
        return set
    }

    // MARK: - Internal: Rendering a voice

    struct Span {
        var start: Fraction
        var end: Fraction
        /// `nil` = Pause.
        var heads: [NoteHead]?
        /// Continuation of a bound note (no new strike).
        var tieIn: Bool = false
        /// Continues by being bound after `end`.
        var tieOut: Bool = false
    }

    /// Time grid of a measure. `phase` shifts pickups so that their beats are correct counted from the end of
    /// the measure (a quarter-note pickup in 4/4 is beat 4, not 1).
    struct Frame {
        var start: Fraction
        var end: Fraction
        var length: Fraction
        var phase: Fraction
        var pulse: Fraction

        init(_ m: MeasureInfo, isPickup: Bool) {
            start = m.offset
            length = m.duration
            end = m.offset + m.duration
            let nominal = m.time.measureDuration
            phase = (isPickup && length < nominal) ? nominal - length : .zero
            let p = m.time.pulse
            pulse = p > .zero ? p : Fraction(1, 4)
        }

        func nominal(_ absolute: Fraction) -> Fraction { absolute - start + phase }
    }

    struct Window {
        var start: Fraction
        var end: Fraction
        var triplet: Bool
        var length: Fraction { end - start }
    }

    static func render(segments: [Segment], measures: [MeasureInfo], hasPickup: Bool, cuts: [Fraction],
                       restVisible: (Int) -> Bool) -> [VoiceEvent] {
        var events: [VoiceEvent] = []
        var k = 0
        let sortedCuts = cuts.sorted()
        for (mi, m) in measures.enumerated() {
            let frame = Frame(m, isPickup: hasPickup && mi == 0)
            var spans: [Span] = []
            var pos = m.offset
            while k < segments.count && segments[k].end <= m.offset { k += 1 }
            var j = k
            while j < segments.count && segments[j].start < frame.end {
                let seg = segments[j]
                let s = max(seg.start, m.offset)
                let e = min(seg.end, frame.end)
                if s > pos { spans.append(Span(start: pos, end: s, heads: nil)) }
                if e > s {
                    spans.append(Span(start: s, end: e, heads: seg.heads,
                                      tieIn: seg.start < m.offset, tieOut: seg.end > frame.end))
                    pos = e
                }
                j += 1
            }
            if pos < frame.end { spans.append(Span(start: pos, end: frame.end, heads: nil)) }
            for c in sortedCuts where c > m.offset && c < frame.end {
                guard let idx = spans.firstIndex(where: { $0.start < c && $0.end > c }) else { continue }
                var left = spans[idx]
                var right = spans[idx]
                left.end = c
                right.start = c
                if left.heads != nil {
                    left.tieOut = true
                    right.tieIn = true
                }
                spans[idx] = left
                spans.insert(right, at: idx + 1)
            }
            let visible = restVisible(mi)
            for (span, pieces) in renderMeasure(spans, frame: frame) {
                for (pi, piece) in pieces.enumerated() {
                    if let heads = span.heads {
                        let first = pi == 0
                        let last = pi == pieces.count - 1
                        let notes = heads.map { h -> NoteHead in
                            var n = h
                            n.tieStop = !first || span.tieIn
                            n.tieStart = !last || span.tieOut
                            if !(first && !span.tieIn) { n.finger = nil }
                            return n
                        }
                        events.append(VoiceEvent(id: 0, offset: piece.offset, value: piece.value, notes: notes))
                    } else {
                        events.append(VoiceEvent(id: 0, offset: piece.offset, value: piece.value, invisible: !visible))
                    }
                }
            }
        }
        return events
    }

    struct Piece {
        var offset: Fraction
        var value: NoteValue
    }

    /// Decomposes the (continuous) spans of a measure into notational pieces.
    static func renderMeasure(_ input: [Span], frame: Frame) -> [(Span, [Piece])] {
        var spans = input
        var (windows, snaps) = computeWindows(frame: frame, spans: spans)
        if !snaps.isEmpty {
            for i in spans.indices {
                spans[i].start = snaps[spans[i].start] ?? spans[i].start
                spans[i].end = snaps[spans[i].end] ?? spans[i].end
            }
            spans.removeAll { $0.end <= $0.start }
            windows = computeWindows(frame: frame, spans: spans).windows
        }
        return spans.map { span in (span, decompose(span, windows: windows, frame: frame)) }
    }

    static func computeWindows(frame: Frame, spans: [Span]) -> (windows: [Window], snaps: [Fraction: Fraction]) {
        var interiorSet = Set<Fraction>()
        for s in spans {
            if s.start > frame.start && s.start < frame.end { interiorSet.insert(s.start) }
            if s.end > frame.start && s.end < frame.end { interiorSet.insert(s.end) }
        }
        let interior = interiorSet.sorted()
        var windows: [Window] = []
        var snaps: [Fraction: Fraction] = [:]
        let p = frame.pulse
        var pos = frame.start
        var guardCount = 0
        while pos < frame.end && guardCount < 10_000 {
            guardCount += 1
            let nominalPos = frame.nominal(pos)
            let k = Grid.floorDiv(nominalPos / p)
            let windowStart = frame.start + (p * k - frame.phase)
            // Quarter-triplets over two beats as a group.
            if p.numerator == 1, k % 2 == 0, windowStart == pos, pos + p * 2 <= frame.end,
               pairWindowFits(start: pos, pulse: p, interior: interior, spans: spans) {
                windows.append(Window(start: pos, end: pos + p * 2, triplet: true))
                pos += p * 2
                continue
            }
            let wEnd = min(windowStart + p, frame.end)
            guard wEnd > pos else { break }
            let inner = interior.filter { $0 > pos && $0 < wEnd }
            if inner.allSatisfy({ Grid.isMultiple($0, of: Grid.dyadic) }) {
                windows.append(Window(start: pos, end: wEnd, triplet: false))
            } else if inner.allSatisfy({ Grid.isMultiple($0 - pos, of: Grid.triplet) }) {
                windows.append(Window(start: pos, end: wEnd, triplet: true))
            } else {
                // Mixed grids: round to the grid with the smaller overall error.
                let toDyadic = inner.map { clamp(Grid.nearestMultiple($0, of: Grid.dyadic), pos, wEnd) }
                let toTriplet = inner.map { clamp(pos + Grid.nearestMultiple($0 - pos, of: Grid.triplet), pos, wEnd) }
                let errD = zip(inner, toDyadic).reduce(Fraction.zero) { $0 + distance($1.0, $1.1) }
                let errT = zip(inner, toTriplet).reduce(Fraction.zero) { $0 + distance($1.0, $1.1) }
                let useTriplet = errT < errD
                for (b, s) in zip(inner, useTriplet ? toTriplet : toDyadic) where b != s { snaps[b] = s }
                windows.append(Window(start: pos, end: wEnd, triplet: useTriplet))
            }
            pos = wEnd
        }
        return (windows, snaps)
    }

    static func pairWindowFits(start: Fraction, pulse: Fraction, interior: [Fraction], spans: [Span]) -> Bool {
        let mid = start + pulse
        let end = start + pulse * 2
        let inner = interior.filter { $0 > start && $0 < end }
        guard inner.contains(where: { !Grid.isMultiple($0, of: Grid.dyadic) }),
              inner.allSatisfy({ Grid.isMultiple($0 - start, of: Grid.triplet) }) else { return false }
        return spans.contains { $0.start < mid && $0.end > mid }
    }

    static func decompose(_ span: Span, windows: [Window], frame: Frame) -> [Piece] {
        var out: [Piece] = []
        var cur = span.start
        let rest = span.heads == nil
        var wi = windows.firstIndex { $0.start <= cur && cur < $0.end } ?? 0
        while cur < span.end && wi < windows.count {
            let w = windows[wi]
            if w.end <= cur { wi += 1; continue }
            if w.triplet {
                let partEnd = min(span.end, w.end)
                let values: [NoteValue]
                if cur == w.start && partEnd == w.end, let plain = plainValue(w.length) {
                    values = [plain]
                } else {
                    values = tripletValues(start: cur - w.start, length: partEnd - cur)
                }
                var p = cur
                for v in values { out.append(Piece(offset: p, value: v)); p += v.duration }
                cur = partEnd
                wi += 1
            } else {
                var runEnd = w.end
                var j = wi + 1
                while j < windows.count && !windows[j].triplet && runEnd < span.end {
                    runEnd = windows[j].end
                    j += 1
                }
                let partEnd = min(span.end, runEnd)
                var p = cur
                for v in dyadicValues(start: cur, length: partEnd - cur, frame: frame, rest: rest) {
                    out.append(Piece(offset: p, value: v))
                    p += v.duration
                }
                cur = partEnd
                wi = j
            }
        }
        return out
    }

    /// Candidates without double punctuation (hard to read for beginners), longest first.
    static let candidates: [NoteValue] = BaseValue.allCases
        .flatMap { [NoteValue($0, dots: 1), NoteValue($0)] }
        .sorted { $0.duration > $1.duration }

    static func plainValue(_ d: Fraction) -> NoteValue? { candidates.first { $0.duration == d } }

    /// Disassembly in a two-person grid with time-counting rules.
    static func dyadicValues(start: Fraction, length: Fraction, frame: Frame, rest: Bool) -> [NoteValue] {
        if rest && start == frame.start && length == frame.length, let whole = plainValue(length) {
            return [whole] // Whole-measure rest
        }
        var out: [NoteValue] = []
        var pos = frame.nominal(start)
        var remaining = length
        let p = frame.pulse
        while remaining > .zero {
            let fitting = candidates.filter { $0.duration <= remaining }
            guard let choice = fitting.first(where: { acceptable($0, at: pos, pulse: p, rest: rest) })
                ?? fitting.first else { break }
            out.append(choice)
            pos += choice.duration
            remaining -= choice.duration
        }
        return out
    }

    static func acceptable(_ v: NoteValue, at pos: Fraction, pulse p: Fraction, rest: Bool) -> Bool {
        let d = v.duration
        let onBeat = Grid.isMultiple(pos, of: p)
        let nextBeat = p * (Grid.floorDiv(pos / p) + 1)
        if rest {
            if d <= p {
                guard pos + d <= nextBeat else { return false }
                if v.dots > 0 { return onBeat }
                return Grid.isMultiple(pos, of: v.base.fraction)
            }
            let compound = p.numerator == 3
            return onBeat && Grid.isMultiple(d, of: p) && Grid.isMultiple(pos, of: d) && (v.dots == 0 || compound)
        }
        if onBeat { return true }
        if pos + d <= nextBeat { return true }
        // Classic syncopation "e q e": Note lasting the beat duration on the first half of the beat duration.
        return p.numerator == 1 && d == p && v.dots == 0 && Grid.isMultiple(pos - p / 2, of: p)
    }

    /// Breakdown within a triplet window: in the "virtual" space (× 3/2) like normal note values, then
    /// supplemented with triplet ratios.
    static func tripletValues(start: Fraction, length: Fraction) -> [NoteValue] {
        var vs = start * Fraction(3, 2)
        var vr = length * Fraction(3, 2)
        var out: [NoteValue] = []
        while vr > .zero {
            let fitting = candidates.filter { $0.duration <= vr }
            guard let choice = fitting.first(where: {
                Grid.isMultiple(vs, of: $0.dots == 0 ? $0.base.fraction : $0.base.fraction / 2)
            }) ?? fitting.first else { break }
            out.append(NoteValue(choice.base, dots: choice.dots, tuplet: .triplet))
            vs += choice.duration
            vr -= choice.duration
        }
        return out
    }

    /// Exact decomposition of any durations: the fractional part of the denominator is converted into a tuple
    /// (1/20 → sixteenth-tone quintal 5:4). Provides a shorter list if it cannot be done.
    static func tupletValues(_ d: Fraction) -> [NoteValue] {
        guard d > .zero else { return [] }
        var odd = d.denominator
        while odd % 2 == 0 { odd /= 2 }
        if odd == 1 { return NoteValue.decompose(d, allowDots: true) }
        var normal = 1
        while normal * 2 < odd { normal *= 2 }
        let tuplet = Tuplet(actual: odd, normal: normal)
        let base = d * Fraction(odd, normal)
        return NoteValue.decompose(base, allowDots: true).map { NoteValue($0.base, dots: $0.dots, tuplet: tuplet) }
    }

    // MARK: - Internal: small helpers

    enum Grid {
        static let dyadic = Fraction(1, 64)
        static let triplet = Fraction(1, 96)

        static func isMultiple(_ x: Fraction, of u: Fraction) -> Bool { (x / u).denominator == 1 }

        static func floorDiv(_ q: Fraction) -> Int {
            let n = q.numerator, d = q.denominator
            return n >= 0 ? n / d : -((-n + d - 1) / d)
        }

        static func nearestMultiple(_ x: Fraction, of u: Fraction) -> Fraction {
            let q = x / u
            return u * floorDiv(Fraction(2 * q.numerator + q.denominator, 2 * q.denominator))
        }

        /// Round only what is not on either of the two notational grids.
        static func normalize(_ x: Fraction) -> Fraction {
            if isMultiple(x, of: dyadic) || isMultiple(x, of: triplet) { return x }
            let a = nearestMultiple(x, of: dyadic)
            let b = nearestMultiple(x, of: triplet)
            return distance(a, x) <= distance(b, x) ? a : b
        }

        static func unit(at x: Fraction) -> Fraction { isMultiple(x, of: dyadic) ? dyadic : triplet }
    }

    static func distance(_ a: Fraction, _ b: Fraction) -> Fraction { a > b ? a - b : b - a }

    static func clamp(_ x: Fraction, _ lo: Fraction, _ hi: Fraction) -> Fraction { min(max(x, lo), hi) }

    static func mod(_ a: Int, _ n: Int) -> Int { ((a % n) + n) % n }

    static func pitch(_ step: Step, _ alter: Int, midi: Int) -> SpelledPitch {
        let base = midi - step.semitone - alter
        let octave = Int((Double(base) / 12).rounded(.down)) - 1
        return SpelledPitch(step, alter, octave: octave)
    }

    static func measureIndex(at offset: Fraction, in measures: [MeasureInfo]) -> Int? {
        guard let first = measures.first, offset >= first.offset else { return nil }
        var lo = 0
        var hi = measures.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if measures[mid].offset <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// First measure shorter than the time signature = pickup.
    static func isPickupLayout(_ measures: [MeasureInfo]) -> Bool {
        guard let first = measures.first, let a = first.actualDuration else { return false }
        return a < first.time.measureDuration && measures.count > 1
    }
}
