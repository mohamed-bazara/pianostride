import CoreGraphics
import Foundation
import MusicCore

/// Starting point of the emergency note.
///
/// Pure functions without state: same score sheet + same options ⇒ same result. The app target holds the
/// `LayoutResult` and only resets it when the score sheet, width, or options change; highlights (current
/// note, correct/incorrect) do not require a new layout.
public enum NotationLayout {
    /// Event ID of the note in the Note Flash (`singleNote`).
    public static let singleNoteEventID = 1

    /// Sets up a full score (screen or, with `options.pageFormat`, pages for PDF/print).
    public static func layout(score: Score, options: LayoutOptions = .screen,
                              font: MusicFont = .bravura) -> LayoutResult {
        LayoutEngine(score: score, options: options, font: font, config: .standard).run()
    }

    /// Note Flash: a system with a key, optional key signature notation, and a large, centrally placed note.
    /// Without a time signature and bar line — it's all about reading the pitch. Accidentals appear
    /// automatically when the note deviates from the key signature.
    public static func singleNote(pitch: SpelledPitch, clef: Clef, key: KeySignature? = nil,
                                  value: NoteValue = .whole, options: LayoutOptions = .noteFlash,
                                  font: MusicFont = .bravura) -> LayoutResult {
        let k = key ?? .cMajor
        let measure = MeasureInfo(number: 1, offset: .zero, time: TimeSignature(4, 4), key: k,
                                  actualDuration: max(value.duration, Fraction(1, 64)))
        let event = VoiceEvent(id: singleNoteEventID, offset: .zero, value: value, notes: [NoteHead(pitch)])
        let score = Score(title: "", measures: [measure],
                          staves: [Staff(clef: clef, hand: clef == .bass ? .left : .right, voices: [Voice(events: [event])])],
                          tempos: [])
        var o = options
        o.showTitle = false
        o.measureNumbers = .none
        o.measuresPerSystem = 1
        var config = EngineConfig()
        config.showTimeSignature = false
        config.showKeySignature = key != nil
        config.showBarlines = false
        config.centerSingleColumn = true
        // Always plan three ledger lines at the bottom and top (E3…F6 in the treble clef, G1…A4 in the
        // bass clef): same sheet size and system position for all common note flash tones.
        config.minimumStaffRange = -7...15
        return LayoutEngine(score: score, options: o, font: font, config: config).run()
    }

    /// Score example from a few measures (explanatory cards, lessons): Width by content (up to
    /// `options.width`), measure and event indices further refer to the original score. `measures` = excerpt
    /// in `score.measures` (nil = all).
    public static func layoutSnippet(score: Score, measures range: Range<Int>? = nil,
                                     options: LayoutOptions = .snippet, showTimeSignature: Bool = true,
                                     font: MusicFont = .bravura) -> LayoutResult {
        var config = EngineConfig()
        config.fitToContent = true
        config.showTimeSignature = showTimeSignature
        var sub = score
        if let r = range {
            let clamped = r.clamped(to: 0..<score.measures.count)
            if !clamped.isEmpty {
                let infos = Array(score.measures[clamped])
                let start = infos.first?.offset ?? .zero
                let end = infos.last?.end ?? start
                sub.measures = infos
                for s in sub.staves.indices {
                    for v in sub.staves[s].voices.indices {
                        sub.staves[s].voices[v].events.removeAll { $0.offset < start || $0.offset >= end }
                    }
                }
                config.measureIndexBase = clamped.lowerBound
            }
        }
        return LayoutEngine(score: sub, options: options, font: font, config: config).run()
    }
}

/// Location of the playback cursor.
public struct CursorPosition: Sendable, Equatable {
    public var systemIndex: Int
    public var pageIndex: Int
    public var x: CGFloat
    /// The top line of the first to the bottom line of the last note system.
    public var top: CGFloat
    public var bottom: CGFloat
}

/// Result of the note: Pages → Systems → Character elements, including positions and hit boxes. All
/// coordinates are in points in the document (y axis downward; pages are stacked on top of each other).
public struct LayoutResult: Sendable {
    public let options: LayoutOptions
    public let font: MusicFont
    /// Actually used line spacing (point).
    public let staffSpace: CGFloat
    /// Size of the entire document (all pages).
    public let size: CGSize
    public let pages: [LayoutPage]
    public let systems: [LayoutSystem]
    public let eventPlacements: [Int: EventPlacement]
    public let notePlacements: [NoteKey: NotePlacement]
    private let measureSystems: [Int: Int]
    private let systemEvents: [[Int]]
    private let systemNotes: [[NoteKey]]

