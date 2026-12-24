import CoreGraphics
import Foundation
import MusicCore

/// A set system in system-local coordinates (y = 0 on the top line of the first note system); `paginate`
/// moves it to its place in the document.
struct BuiltSystem {
    var elements: [LayoutElement]
    var staffFrames: [CGRect]
    var measures: [MeasureSlot]
    var columns: [ColumnSlot]
    var clefs: [[LayoutSystem.ClefMark]]
    var keys: [LayoutSystem.KeyMark]
    var events: [EventPlacement]
    var notes: [NotePlacement]
    var bounds: CGRect
}

/// Work data when setting up a system (Index = event index in `LayoutEngine.events`).
struct SystemContext {
    var columnX: [Int: CGFloat] = [:]
    /// Center of the unshifted heads including the voice offset.
    var eventX: [Int: CGFloat] = [:]
    var stemX: [Int: CGFloat] = [:]
    /// End of the stem (staff-local).
    var stemEnd: [Int: CGFloat] = [:]
    /// Center of each notehead (staff-local).
    var headCenters: [Int: [CGPoint]] = [:]
}

extension LayoutEngine {
    /// Lays out the prepared score completely.
    func run() -> LayoutResult {
        prepare()
        analyze()
        return assemble()
    }

    func assemble() -> LayoutResult {
        let pageWidth = options.pageFormat?.size.width ?? options.width
        let margins = options.pageFormat?.margins ?? options.margins
        let multiStaff = staves.count > 1
        let left = margins.left + (multiStaff ? 1.6 * sp : 0)
        let availableSp = max(16, (pageWidth - margins.right - left) / sp)
        let plans = breakSystems(available: availableSp)
        var systemOfMeasure = [Int](repeating: 0, count: measures.count)
        for (i, plan) in plans.enumerated() { for m in plan { systemOfMeasure[m] = i } }
        let systemOfEvent = events.map { systemOfMeasure[$0.measure] }
        var built: [BuiltSystem] = []
        for (i, plan) in plans.enumerated() {
            built.append(buildSystem(index: i, measureList: plan, isLast: i == plans.count - 1, left: left,
                                     availableSp: availableSp, systemOfEvent: systemOfEvent))
        }
        var effectiveWidth = pageWidth
        if config.fitToContent && options.pageFormat == nil {
            let right = built.map(\.bounds.maxX).max() ?? pageWidth
            effectiveWidth = min(pageWidth, ceil(right + margins.right))
        }
        return paginate(built, pageWidth: effectiveWidth, margins: margins)
    }

    // MARK: Line breaking

    /// Width a measure counts with in line breaking: some compression (90%) is allowed, but never below the
    /// minimum distances.
    func fitWidth(_ m: Int, first: Bool) -> CGFloat {
        let pm = measures[m]
        let fixed = (first ? 0 : pm.prefixWidth) + pm.lead + barlineWidth(m, lastInSystem: false)
        return fixed + pm.gaps.reduce(0) { $0 + max($1.minimum, $1.ideal * 0.9) }
    }

    /// Greedy from the left: as many measures as (slightly cramped) fit. Why not optimal (Knuth-Plass)?
    /// Beginner pieces have few, similarly wide measures; the gain would be small, and predictability (one
    /// more measure → the break-through is delayed only further) takes precedence.
    func breakSystems(available: CGFloat) -> [[Int]] {
        guard !measures.isEmpty else { return [] }
        if let n = options.measuresPerSystem, n > 0 {
            return stride(from: 0, to: measures.count, by: n).map { Array($0..<min($0 + n, measures.count)) }
        }
        var result: [[Int]] = []
        var current: [Int] = []
        var used: CGFloat = 0
        for m in measures.indices {
            if current.isEmpty {
                used = header(startingAt: m).end + fitWidth(m, first: true)
                current = [m]
                continue
            }
            let w = fitWidth(m, first: false)
            if used + w + courtesyWidth(afterMeasure: m) > available {
                result.append(current)
                current = [m]
                used = header(startingAt: m).end + fitWidth(m, first: true)
            } else {
                current.append(m)
                used += w
            }
        }
        if !current.isEmpty { result.append(current) }
        return balancedLastSystem(result, available: available)
    }

