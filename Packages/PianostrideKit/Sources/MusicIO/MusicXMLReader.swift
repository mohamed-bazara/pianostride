import Foundation
import MusicCore

/// Reads MusicXML (score-partwise, versions 1.0–4.0) into a `Score`.
///
/// Supported: divisions, key signature (fifths/mode), time signature, keys per system, notes (pitch, rest,
/// chord, duration, note value, dots, tuplets, ties, system, voice, fingering), backup/forward, tempo
/// (metronome/sound), dynamics, chord symbols (harmony), pickup (implicit beat), and bar line (for display
/// only). Suggested notes and ghost notes are skipped – they are not practiced and would falsify the
/// evaluation.
///
/// Times are calculated exactly as fractions from `<duration>` (not from `<type>`): This is the only way
/// positions are correct even for files whose note values and durations do not match. The written note value
/// is retained if it matches the duration; otherwise, a new one is determined.
///
/// Multiple parts: A piano part with two systems is preferred (accompaniment parts from other instruments are
/// omitted); otherwise, the first two parts are placed on two systems. Rejected: merging all parts together –
/// orchestral/band excerpts are unplayable for beginners.
public enum MusicXMLReader {
    public static func read(data: Data) throws -> Score {
        let root = try XNode.parse(data)
        switch root.name {
        case "score-partwise": break
        case "score-timewise":
            throw MusicIOError.invalidMusicXML("The “score-timewise” format is not supported. Please export as “partwise”.")
        default:
            throw MusicIOError.invalidMusicXML("Unexpected root element <\(root.name)> instead of <score-partwise>.")
        }
        let title = root.path("work", "work-title")?.value.nonEmpty
            ?? root.string("movement-title")?.nonEmpty
            ?? root.all("credit").compactMap { $0.string("credit-words")?.nonEmpty }.first
            ?? "Untitled"
        let creators = root.child("identification")?.all("creator") ?? []
        let composer = creators.first { $0.attributes["type"] == "composer" }?.value.nonEmpty
        let arranger = creators.first { $0.attributes["type"] == "arranger" }?.value.nonEmpty

        let parts = root.all("part").map(PartReader.read)
        guard !parts.isEmpty else { throw MusicIOError.invalidMusicXML("The file contains no part (<part>).") }

        // Parts → Systems.
        var sources: [(part: Int, staffInPart: Int)] = []
        if let piano = parts.firstIndex(where: { $0.staffCount >= 2 }) {
            sources = [(piano, 1), (piano, 2)]
        } else {
            let withNotes = parts.indices.filter { !parts[$0].notes.isEmpty }
            let chosen = Array((withNotes.isEmpty ? Array(parts.indices) : withNotes).prefix(2))
            sources = chosen.map { ($0, 1) }
        }
        let primary = parts[sources[0].part]
        var measures = primary.makeMeasures()
        if measures.isEmpty {
            measures = [MeasureInfo(number: 1, offset: .zero, time: .common, key: .cMajor, barlineEnd: .final)]
        }
        let end = measures.last?.end ?? .zero

        var staves: [Staff] = []
        let pianoMode = sources.count == 2 && sources[0].part == sources[1].part
        for (si, src) in sources.enumerated() {
            let part = parts[src.part]
            // Piano part: System 1 → top, all other systems → bottom. Otherwise: entire part.
            let partStaves: [Int]
            if pianoMode {
                partStaves = si == 0 ? [1] : Array(2...max(2, part.staffCount))
            } else {
                partStaves = Array(1...max(1, part.staffCount))
            }
            let notes = part.notes.filter { partStaves.contains($0.staff) }
            var clefs = part.clefs[partStaves[0]] ?? []
            if clefs.isEmpty || clefs[0].offset > .zero {
                let fallback: Clef = (sources.count == 2 && si == 1) ? .bass : (notes.isEmpty ? .treble : guessClef(notes))
                clefs.insert(ClefChange(offset: .zero, clef: fallback), at: 0)
            }
            let hand: Hand = sources.count == 2 ? (si == 0 ? .right : .left) : (clefs[0].clef == .bass ? .left : .right)
            var staff = Staff(clef: clefs[0].clef, hand: hand, voices: [])
            staff.clefs = dedupe(clefs)
            staff.voices = makeVoices(notes, measures: measures, end: end)
            for d in part.dynamics where partStaves.contains(d.staff) {
                ScoreAssembly.attachDynamic(d.dynamic, at: d.offset, staff: &staff)
            }
            staves.append(staff)
        }
        // Chord symbols belong to the highest system.
        let usedParts = Array(Set(sources.map(\.part))).sorted()
        let harmonies = usedParts.flatMap { parts[$0].harmonies }
        var seen = Set<Fraction>()
        for (offset, text) in harmonies.sorted(by: { $0.0 < $1.0 }) where seen.insert(offset).inserted && offset < end {
            ScoreAssembly.attachChordSymbol(text, at: offset, staff: &staves[0], measures: measures)
        }
        for si in staves.indices {
            for vi in staves[si].voices.indices { ScoreBuilder.repairTies(&staves[si].voices[vi]) }
        }

        // Tempo: first indication per position wins; without indication 80 BPM (user-friendly instead of the
        // MusicXML standard value of 120).
        var tempos: [TempoChange] = []
        for t in usedParts.flatMap({ parts[$0].tempos }).sorted(by: { $0.offset < $1.offset })
        where !tempos.contains(where: { $0.offset == t.offset }) && (t.offset < end || t.offset == .zero) {
            if let last = tempos.last, last.tempo == t.tempo { continue }
            tempos.append(t)
        }
        if tempos.first?.offset != .zero { tempos.insert(TempoChange(offset: .zero, tempo: Tempo(bpm: 80)), at: 0) }

        var score = Score(title: title, composer: composer, arranger: arranger, measures: measures,
                          staves: staves, tempos: tempos)
        ScoreBuilder.assignEventIDs(&score)
        return score
    }

