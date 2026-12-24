import CoreGraphics
import Foundation
import MusicCore

/// Special switch for Note Flash and note examples (publicly controllable only via the entry functions of
/// `NotationLayout`).
struct EngineConfig {
    var showTimeSignature = true
    var showKeySignature = true
    var showBarlines = true
    /// Place the single column of a measure in the middle (Note Flash).
    var centerSingleColumn = false
    /// Width based on content instead of `options.width` (note examples).
    var fitToContent = false
    /// Index of the first measure in `Score.measures` (excerpts).
    var measureIndexBase = 0
    /// Staff positions the system outline includes at least (Note Flash): this keeps the staff in the same
    /// place whether or not the note has ledger lines — the card does not “jump” from note to note.
    var minimumStaffRange: ClosedRange<Int>?

    static let standard = EngineConfig()
}

// MARK: - Internal, prepared data

/// Horizontal distance between two columns (or last column → bar line), in sp.
struct Gap {
    var ideal: CGFloat
    var minimum: CGFloat
}

struct PMeasure {
    var info: MeasureInfo
    var originalIndex: Int
    var duration: Fraction
    var previousKey: KeySignature?
    var keyChange: Bool
    var timeChange: Bool
    var startsWithRepeat: Bool
    var barline: MeasureInfo.Barline
    var columns: [Fraction] = []
    var eventIndices: [Int] = []
    // Distances (sp)
    var columnLeft: [CGFloat] = []
    var columnRight: [CGFloat] = []
    var lead: CGFloat = 0
    var gaps: [Gap] = []
    var prefixWidth: CGFloat = 0
    /// Only full-time breaks or note flash: column in the middle.
    var centerColumn = false
    /// Columns with key change in front: column → (note system, key).
    var clefChanges: [Int: [(staff: Int, clef: Clef)]] = [:]
    /// Key changes that only apply in the NEXT measure: They are positioned in a single line before the bar
    /// line (at the end of the system, also serving as a warning for the next line).
    var trailingClefChanges: [(staff: Int, clef: Clef)] = []

    var offset: Fraction { info.offset }
    var end: Fraction { info.offset + duration }

    func idealWidth(first: Bool) -> CGFloat {
        (first ? 0 : prefixWidth) + lead + gaps.reduce(0) { $0 + $1.ideal }
    }

    func minimumWidth(first: Bool) -> CGFloat {
        (first ? 0 : prefixWidth) + lead + gaps.reduce(0) { $0 + $1.minimum }
    }
}

struct PHead {
    var head: NoteHead
    var position: Int
    var displaced = false
    var accidental: SMuFLGlyph?
    /// Left edge relative to the column center (sp, without line spacing).
    var x: CGFloat = 0
    var width: CGFloat = 0
    var hand: Hand
}

struct PAccidental {
    var headIndex: Int
    var glyph: SMuFLGlyph
    var position: Int
    var x: CGFloat
}

struct PEvent {
    var event: VoiceEvent
    var staff: Int
    var voice: Int
    var measure: Int
    var column = 0
    var clef: Clef
    var hand: Hand
    var multiVoice = false
    var stemUp = true
    var heads: [PHead] = []
    var accidentals: [PAccidental] = []
    var dotPositions: [Int] = []
    var xShift: CGFloat = 0
    var beamGroup: Int?
    var tupletGroup: Int?
    var restPosition = 4
    var wholeMeasureRest = false
    /// x of the first extension point relative to the event center (sp, after time shift).
    var dotX: CGFloat = 0.84
    var headGlyph: SMuFLGlyph = .noteheadBlack
    var leftExtent: CGFloat = 0
    var rightExtent: CGFloat = 0

    var isRest: Bool { event.isRest }
    var visible: Bool { !event.invisible }
    var hasStem: Bool { !isRest && event.value.base.hasStem }
    var flagCount: Int { event.value.base.flagCount }
    var minPosition: Int { heads.map(\.position).min() ?? 4 }
    var maxPosition: Int { heads.map(\.position).max() ?? 4 }
}

struct BeamGroup {
    var events: [Int]
    var stemUp: Bool
}

struct TupletGroup {
    var events: [Int]
    var number: Int
}

struct TiePair {
    var startEvent: Int
    var startHead: Int
    var endEvent: Int?
    var endHead: Int?
}

// MARK: - Engine