    /// Prevents a nearly empty last line (e.g., 4 + 4 + 1 measures): measures shift from the second-to-last
    /// to the last line until both are about equally full. Only the last two lines remain—all other breaks
    /// stay where the reader knows them from the previous layout.
    func balancedLastSystem(_ systems: [[Int]], available: CGFloat) -> [[Int]] {
        guard systems.count >= 2 else { return systems }
        var prev = systems[systems.count - 2]
        var last = systems[systems.count - 1]
        func width(_ list: [Int]) -> CGFloat {
            guard let first = list.first else { return 0 }
            return header(startingAt: first).end + fitWidth(first, first: true)
                + list.dropFirst().reduce(0) { $0 + fitWidth($1, first: false) }
        }
        while prev.count - last.count >= 2, let moved = prev.last {
            let candidate = [moved] + last
            guard width(candidate) <= available else { break }
            prev.removeLast()
            last = candidate
        }
        var out = systems
        out[out.count - 2] = prev
        out[out.count - 1] = last
        return out
    }

    // MARK: Lay out a system

    func buildSystem(index: Int, measureList: [Int], isLast: Bool, left: CGFloat, availableSp: CGFloat,
                     systemOfEvent: [Int]) -> BuiltSystem {
        let head = header(startingAt: measureList[0])

        // 1. Horizontal distribution (justified).
        var fixedSum: CGFloat = 0
        var idealSum: CGFloat = 0
        var minSum: CGFloat = 0
        for (k, m) in measureList.enumerated() {
            let pm = measures[m]
            fixedSum += (k == 0 ? 0 : pm.prefixWidth) + pm.lead
                + barlineWidth(m, lastInSystem: k == measureList.count - 1)
            idealSum += pm.gaps.reduce(0) { $0 + $1.ideal }
            minSum += pm.gaps.reduce(0) { $0 + $1.minimum }
        }
        let courtesy = measureList.last.map { courtesyWidth(afterMeasure: $0) } ?? 0
        let target = availableSp - head.end - fixedSum - courtesy
        let natural = head.end + fixedSum + idealSum + courtesy
        // Last line: from 60% natural filling to full width (otherwise it looks broken if the lines above
        // have the same number of measures); it remains short underneath because twice as wide spaces would
        // distort the rhythm visually.
        let justify = !config.fitToContent
            && (!isLast || options.justifyLastSystem || config.centerSingleColumn || natural > availableSp * 0.6)
        func gapWidth(_ g: Gap) -> CGFloat {
            if idealSum <= target && (!justify || idealSum <= 0) { return g.ideal }
            if target >= idealSum { return g.ideal * target / idealSum }
            if target >= minSum && idealSum > minSum {
                return g.minimum + (g.ideal - g.minimum) * (target - minSum) / (idealSum - minSum)
            }
            // Does not even fit with minimum distances (very narrow view): compress to half at most, rather
            // run over the edge than put notes on top of each other.
            return minSum > 0 ? g.minimum * min(1, max(0.5, target / minSum)) : g.minimum
        }

        var slots: [MeasureSlot] = []
        var columns: [ColumnSlot] = []
        var colX: [Int: [CGFloat]] = [:]
        var x = left + head.end * sp
        for (k, m) in measureList.enumerated() {
            let pm = measures[m]
            let startX = x
            if k > 0 { x += pm.prefixWidth * sp }
            let contentStart = x
            x += pm.lead * sp
            var xs: [CGFloat] = []
            if pm.columns.isEmpty {
                x += pm.gaps.reduce(0) { $0 + gapWidth($1) } * sp
            } else {
                for c in pm.columns.indices {
                    xs.append(x)
                    if c < pm.gaps.count { x += gapWidth(pm.gaps[c]) * sp }
                }
            }
            let barW = barlineWidth(m, lastInSystem: k == measureList.count - 1) * sp
            x += barW
            let endX = x
            if pm.centerColumn && xs.count == 1 {
                let repeatLead = pm.startsWithRepeat ? (repeatSignWidth() + 0.4) * sp : 0
                xs[0] = (contentStart + repeatLead + endX - barW) / 2
            }
            colX[m] = xs
            for (c, cx) in xs.enumerated() {
                columns.append(ColumnSlot(offset: pm.columns[c], x: cx, measureIndex: pm.originalIndex))
            }
            slots.append(MeasureSlot(measureIndex: pm.originalIndex, number: pm.info.number, offset: pm.offset,
                                     duration: pm.duration, startX: startX, endX: endX, contentStartX: contentStart))
        }
        // Last bar line; the note lines run further behind any possible warning.
        let barsRight = slots.last?.endX ?? (left + 10 * sp)
        let systemRight = barsRight + courtesy * sp

        // 2. Event positions.
        var ctx = SystemContext()
        let eventList = measureList.flatMap { measures[$0].eventIndices }
        for idx in eventList {
            let e = events[idx]
            let cx = colX[e.measure].flatMap { $0.indices.contains(e.column) ? $0[e.column] : nil } ?? left
            ctx.columnX[idx] = cx
            let ex = cx + e.xShift * sp
            ctx.eventX[idx] = ex
            if e.hasStem { ctx.stemX[idx] = ex + stemOffset(e) * sp }
            if !e.isRest {
                ctx.headCenters[idx] = e.heads.map {
                    CGPoint(x: ex + ($0.x + $0.width / 2) * sp, y: staffY($0.position))
                }
            }
        }
        for idx in eventList where events[idx].hasStem && events[idx].beamGroup == nil {
            ctx.stemEnd[idx] = defaultStemEnd(events[idx])
        }
        var beamElements: [Int: [LayoutElement]] = [:]
        let groupsHere = Set(eventList.compactMap { events[$0].beamGroup })
        for g in groupsHere.sorted() {
            let els = layoutBeam(g, ctx: &ctx)
            if let first = beamGroups[g].events.first { beamElements[events[first].staff, default: []] += els }
        }

        // 3. Each staff on its own (staff-local).
        var staffElements: [[LayoutElement]] = []
        var clefMarks: [[LayoutSystem.ClefMark]] = []
        var keyMarks: [LayoutSystem.KeyMark] = [LayoutSystem.KeyMark(x: left, key: head.key)]
        for (k, m) in measureList.enumerated() where k > 0 && measures[m].keyChange {
            keyMarks.append(LayoutSystem.KeyMark(x: slots[k].startX, key: measures[m].info.key))
        }
        for s in staves.indices {
            var els: [LayoutElement] = []
            let t = eng.staffLineThickness * sp
            for l in 0..<5 where !options.singleLineStaff || l == 2 {
                els.append(line(from: CGPoint(x: left, y: CGFloat(l) * sp), to: CGPoint(x: systemRight, y: CGFloat(l) * sp),
                                thickness: t, role: .staffLine, staff: s))
            }
            let startClef = staves[s].clef(at: measures[measureList[0]].offset)
            var marks = [LayoutSystem.ClefMark(x: left, clef: startClef)]
            if !options.singleLineStaff {
                els.append(glyph(SMuFLGlyph.clef(startClef, change: false), x: left + head.clefX * sp,
                                 y: staffY(startClef.glyphBaselinePosition), role: .clef, staff: s))
            }
            if let kx = head.keyX {
                els += keySignatureElements(head.key, cancelling: head.cancelFrom, clef: startClef, x: left + kx * sp, staff: s)
            }
            if let tx = head.timeX { els += timeSignatureElements(head.time, x: left + tx * sp, staff: s) }

            for (k, m) in measureList.enumerated() {
                let pm = measures[m]
                if k > 0 {
                    var px = slots[k].startX
                    if pm.keyChange && config.showKeySignature {
                        let kw = keySignatureWidth(pm.info.key, cancelling: pm.previousKey)
                        if kw > 0 {
                            px += 0.7 * sp
                            els += keySignatureElements(pm.info.key, cancelling: pm.previousKey,
                                                        clef: staves[s].clef(at: pm.offset), x: px, staff: s)
                            px += kw * sp
                        }
                    }
                    if pm.timeChange && config.showTimeSignature {
                        px += 0.8 * sp
                        els += timeSignatureElements(pm.info.time, x: px, staff: s)
                    }
                }
                for change in pm.trailingClefChanges where change.staff == s {
                    let g = SMuFLGlyph.clef(change.clef, change: true)
                    let barW = barlineWidth(m, lastInSystem: k == measureList.count - 1) * sp
                    let gx = slots[k].endX - barW - (font.metrics(g).width + 0.3) * sp
                    els.append(glyph(g, x: gx, y: staffY(change.clef.glyphBaselinePosition), role: .clef, staff: s))
                    marks.append(LayoutSystem.ClefMark(x: gx, clef: change.clef))
                }
                for (col, changes) in pm.clefChanges.sorted(by: { $0.key < $1.key }) {
                    for change in changes where change.staff == s {
                        if k == 0 && col == 0 && startClef == change.clef { continue }
                        guard let cx = colX[m], cx.indices.contains(col) else { continue }
                        let gx = cx[col] - pm.columnLeft[col] * sp
                        els.append(glyph(SMuFLGlyph.clef(change.clef, change: true), x: gx,
                                         y: staffY(change.clef.glyphBaselinePosition), role: .clef, staff: s))
                        marks.append(LayoutSystem.ClefMark(x: gx, clef: change.clef))
                    }
                }
            }
            if courtesy > 0, let lastM = measureList.last, lastM + 1 < measures.count {
                let next = measures[lastM + 1]
                let clef = staves[s].clef(at: next.offset)
                var px = barsRight
                if next.keyChange && config.showKeySignature {
                    let kw = keySignatureWidth(next.info.key, cancelling: next.previousKey)
                    if kw > 0 {
                        px += 0.7 * sp
                        els += keySignatureElements(next.info.key, cancelling: next.previousKey, clef: clef, x: px, staff: s)
                        px += kw * sp
                    }
                }
                if next.timeChange && config.showTimeSignature {
                    px += 0.8 * sp
                    els += timeSignatureElements(next.info.time, x: px, staff: s)
                }
            }
            clefMarks.append(marks.sorted { $0.x < $1.x })

            let staffEvents = eventList.filter { events[$0].staff == s && events[$0].visible }
            for idx in staffEvents { els += eventElements(idx, ctx: ctx) }
            els += beamElements[s] ?? []
            for tg in Set(staffEvents.compactMap { events[$0].tupletGroup }).sorted() {
                els += tupletElements(tg, ctx: ctx)
            }
            els += tieElements(staff: s, system: index, ctx: ctx, systemOfEvent: systemOfEvent,
                               contentLeft: left + head.end * sp, systemRight: barsRight)
            for idx in staffEvents { els += fingeringElements(idx, ctx: ctx, avoiding: els) }
            els += rowElements(staff: s, events: staffEvents, ctx: ctx, existing: els)
            staffElements.append(els)
        }

        // 4. Note systems between each other: at least `staffSpacing`, more for ledger lines/names.
        let ignoredForSpacing: Set<ElementRole> = [.staffLine]
        func extent(_ els: [LayoutElement]) -> (minY: CGFloat, maxY: CGFloat) {
            let relevant = els.filter { !ignoredForSpacing.contains($0.role) }
            return (min(0, relevant.map(\.bounds.minY).min() ?? 0), max(4 * sp, relevant.map(\.bounds.maxY).max() ?? 0))
        }
        var tops: [CGFloat] = []
        for s in staffElements.indices {
            if s == 0 { tops.append(0); continue }
            let above = extent(staffElements[s - 1])
            let below = extent(staffElements[s])
            let need = (above.maxY - 4 * sp) + (-below.minY) + 1.2 * sp
            tops.append(tops[s - 1] + 4 * sp + max(options.staffSpacing * sp, need))
        }
        var elements: [LayoutElement] = []
        for (s, els) in staffElements.enumerated() {
            elements += els.map { $0.offsetBy(dx: 0, dy: tops[s]) }
        }
        let bottom = (tops.last ?? 0) + 4 * sp

        // 5. System-wide elements: brace, bar lines, chord symbols, measure numbers.
        elements += systemDecorations(measureList: measureList, slots: slots, left: left, top: 0, bottom: bottom,
                                      tops: tops)
        elements += chordSymbolElements(eventList: eventList, ctx: ctx, staff0: staffElements.first ?? [])
        elements += measureNumberElements(index: index, slots: slots, left: left, staff0: elements)

        // 6. Hit-Boxen.
        var eventFrames: [Int: CGRect] = [:]
        var noteFrames: [NoteKey: CGRect] = [:]
        let hitRoles: Set<ElementRole> = [.notehead, .stem, .accidental, .augmentationDot, .flag, .rest]
        for el in elements {
            guard let id = el.eventID, hitRoles.contains(el.role) else { continue }
            eventFrames[id] = eventFrames[id].map { $0.union(el.bounds) } ?? el.bounds
            if el.role == .notehead, let key = el.note {
                noteFrames[key] = noteFrames[key].map { $0.union(el.bounds) } ?? el.bounds
            }
        }
        var eventPlacements: [EventPlacement] = []
        var notePlacements: [NotePlacement] = []
        for idx in eventList where events[idx].visible {
            let e = events[idx]
            let dy = tops[e.staff]
            let ex = ctx.eventX[idx] ?? left
            let frame = (eventFrames[e.event.id] ?? CGRect(x: ex - sp, y: dy, width: 2 * sp, height: 4 * sp))
                .insetBy(dx: -0.3 * sp, dy: -0.3 * sp)
            eventPlacements.append(EventPlacement(
                eventID: e.event.id, systemIndex: index, pageIndex: 0, staffIndex: e.staff, voiceIndex: e.voice,
                measureIndex: measures[e.measure].originalIndex, offset: e.event.offset, x: ex, frame: frame,
                stemUp: e.hasStem ? e.stemUp : nil, isRest: e.isRest))
            for (h, head) in e.heads.enumerated() {
                let key = NoteKey(eventID: e.event.id, pitch: head.head.pitch)
                let c = ctx.headCenters[idx].flatMap { $0.indices.contains(h) ? $0[h] : nil } ?? CGPoint(x: ex, y: 0)
                let center = CGPoint(x: c.x, y: c.y + dy)
                let nf = (noteFrames[key] ?? CGRect(x: center.x - 0.6 * sp, y: center.y - 0.5 * sp, width: 1.2 * sp, height: sp))
                    .insetBy(dx: -0.2 * sp, dy: -0.2 * sp)
                let ledger = head.position <= -2 ? (-head.position) / 2 : (head.position >= 10 ? (head.position - 8) / 2 : 0)
                notePlacements.append(NotePlacement(
                    key: key, systemIndex: index, staffIndex: e.staff, staffPosition: head.position, center: center,
                    frame: nf, hasAccidental: head.accidental != nil, ledgerLines: ledger))
            }
        }

        let staffFrames = tops.map { CGRect(x: left, y: $0, width: systemRight - left, height: 4 * sp) }
        var bounds = staffFrames.reduce(CGRect.null) { $0.union($1) }
        for el in elements { bounds = bounds.union(el.bounds) }
        if let range = config.minimumStaffRange, let first = tops.first, let last = tops.last {
            let top = first + staffY(range.upperBound) - 0.5 * sp
            let bottom = last + staffY(range.lowerBound) + 0.5 * sp
            bounds = bounds.union(CGRect(x: left, y: top, width: max(0, systemRight - left), height: max(0, bottom - top)))
        }
        return BuiltSystem(elements: elements, staffFrames: staffFrames, measures: slots, columns: columns,
                           clefs: clefMarks, keys: keyMarks,
                           events: eventPlacements, notes: notePlacements, bounds: bounds)
    }