    public static func read(url: URL) throws -> Score {
        try read(data: Data(contentsOf: url))
    }

    // MARK: - Build voices

    static func makeVoices(_ notes: [PartReader.NoteData], measures: [MeasureInfo], end: Fraction) -> [Voice] {
        // Voices sorted by number (1, 2, … then non-numeric ones).
        let voiceKeys = Array(Set(notes.map(\.voice))).sorted { a, b in
            switch (Int(a), Int(b)) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a < b
            }
        }
        var voices: [Voice] = []
        for key in voiceKeys {
            let list = notes.filter { $0.voice == key }
            var events: [VoiceEvent] = []
            // Chords: same start time + same duration in the same voice.
            var groups: [[PartReader.NoteData]] = []
            var index: [String: Int] = [:]
            for n in list {
                if n.pitch == nil {
                    groups.append([n])
                    continue
                }
                let k = "\(n.onset)|\(n.duration)"
                if let g = index[k] { groups[g].append(n) } else {
                    index[k] = groups.count
                    groups.append([n])
                }
            }
            // Pauses that fall together with notes of the same voice are data errors → discard.
            let noteOnsets = Set(groups.filter { $0[0].pitch != nil }.map { $0[0].onset })
            for g in groups {
                let first = g[0]
                if first.pitch == nil && noteOnsets.contains(first.onset) { continue }
                let heads = g.compactMap { n -> NoteHead? in
                    guard let p = n.pitch else { return nil }
                    return NoteHead(p, tieStart: n.tieStart, tieStop: n.tieStop, finger: n.finger)
                }.sorted { $0.pitch < $1.pitch }
                events += eventsFor(group: g, heads: heads, measures: measures)
            }
            let lanes = ScoreAssembly.lanes(events, measures: measures, end: end, invisibleGaps: true)
            voices += lanes
        }
        if voices.isEmpty {
            voices = [Voice(events: ScoreAssembly.filled([], measures: measures, end: end, invisible: false))]
        }
        return voices
    }

    /// An event (or several linked events, if the duration does not have a single note value).
    static func eventsFor(group g: [PartReader.NoteData], heads: [NoteHead], measures: [MeasureInfo]) -> [VoiceEvent] {
        let first = g[0]
        let invisible = first.pitch == nil && first.invisible
        if let v = first.written, v.duration == first.duration {
            return [VoiceEvent(id: 0, offset: first.onset, value: v, notes: heads, invisible: invisible)]
        }
        if let v = NoteValue.exact(first.duration) {
            return [VoiceEvent(id: 0, offset: first.onset, value: v, notes: heads, invisible: invisible)]
        }
        // Break down (e.g., full-time pause in 5/4 time or unusual durations).
        guard let mi = ScoreAssembly.measureIndex(at: first.onset, in: measures) else { return [] }
        let values = ScoreBuilder.notatedValues(for: first.duration, at: first.onset, in: measures[mi],
                                                isPickup: mi == 0 && ScoreAssembly.hasPickup(measures),
                                                rest: heads.isEmpty)
        var out: [VoiceEvent] = []
        var p = first.onset
        for (k, v) in values.enumerated() {
            let hs = heads.map { h -> NoteHead in
                var n = h
                if k > 0 { n.tieStop = true; n.finger = nil }
                if k < values.count - 1 { n.tieStart = true }
                return n
            }
            out.append(VoiceEvent(id: 0, offset: p, value: v, notes: hs, invisible: invisible))
            p += v.duration
        }
        return out
    }

    static func guessClef(_ notes: [PartReader.NoteData]) -> Clef {
        let midis = notes.compactMap { $0.pitch?.midi }.sorted()
        guard !midis.isEmpty else { return .treble }
        return midis[midis.count / 2] < 57 ? .bass : .treble
    }

    static func dedupe(_ clefs: [ClefChange]) -> [ClefChange] {
        var out: [ClefChange] = []
        for c in clefs.sorted(by: { $0.offset < $1.offset }) {
            if let last = out.last {
                if last.offset == c.offset { out[out.count - 1] = c; continue }
                if last.clef == c.clef { continue }
            }
            out.append(c)
        }
        // Combine the same keys again after replacement.
        var merged: [ClefChange] = []
        for c in out where merged.last?.clef != c.clef { merged.append(c) }
        return merged
    }
}

