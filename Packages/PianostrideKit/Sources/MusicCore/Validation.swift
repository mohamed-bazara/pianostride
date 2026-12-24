import Foundation

// MARK: - Findings

/// A result of the automatic examination of a score.
public struct ValidationIssue: Hashable, Sendable, Identifiable, CustomStringConvertible {
    public enum Severity: Int, Hashable, Codable, Sendable, Comparable, CaseIterable {
        /// Noteworthy, but not a concern (e.g., empty system, arc over pitch change).
        case info = 0
        /// Probably a transmission error or problematic for beginners; the piece is considered "untested".
        case warning = 1
        /// Structurally broken (time signature, overlap); timeline/rest would be wrong.
        case error = 2

        public static func < (l: Severity, r: Severity) -> Bool { l.rawValue < r.rawValue }

        public var displayName: String {
            switch self {
            case .info: return "Note"
            case .warning: return "Warning"
            case .error: return "Mistakes"
            }
        }
    }

    public enum Kind: String, Hashable, Codable, Sendable, CaseIterable {
        case emptyScore, emptyStaff
        case invalidMeasureLayout, invalidTimeSignature, invalidNoteValue, invalidPitch, invalidFinger
        case duplicateEventID, unsortedEvents, eventOutsideScore
        case measureUnderfull, crossesBarline, overlappingEvents
        case danglingTie, tieWithoutStart, tieAcrossVoices
        case outOfRange
        case keyMismatch, modeMismatch
        case largeLeap, wideSpan, tinyValue
        case implausibleTempo, missingTempo
        case duplicateNote
    }

    /// Running number within the report.
    public var id: Int
    public var severity: Severity
    public var kind: Kind
    /// Index into `Score.measures` (0-based); the message names the measure number.
    public var measureIndex: Int?
    public var eventID: Int?
    public var staffIndex: Int?
    public var voiceIndex: Int?
    /// German, a message understandable for beginners.
    public var message: String
    /// Suggestion for `keyMismatch`/`modeMismatch`.
    public var suggestedKey: KeySignature?

    public init(id: Int = 0, severity: Severity, kind: Kind, measureIndex: Int? = nil, eventID: Int? = nil,
                staffIndex: Int? = nil, voiceIndex: Int? = nil, message: String, suggestedKey: KeySignature? = nil) {
        self.id = id
        self.severity = severity
        self.kind = kind
        self.measureIndex = measureIndex
        self.eventID = eventID
        self.staffIndex = staffIndex
        self.voiceIndex = voiceIndex
        self.message = message
        self.suggestedKey = suggestedKey
    }

    public var description: String { "\(severity.displayName): \(message)" }
}

/// Result of `ScoreValidator.validate`.
public struct ValidationReport: Hashable, Sendable {
    /// Findings, heaviest first, then according to measure.
    public var issues: [ValidationIssue]
    public var keyboard: ClosedRange<Int>
    /// Lowest…highest MIDI note of the score (nil without notes).
    public var noteRange: ClosedRange<Int>?

    public init(issues: [ValidationIssue], keyboard: ClosedRange<Int>, noteRange: ClosedRange<Int>?) {
        self.issues = issues
        self.keyboard = keyboard
        self.noteRange = noteRange
    }

