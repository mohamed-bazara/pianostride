import Foundation
import MusicCore

/// Write a `Score` as MusicXML 4.0 (score-partwise) with exactly one piano part.
///
/// - One part, `staves` = number of staves (1 or 2; further staves are not written). Voices are numbered by
///   convention: staff 1 → 1, 2, …; staff 2 → 5, 6, ….
/// - `divisions` is the least common multiple of all denominators (in quarters), so that every duration is an
///   integer – including triplets and quintuplets. Rejected: fixed divisions (e.g. 480) with rounding; that
///   would bring triplet rounding errors into the round trip.
/// - Invisible pauses are written as `<note print-object="no"><rest/>` (instead of `<forward>`), so that note
///   values are retained exactly when re-reading.
/// - Fingerings, chord symbols (harmony), ties (tie + tied), tempo (metronome + sound), dynamics, key,
///   measure and key signature changes as well as bar lines are written.
public enum MusicXMLWriter {
    public static func write(_ score: Score) -> Data {
        Data(string(score).utf8)
    }

    public static func string(_ score: Score) -> String {
        let staves = Array(score.staves.prefix(2))
        let divisions = computeDivisions(score, staves: staves)
        var x = XMLOut()
        x.raw("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"no\"?>")
        x.raw("<!DOCTYPE score-partwise PUBLIC \"-//Recordare//DTD MusicXML 4.0 Partwise//EN\" \"http://www.musicxml.org/dtds/partwise.dtd\">")
        x.open("score-partwise", [("version", "4.0")])
        x.open("work")
        x.leaf("work-title", score.title)
        x.close("work")
        x.open("identification")
        if let c = score.composer { x.leaf("creator", c, [("type", "composer")]) }
        if let a = score.arranger { x.leaf("creator", a, [("type", "arranger")]) }
        x.open("encoding")
        x.leaf("software", "Pianostride")
        x.close("encoding")
        x.close("identification")
        x.open("part-list")
        x.open("score-part", [("id", "P1")])
        x.leaf("part-name", "Piano")
        x.close("score-part")
        x.close("part-list")
        x.open("part", [("id", "P1")])

        let measures = score.measures
        let pickup = ScoreAssembly.hasPickup(measures)
        for (mi, m) in measures.enumerated() {
            var attrs: [(String, String)] = [("number", String(m.number))]
            if mi == 0 && pickup { attrs.append(("implicit", "yes")) }
            x.open("measure", attrs)
            if mi > 0 && measures[mi - 1].barlineEnd == .repeatStart {
                x.open("barline", [("location", "left")])
                x.leaf("bar-style", "heavy-light")
                x.empty("repeat", [("direction", "forward")])
                x.close("barline")
            }
            writeAttributes(&x, score: score, staves: staves, measureIndex: mi, divisions: divisions)

            // Position in time across all voices; each voice starts with a <backup> back to the start of the
            // beat (length = actual position reached).
            var cursor = m.offset
            for (si, staff) in staves.enumerated() {
                for (vi, voice) in staff.voices.enumerated() {
                    let events = voice.events.filter { $0.offset >= m.offset && $0.offset < m.end }
                    if events.isEmpty && vi > 0 { continue }
                    var stream = Stream(x: x, divisions: divisions, pos: cursor)
                    stream.moveTo(m.offset, voice: 0, staff: 0)
                    let voiceNumber = si * 4 + vi + 1
                    let tempoChanges = (si == 0 && vi == 0)
                        ? score.tempos.filter { $0.offset >= m.offset && $0.offset < m.end && !($0.offset == .zero && mi > 0) }
                        : []
                    let clefChanges = vi == 0 ? staff.clefs.filter { $0.offset > m.offset && $0.offset < m.end } : []
                    var tempoIndex = 0
                    var clefIndex = 0
                    let groups = tupletMarks(events)
                    for (ei, ev) in events.enumerated() {
                        // Directions before the event (also those that lie in the middle of it → <offset>).
                        while tempoIndex < tempoChanges.count && tempoChanges[tempoIndex].offset < ev.end {
                            stream.moveTo(ev.offset, voice: voiceNumber, staff: si + 1)
                            let t = tempoChanges[tempoIndex]
                            writeTempo(&stream.x, t.tempo, shift: ticks(t.offset - ev.offset, divisions), staff: si + 1)
                            tempoIndex += 1
                        }
                        while clefIndex < clefChanges.count && clefChanges[clefIndex].offset < ev.end {
                            stream.moveTo(ev.offset, voice: voiceNumber, staff: si + 1)
                            stream.x.open("attributes")
                            writeClef(&stream.x, clefChanges[clefIndex].clef, number: staves.count > 1 ? si + 1 : nil)
                            stream.x.close("attributes")
                            clefIndex += 1
                        }
                        stream.moveTo(ev.offset, voice: voiceNumber, staff: si + 1)
                        if let symbol = ev.chordSymbol { writeHarmony(&stream.x, symbol, staff: si + 1) }
                        if let d = ev.dynamic {
                            stream.x.open("direction", [("placement", "below")])
                            stream.x.open("direction-type")
                            stream.x.open("dynamics")
                            stream.x.empty(d.rawValue)
                            stream.x.close("dynamics")
                            stream.x.close("direction-type")
                            stream.x.leaf("staff", String(si + 1))
                            stream.x.close("direction")
                        }
                        writeEvent(&stream.x, ev, measure: m, voice: voiceNumber, staff: si + 1,
                                   divisions: divisions, tuplet: groups[ei])
                        stream.pos = ev.end
                    }
                    // Remaining tempo indications (voice ends before them).
                    while tempoIndex < tempoChanges.count {
                        stream.moveTo(tempoChanges[tempoIndex].offset, voice: voiceNumber, staff: si + 1)
                        writeTempo(&stream.x, tempoChanges[tempoIndex].tempo, shift: 0, staff: si + 1)
                        tempoIndex += 1
                    }
                    stream.moveTo(max(m.end, stream.pos), voice: voiceNumber, staff: si + 1)
                    x = stream.x
                    cursor = stream.pos
                }
            }
            writeRightBarline(&x, m.barlineEnd)
            x.close("measure")
        }
        x.close("part")
        x.close("score-partwise")
        return x.text
    }