// MARK: - Read a part

struct PartReader {
    struct NoteData {
        var staff: Int
        var voice: String
        var onset: Fraction
        var duration: Fraction
        var pitch: SpelledPitch?
        var written: NoteValue?
        var tieStart = false
        var tieStop = false
        var finger: Int?
        var invisible = false
    }

    struct MeasureData {
        var offset: Fraction
        var length: Fraction
        var time: TimeSignature
        var key: KeySignature
        var implicit: Bool
        var barline: MeasureInfo.Barline = .regular
        var repeatStartBefore = false
    }

    var staffCount = 1
    var notes: [NoteData] = []
    var measureData: [MeasureData] = []
    var clefs: [Int: [ClefChange]] = [:]
    var tempos: [TempoChange] = []
    var dynamics: [(offset: Fraction, staff: Int, dynamic: Dynamic)] = []
    var harmonies: [(Fraction, String)] = []

    static func read(_ part: XNode) -> PartReader {
        var r = PartReader()
        var divisions = 1
        var time = TimeSignature.common
        var key = KeySignature.cMajor
        var cursor = Fraction.zero

        for (mIndex, measure) in part.all("measure").enumerated() {
            let start = cursor
            var pos = start
            var maxPos = start
            var lastOnset = start
            var seenContent = false
            var measureTime = time
            var measureKey = key
            var barline = MeasureInfo.Barline.regular
            var repeatStartBefore = false

            // The limit protects exact fraction calculations from overflows with nonsensical values:
            // realistic divisions are below 10,080, and no duration is longer than 16 whole numbers.
            func dur(_ node: XNode) -> Fraction {
                let d = min(max(0, node.int("duration") ?? 0), divisions * 64)
                return Fraction(d, divisions * 4)
            }

            for child in measure.children {
                switch child.name {
                case "attributes":
                    if let d = child.int("divisions"), d > 0 { divisions = min(d, 100_000) }
                    if let k = child.child("key"), let f = k.int("fifths") {
                        key = KeySignature(fifths: f, mode: k.string("mode") == "minor" ? .minor : .major)
                    }
                    if let t = child.child("time"), let b = t.string("beats"), let bt = t.int("beat-type"), bt > 0 {
                        // Composite meters such as "3+2" are added together.
                        let beats = b.split(separator: "+").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.reduce(0, +)
                        if beats > 0 { time = TimeSignature(beats, bt) }
                    }
                    if let s = child.int("staves"), s > 0 { r.staffCount = max(r.staffCount, s) }
                    for c in child.all("clef") {
                        let number = Int(c.attributes["number"] ?? "1") ?? 1
                        let clef: Clef = c.string("sign")?.uppercased() == "F" ? .bass : .treble
                        r.clefs[number, default: []].append(ClefChange(offset: pos, clef: clef))
                    }
                    if !seenContent {
                        measureTime = time
                        measureKey = key
                    }
                case "note":
                    if child.has("grace") { continue }
                    let d = dur(child)
                    let isChord = child.has("chord")
                    let onset = isChord ? lastOnset : pos
                    seenContent = true
                    if child.has("cue") {
                        if !isChord {
                            lastOnset = pos
                            pos += d
                            maxPos = max(maxPos, pos)
                        }
                        continue
                    }
                    if !isChord {
                        lastOnset = pos
                        pos += d
                    }
                    maxPos = max(maxPos, onset + d)
                    guard d > .zero else { continue }
                    var n = NoteData(staff: max(1, child.int("staff") ?? 1), voice: child.string("voice") ?? "1",
                                     onset: onset, duration: d)
                    r.staffCount = max(r.staffCount, min(n.staff, 2))
                    if let p = child.child("pitch"), let stepText = p.string("step")?.first,
                       let step = Step(letter: stepText), stepText.uppercased() != "H", let octave = p.int("octave"),
                       (-1...9).contains(octave) {
                        let alter = (p.double("alter")).flatMap(XNode.safeInt) ?? 0
                        let pitch = SpelledPitch(step, max(-2, min(2, alter)), octave: octave)
                        if (0...127).contains(pitch.midi) { n.pitch = pitch } else { n.invisible = true }
                    } else if child.has("rest") {
                        n.pitch = nil
                        n.invisible = child.attributes["print-object"] == "no"
                    } else {
                        // Unmatched notes (drums) → treat as an invisible pause.
                        n.invisible = true
                    }
                    n.written = writtenValue(child)
                    for t in child.all("tie") { applyTie(t.attributes["type"], to: &n) }
                    for t in child.child("notations")?.all("tied") ?? [] { applyTie(t.attributes["type"], to: &n) }
                    if let f = child.path("notations", "technical", "fingering")?.value.first(where: \.isNumber),
                       let v = f.wholeNumberValue, (1...5).contains(v) {
                        n.finger = v
                    }
                    r.notes.append(n)
                case "backup":
                    pos = max(start, pos - dur(child))
                case "forward":
                    pos += dur(child)
                    maxPos = max(maxPos, pos)
                case "direction":
                    let shift = Fraction(max(-divisions * 64, min(child.int("offset") ?? 0, divisions * 64)), divisions * 4)
                    let at = max(start, pos + shift)
                    let staff = max(1, child.int("staff") ?? 1)
                    for dt in child.all("direction-type") {
                        if let m = dt.child("metronome"), let t = metronome(m) {
                            r.tempos.append(TempoChange(offset: at, tempo: t))
                        }
                        for dyn in dt.child("dynamics")?.children ?? [] {
                            if let d = Dynamic(rawValue: dyn.name) { r.dynamics.append((at, staff, d)) }
                        }
                    }
                    if let s = child.child("sound"), let bpm = s.attributes["tempo"].flatMap(XNode.number), bpm > 0,
                       !child.all("direction-type").contains(where: { $0.has("metronome") }) {
                        r.tempos.append(TempoChange(offset: at, tempo: Tempo(bpm: bpm)))
                    }
                case "sound":
                    if let bpm = child.attributes["tempo"].flatMap(XNode.number), bpm > 0 {
                        r.tempos.append(TempoChange(offset: pos, tempo: Tempo(bpm: bpm)))
                    }
                case "harmony":
                    let shift = Fraction(max(-divisions * 64, min(child.int("offset") ?? 0, divisions * 64)), divisions * 4)
                    if let symbol = HarmonyText.symbol(from: child) {
                        r.harmonies.append((max(start, pos + shift), symbol))
                    }
                case "barline":
                    let style = child.string("bar-style")
                    let rep = child.child("repeat")?.attributes["direction"]
                    if child.attributes["location"] == "left" {
                        if rep == "forward" { repeatStartBefore = true }
                    } else {
                        if rep == "backward" { barline = .repeatEnd }
                        else if style == "light-heavy" || style == "heavy" { barline = .final }
                        else if style == "light-light" { barline = .double }
                    }
                default:
                    break
                }
            }
            let nominal = measureTime.measureDuration
            let used = maxPos - start
            let implicit = measure.attributes["implicit"] == "yes" || (mIndex == 0 && used > .zero && used < nominal)
            let length: Fraction
            if implicit && used > .zero { length = used } else { length = max(used, nominal) }
            r.measureData.append(MeasureData(offset: start, length: length, time: measureTime, key: measureKey,
                                             implicit: implicit && used > .zero && used < nominal, barline: barline,
                                             repeatStartBefore: repeatStartBefore))
            cursor = start + length
        }
        return r
    }

