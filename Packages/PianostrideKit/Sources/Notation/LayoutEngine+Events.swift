import CoreGraphics
import Foundation
import MusicCore

/// Symbolic elements for events (staff-local, y = 0 on the top line).
extension LayoutEngine {
    // MARK: Notes and rests

    func eventElements(_ idx: Int, ctx: SystemContext) -> [LayoutElement] {
        let e = events[idx]
        let id = e.event.id
        let s = e.staff
        guard let ex = ctx.eventX[idx] else { return [] }
        var out: [LayoutElement] = []

        if e.isRest {
            let base: BaseValue = e.wholeMeasureRest ? .whole : e.event.value.base
            let g = SMuFLGlyph.rest(for: base)
            let m = font.metrics(g)
            let gx = ex - (m.southWest.x + m.width / 2) * sp
            out.append(glyph(g, x: gx, y: staffY(e.restPosition), role: .rest, eventID: id, staff: s, hand: e.hand))
            for p in e.dotPositions {
                for d in 0..<e.event.value.dots {
                    out.append(glyph(.augmentationDot, x: gx + (m.northEast.x + 0.3 + CGFloat(d) * 0.5) * sp,
                                     y: staffY(p), role: .augmentationDot, eventID: id, staff: s, hand: e.hand))
                }
            }
            return out
        }

        // ledger lines first (lie under the heads).
        let ext = eng.legerLineExtension * sp
        let legerT = eng.legerLineThickness * sp
        let positions = e.heads.map(\.position)
        if let lo = positions.min(), lo <= -2 {
            var p = -2
            while p >= lo {
                let covered = e.heads.filter { $0.position <= p }
                if let l = covered.map(\.x).min(), let r = covered.map({ $0.x + $0.width }).max() {
                    out.append(line(from: CGPoint(x: ex + l * sp - ext, y: staffY(p)),
                                    to: CGPoint(x: ex + r * sp + ext, y: staffY(p)),
                                    thickness: legerT, role: .ledgerLine, eventID: id, staff: s, hand: e.hand))
                }
                p -= 2
            }
        }
        if let hi = positions.max(), hi >= 10 {
            var p = 10
            while p <= hi {
                let covered = e.heads.filter { $0.position >= p }
                if let l = covered.map(\.x).min(), let r = covered.map({ $0.x + $0.width }).max() {
                    out.append(line(from: CGPoint(x: ex + l * sp - ext, y: staffY(p)),
                                    to: CGPoint(x: ex + r * sp + ext, y: staffY(p)),
                                    thickness: legerT, role: .ledgerLine, eventID: id, staff: s, hand: e.hand))
                }
                p += 2
            }
        }

        // Stem and tail.
        if e.hasStem, let sx = ctx.stemX[idx], let yEnd = ctx.stemEnd[idx] {
            let t = eng.stemThickness * sp
            let far = e.stemUp ? e.minPosition : e.maxPosition
            let anchorY = e.stemUp ? (font.anchor("stemUpSE", of: e.headGlyph)?.y ?? 0.168)
                                   : (font.anchor("stemDownNW", of: e.headGlyph)?.y ?? -0.168)
            let yStart = staffY(far) - anchorY * sp
            out.append(line(from: CGPoint(x: sx, y: yStart), to: CGPoint(x: sx, y: yEnd), thickness: t,
                            role: .stem, eventID: id, staff: s, hand: e.hand))
            if e.beamGroup == nil, let fg = SMuFLGlyph.flag(for: e.event.value.base, stemUp: e.stemUp) {
                let a = font.anchor(e.stemUp ? "stemUpNW" : "stemDownSW", of: fg) ?? .zero
                out.append(glyph(fg, x: sx - t / 2 - a.x * sp, y: yEnd + a.y * sp, role: .flag, eventID: id,
                                 staff: s, hand: e.hand))
            }
        }

        // Head (possibly with note names on the head).
        let hm = font.metrics(e.headGlyph)
        for head in e.heads {
            let key = NoteKey(eventID: id, pitch: head.head.pitch)
            let left = ex + head.x * sp
            let y = staffY(head.position)
            out.append(glyph(e.headGlyph, x: left - hm.southWest.x * sp, y: y, role: .notehead, eventID: id,
                             note: key, staff: s, hand: head.hand))
            if options.noteNames == .inNotehead {
                out.append(noteNameInHead(head, center: CGPoint(x: left + head.width * sp / 2, y: y),
                                          filled: e.headGlyph == .noteheadBlack, key: key, staff: s))
            }
        }

        // Accidentals.
        for a in e.accidentals where e.heads.indices.contains(a.headIndex) {
            let head = e.heads[a.headIndex]
            out.append(glyph(a.glyph, x: ex + a.x * sp, y: staffY(a.position), role: .accidental, eventID: id,
                             note: NoteKey(eventID: id, pitch: head.head.pitch), staff: s, hand: head.hand))
        }

        // Extension points to the right of the heads, in the spaces between them.
        if !e.dotPositions.isEmpty {
            for p in e.dotPositions {
                for d in 0..<e.event.value.dots {
                    out.append(glyph(.augmentationDot, x: ex + (e.dotX + CGFloat(d) * 0.5) * sp, y: staffY(p),
                                     role: .augmentationDot, eventID: id, staff: s, hand: e.hand))
                }
            }
        }
        return out
    }