/// Sets up a score. One-time use: `init` → `run()`.
///
/// Procedure: prepare (measures, events) → musical analysis (accidentals, stems, beams, tuplets, ties) →
/// horizontal distances per measure → line breaking → draw systems → stack vertically → pages. The analysis
/// is deliberately separate from the drawing: column widths depend on accidentals and shifted heads, but
/// beams depend on the x positions.
final class LayoutEngine {
    let score: Score
    let options: LayoutOptions
    let font: MusicFont
    let config: EngineConfig
    let sp: CGFloat
    let eng: EngravingDefaults

    var measures: [PMeasure] = []
    var staves: [Staff] = []
    var events: [PEvent] = []
    var beamGroups: [BeamGroup] = []
    var tuplets: [TupletGroup] = []
    var ties: [TiePair] = []
    /// (Note system, measure) with several visible voices.
    var multiVoiceKeys: Set<[Int]> = []

    init(score: Score, options: LayoutOptions, font: MusicFont, config: EngineConfig) {
        self.score = score
        self.options = options
        self.font = font
        self.config = config
        self.sp = max(1, options.staffSpace)
        self.eng = font.engraving
    }

    // MARK: Preparation

    /// Invalid time signatures (0 beats, denominator 0) would crash in `Fraction`.
    static func sanitized(_ t: TimeSignature) -> TimeSignature {
        t.beats > 0 && t.beatType > 0 ? t : .common
    }

    /// Handle broken note values from external files before `NoteValue.duration` calculates: Dividing a tuple
    /// with 0 by 0 causes many points to cause the denominator to overflow (both terminate the program). The
    /// note then displays the base value instead of crashing.
    static func sanitized(_ e: VoiceEvent) -> VoiceEvent {
        var e = e
        if let t = e.value.tuplet, t.actual <= 0 || t.normal <= 0 { e.value.tuplet = nil }
        e.value.dots = max(0, min(3, e.value.dots))
        return e
    }

    func prepare() {
        staves = score.staves.isEmpty ? [Staff(clef: .treble, hand: .right)] : score.staves
        var infos = score.measures.sorted { $0.offset < $1.offset }
        for i in infos.indices { infos[i].time = Self.sanitized(infos[i].time) }
        if infos.isEmpty {
            let end = staves.flatMap(\.voices).flatMap(\.events).map { Self.sanitized($0).end }.max() ?? .zero
            let time = TimeSignature.common
            let count = max(1, Int((end / time.measureDuration).doubleValue.rounded(.up)))
            infos = (0..<count).map {
                MeasureInfo(number: $0 + 1, offset: time.measureDuration * $0, time: time, key: .cMajor)
            }
        }

        measures = []
        for (i, info) in infos.enumerated() {
            var duration = info.actualDuration ?? info.time.measureDuration
            if duration <= .zero { duration = info.time.measureDuration }
            let prev = i > 0 ? infos[i - 1] : nil
            var barline = info.barlineEnd
            if i == infos.count - 1 && barline == .regular && options.automaticFinalBarline && config.showBarlines {
                barline = .final
            }
            measures.append(PMeasure(
                info: info, originalIndex: i + config.measureIndexBase, duration: duration,
                previousKey: prev?.key, keyChange: prev.map { $0.key != info.key } ?? false,
                timeChange: prev.map { $0.time != info.time } ?? true,
                startsWithRepeat: prev?.barlineEnd == .repeatStart, barline: barline))
        }

        events = []
        for (si, staff) in staves.enumerated() {
            for (vi, voice) in staff.voices.enumerated() {
                let sorted = voice.events.enumerated().sorted {
                    $0.element.offset != $1.element.offset ? $0.element.offset < $1.element.offset : $0.offset < $1.offset
                }.map(\.element)
                for raw in sorted {
                    let ev = Self.sanitized(raw)
                    let m = measureIndex(at: ev.offset)
                    let clef = staff.clef(at: ev.offset)
                    var pe = PEvent(event: ev, staff: si, voice: vi, measure: m, clef: clef, hand: staff.hand)
                    pe.heads = ev.notes.map {
                        // One-line staff (rhythm): every head sits on the middle line, whichever key sounds
                        // (the pattern is written as C4 and sounds as C4). Otherwise limit absurd octaves
                        // (data errors) so that ledger line loops stay finite.
                        PHead(head: $0, position: options.singleLineStaff ? 4 : max(-40, min(48, clef.staffPosition(of: $0.pitch))),
                              hand: $0.hand ?? staff.hand)
                    }.sorted { $0.position != $1.position ? $0.position < $1.position : $0.head.pitch.alter < $1.head.pitch.alter }
                    pe.headGlyph = SMuFLGlyph.notehead(for: ev.value.base)
                    events.append(pe)
                    measures[m].eventIndices.append(events.count - 1)
                }
            }
        }
    }