    func makeMeasures() -> [MeasureInfo] {
        let pickup = measureData.first?.implicit ?? false
        var out: [MeasureInfo] = []
        for (i, m) in measureData.enumerated() {
            var info = MeasureInfo(number: pickup ? i : i + 1, offset: m.offset, time: m.time, key: m.key,
                                   barlineEnd: m.barline)
            if m.length != m.time.measureDuration { info.actualDuration = m.length }
            if m.repeatStartBefore, i > 0, out[i - 1].barlineEnd == .regular { out[i - 1].barlineEnd = .repeatStart }
            out.append(info)
        }
        return out
    }

    static func applyTie(_ type: String?, to n: inout NoteData) {
        switch type {
        case "start": n.tieStart = true
        case "stop": n.tieStop = true
        case "continue": n.tieStart = true; n.tieStop = true
        default: break
        }
    }

    static func writtenValue(_ note: XNode) -> NoteValue? {
        guard let type = note.string("type"), let base = baseValue(type) else { return nil }
        var tuplet: Tuplet?
        if let tm = note.child("time-modification"), let a = tm.int("actual-notes"), let n = tm.int("normal-notes"),
           a > 0, n > 0, a != n {
            tuplet = Tuplet(actual: a, normal: n)
        }
        return NoteValue(base, dots: min(note.all("dot").count, 3), tuplet: tuplet)
    }

