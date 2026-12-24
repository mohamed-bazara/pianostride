import Foundation
import MusicCore

/// Error in the TNT text with position (position-based) and German message.
public struct TNTError: LocalizedError, Equatable, Sendable {
    public var line: Int
    public var column: Int
    public var message: String

    public init(line: Int, column: Int, _ message: String) {
        self.line = line
        self.column = column
        self.message = message
    }

    public var errorDescription: String? { "Line \(line), column \(column): \(message)" }
}

/// TNT ("keyboard-based musical notation"): compact text format for lesson content, conveniently handwritten
/// and easy to compare in a staff.
///
/// Why use a custom format instead of MusicXML, ABC, or LilyPond? MusicXML cannot be written by hand; ABC
/// does not recognize separate hands with fingerings and uses relative octaves, which makes beginner lessons
/// prone to errors; and LilyPond requires its own interpreter. TNT accurately maps the app's data model
/// (absolute pitches, two hands, fingerings, chord symbols) and checks every measure—typos are detected
/// during loading, not during lessons.
///
/// ## Grammar
///
/// **Header lines** (`name: value`, in any order):
/// - `title: …`, `composer: …`, `arranger: …` (Text until the end of the line, `#` is not a comment here)
/// - `key: C|G|D|A|E|B|F#|C#|F|Bb|Eb|Ab|Db|Gb|Cb` or minor with `m`: `Am|Em|Dm|F#m|…`
/// - `time: 4/4` (also `3/4`, `6/8`, `C` = 4/4)
/// - `tempo: 100` (quarter per minute); with reference value `tempo: 60 q.` (dotted quarter)
/// - `pickup: 1/4` (onset length as a fraction of a whole note)
///
/// **Comments:** `#` at the beginning of a line or in line breaks after a blank space until the end of the
/// line.
///
/// **Voice lines:** `RH: …`, `LH: …`, second voices `RH2: …`, `LH2: …`. Multiple lines with the same prefix
/// are strung together. Only RH(2) ⇒ a system in the violin clef, only LH(2) ⇒ a system in the bass clef,
/// both ⇒ a large system.
///
/// **Events** (separated by empty space):
/// - Note: Pitch + duration + notes + optional `~` + optional `:Finger`, e.g., `C4q`, `F#3e.`, `Bb4h:2`,
///   `E4q~`. Pitch: `C D E F G A B` (international; `H` = `B`), accidentals `# ## b bb`, octave scientific
///   (C4 = middle C). Pitches are absolute – the accidental notation is not applied automatically (so write
///   `F#4` in G major).
/// - Duration: `w h q e s t` (Whole, Half, Quarter, Eighth, Sixteenth, Twentieth; extension `z` =
///   Twenty-fourth), points `.`/`..`. If the duration is missing, the duration of the previous note of this
///   voice applies (initially quarter).
/// - `~` binds to the next same pitch of this voice (if it is missing, it is an error).
/// - Rest: `rq`, `rh.`; `R` = full-measure rest. Extension: `xq` = invisible rest (placeholder).
/// - Chord: `[C4 E4 G4]q`, with fingering `[C4:1 E4:3 G4:5]h`, ties per note `[C4~ E4]h`.
/// - Triole: `{3 C4e D4e E4e}` (written values; generally `{N …}` or `{N:M …}`).
/// - bar line `|` (beat count is checked), `||` double bar, `|.` period; extension `|:` / `:|` repetition. A
///   full measure without `|` is automatically ended.
/// - The chord symbol `"Am"` and dynamics `!p`, `!mf` appear before the event to which they belong.
/// - Inline commands: `%time=3/4`, `%key=G` (directly after a bar line or at the beginning), `%tempo=80`
///   (`%tempo=60q.` also) and `%clef=bass|treble` (at the current position).
///
/// A measure closed with `|` must be full; only the last measure may be shorter during a pickup (it will then
/// become the supplementary closing beat). If a voice ends without a bar line in the middle of the time, it
/// is filled with rests (invisible in RH2/LH2). In RH2/LH2, rests in measures without notes are invisible.
///
/// ## Example
/// ```
/// title: Kuckuck
/// key: F
/// time: 3/4
/// tempo: 96
/// RH: "F" C5h:5 A4q:3 | C5h A4q | G4q A4q Bb4q:4 | "C" A4h G4q |
/// LH: [F3 A3]h. | [F3 A3]h. | [E3 G3 C4]h. | [E3 G3 C4]h. |
/// ```
public enum TNT {
    public static func parse(_ text: String) throws -> Score {
        var parser = TNTParser()
        return try parser.parse(text)
    }

    /// Write a score as TNT. For each block, there are `measuresPerLine` measures, with RH and LH lines
    /// alternating like a musical system. More than two voices per system, tempo or key changes in the middle
    /// of a note, and incomplete ending measures without a pickup cannot be represented and will be
    /// approximated.
    public static func format(_ score: Score, measuresPerLine: Int = 4) -> String {
        TNTFormatter(score: score, measuresPerLine: max(1, measuresPerLine)).format()
    }

    // MARK: Shared tables

    static let majorKeys: [Int: String] = [-7: "Cb", -6: "Gb", -5: "Db", -4: "Ab", -3: "Eb", -2: "Bb", -1: "F",
                                           0: "C", 1: "G", 2: "D", 3: "A", 4: "E", 5: "B", 6: "F#", 7: "C#"]
    static let minorKeys: [Int: String] = [-7: "Ab", -6: "Eb", -5: "Bb", -4: "F", -3: "C", -2: "G", -1: "D",
                                           0: "A", 1: "E", 2: "B", 3: "F#", 4: "C#", 5: "G#", 6: "D#", 7: "A#"]