    /// Last measure with start ≤ offset (binary search); events preceding it → measure 0.
    func measureIndex(at offset: Fraction) -> Int {
        var lo = 0
        var hi = measures.count - 1
        var result = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if measures[mid].offset <= offset { result = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return result
    }

    // MARK: Analyse

    func analyze() {
        markMultiVoice()
        computeAccidentalDisplay()
        buildBeamGroups()
        assignStemDirections()
        placeHeadsAndAccidentals()
        resolveVoiceCollisions()
        placeRestsAndDots()
        buildTuplets()
        buildTies()
        buildColumns()
    }

    private func markMultiVoice() {
        var voicesPerKey: [[Int]: Set<Int>] = [:]
        for e in events where e.visible {
            voicesPerKey[[e.staff, e.measure], default: []].insert(e.voice)
        }
        multiVoiceKeys = Set(voicesPerKey.filter { $0.value.count > 1 }.map(\.key))
        for i in events.indices {
            events[i].multiVoice = multiVoiceKeys.contains([events[i].staff, events[i].measure])
        }
    }

    /// Accidental rules: the key signature is the basic state, alterations apply until the end of the measure
    /// for the same line/space (diatonic step + octave) in the same staff — across voices, as is usual in
    /// printed piano music. Tied notes carry no accidental and do not change the state; a later note on the
    /// same step in the new measure therefore gets its accidental again.
    private func computeAccidentalDisplay() {
        for m in measures.indices {
            let key = measures[m].info.key
            var byStaff: [Int: [Int]] = [:]
            for idx in measures[m].eventIndices { byStaff[events[idx].staff, default: []].append(idx) }
            for (_, list) in byStaff {
                let ordered = list.sorted {
                    let a = events[$0], b = events[$1]
                    return a.event.offset != b.event.offset ? a.event.offset < b.event.offset : a.voice < b.voice
                }
                var state: [Int: Int] = [:]
                for idx in ordered where !events[idx].isRest {
                    for h in events[idx].heads.indices {
                        let head = events[idx].heads[h].head
                        let pitch = head.pitch
                        let di = pitch.diatonicIndex
                        if head.tieStop && !head.forceAccidental { continue }
                        let current = state[di] ?? key.alter(for: pitch.step)
                        if head.forceAccidental || pitch.alter != current {
                            events[idx].heads[h].accidental = SMuFLGlyph.accidental(for: pitch.alter)
                            state[di] = pitch.alter
                        }
                    }
                }
            }
        }
    }

    /// Bar unit per time signature: simple measures per quarter, compound (6/8, 9/8, 12/8, 3/8) per dotted
    /// quarter. In 4/4 and in half-time signatures (2/2), an additional four whole eighths of one half of a
    /// beat or half notes are combined (standard in beginner pieces, e.g., Alfred/Schott).
    static func beamBeat(_ t: TimeSignature) -> Fraction {
        if t.beatType == 8 && t.beats % 3 == 0 { return Fraction(3, 8) }
        if t.beatType == 16 && t.beats % 3 == 0 { return Fraction(3, 16) }
        if t.beatType == 16 { return Fraction(1, 8) }
        return Fraction(1, 4)
    }

    private func buildBeamGroups() {
        beamGroups = []
        var byKey: [[Int]: [Int]] = [:]
        for (i, e) in events.enumerated() { byKey[[e.staff, e.voice, e.measure], default: []].append(i) }
        for key in byKey.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let list = byKey[key] else { continue }
            let m = measures[key[2]]
            let beat = Self.beamBeat(m.info.time)
            var groups: [(beat: Int, events: [Int])] = []
            var current: [Int] = []
            var currentBeat = -1
            func flush() {
                if !current.isEmpty { groups.append((currentBeat, current)) }
                current = []
            }
            for idx in list {
                let e = events[idx]
                let beamable = !e.isRest && e.visible && e.flagCount > 0
                guard beamable else { flush(); currentBeat = -1; continue }
                let rel = e.event.offset - m.offset
                let b = rel < .zero ? 0 : (rel / beat).numerator / max(1, (rel / beat).denominator)
                if b != currentBeat { flush(); currentBeat = b }
                current.append(idx)
            }
            flush()

            // 4/4 and 2/2 (2/2, 4/2 …): combine two full eighth-note pairs of the same beat half or half.
            // Sixteenth notes remain in quarters, otherwise groups would become unreadable in length.
            if m.info.time == .common || m.info.time.beatType == 2 {
                var merged: [(beat: Int, events: [Int])] = []
                var i = 0
                while i < groups.count {
                    let g = groups[i]
                    if i + 1 < groups.count, g.beat % 2 == 0, groups[i + 1].beat == g.beat + 1,
                       isPlainEighthPair(g.events), isPlainEighthPair(groups[i + 1].events),
                       let lastA = g.events.last, let firstB = groups[i + 1].events.first,
                       events[lastA].event.end == events[firstB].event.offset {
                        merged.append((g.beat, g.events + groups[i + 1].events))
                        i += 2
                    } else {
                        merged.append(g)
                        i += 1
                    }
                }
                groups = merged
            }

            for g in groups where g.events.count >= 2 {
                beamGroups.append(BeamGroup(events: g.events, stemUp: true))
                for idx in g.events { events[idx].beamGroup = beamGroups.count - 1 }
            }
        }
    }