    static func baseValue(_ type: String) -> BaseValue? {
        switch type {
        case "whole": return .whole
        case "half": return .half
        case "quarter": return .quarter
        case "eighth": return .eighth
        case "16th": return .sixteenth
        case "32nd": return .thirtySecond
        case "64th": return .sixtyFourth
        default: return nil
        }
    }

    static func metronome(_ m: XNode) -> Tempo? {
        guard let unitText = m.string("beat-unit"), let base = baseValue(unitText),
              let bpm = m.string("per-minute").flatMap(XNode.number), bpm > 0 else { return nil }
        let dots = m.all("beat-unit-dot").count
        return Tempo(bpm: bpm, beatUnit: NoteValue(base, dots: min(dots, 2)).duration)
    }
}

// MARK: - Chord symbols

/// Translation between MusicXML `<harmony>` and chord symbol text ("Am", "F#m7", "G7", "C/E").
///
/// The suffix is derived from `kind`, not from its `text` attribute: programs use very different
/// abbreviations there (`min`, `-`, `mi`), but the app displays consistent symbols. Only when `kind="other"`
/// is used is the text copied.
enum HarmonyText {
    static let suffixes: [(kind: String, suffix: String)] = [
        ("major", ""), ("minor", "m"), ("augmented", "aug"), ("diminished", "dim"),
        ("dominant", "7"), ("major-seventh", "maj7"), ("minor-seventh", "m7"),
        ("diminished-seventh", "dim7"), ("augmented-seventh", "aug7"), ("half-diminished", "m7b5"),
        ("major-minor", "m(maj7)"), ("major-sixth", "6"), ("minor-sixth", "m6"),
        ("dominant-ninth", "9"), ("major-ninth", "maj9"), ("minor-ninth", "m9"),
        ("dominant-11th", "11"), ("major-11th", "maj11"), ("minor-11th", "m11"),
        ("dominant-13th", "13"), ("major-13th", "maj13"), ("minor-13th", "m13"),
        ("suspended-second", "sus2"), ("suspended-fourth", "sus4"), ("power", "5"),
    ]