    static func keyName(_ k: KeySignature) -> String {
        k.mode == .minor ? (minorKeys[k.fifths] ?? "A") + "m" : (majorKeys[k.fifths] ?? "C")
    }

    static func key(named raw: String) -> KeySignature? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("H") { s = "B" + s.dropFirst() }
        if s.hasSuffix("m") {
            let tonic = String(s.dropLast())
            return minorKeys.first { $0.value == tonic }.map { KeySignature(fifths: $0.key, mode: .minor) }
        }
        return majorKeys.first { $0.value == s }.map { KeySignature(fifths: $0.key) }
    }

    static let durationLetters: [Character: BaseValue] = ["w": .whole, "h": .half, "q": .quarter, "e": .eighth,
                                                          "s": .sixteenth, "t": .thirtySecond, "z": .sixtyFourth]

    static func letter(_ b: BaseValue) -> String {
        switch b {
        case .whole: return "w"
        case .half: return "h"
        case .quarter: return "q"
        case .eighth: return "e"
        case .sixteenth: return "s"
        case .thirtySecond: return "t"
        case .sixtyFourth: return "z"
        }
    }

    /// Standard denominator of a tuple with `n` notes: the largest power of two less than `n` (3:2, 5:4,
    /// 7:4).
    static func defaultNormal(_ n: Int) -> Int {
        var m = 1
        while m * 2 < n { m *= 2 }
        return m
    }

    /// Length for messages in the unit of the time signature (“3/4”, “5/8”).
    static func describe(_ f: Fraction, in time: TimeSignature) -> String {
        let n = f * time.beatType
        return n.denominator == 1 ? "\(n.numerator)/\(time.beatType)" : f.description
    }
}

// MARK: - Parser

struct TNTParser {
    enum VoiceID: Int, CaseIterable {
        case rh, rh2, lh, lh2
        var side: Int { (self == .rh || self == .rh2) ? 0 : 1 }
        var voiceIndex: Int { (self == .rh || self == .lh) ? 0 : 1 }
        init?(prefix: String) {
            switch prefix.uppercased() {
            case "RH": self = .rh
            case "RH2": self = .rh2
            case "LH": self = .lh
            case "LH2": self = .lh2
            default: return nil
            }
        }
    }

    struct Pos { var line: Int; var column: Int }
    struct Dur { var base: BaseValue; var dots: Int }
    struct Head { var pitch: SpelledPitch; var tie: Bool; var finger: Int?; var pos: Pos }

    enum Kind {
        case event(heads: [Head], dur: Dur?, tieAll: Bool)
        case rest(dur: Dur?, invisible: Bool)
        case measureRest
        case tupletStart(Tuplet)
        case tupletEnd
        case barline(MeasureInfo.Barline)
        case chordSymbol(String)
        case dynamic(Dynamic)
        case command(name: String, value: String)
    }

    struct Token { var kind: Kind; var pos: Pos }

    var title: String?
    var composer: String?
    var arranger: String?
    var key = KeySignature.cMajor
    var time = TimeSignature.common
    var tempo: Tempo?
    var pickupSpec: (value: Fraction, pos: Pos)?
    var streams: [VoiceID: [Token]] = [:]

    func fail(_ p: Pos, _ message: String) -> TNTError { TNTError(line: p.line, column: p.column, message) }

    // MARK: Lines