    private func isPlainEighthPair(_ list: [Int]) -> Bool {
        list.count == 2 && list.allSatisfy {
            let v = events[$0].event.value
            return v.base == .eighth && v.dots == 0 && v.tuplet == nil
        }
    }

    /// Direction of the stem: For multiple voices in time, voice 1 (index 0, 2 …) moves upward, voice 2 moves
    /// downward. Otherwise, the note farthest from the center line determines the direction (if tied,
    /// downward). Bar groups receive a common direction.
    private func assignStemDirections() {
        func rule(_ positions: [Int]) -> Bool {
            guard let lo = positions.min(), let hi = positions.max() else { return true }
            return (4 - lo) > (hi - 4)
        }
        for i in events.indices where !events[i].isRest {
            let e = events[i]
            events[i].stemUp = e.multiVoice ? (e.voice % 2 == 0) : rule(e.heads.map(\.position))
        }
        for g in beamGroups.indices {
            let list = beamGroups[g].events
            guard let first = list.first else { continue }
            let e = events[first]
            let up = e.multiVoice ? (e.voice % 2 == 0) : rule(list.flatMap { events[$0].heads.map(\.position) })
            beamGroups[g].stemUp = up
            for idx in list { events[idx].stemUp = up }
        }
    }

    /// Note heads (secondary spacing) and sign columns.
    private func placeHeadsAndAccidentals() {
        let stemT = eng.stemThickness
        for i in events.indices where !events[i].isRest {
            let glyph = events[i].headGlyph
            let w = font.metrics(glyph).width
            let overlap = events[i].event.value.base.hasStem ? stemT : 0
            let up = events[i].stemUp || !events[i].event.value.base.hasStem
            var heads = events[i].heads
            let order = up ? Array(heads.indices) : Array(heads.indices.reversed())
            var prev: Int?
            for h in order {
                heads[h].width = w
                if let p = prev, abs(heads[h].position - heads[p].position) <= 1, !heads[p].displaced {
                    heads[h].displaced = true
                    heads[h].x = up ? (w / 2 - overlap) : (-w / 2 - w + overlap)
                } else {
                    heads[h].displaced = false
                    heads[h].x = -w / 2
                }
                prev = h
            }
            events[i].heads = heads

            // Signs from top to bottom in columns, starting from the right; conflict when the vertical
            // extensions of the glyphs overlap.
            let headsLeft = heads.map(\.x).min() ?? -w / 2
            var columns: [[(lo: CGFloat, hi: CGFloat)]] = []
            var columnWidths: [CGFloat] = []
            var placed: [(head: Int, glyph: SMuFLGlyph, col: Int)] = []
            for h in heads.indices.reversed() {
                guard let g = heads[h].accidental else { continue }
                let m = font.metrics(g)
                let center = CGFloat(heads[h].position) / 2
                let range = (lo: center + m.southWest.y, hi: center + m.northEast.y)
                var col = 0
                while col < columns.count, columns[col].contains(where: { $0.lo < range.hi - 0.15 && range.lo < $0.hi - 0.15 }) {
                    col += 1
                }
                if col == columns.count { columns.append([]); columnWidths.append(0) }
                columns[col].append(range)
                columnWidths[col] = max(columnWidths[col], m.width)
                placed.append((h, g, col))
            }
            // Ledger lines extend beyond the head by `legerLineExtension`; an accidental at the usual
            // distance of 0.2 sp would then sit on the line (♭ before the low B). Instead of shortening the
            // ledger line (Dorico), the first column moves just behind the end of the line: the same look,
            // but the ledger line stays complete as a reading aid.
            let positions = heads.map(\.position)
            var ledgerYs: [CGFloat] = []
            if let lo = positions.min(), lo <= -2 { ledgerYs += stride(from: -2, through: lo, by: -2).map { CGFloat($0) / 2 } }
            if let hi = positions.max(), hi >= 10 { ledgerYs += stride(from: 10, through: hi, by: 2).map { CGFloat($0) / 2 } }
            let firstColumnHitsLedger = columns.first.map { ranges in
                ranges.contains { r in ledgerYs.contains { $0 > r.lo && $0 < r.hi } }
            } ?? false
            var colRight: [CGFloat] = []
            var x = headsLeft - (firstColumnHitsLedger ? max(0.2, eng.legerLineExtension + 0.1) : 0.2)
            for cw in columnWidths {
                colRight.append(x)
                x -= cw + 0.12
            }
            events[i].accidentals = placed.map { p in
                let m = font.metrics(p.glyph)
                return PAccidental(headIndex: p.head, glyph: p.glyph, position: heads[p.head].position,
                                   x: colRight[p.col] - m.width - m.southWest.x)
            }
        }
    }