    /// Note name inside the notehead: white on a black head, black inside a hollow head; names with several
    /// characters (“C♯”) are shrunk to the width of the head.
    func noteNameInHead(_ head: PHead, center: CGPoint, filled: Bool, key: NoteKey, staff: Int) -> LayoutElement {
        let name = noteNameText(head.head.pitch)
        var size = 0.92 * sp
        let maxWidth = head.width * sp * (filled ? 0.86 : 0.7)
        let w = font.shape(name, font: .noteNameInHead, size: size).width
        if w > maxWidth, w > 0 { size *= maxWidth / w }
        let cap = font.shape(name, font: .noteNameInHead, size: size).capHeight
        return text(name, font: .noteNameInHead, size: size, x: center.x, baseline: center.y + cap / 2,
                    align: .center, role: .noteName, eventID: key.eventID, note: key, staff: staff,
                    hand: head.hand, inverted: filled)
    }

    // MARK: Tuplets

    /// Number at the beam if the group forms exactly one beam; otherwise a bracket with a number outside the
    /// staff (quarter-note triplets, triplets with rests).
    func tupletElements(_ ti: Int, ctx: SystemContext) -> [LayoutElement] {
        let group = tuplets[ti]
        let list = group.events.filter { events[$0].visible }
        guard let firstIdx = list.first, let lastIdx = list.last else { return [] }
        let digits = SMuFLGlyph.digits(group.number, table: SMuFLGlyph.tupletDigits)
        let scale: CGFloat = 0.72
        let digitHeight = (font.metrics(digits.first ?? .tuplet3).northEast.y) * scale * sp
        let ids = list.map { events[$0].event.id }
        let staff = events[firstIdx].staff
        var out: [LayoutElement] = []

        if let b = events[firstIdx].beamGroup, Set(beamGroups[b].events) == Set(list),
           let sx0 = ctx.stemX[firstIdx], let sx1 = ctx.stemX[lastIdx],
           let e0 = ctx.stemEnd[firstIdx], let e1 = ctx.stemEnd[lastIdx] {
            let up = beamGroups[b].stemUp
            let xm = (sx0 + sx1) / 2
            let ym = (e0 + e1) / 2
            let baseline = up ? ym - 0.4 * sp : ym + 0.4 * sp + digitHeight
            out += digitElements(digits, centerX: xm, y: baseline, role: .tupletNumber, scale: scale,
                                 eventID: ids.first, related: ids, staff: staff)
            return out
        }

        let notes = list.filter { !events[$0].isRest }
        let upCount = notes.filter { events[$0].stemUp }.count
        let up = notes.isEmpty || upCount * 2 >= notes.count
        var extreme: CGFloat = up ? .greatestFiniteMagnitude : -.greatestFiniteMagnitude
        for idx in list {
            let e = events[idx]
            var y: CGFloat
            if e.isRest {
                let m = font.metrics(SMuFLGlyph.rest(for: e.event.value.base))
                y = up ? staffY(e.restPosition) - m.northEast.y * sp : staffY(e.restPosition) - m.southWest.y * sp
            } else {
                y = up ? staffY(e.maxPosition) - 0.5 * sp : staffY(e.minPosition) + 0.5 * sp
                if e.hasStem, e.stemUp == up, let se = ctx.stemEnd[idx] { y = up ? min(y, se) : max(y, se) }
            }
            extreme = up ? min(extreme, y) : max(extreme, y)
        }
        let by = up ? min(extreme - 0.9 * sp, -0.9 * sp) : max(extreme + 0.9 * sp, 4.9 * sp)
        func leftEdge(_ idx: Int) -> CGFloat {
            let e = events[idx]
            let ex = ctx.eventX[idx] ?? 0
            return ex + (e.isRest ? -0.55 : (e.heads.map(\.x).min() ?? -0.59)) * sp
        }
        func rightEdge(_ idx: Int) -> CGFloat {
            let e = events[idx]
            let ex = ctx.eventX[idx] ?? 0
            var r = ex + (e.isRest ? 0.55 : (e.heads.map { $0.x + $0.width }.max() ?? 0.59)) * sp
            if e.hasStem, e.stemUp, let sx = ctx.stemX[idx] { r = max(r, sx + eng.stemThickness * sp / 2) }
            return r
        }
        let xl = leftEdge(firstIdx)
        let xr = rightEdge(lastIdx)
        let xm = (xl + xr) / 2
        let numberWidth = digitsWidth(digits) * scale * sp
        let gap = numberWidth / 2 + 0.3 * sp
        let t = eng.tupletBracketThickness * sp
        let hook: CGFloat = (up ? 1 : -1) * 0.6 * sp
        let hand = events[firstIdx].hand
        if xr - xl > numberWidth + 1.2 * sp {
            out.append(line(from: CGPoint(x: xl, y: by + hook), to: CGPoint(x: xl, y: by), thickness: t,
                            role: .tupletBracket, eventID: ids.first, staff: staff, hand: hand))
            out.append(line(from: CGPoint(x: xl, y: by), to: CGPoint(x: xm - gap, y: by), thickness: t,
                            role: .tupletBracket, eventID: ids.first, staff: staff, hand: hand))
            out.append(line(from: CGPoint(x: xm + gap, y: by), to: CGPoint(x: xr, y: by), thickness: t,
                            role: .tupletBracket, eventID: ids.first, staff: staff, hand: hand))
            out.append(line(from: CGPoint(x: xr, y: by), to: CGPoint(x: xr, y: by + hook), thickness: t,
                            role: .tupletBracket, eventID: ids.first, staff: staff, hand: hand))
            for i in out.indices { out[i].relatedEventIDs = ids }
        }
        out += digitElements(digits, centerX: xm, y: by + digitHeight / 2, role: .tupletNumber, scale: scale,
                             eventID: ids.first, related: ids, staff: staff)
        return out
    }