    public var errors: [ValidationIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [ValidationIssue] { issues.filter { $0.severity == .warning } }
    public var infos: [ValidationIssue] { issues.filter { $0.severity == .info } }

    /// Structurally in order (no errors).
    public var isValid: Bool { !issues.contains { $0.severity == .error } }

    /// All the tones are on the keyboard.
    public var fitsKeyboard: Bool {
        guard let r = noteRange else { return true }
        return keyboard.contains(r.lowerBound) && keyboard.contains(r.upperBound)
    }

    /// "Automatically checked": no errors or warnings. Hints are allowed.
    public var isAutomaticallyVerified: Bool { issues.allSatisfy { $0.severity == .info } }

    /// First proposed key (from the key class statistics), if the preliminary notation is doubtful.
    public var suggestedKey: KeySignature? {
        issues.first { $0.kind == .keyMismatch && $0.suggestedKey != nil }?.suggestedKey
    }

    public func issues(of kind: ValidationIssue.Kind) -> [ValidationIssue] { issues.filter { $0.kind == kind } }
    public func issues(inMeasure index: Int) -> [ValidationIssue] { issues.filter { $0.measureIndex == index } }

    /// Short German summary for Library and Import dialog.
    public var summary: String {
        var parts: [String] = []
        let e = errors.count, w = warnings.count, i = infos.count
        if isAutomaticallyVerified {
            parts.append(i == 0 ? "Checked automatically: nothing unusual."
                                : "Checked automatically: no errors or warnings (\(MessageText.count(i, "note", "notes"))).")
        } else {
            var counts: [String] = []
            if e > 0 { counts.append(MessageText.count(e, "error", "errors")) }
            if w > 0 { counts.append(MessageText.count(w, "warning", "warnings")) }
            if i > 0 { counts.append(MessageText.count(i, "note", "notes")) }
            parts.append("Not verified automatically: " + counts.joined(separator: ", ") + ".")
        }
        let keys = keyboard == KeyboardRange.range ? "the 61 keys" : "the keyboard"
        let kb = "\(MessageText.midiName(keyboard.lowerBound))–\(MessageText.midiName(keyboard.upperBound))"
        if let r = noteRange {
            let span = "\(MessageText.midiName(r.lowerBound))–\(MessageText.midiName(r.upperBound))"
            parts.append(fitsKeyboard ? "Range \(span) fits \(keys)."
                                      : "Range \(span) doesn't fit \(keys) (\(kb)).")
        } else {
            parts.append("No notes present.")
        }
        if let k = suggestedKey { parts.append("Check the key (suggestion: \(k.displayName)).") }
        return parts.joined(separator: " ")
    }
}

// MARK: - Examination

/// Automatic quality control of imported or transferred notes.
///
/// Why a standalone checker instead of tests in the parsers? The found scores come from MusicXML, MIDI, the
/// editor, and (later) OMR; each source has different typical errors. A common checker on the model ensures
/// that "checked" means the same everywhere. The checker doesn't change anything—corrections are the
/// responsibility of `ScoreTransform` or the editor—and it doesn't crash even with broken data (time
/// signature 4/0, Tuplet 0:0), but instead reports them.
public enum ScoreValidator {
    /// Largest inconspicuous jump within a voice (two octaves).
    public static let maxLeap = 24
    /// Largest inconspicuous finger span of one hand (large dB = 16 half tones).
    public static let maxSpan = 16
    /// Shortest inconspicuous note value (thirty-two hundredths).
    public static let shortestPlausibleValue = Fraction(1, 32)
    /// Plausible metronome marks.
    public static let plausibleTempo: ClosedRange<Double> = 30...240

    public static func validate(_ score: Score, keyboard: ClosedRange<Int> = KeyboardRange.range) -> ValidationReport {
        var c = IssueCollector()
        checkTempos(score, &c)
        let structureOK = checkMeasures(score, &c)
        let voices = checkEvents(score, keyboard: keyboard, &c)
        if structureOK { checkCoverage(score, voices: voices, &c) }
        checkTies(score, voices: voices, &c)
        checkLeaps(score, voices: voices, &c)
        checkSpans(score, voices: voices, &c)
        checkKeys(score, voices: voices, &c)

        var range: ClosedRange<Int>?
        for staffVoices in voices { for v in staffVoices { for ev in v { for h in ev.notes {
            let m = h.pitch.midi
            range = range.map { min($0.lowerBound, m)...max($0.upperBound, m) } ?? m...m
        } } } }
        return ValidationReport(issues: c.sorted(), keyboard: keyboard, noteRange: range)
    }

    // MARK: Tempo

    static func checkTempos(_ score: Score, _ c: inout IssueCollector) {
        if score.tempos.isEmpty {
            c.add(.info, .missingTempo, message: "No tempo given – the default tempo 80 applies.")
        }
        for t in score.tempos {
            let mi = score.measureIndex(at: t.offset)
            let bpm = t.tempo.bpm
            if !bpm.isFinite || bpm <= 0 || t.tempo.beatUnit <= .zero {
                c.add(.error, .implausibleTempo, measure: mi, message: "Invalid tempo marking (\(bpm)).")
            } else if !plausibleTempo.contains(bpm) {
                let shown = Int(bpm.rounded())
                c.add(.warning, .implausibleTempo, measure: mi,
                      message: "Implausible tempo \(shown) (expected \(Int(plausibleTempo.lowerBound))–\(Int(plausibleTempo.upperBound))). Please check the tempo marking.")
            }
            if t.offset < .zero {
                c.add(.warning, .implausibleTempo, message: "Tempo change before the start of the piece.")
            }
        }
    }

    // MARK: Measures

    /// Checks for time signatures and continuous meter sequences. `false` if beat boundaries are not
    /// computable – in that case, the beat sum checks are skipped because they would only report sequence
    /// errors.
    static func checkMeasures(_ score: Score, _ c: inout IssueCollector) -> Bool {
        if score.measures.isEmpty {
            c.add(.error, .emptyScore, message: "The score contains no measures.")
            return false
        }
        if score.staves.isEmpty {
            c.add(.error, .emptyScore, message: "The score contains no staff.")
        }
        var ok = true
        var expected = Fraction.zero
        let last = score.measures.count - 1
        for (i, m) in score.measures.enumerated() {
            guard ScoreSanity.isValid(m.time) else {
                c.add(.error, .invalidTimeSignature, measure: i,
                      message: "Measure \(m.number): invalid time signature \(m.time.beats)/\(m.time.beatType).")
                ok = false
                continue
            }
            let bt = m.time.beatType
            if bt & (bt - 1) != 0 {
                c.add(.warning, .invalidTimeSignature, measure: i,
                      message: "Measure \(m.number): unusual time signature \(m.time) (denominator is not a power of two).")
            }
            let nominal = m.time.measureDuration
            if let a = m.actualDuration {
                if a <= .zero {
                    c.add(.error, .invalidMeasureLayout, measure: i, message: "Measure \(m.number) has no length.")
                    ok = false
                    continue
                }
                if a > nominal {
                    c.add(.warning, .invalidMeasureLayout, measure: i,
                          message: "Measure \(m.number), at \(MessageText.duration(a, beatType: bt)), is longer than the time signature \(m.time).")
                } else if a < nominal && i != 0 && i != last {
                    c.add(.info, .invalidMeasureLayout, measure: i,
                          message: "Measure \(m.number) is shortened (\(MessageText.duration(a, beatType: bt)) instead of \(m.time)).")
                }
            }
            if m.offset != expected {
                c.add(.error, .invalidMeasureLayout, measure: i,
                      message: "Measure \(m.number) starts in the wrong place (\(m.offset) instead of \(expected) whole notes).")
                ok = false
            }
            expected = m.offset + (m.actualDuration ?? nominal)
        }
        return ok
    }