    static func symbol(from harmony: XNode) -> String? {
        let kindNode = harmony.child("kind")
        let kind = kindNode?.value ?? "major"
        if kind == "none" { return "N.C." }
        guard let root = harmony.child("root"), let step = root.string("root-step")?.uppercased(),
              let letter = step.first, Step(letter: letter) != nil, letter != "H" else { return nil }
        let alter = max(-2, min(2, root.double("root-alter").flatMap(XNode.safeInt) ?? 0))
        var s = String(letter) + accidental(alter)
        if let suffix = suffixes.first(where: { $0.kind == kind })?.suffix {
            s += suffix
        } else {
            s += kindNode?.attributes["text"] ?? ""
        }
        if let bass = harmony.child("bass"), let b = bass.string("bass-step")?.uppercased().first {
            s += "/" + String(b) + accidental(max(-2, min(2, bass.double("bass-alter").flatMap(XNode.safeInt) ?? 0)))
        }
        return s
    }

    static func accidental(_ alter: Int) -> String {
        alter > 0 ? String(repeating: "#", count: min(alter, 2)) : String(repeating: "b", count: min(-alter, 2))
    }

    /// Break down "F#m7/C#" into root note, ending, and bass. `nil` if no root note is recognizable.
    static func parse(_ symbol: String) -> (step: String, alter: Int, suffix: String, bass: (String, Int)?)? {
        var chars = Substring(symbol.trimmingCharacters(in: .whitespaces))
        guard let first = chars.first, "ABCDEFG".contains(first) else { return nil }
        chars = chars.dropFirst()
        var alter = 0
        while let c = chars.first, c == "#" || c == "b" || c == "♯" || c == "♭" {
            // “Bb” is B with ♭, likewise “Cb5”; a “b” after the root is always an accidental.
            alter += (c == "#" || c == "♯") ? 1 : -1
            chars = chars.dropFirst()
        }
        var suffix = String(chars)
        var bass: (String, Int)?
        if let slash = suffix.lastIndex(of: "/") {
            let b = suffix[suffix.index(after: slash)...]
            if let bl = b.first, "ABCDEFG".contains(bl) {
                let ba = b.dropFirst().reduce(0) { $0 + ($1 == "#" ? 1 : ($1 == "b" ? -1 : 0)) }
                bass = (String(bl), ba)
                suffix = String(suffix[..<slash])
            }
        }
        return (String(first), alter, suffix, bass)
    }
}

extension String {
    var nonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