    // MARK: Ties

    /// Direction of the tie: by voice if there are two voices, opposite the stem for single notes, for chords
    /// the upper half upwards and the lower half downwards.
    func tieCurvesUp(_ e: PEvent, head h: Int) -> Bool {
        if e.multiVoice { return e.voice % 2 == 0 }
        let n = e.heads.count
        if n <= 1 { return !e.stemUp }
        if n % 2 == 1 && h == n / 2 { return !e.stemUp }
        return h >= n / 2
    }

    func tieElements(staff: Int, system: Int, ctx: SystemContext, systemOfEvent: [Int], contentLeft: CGFloat,
                     systemRight: CGFloat) -> [LayoutElement] {
        var out: [LayoutElement] = []
        for pair in ties {
            let start = events[pair.startEvent]
            guard start.staff == staff, start.visible, start.heads.indices.contains(pair.startHead) else { continue }
            let up = tieCurvesUp(start, head: pair.startHead)
            let dir: CGFloat = up ? -1 : 1
            let chord = start.heads.count > 1
            let startSystem = systemOfEvent[pair.startEvent]
            let endSystem = pair.endEvent.map { systemOfEvent[$0] }
            let ids = [start.event.id] + (pair.endEvent.map { [events[$0].event.id] } ?? [])

            func startPoint() -> CGPoint? {
                guard let c = ctx.headCenters[pair.startEvent]?[safe: pair.startHead] else { return nil }
                let hw = start.heads[pair.startHead].width * sp / 2
                if chord {
                    var x = c.x + hw + 0.15 * sp
                    if start.event.value.dots > 0, let ex = ctx.eventX[pair.startEvent] {
                        // Start behind the points, otherwise the arc will cut them.
                        x = max(x, ex + (start.dotX + CGFloat(start.event.value.dots) * 0.5 + 0.1) * sp)
                    }
                    return CGPoint(x: x, y: c.y + dir * 0.15 * sp)
                }
                return CGPoint(x: c.x + hw * 0.5, y: c.y + dir * 0.6 * sp)
            }
            func endPoint() -> CGPoint? {
                guard let ee = pair.endEvent, let eh = pair.endHead,
                      let c = ctx.headCenters[ee]?[safe: eh] else { return nil }
                let hw = events[ee].heads[safe: eh].map { $0.width * sp / 2 } ?? 0.59 * sp
                if chord { return CGPoint(x: c.x - hw - 0.15 * sp, y: c.y + dir * 0.15 * sp) }
                return CGPoint(x: c.x - hw * 0.5, y: c.y + dir * 0.6 * sp)
            }

            if startSystem == system {
                guard let a = startPoint() else { continue }
                var b: CGPoint
                if let es = endSystem, es == system, let p = endPoint() {
                    b = p
                } else if endSystem != nil {
                    b = CGPoint(x: systemRight - 0.4 * sp, y: a.y)
                } else {
                    b = CGPoint(x: a.x + 2 * sp, y: a.y)
                }
                if b.x - a.x < 0.8 * sp { b.x = a.x + 0.8 * sp }
                out.append(tie(from: a, to: b, up: up, eventID: start.event.id, related: ids, staff: staff,
                               hand: start.heads[pair.startHead].hand))
            } else if let es = endSystem, es == system, startSystem < system, let b = endPoint() {
                let a = CGPoint(x: max(contentLeft, b.x - 3 * sp), y: b.y)
                guard b.x - a.x >= 0.8 * sp else { continue }
                out.append(tie(from: a, to: b, up: up, eventID: pair.endEvent.map { events[$0].event.id },
                               related: ids, staff: staff, hand: start.heads[pair.startHead].hand))
            }
        }
        return out
    }