    // MARK: Events

    /// Checks individual events and provides the time-sorted, computable events for further checks for each
    /// system/voice.
    static func checkEvents(_ score: Score, keyboard: ClosedRange<Int>, _ c: inout IssueCollector) -> [[[VoiceEvent]]] {
        var idCount: [Int: Int] = [:]
        var firstLocation: [Int: (Int, Int, Fraction)] = [:]
        var noteCount = 0
        var result: [[[VoiceEvent]]] = []
        for (si, staff) in score.staves.enumerated() {
            var staffResult: [[VoiceEvent]] = []
            let hasEvents = staff.voices.contains { !$0.events.isEmpty }
            let hasNotes = staff.voices.contains { $0.events.contains { !$0.isRest } }
            if !hasNotes {
                c.add(.info, .emptyStaff, staff: si,
                      message: "\(MessageText.staff(si, staff)) contains no notes\(hasEvents ? "" : " (shown as rests)").")
            }
            for (vi, voice) in staff.voices.enumerated() {
                if zip(voice.events, voice.events.dropFirst()).contains(where: { $1.offset < $0.offset }) {
                    c.add(.warning, .unsortedEvents, staff: si, voice: vi,
                          message: "\(MessageText.staff(si, staff)), voice \(vi + 1): events are not sorted by time.")
                }
                var valid: [VoiceEvent] = []
                for ev in ScoreSanity.sorted(voice.events) {
                    idCount[ev.id, default: 0] += 1
                    if firstLocation[ev.id] == nil { firstLocation[ev.id] = (si, vi, ev.offset) }
                    let mi = score.measureIndex(at: ev.offset)
                    let loc = MessageText.location(score, measure: mi, staff: si, voice: vi)
                    guard let dur = ScoreSanity.duration(of: ev.value) else {
                        c.add(.error, .invalidNoteValue, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(loc): invalid note value (dots: \(ev.value.dots), tuplet: \(ev.value.tuplet.map { "\($0.actual):\($0.normal)" } ?? "–")).")
                        continue
                    }
                    valid.append(ev)
                    if dur < shortestPlausibleValue {
                        c.add(.warning, .tinyValue, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(loc): very short note value (\(ev.value)) – shorter than a thirty-second note.")
                    }
                    var seen: [Int: SpelledPitch] = [:]
                    var duplicates: [SpelledPitch] = []
                    var outside: [SpelledPitch] = []
                    for head in ev.notes {
                        noteCount += 1
                        let p = head.pitch
                        if !(-2...2).contains(p.alter) {
                            c.add(.warning, .invalidPitch, measure: mi, event: ev.id, staff: si, voice: vi,
                                  message: "\(loc): unusual accidental (\(p.alter)) on \(p.step.letter).")
                        }
                        if !(0...127).contains(p.midi) {
                            c.add(.error, .invalidPitch, measure: mi, event: ev.id, staff: si, voice: vi,
                                  message: "\(loc): pitch outside the MIDI range.")
                        } else if !keyboard.contains(p.midi) {
                            outside.append(p)
                        }
                        if let f = head.finger, !(1...5).contains(f) {
                            c.add(.warning, .invalidFinger, measure: mi, event: ev.id, staff: si, voice: vi,
                                  message: "\(loc): there is no fingering \(f) (only 1–5).")
                        }
                        if seen[p.midi] != nil { duplicates.append(p) } else { seen[p.midi] = p }
                    }
                    if !duplicates.isEmpty {
                        let names = duplicates.map(MessageText.pitch).joined(separator: ", ")
                        c.add(.warning, .duplicateNote, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(loc): note \(names) appears twice in the chord.")
                    }
                    if !outside.isEmpty {
                        let names = outside.map(MessageText.pitch).joined(separator: ", ")
                        let kb = "\(MessageText.midiName(keyboard.lowerBound))–\(MessageText.midiName(keyboard.upperBound))"
                        c.add(.warning, .outOfRange, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(loc): \(names) is outside the keyboard (\(kb)). Move it by octaves with “Adapt to Keyboard”.")
                    }
                }
                staffResult.append(valid)
            }
            result.append(staffResult)
        }
        for (id, n) in idCount where n > 1 {
            let loc = firstLocation[id]
            c.add(.error, .duplicateEventID, measure: loc.flatMap { score.measureIndex(at: $0.2) }, event: id,
                  staff: loc?.0, voice: loc?.1, message: "Event ID \(id) appears \(n) times (IDs must be unique).")
        }
        if noteCount == 0 && !score.measures.isEmpty {
            c.add(.warning, .emptyScore, message: "The score contains no notes.")
        }
        return result
    }

    // MARK: Measure totals, overlaps, bar line

    static func checkCoverage(_ score: Score, voices: [[[VoiceEvent]]], _ c: inout IssueCollector) {
        let bounds: [(start: Fraction, end: Fraction)] = score.measures.map { m in
            (m.offset, m.offset + (ScoreSanity.duration(of: m) ?? .zero))
        }
        guard let scoreEnd = bounds.last?.end else { return }
        for (si, staffVoices) in voices.enumerated() {
            let staff = score.staves[si]
            for (vi, events) in staffVoices.enumerated() where !events.isEmpty {
                var intervals: [(Fraction, Fraction)] = []
                var maxEnd = Fraction.zero
                var maxEndID: Int?
                for ev in events {
                    let mi = score.measureIndex(at: ev.offset)
                    let loc = MessageText.location(score, measure: mi, staff: si, voice: vi)
                    let end = ev.offset + (ScoreSanity.duration(of: ev.value) ?? .zero)
                    if ev.offset < .zero || ev.offset >= scoreEnd {
                        c.add(.error, .eventOutsideScore, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(MessageText.staff(si, staff)), voice \(vi + 1): event is outside the measures (position \(ev.offset)).")
                        continue
                    }
                    if end > scoreEnd {
                        c.add(.error, .eventOutsideScore, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(loc): note extends past the end of the piece.")
                    } else if let mi, end > bounds[mi].end {
                        c.add(.error, .crossesBarline, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(loc): \(ev.value) extends past the bar line (measure overfull, or split the note with a tie).")
                    }
                    if ev.offset < maxEnd {
                        let other = maxEndID.map { " (event \($0))" } ?? ""
                        c.add(.error, .overlappingEvents, measure: mi, event: ev.id, staff: si, voice: vi,
                              message: "\(loc): event overlaps the previous one\(other). Simultaneous notes belong in a chord or a second voice.")
                    }
                    intervals.append((ev.offset, min(end, scoreEnd)))
                    if end > maxEnd { maxEnd = end; maxEndID = ev.id }
                }
                // Summarize covered areas and measure the gaps individually.
                var merged: [(Fraction, Fraction)] = []
                for iv in intervals.sorted(by: { $0.0 < $1.0 }) {
                    if let last = merged.last, iv.0 <= last.1 {
                        merged[merged.count - 1].1 = max(last.1, iv.1)
                    } else {
                        merged.append(iv)
                    }
                }
                var j = 0
                for (mi, b) in bounds.enumerated() {
                    while j < merged.count && merged[j].1 <= b.start { j += 1 }
                    var covered = Fraction.zero
                    var k = j
                    while k < merged.count && merged[k].0 < b.end {
                        covered += min(merged[k].1, b.end) - max(merged[k].0, b.start)
                        k += 1
                    }
                    let length = b.end - b.start
                    let missing = length - covered
                    guard missing > .zero else { continue }
                    let bt = score.measures[mi].time.beatType
                    let loc = MessageText.location(score, measure: mi, staff: si, voice: vi)
                    if vi == 0 {
                        c.add(.error, .measureUnderfull, measure: mi, staff: si, voice: vi,
                              message: "\(loc): the note values add up to only \(MessageText.duration(covered, beatType: bt)) instead of \(MessageText.duration(length, beatType: bt)) – \(MessageText.duration(missing, beatType: bt)) missing.")
                    } else if covered > .zero {
                        // Second voices may be missing in whole measures, but gaps within a measure must not
                        // be: there should be (possibly invisible) pauses there.
                        c.add(.warning, .measureUnderfull, measure: mi, staff: si, voice: vi,
                              message: "\(loc): gap of \(MessageText.duration(missing, beatType: bt)) – fill it with (invisible) rests.")
                    }
                }
            }
        }
    }

    // MARK: Ties

    static func checkTies(_ score: Score, voices: [[[VoiceEvent]]], _ c: inout IssueCollector) {
        for (si, staffVoices) in voices.enumerated() {
            // Per voice: Start time → Events and end time → Events.
            var starts: [[Fraction: [VoiceEvent]]] = []
            var ends: [[Fraction: [VoiceEvent]]] = []
            for events in staffVoices {
                var s: [Fraction: [VoiceEvent]] = [:], e: [Fraction: [VoiceEvent]] = [:]
                for ev in events {
                    s[ev.offset, default: []].append(ev)
                    e[ev.offset + (ScoreSanity.duration(of: ev.value) ?? .zero), default: []].append(ev)
                }
                starts.append(s); ends.append(e)
            }
            for (vi, events) in staffVoices.enumerated() {
                for ev in events {
                    let end = ev.offset + (ScoreSanity.duration(of: ev.value) ?? .zero)
                    let mi = score.measureIndex(at: ev.offset)
                    let loc = MessageText.location(score, measure: mi, staff: si, voice: vi)
                    for head in ev.notes where head.tieStart {
                        let midi = head.pitch.midi
                        let next = starts[vi][end] ?? []
                        if next.contains(where: { $0.notes.contains { $0.pitch.midi == midi && $0.tieStop } }) { continue }
                        if next.contains(where: { $0.notes.contains { $0.pitch.midi == midi } }) {
                            c.add(.warning, .danglingTie, measure: mi, event: ev.id, staff: si, voice: vi,
                                  message: "\(loc): tie on \(MessageText.pitch(head.pitch)), but the following note has no tie end.")
                            continue
                        }
                        let otherVoice = starts.indices.contains { ov in
                            ov != vi && (starts[ov][end] ?? []).contains { $0.notes.contains { $0.pitch.midi == midi && $0.tieStop } }
                        }
                        if otherVoice {
                            c.add(.info, .tieAcrossVoices, measure: mi, event: ev.id, staff: si, voice: vi,
                                  message: "\(loc): tie on \(MessageText.pitch(head.pitch)) changes voice – the note is struck again when practicing.")
                        } else {
                            c.add(.warning, .danglingTie, measure: mi, event: ev.id, staff: si, voice: vi,
                                  message: "\(loc): tie on \(MessageText.pitch(head.pitch)) without a matching following note.")
                        }
                    }
                    for head in ev.notes where head.tieStop {
                        let midi = head.pitch.midi
                        let prev = ends[vi][ev.offset] ?? []
                        if prev.contains(where: { $0.notes.contains { $0.pitch.midi == midi && $0.tieStart } }) { continue }
                        let otherVoice = ends.indices.contains { ov in
                            ov != vi && (ends[ov][ev.offset] ?? []).contains { $0.notes.contains { $0.pitch.midi == midi && $0.tieStart } }
                        }
                        if !otherVoice {
                            c.add(.warning, .tieWithoutStart, measure: mi, event: ev.id, staff: si, voice: vi,
                                  message: "\(loc): tie end on \(MessageText.pitch(head.pitch)) without a tie start – the note is struck again.")
                        }
                    }
                }
            }
        }
    }

    // MARK: Outlier

    static func checkLeaps(_ score: Score, voices: [[[VoiceEvent]]], _ c: inout IssueCollector) {
        for (si, staffVoices) in voices.enumerated() {
            for (vi, events) in staffVoices.enumerated() {
                var prev: VoiceEvent?
                for ev in events where !ev.isRest {
                    defer { prev = ev }
                    guard let p = prev else { continue }
                    // Smallest distance between the two events: A chord change C3/C5 → C3 is not a jump.
                    var best: (Int, SpelledPitch, SpelledPitch)?
                    for a in p.notes { for b in ev.notes {
                        let d = abs(a.pitch.midi - b.pitch.midi)
                        if best.map({ d < $0.0 }) ?? true { best = (d, a.pitch, b.pitch) }
                    } }
                    guard let (d, from, to) = best, d > maxLeap else { continue }
                    let mi = score.measureIndex(at: ev.offset)
                    c.add(.warning, .largeLeap, measure: mi, event: ev.id, staff: si, voice: vi,
                          message: "\(MessageText.location(score, measure: mi, staff: si, voice: vi)): jump from \(MessageText.pitch(from)) to \(MessageText.pitch(to)) (\(d) half steps, more than two octaves) – check the octave.")
                }
            }
        }
    }

    static func checkSpans(_ score: Score, voices: [[[VoiceEvent]]], _ c: inout IssueCollector) {
        struct Key: Hashable { var hand: Hand; var offset: Fraction }
        struct Group { var low: SpelledPitch; var high: SpelledPitch; var eventID: Int; var staff: Int }
        var groups: [Key: Group] = [:]
        for (si, staffVoices) in voices.enumerated() {
            let staff = score.staves[si]
            for events in staffVoices {
                for ev in events {
                    for head in ev.notes {
                        let k = Key(hand: ScoreSanity.hand(of: head, in: staff), offset: ev.offset)
                        if var g = groups[k] {
                            if head.pitch.midi < g.low.midi { g.low = head.pitch }
                            if head.pitch.midi > g.high.midi { g.high = head.pitch }
                            groups[k] = g
                        } else {
                            groups[k] = Group(low: head.pitch, high: head.pitch, eventID: ev.id, staff: si)
                        }
                    }
                }
            }
        }
        for (k, g) in groups.sorted(by: { $0.key.offset < $1.key.offset }) {
            let span = g.high.midi - g.low.midi
            guard span > maxSpan else { continue }
            let mi = score.measureIndex(at: k.offset)
            let where_ = mi.map { "Measure \(score.measures[$0].number)" } ?? "Unknown measure"
            c.add(.warning, .wideSpan, measure: mi, event: g.eventID, staff: g.staff,
                  message: "\(where_), \(k.hand.displayName): hand span \(MessageText.pitch(g.low))–\(MessageText.pitch(g.high)) (\(span) half steps) is larger than a tenth.")
        }
    }

    // MARK: Key

    /// Compares the played note classes with the notation in each key section.
    ///
    /// Why count pitch classes instead of using the spelling? Transfer errors (e.g. MIDI import without a
    /// key) show in many notes being outside the scale, however they were written. A different key signature
    /// is only suggested if it leaves clearly fewer foreign notes; chromatic pieces trigger a hint at most.
    /// In minor, the raised 6th/7th degree (F♯/G♯ in A minor) counts as belonging to the scale.
    static func checkKeys(_ score: Score, voices: [[[VoiceEvent]]], _ c: inout IssueCollector) {
        guard !score.measures.isEmpty else { return }
        struct Region { var first: Int; var last: Int; var key: KeySignature }
        var regions: [Region] = []
        for (i, m) in score.measures.enumerated() {
            if let r = regions.last, r.key.fifths == m.key.fifths, r.key.mode == m.key.mode {
                regions[regions.count - 1].last = i
            } else {
                regions.append(Region(first: i, last: i, key: m.key))
            }
        }
        struct Attack { var pitch: SpelledPitch; var weight: Double; var offset: Fraction }
        var perRegion = [[Attack]](repeating: [], count: regions.count)
        var regionOfMeasure = [Int](repeating: 0, count: score.measures.count)
        for (ri, r) in regions.enumerated() { for m in r.first...r.last { regionOfMeasure[m] = ri } }
        for staffVoices in voices {
            for events in staffVoices {
                for ev in events {
                    guard let mi = score.measureIndex(at: ev.offset) else { continue }
                    let w = (ScoreSanity.duration(of: ev.value) ?? .zero).doubleValue
                    for head in ev.notes where !head.tieStop {
                        perRegion[regionOfMeasure[mi]].append(Attack(pitch: head.pitch, weight: w, offset: ev.offset))
                    }
                }
            }
        }
        for (ri, r) in regions.enumerated() {
            let attacks = perRegion[ri]
            guard attacks.count >= 8 else { continue }
            var counts = [Int](repeating: 0, count: 12)
            var weights = [Double](repeating: 0, count: 12)
            for a in attacks {
                let pc = ChordDetector.mod12(a.pitch.midi)
                counts[pc] += 1
                weights[pc] += a.weight
            }
            let total = attacks.count
            let given = KeyEstimator.foreignCount(counts, fifths: r.key.fifths)
            let ratio = Double(given) / Double(total)
            var reported = false
            if given >= 3 && ratio >= 0.05 {
                // Best other pre-arrangement; Draw (unison: F/G major) over the notation.
                var best: (fifths: Int, foreign: Int, agree: Int)?
                for f in -7...7 where f != r.key.fifths {
                    let foreign = KeyEstimator.foreignCount(counts, fifths: f)
                    let sig = KeySignature(fifths: f)
                    let agree = attacks.filter { sig.alter(for: $0.pitch.step) == $0.pitch.alter }.count
                    if let b = best {
                        if foreign < b.foreign || (foreign == b.foreign && (agree > b.agree || (agree == b.agree && abs(f) < abs(b.fifths)))) {
                            best = (f, foreign, agree)
                        }
                    } else {
                        best = (f, foreign, agree)
                    }
                }
                if let b = best, b.foreign * 3 <= given, given - b.foreign >= 2 {
                    let suggestion = KeyEstimator.bestMode(weights: weights, fifths: b.fifths)
                    let percent = Int((ratio * 100).rounded())
                    c.add(.warning, .keyMismatch, measure: r.first,
                          message: "Check the key (from measure \(score.measures[r.first].number)): \(given) of \(total) notes (\(percent)%) don't match the key signature \(r.key.displayName). The pitch classes point more to \(suggestion.displayName) (\(MessageText.signature(suggestion.fifths))).",
                          suggestedKey: suggestion)
                    reported = true
                } else if ratio >= 0.25 {
                    c.add(.info, .keyMismatch, measure: r.first,
                          message: "From measure \(score.measures[r.first].number) many notes don't belong to the scale (\(Int((ratio * 100).rounded()))%) – chromatic piece, or check the key.")
                    reported = true
                }
            }
            guard !reported else { continue }
            // Tone gender: only report if profile correlation AND closing tone speak for it.
            let majorTonic = ChordDetector.mod12(7 * r.key.fifths)
            let minorTonic = ChordDetector.mod12(majorTonic + 9)
            let cMaj = KeyEstimator.correlation(weights, profile: KeyEstimator.majorProfile, tonic: majorTonic)
            let cMin = KeyEstimator.correlation(weights, profile: KeyEstimator.minorProfile, tonic: minorTonic)
            guard let lastOffset = attacks.map(\.offset).max(),
                  let finalBass = attacks.filter({ $0.offset == lastOffset }).map({ $0.pitch.midi }).min() else { continue }
            let finalPC = ChordDetector.mod12(finalBass)
            if r.key.mode == .major && cMin > cMaj + 0.1 && finalPC == minorTonic {
                let k = KeySignature(fifths: r.key.fifths, mode: .minor)
                c.add(.info, .modeMismatch, measure: r.first,
                      message: "Check major or minor: the piece sounds and ends more in \(k.displayName) than in \(r.key.displayName).",
                      suggestedKey: k)
            } else if r.key.mode == .minor && cMaj > cMin + 0.1 && finalPC == majorTonic {
                let k = KeySignature(fifths: r.key.fifths, mode: .major)
                c.add(.info, .modeMismatch, measure: r.first,
                      message: "Check major or minor: the piece sounds and ends more in \(k.displayName) than in \(r.key.displayName).",
                      suggestedKey: k)
            }
        }
    }
}

// MARK: - Key assessment

/// Estimates tones from tone classes (Krumhansl-Kessler profiles).
///
/// Public, because both MIDI import (SMF without key signature meta-event) and the workshop editor must
/// suggest a preview.
public enum KeyEstimator {
    static let majorProfile: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minorProfile: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    /// Best key for weighted tone classes (12 values, e.g., pitch duration). `nil` without data. For
    /// enharmonically identical notations, the one with fewer signs (Des instead of Cis) wins.
    public static func estimate(weights: [Double]) -> KeySignature? {
        guard weights.count == 12, weights.contains(where: { $0 > 0 }) else { return nil }
        var best: (KeySignature, Double)?
        for f in -6...6 {
            let major = ChordDetector.mod12(7 * f)
            for (mode, profile, tonic) in [(KeySignature.Mode.major, majorProfile, major),
                                           (.minor, minorProfile, ChordDetector.mod12(major + 9))] {
                let r = correlation(weights, profile: profile, tonic: tonic)
                if best.map({ r > $0.1 + 1e-12 }) ?? true { best = (KeySignature(fifths: f, mode: mode), r) }
            }
        }
        return best?.0
    }

    /// Best key for all notes of a score (weighted with the duration).
    public static func estimate(for score: Score) -> KeySignature? {
        var w = [Double](repeating: 0, count: 12)
        for (_, _, ev, head) in score.allNotes() where !head.tieStop {
            w[ChordDetector.mod12(head.pitch.midi)] += (ScoreSanity.duration(of: ev.value) ?? .zero).doubleValue
        }
        return estimate(weights: w)
    }

    /// Hard or soft to a firm imprint.
    static func bestMode(weights: [Double], fifths: Int) -> KeySignature {
        let major = ChordDetector.mod12(7 * fifths)
        let rMaj = correlation(weights, profile: majorProfile, tonic: major)
        let rMin = correlation(weights, profile: minorProfile, tonic: ChordDetector.mod12(major + 9))
        return KeySignature(fifths: fifths, mode: rMin > rMaj ? .minor : .major)
    }

    /// Number of lead-foreign strikes for a pre-order (major or minor including increased 6th/7th stage, the
    /// cheaper one counts – the pre-order is checked, not the key signature).
    static func foreignCount(_ counts: [Int], fifths: Int) -> Int {
        let t = ChordDetector.mod12(7 * fifths)
        let diatonic = Set([0, 2, 4, 5, 7, 9, 11].map { ChordDetector.mod12(t + $0) })
        // Relative minor (root note t+9): raised 6th = t+6, raised 7th = t+8.
        let minor = diatonic.union([ChordDetector.mod12(t + 6), ChordDetector.mod12(t + 8)])
        let fMaj = (0..<12).filter { !diatonic.contains($0) }.reduce(0) { $0 + counts[$1] }
        let fMin = (0..<12).filter { !minor.contains($0) }.reduce(0) { $0 + counts[$1] }
        // Minor exceptions only if the piece is typically in the minor key (leading tone actually present);
        // otherwise, "C major with many flats" would never stand out. The leading tone alone is sufficient as an
        // indication.
        return counts[ChordDetector.mod12(t + 8)] > 0 ? min(fMaj, fMin) : fMaj
    }

    /// Pearson correlation of tone class weights with a rotated profile.
    static func correlation(_ h: [Double], profile: [Double], tonic: Int) -> Double {
        let p = (0..<12).map { profile[ChordDetector.mod12($0 - tonic)] }
        let mh = h.reduce(0, +) / 12, mp = p.reduce(0, +) / 12
        var num = 0.0, dh = 0.0, dp = 0.0
        for i in 0..<12 {
            num += (h[i] - mh) * (p[i] - mp)
            dh += (h[i] - mh) * (h[i] - mh)
            dp += (p[i] - mp) * (p[i] - mp)
        }
        let den = (dh * dp).squareRoot()
        return den > 0 ? num / den : 0
    }
}

// MARK: - Internal helpers

/// Crash-proof basic sizes for examination, arrangement, chord recognition and fingering.
///
/// Why necessary? `NoteValue.duration` and `TimeSignature.measureDuration` generate `Fraction`s that
/// terminate via `precondition` when the denominator is 0. Imported files may contain broken tuples (0:0) or
/// time signatures (4/0); in that case, it should be reported or skipped rather than crashed. Even absurd
/// notations (dots = 100) would cause the denominator to overflow.
enum ScoreSanity {
    static func isValid(_ value: NoteValue) -> Bool {
        guard (0...4).contains(value.dots) else { return false }
        if let t = value.tuplet { return (1...64).contains(t.actual) && (1...64).contains(t.normal) }
        return true
    }

    static func duration(of value: NoteValue) -> Fraction? { isValid(value) ? value.duration : nil }

    static func isValid(_ time: TimeSignature) -> Bool {
        (1...128).contains(time.beats) && (1...128).contains(time.beatType)
    }

    static func duration(of m: MeasureInfo) -> Fraction? {
        if let a = m.actualDuration { return a > .zero ? a : nil }
        return isValid(m.time) ? m.time.measureDuration : nil
    }

    /// End of a measure or `nil` if not computable.
    static func end(of m: MeasureInfo) -> Fraction? { duration(of: m).map { m.offset + $0 } }

    /// Sorted chronologically, in the original order in the event of a tie (stable).
    static func sorted(_ events: [VoiceEvent]) -> [VoiceEvent] {
        events.enumerated().sorted { ($0.element.offset, $0.offset) < ($1.element.offset, $1.offset) }.map(\.element)
    }

    static func hand(of head: NoteHead, in staff: Staff) -> Hand { head.hand ?? staff.hand }

    /// End of the score, if all measures are predictable.
    static func scoreEnd(_ score: Score) -> Fraction? {
        guard let last = score.measures.last else { return .zero }
        return end(of: last)
    }
}

/// Text blocks for reports and notices (German, technical terms in English according to docs/GLOSSARY.md).
enum MessageText {
    static func pitch(_ p: SpelledPitch) -> String { PitchNaming.standard.name(p) }

    static func midiName(_ midi: Int) -> String { pitch(SpelledPitch.spelling(forMIDI: midi)) }

    static func count(_ n: Int, _ singular: String, _ plural: String) -> String { "\(n) \(n == 1 ? singular : plural)" }

    /// Duration relative to the denominator of the time signature ("5/8" in 6/8), otherwise as a fraction of
    /// a whole.
    static func duration(_ f: Fraction, beatType: Int) -> String {
        guard beatType > 0 else { return f.description }
        let units = f * beatType
        return units.denominator == 1 ? "\(units.numerator)/\(beatType)" : f.description
    }

    static func staff(_ index: Int, _ staff: Staff) -> String { "Staff \(index + 1) (\(staff.hand.displayName))" }

    static func location(_ score: Score, measure: Int?, staff si: Int, voice vi: Int) -> String {
        let m = measure.map { "Measure \(score.measures[$0].number)" } ?? "Before the first measure"
        let st = si < score.staves.count ? staff(si, score.staves[si]) : "Staff \(si + 1)"
        return "\(m), \(st), voice \(vi + 1)"
    }

    static func octaves(_ n: Int) -> String {
        switch abs(n) {
        case 1: return "one octave"
        case 2: return "two octaves"
        case 3: return "three octaves"
        default: return "\(abs(n)) octaves"
        }
    }

    static func signature(_ fifths: Int) -> String {
        switch fifths {
        case 0: return "no sharps or flats"
        case 1: return "1 Sharp"
        case 2...: return "\(fifths) Sharps"
        case -1: return "1 Flat"
        default: return "\(-fifths) Flats"
        }
    }
}

/// Collect findings and sort them for the report.
struct IssueCollector {
    private var items: [ValidationIssue] = []

    mutating func add(_ severity: ValidationIssue.Severity, _ kind: ValidationIssue.Kind, measure: Int? = nil,
                      event: Int? = nil, staff: Int? = nil, voice: Int? = nil, message: String,
                      suggestedKey: KeySignature? = nil) {
        items.append(ValidationIssue(severity: severity, kind: kind, measureIndex: measure, eventID: event,
                                     staffIndex: staff, voiceIndex: voice, message: message, suggestedKey: suggestedKey))
    }

    func sorted() -> [ValidationIssue] {
        let ordered = items.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.severity != y.severity { return x.severity > y.severity }
            let mx = x.measureIndex ?? -1, my = y.measureIndex ?? -1
            if mx != my { return mx < my }
            return a.offset < b.offset
        }
        return ordered.enumerated().map { i, pair in
            var issue = pair.element
            issue.id = i
            return issue
        }
    }
}