    /// Two voices in one column whose heads touch (second/unison): the lower voice (stem down) moves one head
    /// width to the right — the stems then lie on top of each other as with a second in a chord (standard in
    /// engraving). Crossed voices (voice 1 lower than voice 2) move the other way: otherwise the upward stem
    /// of voice 1 would run right through the head of voice 2, or both stems would merge into one line and
    /// one could no longer see which note belongs to which voice.
    private func resolveVoiceCollisions() {
        var byColumn: [[Int]: [Int]] = [:]
        for (i, e) in events.enumerated() where e.multiVoice && !e.isRest && e.visible {
            byColumn[[e.staff, e.measure, e.event.offset.numerator, e.event.offset.denominator], default: []].append(i)
        }
        for (_, list) in byColumn where list.count > 1 {
            let ups = list.filter { events[$0].stemUp }
            let downs = list.filter { !events[$0].stemUp }
            guard !ups.isEmpty, !downs.isEmpty else { continue }
            let minUp = ups.map { events[$0].minPosition }.min() ?? 0
            let maxDown = downs.map { events[$0].maxPosition }.max() ?? 0
            guard minUp - maxDown <= 1 else { continue }
            let crossed = minUp < maxDown
            let w = (crossed ? downs : ups).map { font.metrics(events[$0].headGlyph).width }.max() ?? 1.18
            for i in (crossed ? ups : downs) { events[i].xShift = w }
        }
    }

    /// Right edge of all heads of a column (sp, relative to the column center) for multiple voices. Extension
    /// points are then located behind the head that is furthest to the right — otherwise the point of the
    /// left voice would land between the shifted heads or on the stem.
    private func multiVoiceColumnRight() -> [[Int]: CGFloat] {
        var right: [[Int]: CGFloat] = [:]
        for e in events where e.multiVoice && !e.isRest && e.visible {
            let key = [e.staff, e.measure, e.event.offset.numerator, e.event.offset.denominator]
            let r = e.xShift + (e.heads.map { $0.x + $0.width }.max() ?? 0.59)
            right[key] = max(right[key] ?? -.greatestFiniteMagnitude, r)
        }
        return right
    }