    // MARK: Fingerings

    /// Fingering of the right hand above, of the left hand below the notes (by voice if there are two),
    /// beyond stem/beam and always outside the staff lines. Why not right at the head inside the staff?
    /// Digits on staff lines are hard to read for beginners; a calm row of digits above or below the system
    /// is what common piano methods print.
    func fingeringElements(_ idx: Int, ctx: SystemContext, avoiding existing: [LayoutElement]) -> [LayoutElement] {
        guard options.showFingerings else { return [] }
        let e = events[idx]
        guard !e.isRest, let ex = ctx.eventX[idx] else { return [] }
        let fingered = e.heads.enumerated().compactMap { h, head -> (Int, Int)? in
            guard let f = head.head.finger, (0...5).contains(f) else { return nil }
            return (h, f)
        }
        guard !fingered.isEmpty else { return [] }
        let hand = e.heads.first?.hand ?? e.hand
        let above = e.multiVoice ? e.voice % 2 == 0 : hand == .right
        let scale: CGFloat = 0.95
        let digitHeight = 1.03 * scale * sp
        let step = digitHeight + 0.12 * sp
        let blockers = existing.filter { [.stem, .beam, .flag, .tupletNumber, .tupletBracket, .tie].contains($0.role)
            && $0.bounds.maxX > ex - 0.8 * sp && $0.bounds.minX < ex + 0.8 * sp }
        var out: [LayoutElement] = []
        if above {
            var edge = staffY(e.maxPosition) - 0.5 * sp
            if e.hasStem, e.stemUp, let se = ctx.stemEnd[idx] { edge = min(edge, se) }
            if let b = blockers.map(\.bounds.minY).min() { edge = min(edge, b) }
            // The digit needs more air over a stem than over a head: With 0.35 sp, a "1" could be read over
            // an upward-curved stem as its extension.
            let gap: CGFloat = edge < staffY(e.maxPosition) - 0.5 * sp - 0.01 ? 0.6 : 0.35
            var baseline = min(edge - gap * sp, -0.45 * sp)
            for (h, f) in fingered {
                out.append(fingeringDigit(f, x: ex, baseline: baseline, scale: scale, e: e, head: h))
                baseline -= step
            }
        } else {
            var edge = staffY(e.minPosition) + 0.5 * sp
            if e.hasStem, !e.stemUp, let se = ctx.stemEnd[idx] { edge = max(edge, se) }
            if let b = blockers.map(\.bounds.maxY).max() { edge = max(edge, b) }
            let gap: CGFloat = edge > staffY(e.minPosition) + 0.5 * sp + 0.01 ? 0.6 : 0.35
            var top = max(edge + gap * sp, 4.45 * sp)
            for (h, f) in fingered.reversed() {
                out.append(fingeringDigit(f, x: ex, baseline: top + digitHeight, scale: scale, e: e, head: h))
                top += step
            }
        }
        return out
    }