    // MARK: - Position tracking

    /// Writing stream of a voice within a measure: use `<forward>`/`<backup>` if the next event does not
    /// start at the current position (erroneous or incomplete voices remain temporally correct).
    struct Stream {
        var x: XMLOut
        let divisions: Int
        var pos: Fraction

        mutating func moveTo(_ target: Fraction, voice: Int, staff: Int) {
            if target > pos {
                x.open("forward")
                x.leaf("duration", String(MusicXMLWriter.ticks(target - pos, divisions)))
                x.leaf("voice", String(voice))
                x.leaf("staff", String(staff))
                x.close("forward")
            } else if target < pos {
                x.open("backup")
                x.leaf("duration", String(MusicXMLWriter.ticks(pos - target, divisions)))
                x.close("backup")
            }
            pos = target
        }
    }

    // MARK: - Elements

    static func writeAttributes(_ x: inout XMLOut, score: Score, staves: [Staff], measureIndex mi: Int, divisions: Int) {
        let m = score.measures[mi]
        let prev = mi > 0 ? score.measures[mi - 1] : nil
        let keyChanged = prev == nil || prev?.key != m.key
        let timeChanged = prev == nil || prev?.time != m.time
        let clefsHere = staves.enumerated().compactMap { si, st -> (Int, Clef)? in
            if mi == 0 { return (si, st.clef(at: .zero)) }
            guard let c = st.clefs.first(where: { $0.offset == m.offset && $0.offset > .zero }) else { return nil }
            return (si, c.clef)
        }
        guard mi == 0 || keyChanged || timeChanged || !clefsHere.isEmpty else { return }
        x.open("attributes")
        if mi == 0 { x.leaf("divisions", String(divisions)) }
        if keyChanged {
            x.open("key")
            x.leaf("fifths", String(m.key.fifths))
            x.leaf("mode", m.key.mode == .minor ? "minor" : "major")
            x.close("key")
        }
        if timeChanged {
            x.open("time")
            x.leaf("beats", String(m.time.beats))
            x.leaf("beat-type", String(m.time.beatType))
            x.close("time")
        }
        if mi == 0 && staves.count > 1 { x.leaf("staves", String(staves.count)) }
        for (si, clef) in clefsHere { writeClef(&x, clef, number: staves.count > 1 ? si + 1 : nil) }
        x.close("attributes")
    }