    private func placeRestsAndDots() {
        let columnRight = multiVoiceColumnRight()
        for i in events.indices {
            let e = events[i]
            let m = measures[e.measure]
            if e.isRest {
                // Whole-beat pause only in full measures; the real pause is in the pickup.
                let fillsMeasure = e.event.offset == m.offset && e.event.duration >= m.duration
                events[i].wholeMeasureRest = fillsMeasure && m.duration >= m.info.time.measureDuration
                let base = events[i].wholeMeasureRest ? BaseValue.whole : e.event.value.base
                var pos = base == .whole ? 6 : 4
                if e.multiVoice { pos += (e.voice % 2 == 0) ? 4 : -4 }
                if base == .whole && e.multiVoice && e.voice % 2 == 1 { pos = 2 }
                events[i].restPosition = pos
                let g = SMuFLGlyph.rest(for: base)
                let gm = font.metrics(g)
                events[i].leftExtent = gm.width / 2
                events[i].rightExtent = gm.width / 2
                if e.event.value.dots > 0 && !events[i].wholeMeasureRest {
                    events[i].dotPositions = [pos % 2 == 0 ? pos + 1 : pos]
                    events[i].rightExtent += 0.3 + CGFloat(e.event.value.dots) * 0.5
                }
                continue
            }
            var dots: [Int] = []
            if e.event.value.dots > 0 {
                for h in e.heads {
                    var p = h.position
                    if p % 2 == 0 { p += (e.multiVoice && !e.stemUp) ? -1 : 1 }
                    if !dots.contains(p) { dots.append(p) }
                }
            }
            events[i].dotPositions = dots
            let headsRight = e.heads.map { $0.x + $0.width }.max() ?? 0.59
            let headsLeft = e.heads.map(\.x).min() ?? -0.59
            let accLeft = e.accidentals.map(\.x).min() ?? headsLeft
            let key = [e.staff, e.measure, e.event.offset.numerator, e.event.offset.denominator]
            let dotBase = max(headsRight, (columnRight[key] ?? -.greatestFiniteMagnitude) - e.xShift)
            events[i].dotX = dotBase + 0.25
            var right = headsRight
            if !dots.isEmpty { right = dotBase + 0.25 + CGFloat(e.event.value.dots) * 0.5 }
            if e.stemUp && e.beamGroup == nil, let flag = SMuFLGlyph.flag(for: e.event.value.base, stemUp: true) {
                let stemX = stemOffset(e)
                right = max(right, stemX + font.metrics(flag).width)
            }
            events[i].leftExtent = -min(accLeft, headsLeft) - e.xShift
            events[i].rightExtent = right + e.xShift
        }
    }

    /// x of the stem (center of the line) relative to the center of the column, in sp (without voice offset).
    func stemOffset(_ e: PEvent) -> CGFloat {
        let m = font.metrics(e.headGlyph)
        let w = m.width
        let t = eng.stemThickness
        if e.stemUp {
            let ax = font.anchor("stemUpSE", of: e.headGlyph)?.x ?? w
            return -w / 2 + ax - t / 2
        } else {
            let ax = font.anchor("stemDownNW", of: e.headGlyph)?.x ?? 0
            return -w / 2 + ax + t / 2
        }
    }