    private func fingeringDigit(_ finger: Int, x: CGFloat, baseline: CGFloat, scale: CGFloat, e: PEvent,
                                head h: Int) -> LayoutElement {
        let g = SMuFLGlyph.fingeringDigits[finger]
        let m = font.metrics(g)
        let gx = x - (m.southWest.x + m.width / 2) * sp * scale
        let head = e.heads[h]
        return glyph(g, x: gx, y: baseline, role: .fingering, scale: scale, eventID: e.event.id,
                     note: NoteKey(eventID: e.event.id, pitch: head.head.pitch), staff: e.staff, hand: head.hand)
    }

    // MARK: Lines under the system (note names, dynamics)

    func rowElements(staff: Int, events list: [Int], ctx: SystemContext, existing: [LayoutElement]) -> [LayoutElement] {
        var out: [LayoutElement] = []
        let ignored: Set<ElementRole> = [.staffLine, .clef, .keySignature, .timeSignature]
        var lowest = max(4 * sp, existing.filter { !ignored.contains($0.role) }.map(\.bounds.maxY).max() ?? 0)

        if options.noteNames == .belowNote {
            let size = noteNameSize
            let sample = font.shape("H", font: .noteName, size: size)
            let lineHeight = (sample.ascent + sample.descent) * 1.05
            let firstBaseline = max(4 * sp + 1.0 * sp, lowest + 0.5 * sp) + sample.ascent
            // In each column, all the notes of all the voices, from top to bottom, without duplicates.
            var byColumn: [[Int]: [(pitch: SpelledPitch, eventID: Int, hand: Hand, x: CGFloat)]] = [:]
            for idx in list where !events[idx].isRest {
                let e = events[idx]
                let x = ctx.columnX[idx] ?? 0
                for head in e.heads {
                    byColumn[[e.measure, e.column], default: []].append((head.head.pitch, e.event.id, head.hand, x))
                }
            }
            var maxY = lowest
            for (_, entries) in byColumn {
                var seen = Set<SpelledPitch>()
                let sorted = entries.sorted { $0.pitch > $1.pitch }.filter { seen.insert($0.pitch).inserted }
                for (i, n) in sorted.enumerated() {
                    let el = text(noteNameText(n.pitch), font: .noteName, size: size, x: n.x,
                                  baseline: firstBaseline + CGFloat(i) * lineHeight, align: .center, role: .noteName,
                                  eventID: n.eventID, note: NoteKey(eventID: n.eventID, pitch: n.pitch),
                                  staff: staff, hand: n.hand)
                    maxY = max(maxY, el.bounds.maxY)
                    out.append(el)
                }
            }
            lowest = maxY
        }

        if options.showDynamics {
            let baseline = max(4 * sp + 2.8 * sp, lowest + 2.3 * sp)
            for idx in list {
                let e = events[idx]
                guard let d = e.event.dynamic, let ex = ctx.eventX[idx] else { continue }
                let g = SMuFLGlyph.dynamic(d)
                let m = font.metrics(g)
                out.append(glyph(g, x: ex - (m.southWest.x + m.width / 2) * sp, y: baseline, role: .dynamic,
                                 eventID: e.event.id, staff: staff, hand: e.hand))
            }
        }
        return out
    }