    init(options: LayoutOptions, font: MusicFont, staffSpace: CGFloat, size: CGSize, pages: [LayoutPage],
         systems: [LayoutSystem], eventPlacements: [Int: EventPlacement], notePlacements: [NoteKey: NotePlacement]) {
        self.options = options
        self.font = font
        self.staffSpace = staffSpace
        self.size = size
        self.pages = pages
        self.systems = systems
        self.eventPlacements = eventPlacements
        self.notePlacements = notePlacements
        var ms: [Int: Int] = [:]
        for s in systems { for m in s.measures { ms[m.measureIndex] = s.index } }
        measureSystems = ms
        var se = [[Int]](repeating: [], count: systems.count)
        for (id, p) in eventPlacements where se.indices.contains(p.systemIndex) { se[p.systemIndex].append(id) }
        systemEvents = se
        var sn = [[NoteKey]](repeating: [], count: systems.count)
        for (k, p) in notePlacements where sn.indices.contains(p.systemIndex) { sn[p.systemIndex].append(k) }
        systemNotes = sn
    }

    /// Error loading the score (then only approximate measurements are set).
    public var fontWarning: NotationError? { font.loadError }

    public var isEmpty: Bool { systems.isEmpty }

    /// All sign elements (systems and side elements), optionally only on one side.
    public func elements(onPage page: Int? = nil) -> [LayoutElement] {
        if let page {
            guard pages.indices.contains(page) else { return [] }
            let p = pages[page]
            return p.systemIndices.flatMap { systems[$0].elements } + p.elements
        }
        return systems.flatMap(\.elements) + pages.flatMap(\.elements)
    }

    // MARK: Queries

    /// x-middle of the note head or the pause of an event (document-x).
    public func xPosition(ofEvent id: Int) -> CGFloat? { eventPlacements[id]?.x }

    /// System in which a measure is located (index in `Score.measures`).
    public func systemIndex(ofMeasure index: Int) -> Int? { measureSystems[index] }

    /// Frame of a measure (from left to right bar line, all note systems).
    public func frame(ofMeasure index: Int) -> CGRect? {
        guard let s = measureSystems[index], let slot = systems[s].measures.first(where: { $0.measureIndex == index }),
              let top = systems[s].staffFrames.first?.minY, let bottom = systems[s].staffFrames.last?.maxY else { return nil }
        return CGRect(x: slot.startX, y: top, width: slot.endX - slot.startX, height: bottom - top)
    }

    /// System whose outline contains the point; otherwise the vertically nearest one.
    public func systemIndex(at point: CGPoint) -> Int? {
        guard !systems.isEmpty else { return nil }
        if let hit = systems.first(where: { $0.frame.contains(point) }) { return hit.index }
        return systems.min { distance(point.y, $0.frame) < distance(point.y, $1.frame) }?.index
    }

    private func distance(_ y: CGFloat, _ r: CGRect) -> CGFloat {
        y < r.minY ? r.minY - y : (y > r.maxY ? y - r.maxY : 0)
    }

    /// Collision test: first note heads (the nearest wins), then entire events (stem, pause, points).
    /// `tolerance` increases the hit boxes (default ¼ space).
    public func hitTest(point: CGPoint, tolerance: CGFloat? = nil) -> HitTarget? {
        let tol = tolerance ?? staffSpace * 0.25
        let candidates = systems.filter { $0.frame.insetBy(dx: -tol, dy: -tol).contains(point) }.map(\.index)
        var bestNote: (NotePlacement, CGFloat)?
        for s in candidates {
            for key in systemNotes[s] {
                guard let n = notePlacements[key], n.frame.insetBy(dx: -tol, dy: -tol).contains(point) else { continue }
                let d = hypot(n.center.x - point.x, n.center.y - point.y)
                if d < (bestNote?.1 ?? .greatestFiniteMagnitude) { bestNote = (n, d) }
            }
        }
        if let (n, _) = bestNote, let e = eventPlacements[n.key.eventID] {
            return HitTarget(eventID: e.eventID, note: n.key, systemIndex: e.systemIndex, staffIndex: e.staffIndex,
                             voiceIndex: e.voiceIndex, measureIndex: e.measureIndex)
        }
        var bestEvent: (EventPlacement, CGFloat)?
        for s in candidates {
            for id in systemEvents[s] {
                guard let e = eventPlacements[id], e.frame.insetBy(dx: -tol, dy: -tol).contains(point) else { continue }
                let d = abs(e.x - point.x)
                if d < (bestEvent?.1 ?? .greatestFiniteMagnitude) { bestEvent = (e, d) }
            }
        }
        if let (e, _) = bestEvent {
            return HitTarget(eventID: e.eventID, note: nil, systemIndex: e.systemIndex, staffIndex: e.staffIndex,
                             voiceIndex: e.voiceIndex, measureIndex: e.measureIndex)
        }
        return nil
    }