    static func writeClef(_ x: inout XMLOut, _ clef: Clef, number: Int?) {
        x.open("clef", number.map { [("number", String($0))] } ?? [])
        x.leaf("sign", clef == .bass ? "F" : "G")
        x.leaf("line", clef == .bass ? "4" : "2")
        x.close("clef")
    }

    static func writeTempo(_ x: inout XMLOut, _ tempo: Tempo, shift: Int, staff: Int) {
        x.open("direction", [("placement", "above")])
        x.open("direction-type")
        x.open("metronome")
        let unit = NoteValue.exact(tempo.beatUnit).flatMap { $0.tuplet == nil ? $0 : nil } ?? .quarter
        let bpm = unit.duration == tempo.beatUnit ? tempo.bpm : tempo.bpm * tempo.beatUnit.doubleValue * 4
        x.leaf("beat-unit", typeName(unit.base))
        for _ in 0..<unit.dots { x.empty("beat-unit-dot") }
        x.leaf("per-minute", ScoreAssembly.number(bpm))
        x.close("metronome")
        x.close("direction-type")
        if shift != 0 { x.leaf("offset", String(shift)) }
        x.leaf("staff", String(staff))
        x.empty("sound", [("tempo", ScoreAssembly.number(tempo.bpm * tempo.beatUnit.doubleValue * 4))])
        x.close("direction")
    }

    static func writeHarmony(_ x: inout XMLOut, _ symbol: String, staff: Int) {
        guard let parsed = HarmonyText.parse(symbol) else { return }
        x.open("harmony", [("print-frame", "no")])
        x.open("root")
        x.leaf("root-step", parsed.step)
        if parsed.alter != 0 { x.leaf("root-alter", String(parsed.alter)) }
        x.close("root")
        if let kind = HarmonyText.suffixes.first(where: { $0.suffix == parsed.suffix })?.kind {
            x.leaf("kind", kind, [("text", parsed.suffix)])
        } else {
            x.leaf("kind", "other", [("text", parsed.suffix)])
        }
        if let (bs, ba) = parsed.bass {
            x.open("bass")
            x.leaf("bass-step", bs)
            if ba != 0 { x.leaf("bass-alter", String(ba)) }
            x.close("bass")
        }
        x.leaf("staff", String(staff))
        x.close("harmony")
    }

    /// Tuplet brackets: Start/stop per group (a group ends as soon as its total duration reaches the two-beat
    /// measure – 3 triplet eighths = 1 quarter).
    static func tupletMarks(_ events: [VoiceEvent]) -> [String?] {
        var marks = [String?](repeating: nil, count: events.count)
        var groupStart: Int?
        var sum = Fraction.zero
        for (i, ev) in events.enumerated() {
            guard let t = ev.value.tuplet else {
                if let s = groupStart { close(&marks, s, i - 1) }
                groupStart = nil
                continue
            }
            if groupStart == nil || events[groupStart ?? i].value.tuplet != t {
                if let s = groupStart { close(&marks, s, i - 1) }
                groupStart = i
                sum = .zero
            }
            sum += ev.duration
            if sum.denominator & (sum.denominator - 1) == 0, let s = groupStart {
                close(&marks, s, i)
                groupStart = nil
            }
        }
        if let s = groupStart { close(&marks, s, events.count - 1) }
        return marks
    }

    private static func close(_ marks: inout [String?], _ start: Int, _ end: Int) {
        guard start <= end else { return }
        if start == end { return } // // Individual tuple event: no parentheses
        marks[start] = "start"
        marks[end] = "stop"
    }