    // MARK: System-wide Elements

    /// Brace, line at the start of the system, bar lines (drawn through in the grand staff) and repeat signs.
    /// Coordinates are already system-local (staves offset).
    func systemDecorations(measureList: [Int], slots: [MeasureSlot], left: CGFloat, top: CGFloat, bottom: CGFloat,
                           tops: [CGFloat]) -> [LayoutElement] {
        var out: [LayoutElement] = []
        let half = eng.staffLineThickness * sp / 2
        let y0 = top - half
        let y1 = bottom + half
        let thin = eng.thinBarlineThickness * sp
        let thick = eng.thickBarlineThickness * sp
        let multi = tops.count > 1
        if multi {
            let height = bottom - top
            let stretchY = height / (4 * sp)
            let stretch = CGSize(width: min(stretchY * 0.8, 3.2), height: stretchY)
            let bm = font.metrics(.brace)
            let bx = left - 0.35 * sp - bm.width * sp * stretch.width
            out.append(glyph(.brace, x: bx, y: bottom, role: .brace, stretch: stretch))
            out.append(line(from: CGPoint(x: left + thin / 2, y: y0), to: CGPoint(x: left + thin / 2, y: y1),
                            thickness: thin, role: .barline))
        }
        guard config.showBarlines else { return out }
        func vline(_ x: CGFloat, _ w: CGFloat) {
            out.append(line(from: CGPoint(x: x, y: y0), to: CGPoint(x: x, y: y1), thickness: w, role: .barline))
        }
        func dots(_ x: CGFloat) {
            for t in tops {
                for p in [3, 5] {
                    out.append(glyph(.repeatDot, x: x, y: t + staffY(p), role: .repeatDot))
                }
            }
        }
        let dotW = font.metrics(.repeatDot).width * sp
        for (k, m) in measureList.enumerated() {
            let slot = slots[k]
            let pm = measures[m]
            let last = k == measureList.count - 1
            if pm.startsWithRepeat {
                // Start of repetition: in the middle of the system from the bar line, at the beginning of the
                // system after the head.
                let x = k == 0 ? slot.contentStartX : slot.startX
                vline(x + thick / 2, thick)
                let tx = x + thick + eng.thinThickBarlineSeparation * sp
                vline(tx + thin / 2, thin)
                dots(tx + thin + eng.repeatBarlineDotSeparation * sp)
            }
            let x = slot.endX
            switch pm.barline {
            case .regular:
                vline(x - thin / 2, thin)
            case .double:
                vline(x - thin / 2, thin)
                vline(x - thin - eng.barlineSeparation * sp - thin / 2, thin)
            case .final:
                vline(x - thick / 2, thick)
                vline(x - thick - eng.thinThickBarlineSeparation * sp - thin / 2, thin)
            case .repeatEnd:
                vline(x - thick / 2, thick)
                let tx = x - thick - eng.thinThickBarlineSeparation * sp - thin
                vline(tx + thin / 2, thin)
                dots(tx - eng.repeatBarlineDotSeparation * sp - dotW)
            case .repeatStart:
                if last || m == measures.count - 1 { vline(x - thin / 2, thin) }
            }
        }
        return out
    }