    /// Tuplet groups: consecutive events of one voice with the same ratio until the sum is a “normal”
    /// duration again (denominator without the tuplet factor), e.g. 3 × 1/12 = 1/4. Deliberately without
    /// explicit group boundaries in the model: MusicCore only knows the ratio per note; that is enough for
    /// triplets in beginner literature.
    private func buildTuplets() {
        tuplets = []
        var byVoice: [[Int]: [Int]] = [:]
        for (i, e) in events.enumerated() { byVoice[[e.staff, e.voice], default: []].append(i) }
        for key in byVoice.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let list = byVoice[key] else { continue }
            var current: [Int] = []
            var ratio: Tuplet?
            var sum = Fraction.zero
            func close() {
                if let r = ratio, !current.isEmpty {
                    tuplets.append(TupletGroup(events: current, number: r.actual))
                    for idx in current { events[idx].tupletGroup = tuplets.count - 1 }
                }
                current = []
                ratio = nil
                sum = .zero
            }
            for idx in list {
                let e = events[idx]
                guard let t = e.event.value.tuplet, e.visible else { close(); continue }
                if let r = ratio, r != t || (current.last.map { events[$0].measure } ?? e.measure) != e.measure { close() }
                ratio = t
                current.append(idx)
                sum += e.event.duration
                let factor = t.actual / max(1, Fraction.gcdPublic(t.actual, t.normal))
                if factor <= 1 || sum.denominator % factor != 0 { close() }
            }
            close()
        }
    }

    /// ties: Head with `tieStart` → next event of the same voice with the same MIDI pitch and `tieStop`. If
    /// the target is missing, a short, open arc is created.
    private func buildTies() {
        ties = []
        var byVoice: [[Int]: [Int]] = [:]
        for (i, e) in events.enumerated() where !e.isRest { byVoice[[e.staff, e.voice], default: []].append(i) }
        for (_, list) in byVoice {
            for (n, idx) in list.enumerated() {
                for (h, head) in events[idx].heads.enumerated() where head.head.tieStart {
                    var pair = TiePair(startEvent: idx, startHead: h)
                    if n + 1 < list.count {
                        let next = list[n + 1]
                        if let eh = events[next].heads.firstIndex(where: {
                            $0.head.pitch.midi == head.head.pitch.midi && $0.head.tieStop
                        }) ?? events[next].heads.firstIndex(where: { $0.head.pitch.midi == head.head.pitch.midi }) {
                            pair.endEvent = next
                            pair.endHead = eh
                        }
                    }
                    ties.append(pair)
                }
            }
        }
    }

    // MARK: Columns and spacing

    /// Ideal width for a timeline (sp): logarithmic according to duration (sixteenths 2.4 · eighths 3.6 ·
    /// quarters 4.8 · halves 6.0 · whole numbers 7.2). Why logarithmic instead of proportional? Proportional
    /// would make whole numbers 16 times as wide as sixteenths — unreadablely narrow or excessively wide. The
    /// log rule (Gourlay) is the usual compromise in short.
    func idealSpace(_ slice: Fraction) -> CGFloat {
        let d = max(slice.doubleValue, 1.0 / 64)
        return max(1.6, CGFloat(2.4 + 1.2 * log2(d * 16))) * max(0.3, options.spacingFactor)
    }

    private func buildColumns() {
        for m in measures.indices {
            var set = Set<Fraction>()
            for idx in measures[m].eventIndices where events[idx].visible { set.insert(events[idx].event.offset) }
            if set.isEmpty {
                for idx in measures[m].eventIndices { set.insert(events[idx].event.offset) }
            }
            let cols = set.sorted()
            measures[m].columns = cols
            for idx in measures[m].eventIndices {
                events[idx].column = cols.firstIndex(of: events[idx].event.offset) ?? 0
            }
            // Clef change: exactly at the start of a measure → before the bar line of the previous measure;
            // in the middle of a measure → before the first column from the change on.
            for (si, staff) in staves.enumerated() {
                for change in staff.clefs.dropFirst() where change.offset >= measures[m].offset && change.offset < measures[m].end {
                    if change.offset == measures[m].offset && m > 0 {
                        let before = staff.clefs.last(where: { $0.offset < change.offset })?.clef
                        if before != change.clef { measures[m - 1].trailingClefChanges.append((si, change.clef)) }
                        continue
                    }
                    guard let col = cols.firstIndex(where: { $0 >= change.offset }) else { continue }
                    measures[m].clefChanges[col, default: []].append((si, change.clef))
                }
            }
        }
        // Only now the distances: A change at the start of the tacking broadens the PREVIOUS measure.
        for m in measures.indices { computeSpacing(m) }
    }

    /// Place for key change in front of the bar line (sp).
    func trailingClefWidth(_ m: Int) -> CGFloat {
        let changes = measures[m].trailingClefChanges
        guard !changes.isEmpty else { return 0 }
        return (changes.map { font.metrics(SMuFLGlyph.clef($0.clef, change: true)).width }.max() ?? 0) + 0.6
    }

    private func computeSpacing(_ m: Int) {
        let cols = measures[m].columns
        var left = [CGFloat](repeating: 0.6, count: cols.count)
        var right = [CGFloat](repeating: 0.6, count: cols.count)
        var nameHalf = [CGFloat](repeating: 0, count: cols.count)
        var chordWidth = [CGFloat?](repeating: nil, count: cols.count)
        var onlyWholeRests = !cols.isEmpty
        for idx in measures[m].eventIndices where events[idx].visible {
            let e = events[idx]
            left[e.column] = max(left[e.column], e.leftExtent)
            right[e.column] = max(right[e.column], e.rightExtent)
            if !e.wholeMeasureRest { onlyWholeRests = false }
            if options.noteNames == .belowNote && !e.isRest {
                let w = e.heads.map { noteNameWidth($0.head.pitch) }.max() ?? 0
                nameHalf[e.column] = max(nameHalf[e.column], w / 2)
            }
            if options.showChordSymbols, let c = e.event.chordSymbol, !c.isEmpty {
                chordWidth[e.column] = max(chordWidth[e.column] ?? 0, chordSymbolWidth(c))
            }
        }
        for (col, changes) in measures[m].clefChanges {
            let w = changes.map { font.metrics(SMuFLGlyph.clef($0.clef, change: true)).width }.max() ?? 0
            left[col] += w + 0.4
        }
        measures[m].columnLeft = left
        measures[m].columnRight = right
        measures[m].centerColumn = onlyWholeRests || (config.centerSingleColumn && cols.count == 1)

        if cols.isEmpty {
            measures[m].lead = 0
            measures[m].gaps = [Gap(ideal: options.minimumMeasureWidth, minimum: options.minimumMeasureWidth * 0.5)]
        } else {
            var lead = 0.9 + left[0]
            if measures[m].startsWithRepeat { lead += repeatSignWidth() + 0.4 }
            measures[m].lead = lead
            var gaps: [Gap] = []
            for i in cols.indices {
                let isLast = i == cols.count - 1
                let slice = isLast ? max(measures[m].end - cols[i], Fraction(1, 64)) : cols[i + 1] - cols[i]
                if isLast {
                    let minimum = right[i] + 0.9
                    gaps.append(Gap(ideal: max(idealSpace(slice) - 1.5, minimum), minimum: minimum))
                } else {
                    var minimum = right[i] + left[i + 1] + 0.45
                    if options.noteNames == .belowNote { minimum = max(minimum, nameHalf[i] + nameHalf[i + 1] + 0.5) }
                    gaps.append(Gap(ideal: max(idealSpace(slice), minimum), minimum: minimum))
                }
            }
            // Chord symbols must not touch each other: distance to the next symbol in time.
            for i in cols.indices {
                guard let w = chordWidth[i] else { continue }
                let next = (i + 1..<cols.count).first { chordWidth[$0] != nil }
                let range = i..<(next ?? cols.count)
                let need = w + 0.8 - (next == nil ? 1.4 : 0)
                let have = range.reduce(CGFloat(0)) { $0 + gaps[$1].ideal }
                if have < need {
                    let factor = need / max(have, 0.01)
                    for k in range { gaps[k].ideal *= factor; gaps[k].minimum = max(gaps[k].minimum, gaps[k].ideal * 0.85) }
                }
            }
            measures[m].gaps = gaps
            let natural = lead + gaps.reduce(0) { $0 + $1.ideal }
            if natural < options.minimumMeasureWidth {
                let stretch = gaps.reduce(0) { $0 + $1.ideal }
                let factor = (options.minimumMeasureWidth - lead) / max(stretch, 0.01)
                for k in measures[m].gaps.indices { measures[m].gaps[k].ideal *= factor }
            }
        }
        let tw = trailingClefWidth(m)
        if tw > 0, let last = measures[m].gaps.indices.last {
            measures[m].gaps[last].ideal += tw
            measures[m].gaps[last].minimum += tw
        }
        measures[m].prefixWidth = prefixWidth(m)
    }

    func noteNameText(_ p: SpelledPitch) -> String { options.noteNaming.letterName(p) }
    var noteNameSize: CGFloat { 1.35 * sp }
    var chordSymbolSize: CGFloat { 1.5 * sp }

    func noteNameWidth(_ p: SpelledPitch) -> CGFloat {
        font.shape(noteNameText(p), font: .noteName, size: noteNameSize).width / sp
    }

    func chordSymbolText(_ s: String) -> String {
        // "F#m7" → "F♯m7", "Bb" → "B♭": only the sharp sign directly after the root note (and after "/").
        var out = ""
        var previous: Character?
        for ch in s {
            if let p = previous, "ABCDEFGH".contains(p) {
                if ch == "#" { out.append("♯"); previous = ch; continue }
                if ch == "b" { out.append("♭"); previous = ch; continue }
            }
            out.append(ch)
            previous = ch
        }
        return out
    }

    func chordSymbolWidth(_ s: String) -> CGFloat {
        font.shape(chordSymbolText(s), font: .chordSymbol, size: chordSymbolSize).width / sp
    }
}

extension Fraction {
    static func gcdPublic(_ a: Int, _ b: Int) -> Int {
        var (a, b) = (abs(a), abs(b))
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }
}