    static func writeEvent(_ x: inout XMLOut, _ ev: VoiceEvent, measure m: MeasureInfo, voice: Int, staff: Int,
                           divisions: Int, tuplet: String?) {
        let duration = String(ticks(ev.duration, divisions))
        if ev.isRest {
            x.open("note", ev.invisible ? [("print-object", "no")] : [])
            let wholeMeasure = ev.offset == m.offset && ev.duration == m.duration
            x.empty("rest", wholeMeasure ? [("measure", "yes")] : [])
            x.leaf("duration", duration)
            x.leaf("voice", String(voice))
            writeValue(&x, ev.value)
            x.leaf("staff", String(staff))
            if let t = tuplet {
                x.open("notations")
                x.empty("tuplet", [("type", t)])
                x.close("notations")
            }
            x.close("note")
            return
        }
        for (hi, head) in ev.notes.enumerated() {
            x.open("note")
            if hi > 0 { x.empty("chord") }
            x.open("pitch")
            x.leaf("step", head.pitch.step.letter)
            if head.pitch.alter != 0 { x.leaf("alter", String(head.pitch.alter)) }
            x.leaf("octave", String(head.pitch.octave))
            x.close("pitch")
            x.leaf("duration", duration)
            if head.tieStop { x.empty("tie", [("type", "stop")]) }
            if head.tieStart { x.empty("tie", [("type", "start")]) }
            x.leaf("voice", String(voice))
            writeValue(&x, ev.value)
            x.leaf("staff", String(staff))
            let hasTuplet = hi == 0 && tuplet != nil
            if head.tieStop || head.tieStart || head.finger != nil || hasTuplet {
                x.open("notations")
                if head.tieStop { x.empty("tied", [("type", "stop")]) }
                if head.tieStart { x.empty("tied", [("type", "start")]) }
                if hasTuplet, let t = tuplet { x.empty("tuplet", [("type", t)]) }
                if let f = head.finger {
                    x.open("technical")
                    x.leaf("fingering", String(f))
                    x.close("technical")
                }
                x.close("notations")
            }
            x.close("note")
        }
    }

    static func writeValue(_ x: inout XMLOut, _ v: NoteValue) {
        x.leaf("type", typeName(v.base))
        for _ in 0..<v.dots { x.empty("dot") }
        if let t = v.tuplet {
            x.open("time-modification")
            x.leaf("actual-notes", String(t.actual))
            x.leaf("normal-notes", String(t.normal))
            x.close("time-modification")
        }
    }

    static func writeRightBarline(_ x: inout XMLOut, _ b: MeasureInfo.Barline) {
        switch b {
        case .regular, .repeatStart: return
        case .double:
            x.open("barline", [("location", "right")])
            x.leaf("bar-style", "light-light")
            x.close("barline")
        case .final:
            x.open("barline", [("location", "right")])
            x.leaf("bar-style", "light-heavy")
            x.close("barline")
        case .repeatEnd:
            x.open("barline", [("location", "right")])
            x.leaf("bar-style", "light-heavy")
            x.empty("repeat", [("direction", "backward")])
            x.close("barline")
        }
    }

    static func typeName(_ b: BaseValue) -> String {
        switch b {
        case .whole: return "whole"
        case .half: return "half"
        case .quarter: return "quarter"
        case .eighth: return "eighth"
        case .sixteenth: return "16th"
        case .thirtySecond: return "32nd"
        case .sixtyFourth: return "64th"
        }
    }

    // MARK: - Divisions

    static func ticks(_ d: Fraction, _ divisions: Int) -> Int {
        let q = d * 4 * divisions
        return q.denominator == 1 ? q.numerator : Int((q.doubleValue).rounded())
    }

    static func computeDivisions(_ score: Score, staves: [Staff]) -> Int {
        var div = 1
        func include(_ f: Fraction) {
            let q = f * 4
            let next = ScoreAssembly.lcm(div, q.denominator)
            if next <= 1_000_000 { div = next }
        }
        for m in score.measures { include(m.offset); include(m.duration) }
        for st in staves {
            for v in st.voices { for e in v.events { include(e.offset); include(e.duration) } }
            for c in st.clefs { include(c.offset) }
        }
        for t in score.tempos { include(t.offset) }
        return div
    }
}