    /// Chord symbols in a single line above the top staff, aligned to the left with the note head. Same
    /// column in both systems → only once.
    func chordSymbolElements(eventList: [Int], ctx: SystemContext, staff0: [LayoutElement]) -> [LayoutElement] {
        guard options.showChordSymbols else { return [] }
        var seen = Set<[Int]>()
        var items: [(String, CGFloat, Int)] = []
        for idx in eventList.sorted(by: { events[$0].staff < events[$1].staff }) {
            let e = events[idx]
            guard e.visible, let symbol = e.event.chordSymbol?.trimmingCharacters(in: .whitespaces), !symbol.isEmpty,
                  let cx = ctx.columnX[idx], seen.insert([e.measure, e.column]).inserted else { continue }
            items.append((chordSymbolText(symbol), cx - 0.6 * sp, e.event.id))
        }
        guard !items.isEmpty else { return [] }
        let size = chordSymbolSize
        let sample = font.shape("C", font: .chordSymbol, size: size)
        let topOfStaff = staff0.filter { $0.role != .staffLine }.map(\.bounds.minY).min() ?? 0
        let baseline = min(topOfStaff, -1.0 * sp) - 0.6 * sp - sample.descent
        return items.map {
            text($0.0, font: .chordSymbol, size: size, x: $0.1, baseline: baseline, role: .chordSymbol, eventID: $0.2)
        }
    }

    func measureNumberElements(index: Int, slots: [MeasureSlot], left: CGFloat,
                               staff0: [LayoutElement]) -> [LayoutElement] {
        let size = max(7, 1.2 * sp)
        var targets: [(Int, CGFloat)] = []
        switch options.measureNumbers {
        case .none: return []
        case .systemStart:
            if let first = slots.first, first.number > 1 || index > 0 { targets = [(first.number, left)] }
        case .everyMeasure:
            targets = slots.enumerated().map { k, s in (s.number, k == 0 ? left : s.startX) }
        }
        // Pickups (measure 0) and negative numbers are not counted.
        targets.removeAll { $0.0 <= 0 }
        var out: [LayoutElement] = []
        for (number, x) in targets {
            let label = "\(number)"
            let w = font.shape(label, font: .measureNumber, size: size).width
            let blockers = staff0.filter {
                $0.role != .staffLine && $0.role != .barline && $0.bounds.maxX > x && $0.bounds.minX < x + w
            }
            let top = min(-1.4 * sp, (blockers.map(\.bounds.minY).min() ?? 0) - 0.3 * sp)
            // Georgia has old-style digits (3, 4, 5, 7, 9 fall below the baseline): subtract the descender.
            let descent = font.shape(label, font: .measureNumber, size: size).descent
            out.append(text(label, font: .measureNumber, size: size, x: x, baseline: top - descent, role: .measureNumber))
        }
        return out
    }

    // MARK: Pages