    // MARK: Stem

    /// Stem end without beam: 3.5 spaces from the outermost note, extended from the ledger line notes to the
    /// middle line; 32nd/64th longer, so that the flags do not touch the head.
    func defaultStemEnd(_ e: PEvent) -> CGFloat {
        let extra: CGFloat = e.flagCount >= 3 ? CGFloat(e.flagCount - 2) * 0.75 : 0
        let length = (3.5 + extra) * sp
        if e.stemUp { return min(staffY(e.maxPosition) - length, staffY(4)) }
        return max(staffY(e.minPosition) + length, staffY(4))
    }

    // MARK: Beams

    /// Beam placement: Slope from the first and last note (half interval height, no more than 1 space),
    /// horizontal for "hollow" figures; then extend outward so that the shortest stem still has ~3.25 spaces
    /// and ledger line notes reach the midline.
    func layoutBeam(_ gi: Int, ctx: inout SystemContext) -> [LayoutElement] {
        let group = beamGroups[gi]
        let list = group.events
        guard list.count >= 2, let firstIdx = list.first, let lastIdx = list.last else { return [] }
        let up = group.stemUp
        let xs = list.map { ctx.stemX[$0] ?? ctx.eventX[$0] ?? 0 }
        guard let x0 = xs.first, let x1 = xs.last else { return [] }
        let maxBeams = max(1, list.map { events[$0].flagCount }.max() ?? 1)
        let minLength = (3.25 + CGFloat(max(0, maxBeams - 2)) * 0.75) * sp
        func refY(_ i: Int) -> CGFloat { staffY(up ? events[i].maxPosition : events[i].minPosition) }
        let y0 = refY(firstIdx)
        let y1 = refY(lastIdx)
        var rise = (y1 - y0) * 0.5
        rise = max(-sp, min(sp, rise))
        let interior = list.dropFirst().dropLast().map(refY)
        if up, interior.contains(where: { $0 < min(y0, y1) }) { rise = 0 }
        if !up, interior.contains(where: { $0 > max(y0, y1) }) { rise = 0 }
        let dx = x1 - x0
        if dx < 2 * sp { rise = max(-dx * 0.25, min(dx * 0.25, rise)) }
        let slope = dx > 0 ? rise / dx : 0
        var base: CGFloat
        if up {
            base = zip(list, xs).map { refY($0) - minLength - slope * ($1 - x0) }.min() ?? (y0 - minLength)
            let lowest = xs.map { base + slope * ($0 - x0) }.max() ?? base
            if lowest > staffY(4) { base -= lowest - staffY(4) }
        } else {
            base = zip(list, xs).map { refY($0) + minLength - slope * ($1 - x0) }.max() ?? (y0 + minLength)
            let highest = xs.map { base + slope * ($0 - x0) }.min() ?? base
            if highest < staffY(4) { base += staffY(4) - highest }
        }
        for (i, idx) in list.enumerated() { ctx.stemEnd[idx] = base + slope * (xs[i] - x0) }

        let thickness = eng.beamThickness * sp
        let step = (eng.beamThickness + eng.beamSpacing) * sp
        let inward: CGFloat = up ? 1 : -1
        let stemT = eng.stemThickness * sp
        let ids = list.map { events[$0].event.id }
        let hand = events[firstIdx].hand
        let staff = events[firstIdx].staff
        func segment(_ xa: CGFloat, _ xb: CGFloat, level: Int) -> LayoutElement {
            let off = CGFloat(level) * step * inward
            let ya = base + slope * (xa - x0) + off
            let yb = base + slope * (xb - x0) + off
            return polygon([CGPoint(x: xa, y: ya), CGPoint(x: xb, y: yb),
                            CGPoint(x: xb, y: yb + inward * thickness), CGPoint(x: xa, y: ya + inward * thickness)],
                           role: .beam, eventID: ids.first, related: ids, staff: staff, hand: hand)
        }
        var out = [segment(x0 - stemT / 2, x1 + stemT / 2, level: 0)]
        if maxBeams > 1 {
            for level in 1..<maxBeams {
                var k = 0
                while k < list.count {
                    guard events[list[k]].flagCount > level else { k += 1; continue }
                    var j = k
                    while j + 1 < list.count && events[list[j + 1]].flagCount > level { j += 1 }
                    if j > k {
                        out.append(segment(xs[k] - stemT / 2, xs[j] + stemT / 2, level: level))
                    } else {
                        // Individual shorter note in the group: part beams to the corresponding neighbor note
                        // (to the left at the end of the group and after dotted notes, otherwise to the
                        // right).
                        let pointsLeft = k == list.count - 1 || (k > 0 && events[list[k - 1]].event.value.dots > 0)
                        let neighbour = pointsLeft ? xs[k] - xs[max(0, k - 1)] : xs[min(list.count - 1, k + 1)] - xs[k]
                        let stub = min(1.1 * sp, max(0.6 * sp, neighbour * 0.45))
                        out.append(pointsLeft ? segment(xs[k] - stub, xs[k] + stemT / 2, level: level)
                                              : segment(xs[k] - stemT / 2, xs[k] + stub, level: level))
                    }
                    k = j + 1
                }
            }
        }
        return out
    }
}