    mutating func parse(_ text: String) throws -> Score {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if normalized.hasPrefix("\u{FEFF}") { normalized.removeFirst() }
        for (index, rawLine) in normalized.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            try parseLine(Array(rawLine), number: index + 1)
        }
        guard !streams.isEmpty else {
            throw TNTError(line: 1, column: 1, "No voice line found – expected e.g. “RH: C4q D4q E4q F4q |”.")
        }
        return try build()
    }

    mutating func parseLine(_ chars: [Character], number: Int) throws {
        var i = 0
        while i < chars.count, chars[i].isWhitespace { i += 1 }
        guard i < chars.count, chars[i] != "#" else { return }
        let start = i
        while i < chars.count, chars[i].isLetter || chars[i].isNumber { i += 1 }
        let name = String(chars[start..<i])
        var j = i
        while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
        guard !name.isEmpty, j < chars.count, chars[j] == ":" else {
            throw TNTError(line: number, column: start + 1,
                           "Line without a prefix – expected a header line (e.g. “title: …”) or a voice (“RH: …”, “LH: …”).")
        }
        let contentStart = j + 1
        if let voice = VoiceID(prefix: name) {
            streams[voice, default: []] += try lex(chars, from: contentStart, line: number)
            return
        }
        var valueStart = contentStart
        while valueStart < chars.count, chars[valueStart].isWhitespace { valueStart += 1 }
        let value = String(chars[contentStart...]).trimmingCharacters(in: .whitespaces)
        let pos = Pos(line: number, column: valueStart + 1)
        switch name.lowercased() {
        case "title": title = value
        case "composer": composer = value.isEmpty ? nil : value
        case "arranger": arranger = value.isEmpty ? nil : value
        case "key":
            guard let k = TNT.key(named: value) else {
                throw fail(pos, "Unknown key “\(value)” – allowed are e.g. C, G, F, Bb, Am, F#m.")
            }
            key = k
        case "time":
            time = try parseTime(value, pos)
        case "tempo":
            tempo = try parseTempo(value, pos)
        case "pickup":
            pickupSpec = (try parseLength(value, pos), pos)
        default:
            throw TNTError(line: number, column: start + 1,
                           "Unknown header line “\(name):” – allowed: title, composer, arranger, key, time, tempo, pickup, RH, LH, RH2, LH2.")
        }
    }

    func parseTime(_ value: String, _ pos: Pos) throws -> TimeSignature {
        if value == "C" { return .common }
        let parts = value.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let b = parts[0], let t = parts[1], (1...32).contains(b), [1, 2, 4, 8, 16, 32, 64].contains(t) else {
            throw fail(pos, "Invalid time signature “\(value)” – expected e.g. 4/4, 3/4 or 6/8.")
        }
        return TimeSignature(b, t)
    }

    func parseTempo(_ value: String, _ pos: Pos) throws -> Tempo {
        let chars = Array(value.replacingOccurrences(of: " ", with: ""))
        var i = 0
        while i < chars.count, chars[i].isNumber || chars[i] == "." || chars[i] == "," {
            // A point after a digit belongs to the number only if another digit follows it.
            if chars[i] == "." || chars[i] == ",", !(i + 1 < chars.count && chars[i + 1].isNumber) { break }
            i += 1
        }
        guard let bpm = Double(String(chars[0..<i]).replacingOccurrences(of: ",", with: ".")), bpm > 0, bpm <= 400 else {
            throw fail(pos, "Invalid tempo “\(value)” – expected beats per minute (1–400), e.g. 100 or 60 q.")
        }
        guard i < chars.count else { return Tempo(bpm: bpm) }
        guard let base = TNT.durationLetters[chars[i]] else {
            throw fail(pos, "Unknown note value “\(String(chars[i...]))” for the beat – allowed: w h q e s (with dots).")
        }
        let dots = chars[(i + 1)...].count
        guard chars[(i + 1)...].allSatisfy({ $0 == "." }), dots <= 2 else {
            throw fail(pos, "Unexpected characters in tempo “\(value)”.")
        }
        return Tempo(bpm: bpm, beatUnit: NoteValue(base, dots: dots).duration)
    }

    func parseLength(_ value: String, _ pos: Pos) throws -> Fraction {
        let parts = value.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 2, let n = parts[0], let d = parts[1], n > 0, d > 0 { return Fraction(n, d) }
        if parts.count == 1, let n = parts[0], n > 0 { return Fraction(n) }
        throw fail(pos, "Invalid pickup length “\(value)” – expected a fraction like 1/4 or 3/8.")
    }

    // MARK: Lexer

    func lex(_ c: [Character], from start: Int, line: Int) throws -> [Token] {
        var tokens: [Token] = []
        var i = start
        func pos(_ k: Int) -> Pos { Pos(line: line, column: k + 1) }
        func at(_ k: Int) -> Character? { k < c.count ? c[k] : nil }
        func isSeparator(_ k: Int) -> Bool {
            guard let ch = at(k) else { return true }
            return ch.isWhitespace || ch == "|" || ch == "}" || ch == "]" || (ch == ":" && at(k + 1) == "|")
        }
        func requireSeparator(_ what: String) throws {
            if !isSeparator(i) {
                throw fail(pos(i), "Unexpected character “\(at(i).map(String.init) ?? "")” after \(what) – separate events with spaces.")
            }
        }
        func lexPitch() throws -> SpelledPitch {
            let p0 = i
            guard let letter = at(i), let step = Step(letter: letter), letter.isUppercase else {
                throw fail(pos(i), "Note name expected (C D E F G A B).")
            }
            i += 1
            var alter = 0
            while let ch = at(i), ch == "#" || ch == "b" {
                let delta = ch == "#" ? 1 : -1
                if alter != 0 && (alter > 0) != (delta > 0) {
                    throw fail(pos(i), "Sharp and flat mixed in one note.")
                }
                alter += delta
                if abs(alter) > 2 { throw fail(pos(i), "At most two accidentals per note (## or bb).") }
                i += 1
            }
            let o0 = i
            if at(i) == "-" { i += 1 }
            while let ch = at(i), ch.isNumber { i += 1 }
            guard i > o0, let octave = Int(String(c[o0..<i])) else {
                throw fail(pos(o0), "Octave is missing – e.g. “\(letter)4” (C4 = middle C).")
            }
            let pitch = SpelledPitch(step, alter, octave: octave)
            guard (0...127).contains(pitch.midi) else {
                throw fail(pos(p0), "The note “\(String(c[p0..<i]))” is outside the MIDI range.")
            }
            return pitch
        }
        func lexDuration() throws -> Dur? {
            guard let ch = at(i), let base = TNT.durationLetters[ch] else {
                if at(i) == "." { throw fail(pos(i), "Dot without a note value – write e.g. “q.”.") }
                return nil
            }
            i += 1
            var dots = 0
            while at(i) == "." {
                dots += 1
                i += 1
            }
            if dots > 2 { throw fail(pos(i - 1), "At most two dots per note value.") }
            return Dur(base: base, dots: dots)
        }
        func lexModifiers() throws -> (tie: Bool, finger: Int?) {
            var tie = false
            var finger: Int?
            while true {
                if at(i) == "~" {
                    if tie { throw fail(pos(i), "Duplicate “~”.") }
                    tie = true
                    i += 1
                } else if at(i) == ":", let next = at(i + 1), next.isNumber {
                    if finger != nil { throw fail(pos(i), "Fingering given twice.") }
                    i += 1
                    let f0 = i
                    while let ch = at(i), ch.isNumber { i += 1 }
                    guard let f = Int(String(c[f0..<i])), (1...5).contains(f) else {
                        throw fail(pos(f0), "Fingering must be between 1 (thumb) and 5 (little finger).")
                    }
                    finger = f
                } else if at(i) == ":", at(i + 1) != "|" {
                    throw fail(pos(i), "A fingering (1–5) is expected after “:”.")
                } else {
                    return (tie, finger)
                }
            }
        }

        while let ch = at(i) {
            if ch.isWhitespace { i += 1; continue }
            let p = pos(i)
            switch ch {
            case "#":
                return tokens
            case "|":
                i += 1
                var kind = MeasureInfo.Barline.regular
                if at(i) == "|" { kind = .double; i += 1 }
                else if at(i) == "." { kind = .final; i += 1 }
                else if at(i) == ":" { kind = .repeatStart; i += 1 }
                tokens.append(Token(kind: .barline(kind), pos: p))
            case ":" where at(i + 1) == "|":
                i += 2
                tokens.append(Token(kind: .barline(.repeatEnd), pos: p))
            case "\"":
                i += 1
                let s0 = i
                while let q = at(i), q != "\"" { i += 1 }
                guard at(i) == "\"" else { throw fail(p, "Chord symbol without a closing quotation mark.") }
                let text = String(c[s0..<i]).trimmingCharacters(in: .whitespaces)
                i += 1
                guard !text.isEmpty else { throw fail(p, "Empty chord symbol.") }
                tokens.append(Token(kind: .chordSymbol(text), pos: p))
            case "!":
                i += 1
                let s0 = i
                while let q = at(i), q.isLetter { i += 1 }
                let name = String(c[s0..<i])
                guard let d = Dynamic(rawValue: name) else {
                    throw fail(p, "Unknown dynamics “!\(name)” – allowed: ppp pp p mp mf f ff fff.")
                }
                tokens.append(Token(kind: .dynamic(d), pos: p))
            case "%":
                i += 1
                let s0 = i
                while let q = at(i), !q.isWhitespace { i += 1 }
                let body = String(c[s0..<i])
                let parts = body.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2, ["tempo", "time", "key", "clef"].contains(parts[0].lowercased()) else {
                    throw fail(p, "Unknown command “%\(body)” – allowed: %tempo=80, %time=3/4, %key=G, %clef=bass.")
                }
                tokens.append(Token(kind: .command(name: parts[0].lowercased(), value: parts[1]), pos: p))
            case "[":
                i += 1
                var heads: [Head] = []
                while true {
                    while let q = at(i), q.isWhitespace { i += 1 }
                    guard let q = at(i) else { throw fail(p, "Chord without a closing bracket “]”.") }
                    if q == "]" { i += 1; break }
                    let hp = pos(i)
                    let pitch = try lexPitch()
                    if at(i).map(TNT.durationLetters.keys.contains) == true {
                        throw fail(pos(i), "In a chord the duration goes after the bracket, e.g. “[C4 E4 G4]q”.")
                    }
                    let mods = try lexModifiers()
                    heads.append(Head(pitch: pitch, tie: mods.tie, finger: mods.finger, pos: hp))
                    if !isSeparator(i) {
                        throw fail(pos(i), "Unexpected character “\(at(i).map(String.init) ?? "")” in the chord.")
                    }
                }
                guard !heads.isEmpty else { throw fail(p, "Empty chord “[]”.") }
                let dur = try lexDuration()
                var tieAll = false
                if at(i) == "~" { tieAll = true; i += 1 }
                if at(i) == ":" && at(i + 1) != "|" {
                    throw fail(pos(i), "Give the fingering in a chord per note, e.g. “[C4:1 E4:3]q”.")
                }
                try requireSeparator("the chord")
                tokens.append(Token(kind: .event(heads: heads, dur: dur, tieAll: tieAll), pos: p))
            case "{":
                i += 1
                let n0 = i
                while let q = at(i), q.isNumber { i += 1 }
                guard let n = Int(String(c[n0..<i])), (2...32).contains(n) else {
                    throw fail(p, "The number is missing after “{”, e.g. “{3 C4e D4e E4e}”.")
                }
                var normal = TNT.defaultNormal(n)
                if at(i) == ":" {
                    i += 1
                    let m0 = i
                    while let q = at(i), q.isNumber { i += 1 }
                    guard let m = Int(String(c[m0..<i])), m > 0 else {
                        throw fail(pos(m0), "The denominator is missing after “{\(n):”, e.g. “{2:3 …}”.")
                    }
                    normal = m
                } else if n == 2 {
                    throw fail(p, "For a tuplet of 2 notes give the ratio, e.g. “{2:3 C4e D4e}”.")
                }
                guard normal != n else { throw fail(p, "A tuplet \(n):\(normal) doesn't change the duration.") }
                try requireSeparator("“{\(n)”")
                tokens.append(Token(kind: .tupletStart(Tuplet(actual: n, normal: normal)), pos: p))
            case "}":
                i += 1
                tokens.append(Token(kind: .tupletEnd, pos: p))
            case "R":
                i += 1
                try requireSeparator("“R”")
                tokens.append(Token(kind: .measureRest, pos: p))
            case "r", "x":
                i += 1
                let dur = try lexDuration()
                try requireSeparator("the rest")
                tokens.append(Token(kind: .rest(dur: dur, invisible: ch == "x"), pos: p))
            default:
                guard ch.isUppercase, Step(letter: ch) != nil else {
                    if ch.isLetter, Step(letter: ch) != nil {
                        throw fail(p, "Write note names in capitals: “\(ch.uppercased())” instead of “\(ch)”.")
                    }
                    throw fail(p, "Unexpected character “\(ch)”.")
                }
                let pitch = try lexPitch()
                let dur = try lexDuration()
                let mods = try lexModifiers()
                try requireSeparator("the note")
                tokens.append(Token(kind: .event(heads: [Head(pitch: pitch, tie: mods.tie, finger: mods.finger, pos: p)],
                                                 dur: dur, tieAll: false), pos: p))
            }
        }
        return tokens
    }

    // MARK: Beat layout

    struct Layout {
        var pickup: Fraction?
        var time: TimeSignature
        var key: KeySignature
        var timeAt: [Int: TimeSignature] = [:]
        var keyAt: [Int: KeySignature] = [:]
        var measures: [MeasureInfo] = []

        mutating func measure(_ i: Int) -> MeasureInfo {
            while measures.count <= i {
                let n = measures.count
                let prev = measures.last
                let t = timeAt[n] ?? prev?.time ?? time
                let k = keyAt[n] ?? prev?.key ?? key
                var info = MeasureInfo(number: pickup != nil ? n : n + 1, offset: prev?.end ?? .zero, time: t, key: k)
                if n == 0, let p = pickup { info.actualDuration = p }
                measures.append(info)
            }
            return measures[i]
        }
    }

    /// First run-through: collect measure and key changes from all voices (they apply globally).
    func collectMeterCommands(into layout: inout Layout) throws {
        var setBy: [String: (value: String, pos: Pos)] = [:]
        for voice in VoiceID.allCases {
            guard let tokens = streams[voice] else { continue }
            var measure = 0
            var contentInMeasure = false
            for t in tokens {
                switch t.kind {
                case .barline:
                    measure += 1
                    contentInMeasure = false
                case .event, .rest, .measureRest, .tupletStart:
                    contentInMeasure = true
                case .command(let name, let value) where name == "time" || name == "key":
                    guard !contentInMeasure else {
                        throw fail(t.pos, "“%\(name)” must come directly after a bar line “|” or at the beginning.")
                    }
                    let id = "\(name)@\(measure)"
                    if let prev = setBy[id], prev.value != value {
                        throw fail(t.pos, "Contradictory value “%\(name)=\(value)” – line \(prev.pos.line) says “\(prev.value)”.")
                    }
                    setBy[id] = (value, t.pos)
                    if name == "time" {
                        layout.timeAt[measure] = try parseTime(value, t.pos)
                    } else {
                        guard let k = TNT.key(named: value) else {
                            throw fail(t.pos, "Unknown key “\(value)” – allowed are e.g. C, G, F, Bb, Am, F#m.")
                        }
                        layout.keyAt[measure] = k
                    }
                default:
                    break
                }
            }
        }
    }

    // MARK: Voices

    struct VoiceResult {
        var events: [VoiceEvent] = []
        var end = Fraction.zero
        var measureCount = 0
        var shortBarline: (measure: Int, pos: Pos, message: String)?
        var barlines: [Int: MeasureInfo.Barline] = [:]
        var tempos: [(TempoChange, Pos)] = []
        var clefs: [ClefChange] = []
    }

    func parseVoice(_ tokens: [Token], layout: inout Layout) throws -> VoiceResult {
        var r = VoiceResult()
        var mi = 0
        var pos = Fraction.zero
        var tuplet: (Tuplet, Pos, Int)?
        var lastDur = Dur(base: .quarter, dots: 0)
        var pendingSymbol: (String, Pos)?
        var pendingDynamic: (Dynamic, Pos)?
        var pendingTies: [(midi: Int, pos: Pos)] = []

        func measureEnd() -> Fraction { layout.measure(mi).end }
        func advanceIfFull() {
            if pos == measureEnd() && pos > layout.measure(mi).offset { mi += 1 }
        }
        func place(_ value: NoteValue, at p: Pos) throws {
            let m = layout.measure(mi)
            if pos + value.duration > m.end {
                throw fail(p, "Measure \(m.number) is too long: \(TNT.describe(pos + value.duration - m.offset, in: m.time)) instead of \(TNT.describe(m.duration, in: m.time)). Connect across the bar line with a tie “~”.")
            }
        }
        func attachPending(_ ev: inout VoiceEvent) {
            if let s = pendingSymbol { ev.chordSymbol = s.0; pendingSymbol = nil }
            if let d = pendingDynamic { ev.dynamic = d.0; pendingDynamic = nil }
        }

        for t in tokens {
            // A measure that is too short is only allowed at the end of the voice (final measure at pickup).
            if let short = r.shortBarline {
                switch t.kind {
                case .barline: break
                default: throw fail(short.pos, short.message)
                }
            }
            switch t.kind {
            case .event(let heads, let durSpec, let tieAll):
                advanceIfFull()
                let d = durSpec ?? lastDur
                lastDur = d
                let value = NoteValue(d.base, dots: d.dots, tuplet: tuplet?.0)
                try place(value, at: t.pos)
                var notes = heads.map { h in
                    NoteHead(h.pitch, tieStart: h.tie || tieAll, finger: h.finger)
                }
                // Close the arcs from the previous event.
                for tie in pendingTies {
                    guard let k = notes.firstIndex(where: { $0.pitch.midi == tie.midi }) else {
                        throw fail(tie.pos, "Tie “~” without a matching following note (same pitch directly after it).")
                    }
                    notes[k].tieStop = true
                }
                pendingTies = zip(notes, heads).filter { $0.0.tieStart }.map { ($0.0.pitch.midi, $0.1.pos) }
                var ev = VoiceEvent(id: 0, offset: pos, value: value, notes: notes)
                attachPending(&ev)
                r.events.append(ev)
                pos += value.duration
            case .rest(let durSpec, let invisible):
                advanceIfFull()
                if let tie = pendingTies.first {
                    throw fail(tie.pos, "Tie “~” ends on a rest.")
                }
                let d = durSpec ?? lastDur
                lastDur = d
                let value = NoteValue(d.base, dots: d.dots, tuplet: tuplet?.0)
                try place(value, at: t.pos)
                var ev = VoiceEvent(id: 0, offset: pos, value: value, invisible: invisible)
                attachPending(&ev)
                r.events.append(ev)
                pos += value.duration
            case .measureRest:
                advanceIfFull()
                if let tie = pendingTies.first { throw fail(tie.pos, "Tie “~” ends on a rest.") }
                if tuplet != nil { throw fail(t.pos, "“R” is not allowed inside a tuplet.") }
                let m = layout.measure(mi)
                guard pos == m.offset else {
                    throw fail(t.pos, "“R” (whole-measure rest) can only be at the beginning of a measure.")
                }
                _ = layout.measure(mi + 1) // Create the next measure so that pickup detection works
                var rests = ScoreBuilder.restEvents(from: m.offset, to: m.end, measures: layout.measures, invisible: false)
                if !rests.isEmpty { attachPending(&rests[0]) }
                r.events += rests
                pos = m.end
            case .tupletStart(let tp):
                if let open = tuplet { throw fail(t.pos, "Nested tuplets are not supported (open since column \(open.1.column)).") }
                tuplet = (tp, t.pos, r.events.count)
            case .tupletEnd:
                guard let open = tuplet else { throw fail(t.pos, "“}” without an opening “{”.") }
                if open.2 == r.events.count { throw fail(open.1, "Empty tuplet.") }
                tuplet = nil
            case .barline(let kind):
                if let open = tuplet { throw fail(open.1, "Tuplet without a closing “}” before the bar line.") }
                if let p = pendingSymbol { throw fail(p.1, "Chord symbol “\(p.0)” without a following event.") }
                if let p = pendingDynamic { throw fail(p.1, "Dynamics “!\(p.0.rawValue)” without a following event.") }
                let m = layout.measure(mi)
                if kind == .repeatStart && pos == m.offset {
                    // ":| |:" – the beginning of the repetition belongs to the bar line before it.
                    if mi > 0 { r.barlines[mi - 1] = stronger(r.barlines[mi - 1], kind) }
                    continue
                }
                if pos == m.offset {
                    throw fail(t.pos, "Empty measure \(m.number) – write “R” for a whole-measure rest.")
                }
                if pos < m.end {
                    let missing = m.end - pos
                    r.shortBarline = (mi, t.pos,
                        "Measure \(m.number) is too short: \(TNT.describe(pos - m.offset, in: m.time)) instead of \(TNT.describe(m.duration, in: m.time)) (\(TNT.describe(missing, in: m.time)) missing).")
                    r.barlines[mi] = stronger(r.barlines[mi], kind)
                    continue
                }
                r.barlines[mi] = stronger(r.barlines[mi], kind)
                mi += 1
            case .chordSymbol(let s):
                if let p = pendingSymbol { throw fail(p.1, "Chord symbol “\(p.0)” without a following event.") }
                pendingSymbol = (s, t.pos)
            case .dynamic(let d):
                if let p = pendingDynamic { throw fail(p.1, "Dynamics “!\(p.0.rawValue)” without a following event.") }
                pendingDynamic = (d, t.pos)
            case .command(let name, let value):
                switch name {
                case "tempo":
                    r.tempos.append((TempoChange(offset: pos, tempo: try parseTempo(value, t.pos)), t.pos))
                case "clef":
                    let clef: Clef
                    switch value.lowercased() {
                    case "bass", "f": clef = .bass
                    case "treble", "violin", "g": clef = .treble
                    default: throw fail(t.pos, "Unknown clef “\(value)” – allowed: treble, bass.")
                    }
                    r.clefs.append(ClefChange(offset: pos, clef: clef))
                default:
                    // %time/%key were collected in the first run-through; here only check the position.
                    advanceIfFull()
                    if pos != layout.measure(mi).offset || (layout.timeAt[mi] == nil && layout.keyAt[mi] == nil) {
                        throw fail(t.pos, "“%\(name)” must come directly after a bar line “|” – please close every measure with “|”.")
                    }
                }
            }
        }
        if let open = tuplet { throw fail(open.1, "Tuplet without a closing “}”.") }
        if let p = pendingSymbol { throw fail(p.1, "Chord symbol “\(p.0)” without a following event.") }
        if let p = pendingDynamic { throw fail(p.1, "Dynamics “!\(p.0.rawValue)” without a following event.") }
        if let tie = pendingTies.first { throw fail(tie.pos, "Tie “~” at the end without a following note.") }
        r.end = pos
        let m = layout.measure(mi)
        r.measureCount = (pos > m.offset || r.shortBarline != nil) ? mi + 1 : mi
        return r
    }

    func stronger(_ a: MeasureInfo.Barline?, _ b: MeasureInfo.Barline) -> MeasureInfo.Barline {
        func rank(_ x: MeasureInfo.Barline) -> Int {
            switch x {
            case .regular: return 0
            case .double: return 1
            case .repeatStart: return 2
            case .repeatEnd: return 3
            case .final: return 4
            }
        }
        guard let a else { return b }
        return rank(b) > rank(a) ? b : a
    }

    // MARK: Assembly

    mutating func build() throws -> Score {
        var layout = Layout(pickup: nil, time: time, key: key)
        if let p = pickupSpec {
            let m = layout.timeAt[0] ?? time
            guard p.value < m.measureDuration else {
                throw fail(p.pos, "The pickup (\(p.value)) must be shorter than a measure (\(TNT.describe(m.measureDuration, in: m))).")
            }
            layout.pickup = p.value
        }
        try collectMeterCommands(into: &layout)
        if let t0 = layout.timeAt[0] { layout.time = t0 }
        if let k0 = layout.keyAt[0] { layout.key = k0 }

        var results: [VoiceID: VoiceResult] = [:]
        for voice in VoiceID.allCases {
            guard let tokens = streams[voice] else { continue }
            results[voice] = try parseVoice(tokens, layout: &layout)
        }
        let count = max(1, results.values.map(\.measureCount).max() ?? 1)
        _ = layout.measure(count - 1)
        var measures = Array(layout.measures.prefix(count))
        for (_, r) in results {
            if let s = r.shortBarline, !(layout.pickup != nil && s.measure == count - 1) {
                throw fail(s.pos, s.message)
            }
            for (k, b) in r.barlines where k < count { measures[k].barlineEnd = stronger(measures[k].barlineEnd, b) }
        }
        // Additional closing beat at pickup.
        let maxEnd = results.values.map(\.end).max() ?? .zero
        if layout.pickup != nil, count > 1, let last = measures.last, maxEnd > last.offset, maxEnd < last.end {
            measures[count - 1].actualDuration = maxEnd - last.offset
        }
        let end = measures.last?.end ?? .zero

        // Systems.
        let hasRH = results[.rh] != nil || results[.rh2] != nil
        let hasLH = results[.lh] != nil || results[.lh2] != nil
        var staves: [Staff] = []
        for side in [0, 1] where (side == 0 ? hasRH : hasLH) {
            let main: VoiceID = side == 0 ? .rh : .lh
            let second: VoiceID = side == 0 ? .rh2 : .lh2
            var staff = Staff(clef: side == 0 ? .treble : .bass, hand: side == 0 ? .right : .left, voices: [])
            var voices = [Voice(events: ScoreAssembly.filled(results[main]?.events ?? [], measures: measures,
                                                             end: end, invisible: false))]
            if let r2 = results[second] {
                var events = ScoreAssembly.filled(r2.events, measures: measures, end: end, invisible: true)
                // Hide pauses of the second voice in measures without notes.
                for m in measures {
                    let inMeasure = events.indices.filter { events[$0].offset >= m.offset && events[$0].offset < m.end }
                    if inMeasure.allSatisfy({ events[$0].isRest }) {
                        for k in inMeasure { events[k].invisible = true }
                    }
                }
                voices.append(Voice(events: events))
            }
            staff.voices = voices
            var clefs = staff.clefs
            for c in ([results[main]?.clefs, results[second]?.clefs].compactMap { $0 }.flatMap { $0 }).sorted(by: { $0.offset < $1.offset }) {
                if let k = clefs.firstIndex(where: { $0.offset == c.offset }) { clefs[k] = c } else { clefs.append(c) }
            }
            var merged: [ClefChange] = []
            for c in clefs.sorted(by: { $0.offset < $1.offset }) where c.offset < end || c.offset == .zero {
                if merged.last?.clef != c.clef { merged.append(c) }
            }
            if merged.first?.offset != .zero { merged.insert(ClefChange(offset: .zero, clef: staff.clefs[0].clef), at: 0) }
            staff.clefs = merged
            staves.append(staff)
        }

        // Tempo.
        var tempos = [TempoChange(offset: .zero, tempo: tempo ?? Tempo(bpm: 80))]
        let inline = results.values.flatMap(\.tempos).sorted { $0.0.offset < $1.0.offset }
        var seen: [Fraction: (Tempo, Pos)] = [:]
        for (change, p) in inline {
            if let prev = seen[change.offset], prev.0 != change.tempo {
                throw fail(p, "Contradictory tempo marking – line \(prev.1.line) has a different tempo at the same position.")
            }
            seen[change.offset] = (change.tempo, p)
            if change.offset == .zero { tempos[0] = change } else if !tempos.contains(change) { tempos.append(change) }
        }

        var score = Score(title: title ?? "Untitled", composer: composer, arranger: arranger, measures: measures,
                          staves: staves, tempos: tempos)
        for si in score.staves.indices {
            for vi in score.staves[si].voices.indices { ScoreBuilder.repairTies(&score.staves[si].voices[vi]) }
        }
        ScoreBuilder.assignEventIDs(&score)
        return score
    }
}