    func paginate(_ built: [BuiltSystem], pageWidth: CGFloat, margins: LayoutInsets) -> LayoutResult {
        let pageHeight = options.pageFormat?.size.height
        let gap = options.pageFormat == nil ? 0 : max(0, options.pageGap)
        var pages: [LayoutPage] = []
        var systems: [LayoutSystem] = []
        var eventPlacements: [Int: EventPlacement] = [:]
        var notePlacements: [NoteKey: NotePlacement] = [:]
        var pageElements: [LayoutElement] = []
        var pageTop: CGFloat = 0
        var cursor = margins.top
        var pageSystemStart = 0
        let labelSize = max(7, 1.3 * sp)
        let footer = pageHeight == nil ? 0 : labelSize * 2

        let title = score.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if options.showTitle && !title.isEmpty {
            let size = max(14, 2.4 * sp)
            let shaped = font.shape(title, font: .title, size: size)
            pageElements.append(text(title, font: .title, size: size, x: pageWidth / 2, baseline: cursor + shaped.ascent,
                                     align: .center, role: .title))
            cursor += shaped.ascent + shaped.descent + 0.4 * sp
            let credits = [score.composer, score.arranger.map { "Arrangement: \($0)" }]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let subSize = max(9, 1.4 * sp)
            for c in credits {
                let s = font.shape(c, font: .subtitle, size: subSize)
                pageElements.append(text(c, font: .subtitle, size: subSize, x: pageWidth - margins.right,
                                         baseline: cursor + s.ascent, align: .right, role: .subtitle))
                cursor += s.ascent + s.descent + 0.2 * sp
            }
            cursor += 2.0 * sp
        }

        func closePage() {
            let height = pageHeight ?? 0
            pages.append(LayoutPage(index: pages.count, frame: CGRect(x: 0, y: pageTop, width: pageWidth, height: height),
                                    systemIndices: pageSystemStart..<systems.count, elements: pageElements))
            pageElements = []
            pageSystemStart = systems.count
        }

        for (i, b) in built.enumerated() {
            let h = b.bounds.height
            if let ph = pageHeight, systems.count > pageSystemStart,
               cursor + h > pageTop + ph - margins.bottom - footer {
                closePage()
                pageTop += ph + gap
                cursor = pageTop + margins.top
            }
            let dy = cursor - b.bounds.minY
            let pageIndex = pages.count
            let elements = b.elements.map { $0.offsetBy(dx: 0, dy: dy) }
            for var e in b.events {
                e.pageIndex = pageIndex
                e.frame = e.frame.offsetBy(dx: 0, dy: dy)
                eventPlacements[e.eventID] = e
            }
            for var n in b.notes {
                n.center.y += dy
                n.frame = n.frame.offsetBy(dx: 0, dy: dy)
                notePlacements[n.key] = n
            }
            systems.append(LayoutSystem(
                index: i, pageIndex: pageIndex, frame: b.bounds.offsetBy(dx: 0, dy: dy),
                staffFrames: b.staffFrames.map { $0.offsetBy(dx: 0, dy: dy) }, measures: b.measures, columns: b.columns,
                elements: elements, clefs: b.clefs, keys: b.keys))
            cursor += h + options.systemSpacing * sp
        }

        let contentBottom = systems.last.map { $0.frame.maxY } ?? cursor
        if pageHeight == nil {
            let height = max(contentBottom, cursor - options.systemSpacing * sp) + margins.bottom
            pages.append(LayoutPage(index: 0, frame: CGRect(x: 0, y: 0, width: pageWidth, height: ceil(height)),
                                    systemIndices: 0..<systems.count, elements: pageElements))
        } else {
            closePage()
        }

        // Page numbers only now, when the page number is fixed.
        if let ph = pageHeight, pages.count > 1 {
            for p in pages.indices {
                let label = "Page \(p + 1) of \(pages.count)"
                let baseline = pages[p].frame.minY + ph - margins.bottom / 2
                pages[p].elements.append(text(label, font: .label, size: labelSize, x: pageWidth / 2, baseline: baseline,
                                              align: .center, role: .pageNumber))
            }
        }
        let docHeight = pages.last.map { $0.frame.maxY } ?? 0
        return LayoutResult(options: options, font: font, staffSpace: sp,
                            size: CGSize(width: pageWidth, height: docHeight), pages: pages, systems: systems,
                            eventPlacements: eventPlacements, notePlacements: notePlacements)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