    /// Click position → musical time (for the editor). Close to a column (< ¾ space) it snaps there,
    /// otherwise it is interpolated linearly between the columns and rounded to `grid`. The result always
    /// lies in the measure that was hit (start ≤ t < end).
    public func offsetForX(system: Int, x: CGFloat, grid: Fraction = Fraction(1, 16)) -> Fraction? {
        guard systems.indices.contains(system) else { return nil }
        let sys = systems[system]
        guard let lastSlot = sys.measures.last else { return nil }
        let slot = sys.measures.first(where: { x < $0.endX }) ?? lastSlot
        let cols = sys.columns.filter { $0.measureIndex == slot.measureIndex }.sorted { $0.x < $1.x }
        if let near = cols.min(by: { abs($0.x - x) < abs($1.x - x) }), abs(near.x - x) <= staffSpace * 0.75 {
            return near.offset
        }
        var points: [(x: CGFloat, t: Double)] = [(slot.contentStartX, slot.offset.doubleValue)]
        points += cols.map { ($0.x, $0.offset.doubleValue) }
        points.append((slot.endX, (slot.offset + slot.duration).doubleValue))
        var value = slot.offset.doubleValue
        if x >= points[points.count - 1].x {
            value = points[points.count - 1].t
        } else if x > points[0].x {
            for i in 1..<points.count where x <= points[i].x {
                let a = points[i - 1], b = points[i]
                let f = b.x > a.x ? Double((x - a.x) / (b.x - a.x)) : 0
                value = a.t + (b.t - a.t) * f
                break
            }
        }
        let g = grid > .zero ? grid : Fraction(1, 16)
        let steps = Int(((value - slot.offset.doubleValue) / g.doubleValue).rounded(.down))
        let maxSteps = max(0, Int(((slot.duration.doubleValue) / g.doubleValue).rounded(.up)) - 1)
        return slot.offset + g * min(max(0, steps), maxSteps)
    }

    /// y (and optionally x for key/key signature changes) → line/interval and pitch. Without `system`, the
    /// system that is closest vertically is used.
    public func staffPosition(forY y: CGFloat, x: CGFloat? = nil, system: Int? = nil) -> StaffPositionHit? {
        let index: Int?
        if let system { index = systems.indices.contains(system) ? system : nil } else {
            index = systems.min { a, b in
                let da = a.staffFrames.map { distance(y, $0) }.min() ?? .greatestFiniteMagnitude
                let db = b.staffFrames.map { distance(y, $0) }.min() ?? .greatestFiniteMagnitude
                return da < db
            }?.index
        }
        guard let si = index else { return nil }
        let sys = systems[si]
        guard let staff = sys.staffFrames.indices.min(by: {
            distance(y, sys.staffFrames[$0]) < distance(y, sys.staffFrames[$1])
        }) else { return nil }
        let frame = sys.staffFrames[staff]
        let position = Int(((frame.maxY - y) / (staffSpace / 2)).rounded())
        let px = x ?? frame.minX
        let marks = sys.clefs.indices.contains(staff) ? sys.clefs[staff] : []
        let clef = marks.last(where: { $0.x <= px })?.clef ?? marks.first?.clef ?? .treble
        let key = sys.keys.last(where: { $0.x <= px })?.key ?? sys.keys.first?.key ?? .cMajor
        let diatonic = clef.bottomLineDiatonic + position
        let octave = Int((Double(diatonic) / 7).rounded(.down))
        let step = Step(rawValue: diatonic - octave * 7) ?? .c
        return StaffPositionHit(systemIndex: si, staffIndex: staff, position: position, clef: clef,
                                naturalPitch: SpelledPitch(step, 0, octave: octave),
                                pitchInKey: SpelledPitch(step, key.alter(for: step), octave: octave))
    }

    /// Cursor for a musical position in whole notes (Double, e.g. from `TempoMap.position(atSeconds:)`);
    /// linearly interpolated between the columns.
    public func cursor(atPosition position: Double) -> CursorPosition? {
        var found: (LayoutSystem, MeasureSlot)?
        for sys in systems {
            for slot in sys.measures where slot.offset.doubleValue <= position + 1e-9 {
                found = (sys, slot)
            }
        }
        guard let (sys, slot) = found ?? systems.first.flatMap({ s in s.measures.first.map { (s, $0) } }) else { return nil }
        let cols = sys.columns.filter { $0.measureIndex == slot.measureIndex }.sorted { $0.offset < $1.offset }
        var points: [(x: CGFloat, t: Double)] = cols.map { ($0.x, $0.offset.doubleValue) }
        let endT = (slot.offset + slot.duration).doubleValue
        if points.isEmpty { points = [(slot.contentStartX, slot.offset.doubleValue)] }
        points.append((slot.endX, endT))
        var x = points[0].x
        if position >= points[0].t {
            x = points[points.count - 1].x
            for i in 1..<points.count where position <= points[i].t {
                let a = points[i - 1], b = points[i]
                let f = b.t > a.t ? (position - a.t) / (b.t - a.t) : 0
                x = a.x + (b.x - a.x) * CGFloat(min(1, max(0, f)))
                break
            }
        }
        return CursorPosition(systemIndex: sys.index, pageIndex: sys.pageIndex, x: x,
                              top: sys.staffFrames.first?.minY ?? sys.frame.minY,
                              bottom: sys.staffFrames.last?.maxY ?? sys.frame.maxY)
    }

    public func cursor(at offset: Fraction) -> CursorPosition? { cursor(atPosition: offset.doubleValue) }
}