// MARK: - Formatter

struct TNTFormatter {
    let score: Score
    let measuresPerLine: Int

    func format() -> String {
        var lines: [String] = []
        lines.append("title: \(oneLine(score.title))")
        if let c = score.composer { lines.append("composer: \(oneLine(c))") }
        if let a = score.arranger { lines.append("arranger: \(oneLine(a))") }
        lines.append("key: \(TNT.keyName(score.initialKey))")
        lines.append("time: \(score.initialTime.beats)/\(score.initialTime.beatType)")
        lines.append("tempo: \(tempoText(score.initialTempo, separator: " "))")
        let pickup = ScoreAssembly.hasPickup(score.measures)
        if pickup, let first = score.measures.first { lines.append("pickup: \(first.duration)") }

        // Systems → Prefixes.
        var voiceLines: [(prefix: String, staff: Int, voice: Int)] = []
        let staves = Array(score.staves.prefix(2))
        for (si, staff) in staves.enumerated() {
            let base = staves.count == 2 ? (si == 0 ? "RH" : "LH") : (staff.hand == .left ? "LH" : "RH")
            for vi in 0..<min(2, max(1, staff.voices.count)) {
                voiceLines.append((vi == 0 ? base : base + "2", si, vi))
            }
        }
        if voiceLines.isEmpty { voiceLines = [("RH", -1, 0)] }

        let count = score.measures.count
        var block = 0
        while block < max(count, 1) {
            lines.append("")
            let range = block..<min(max(count, 1), block + measuresPerLine)
            for (li, vl) in voiceLines.enumerated() {
                var tokens: [String] = []
                for mi in range where mi < count {
                    tokens += measureTokens(staff: vl.staff, voice: vl.voice, measure: mi, first: li == 0,
                                            prefix: vl.prefix)
                    tokens.append(barline(score.measures[mi].barlineEnd))
                }
                if count == 0 { tokens = ["R", "|"] }
                lines.append("\(vl.prefix): " + tokens.joined(separator: " "))
            }
            block += measuresPerLine
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    }

    func tempoText(_ t: Tempo, separator: String) -> String {
        if t.beatUnit == Fraction(1, 4) { return ScoreAssembly.number(t.bpm) }
        if let v = NoteValue.exact(t.beatUnit), v.tuplet == nil, v.dots <= 2 {
            return ScoreAssembly.number(t.bpm) + separator + TNT.letter(v.base) + String(repeating: ".", count: v.dots)
        }
        return ScoreAssembly.number(t.bpm * t.beatUnit.doubleValue * 4)
    }

    func barline(_ b: MeasureInfo.Barline) -> String {
        switch b {
        case .regular: return "|"
        case .double: return "||"
        case .final: return "|."
        case .repeatEnd: return ":|"
        case .repeatStart: return "|:"
        }
    }

    func measureTokens(staff si: Int, voice vi: Int, measure mi: Int, first: Bool, prefix: String) -> [String] {
        let m = score.measures[mi]
        var out: [String] = []
        if first && mi > 0 {
            let prev = score.measures[mi - 1]
            if prev.time != m.time { out.append("%time=\(m.time.beats)/\(m.time.beatType)") }
            if prev.key != m.key { out.append("%key=\(TNT.keyName(m.key))") }
        }
        guard si >= 0, si < score.staves.count, vi < score.staves[si].voices.count else { return out + ["R"] }
        let staff = score.staves[si]
        let events = staff.voices[vi].events.filter { $0.offset >= m.offset && $0.offset < m.end }

        // Instructions with position: Tempo (first line), key (system's voice 1).
        var directives: [(Fraction, String)] = []
        if first {
            for t in score.tempos where t.offset > .zero && t.offset >= m.offset && t.offset < m.end {
                directives.append((t.offset, "%tempo=" + tempoText(t.tempo, separator: "")))
            }
        }
        if vi == 0 {
            let defaultClef: Clef = prefix.hasPrefix("LH") ? .bass : .treble
            for c in staff.clefs where c.offset >= m.offset && c.offset < m.end {
                if c.offset == .zero && c.clef == defaultClef { continue }
                directives.append((c.offset, "%clef=" + (c.clef == .bass ? "bass" : "treble")))
            }
        }
        directives.sort { $0.0 < $1.0 }

        let hasNotes = events.contains { !$0.isRest }
        let onlyStartDirectives = directives.allSatisfy { $0.0 == m.offset }
        let canonicalRest = !hasNotes && events.allSatisfy { $0.value.tuplet == nil }
            && events.dropFirst().allSatisfy { $0.chordSymbol == nil && $0.dynamic == nil }
            && (vi > 0 || events.allSatisfy { !$0.invisible })
            && events == ScoreAssembly.restsLike(events, measure: m, measures: score.measures)
        if events.isEmpty || (canonicalRest && onlyStartDirectives) {
            out += directives.map(\.1)
            if let f = events.first {
                if let s = f.chordSymbol { out.append(quote(s)) }
                if let d = f.dynamic { out.append("!" + d.rawValue) }
            }
            out.append("R")
            return out
        }

        var di = 0
        var group: Tuplet?
        var groupSum = Fraction.zero
        func closeGroup() {
            if group != nil, let last = out.indices.last { out[last] += "}" }
            group = nil
        }
        for ev in events {
            while di < directives.count && directives[di].0 < ev.end {
                if group != nil { closeGroup() }
                out.append(directives[di].1)
                di += 1
            }
            if let t = ev.value.tuplet {
                if group != t {
                    closeGroup()
                    out.append(t.normal == TNT.defaultNormal(t.actual) && t.actual != 2 ? "{\(t.actual)" : "{\(t.actual):\(t.normal)")
                    group = t
                    groupSum = .zero
                }
            } else {
                closeGroup()
            }
            if let s = ev.chordSymbol { out.append(quote(s)) }
            if let d = ev.dynamic { out.append("!" + d.rawValue) }
            out.append(eventText(ev))
            if group != nil {
                groupSum += ev.duration
                if groupSum.denominator & (groupSum.denominator - 1) == 0 { closeGroup() }
            }
        }
        closeGroup()
        while di < directives.count { out.append(directives[di].1); di += 1 }
        return out
    }

    func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }

    func eventText(_ ev: VoiceEvent) -> String {
        let dur = TNT.letter(ev.value.base) + String(repeating: ".", count: min(ev.value.dots, 2))
        if ev.isRest { return (ev.invisible ? "x" : "r") + dur }
        func head(_ n: NoteHead) -> String {
            var s = pitchText(n.pitch)
            if n.tieStart { s += "~" }
            if let f = n.finger, (1...5).contains(f) { s += ":\(f)" }
            return s
        }
        if ev.notes.count == 1, let n = ev.notes.first {
            var s = pitchText(n.pitch) + dur
            if n.tieStart { s += "~" }
            if let f = n.finger, (1...5).contains(f) { s += ":\(f)" }
            return s
        }
        return "[" + ev.notes.map(head).joined(separator: " ") + "]" + dur
    }

    func pitchText(_ p: SpelledPitch) -> String {
        let acc = p.alter > 0 ? String(repeating: "#", count: min(p.alter, 2)) : String(repeating: "b", count: min(-p.alter, 2))
        return p.step.letter + acc + String(p.octave)
    }
}

extension ScoreAssembly {
    /// The whole-time pause that would produce the `R` in this measure - with chord symbol/dynamics and
    /// visibility of the existing events, so that only the note values are compared.
    static func restsLike(_ events: [VoiceEvent], measure m: MeasureInfo, measures: [MeasureInfo]) -> [VoiceEvent] {
        var rests = ScoreBuilder.restEvents(from: m.offset, to: m.end, measures: measures, invisible: false)
        for k in rests.indices {
            guard k < events.count else { break }
            rests[k].id = events[k].id
            rests[k].invisible = events[k].invisible
            rests[k].chordSymbol = events[k].chordSymbol
            rests[k].dynamic = events[k].dynamic
            rests[k].annotation = events[k].annotation
        }
        return rests
    }
}
