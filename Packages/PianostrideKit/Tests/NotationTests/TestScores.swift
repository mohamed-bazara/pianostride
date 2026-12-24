import CoreGraphics
import Foundation
import MusicCore
@testable import Notation

/// Builds test scores directly from MusicCore types (MusicIO is created in parallel).
///
/// Mini-syntax per voice, tokens separated by spaces, `|` is ignored:
/// - `C4/4` quarter C4 · `F#4/8.` dotted eighth · `Bb3/8t` triplet-eighth · `E5/16`
/// - `C4+E4+G4/2` chord · `C4:1/4` fingering 1 · `C4:1+E4:3+G4:5/2`
/// - `r/4` pause · `x/4` invisible pause · `~` at the end: tie to the next same pitch
/// - `{Am}` before the token: chord symbol · `!p` before the token: dynamics · `^` before a pitch: enforce a
///   sign
enum TestScore {
    struct StaffSpec {
        var clef: Clef
        var hand: Hand
        var voices: [String]
        init(_ clef: Clef, _ hand: Hand? = nil, _ voices: String...) {
            self.clef = clef
            self.hand = hand ?? (clef == .bass ? .left : .right)
            self.voices = voices
        }
    }

    final class IDSource {
        var next = 1
        func take() -> Int { defer { next += 1 }; return next }
    }

    static func parseValue(_ s: Substring) -> NoteValue {
        var text = String(s)
        var tuplet: Tuplet?
        if text.hasSuffix("t") { tuplet = .triplet; text.removeLast() }
        var dots = 0
        while text.hasSuffix(".") { dots += 1; text.removeLast() }
        let base = BaseValue(rawValue: Int(text) ?? 4) ?? .quarter
        return NoteValue(base, dots: dots, tuplet: tuplet)
    }

    static func voice(_ text: String, start: Fraction = .zero, ids: IDSource) -> Voice {
        var events: [VoiceEvent] = []
        var offset = start
        var pendingTies = Set<Int>()
        for raw in text.split(separator: " ") where raw != "|" && !raw.isEmpty {
            var token = Substring(raw)
            var chord: String?
            var dynamic: Dynamic?
            if token.hasPrefix("{"), let close = token.firstIndex(of: "}") {
                chord = String(token[token.index(after: token.startIndex)..<close])
                token = token[token.index(after: close)...]
            }
            if token.hasPrefix("!"), let slash = token.firstIndex(of: "/") {
                // "!p" stands before the pitch: dynamics up to the first uppercase letter/s/x.
                let body = token.dropFirst()
                let end = body.firstIndex(where: { $0.isUppercase || $0 == "r" || $0 == "x" }) ?? slash
                dynamic = Dynamic(rawValue: String(body[body.startIndex..<end]))
                token = body[end...]
            }
            var tie = false
            if token.hasSuffix("~") { tie = true; token = token.dropLast() }
            let parts = token.split(separator: "/", maxSplits: 1)
            let value = parts.count > 1 ? parseValue(parts[1]) : .quarter
            let head = parts.first ?? "r"
            var ev = VoiceEvent(id: ids.take(), offset: offset, value: value, dynamic: dynamic, chordSymbol: chord)
            if head == "r" || head == "x" {
                ev.invisible = head == "x"
            } else {
                var nextTies = Set<Int>()
                for p in head.split(separator: "+") {
                    var pitchText = Substring(p)
                    var force = false
                    if pitchText.hasPrefix("^") { force = true; pitchText = pitchText.dropFirst() }
                    var finger: Int?
                    if let colon = pitchText.firstIndex(of: ":") {
                        finger = Int(pitchText[pitchText.index(after: colon)...])
                        pitchText = pitchText[..<colon]
                    }
                    guard let pitch = SpelledPitch(String(pitchText)) else { continue }
                    let stop = pendingTies.contains(pitch.midi)
                    ev.notes.append(NoteHead(pitch, tieStart: tie, tieStop: stop, finger: finger,
                                             forceAccidental: force))
                    if tie { nextTies.insert(pitch.midi) }
                }
                pendingTies = nextTies
            }
            events.append(ev)
            offset += value.duration
        }
        return Voice(events: events)
    }

    /// Score from systems; the number of beats is determined by the longest voice.
    static func make(title: String = "Test", time: TimeSignature = .common, key: KeySignature = .cMajor,
                     pickup: Fraction? = nil, keyChanges: [Int: KeySignature] = [:],
                     timeChanges: [Int: TimeSignature] = [:], staves: [StaffSpec],
                     composer: String? = nil, finalBarline: MeasureInfo.Barline = .regular) -> Score {
        let ids = IDSource()
        var built: [Staff] = []
        var end = Fraction.zero
        for spec in staves {
            var staff = Staff(clef: spec.clef, hand: spec.hand, voices: [])
            for v in spec.voices {
                let voice = voice(v, ids: ids)
                end = max(end, voice.end)
                staff.voices.append(voice)
            }
            if staff.voices.isEmpty { staff.voices = [Voice()] }
            built.append(staff)
        }
        var measures: [MeasureInfo] = []
        var offset = Fraction.zero
        var currentTime = time
        var currentKey = key
        var number = pickup == nil ? 1 : 0
        repeat {
            let i = measures.count
            if let t = timeChanges[i] { currentTime = t }
            if let k = keyChanges[i] { currentKey = k }
            var info = MeasureInfo(number: number, offset: offset, time: currentTime, key: currentKey)
            if i == 0, let p = pickup { info.actualDuration = p }
            measures.append(info)
            offset += info.duration
            number += 1
        } while offset < end
        if finalBarline != .regular, !measures.isEmpty { measures[measures.count - 1].barlineEnd = finalBarline }
        return Score(title: title, composer: composer, measures: measures, staves: built,
                     tempos: [TempoChange(offset: .zero, tempo: Tempo(bpm: 90))])
    }

    static func treble(_ voice: String, time: TimeSignature = .common, key: KeySignature = .cMajor) -> Score {
        make(time: time, key: key, staves: [StaffSpec(.treble, nil, voice)])
    }
}

/// Help queries on the layout for testing.
extension LayoutResult {
    func elements(role: ElementRole) -> [LayoutElement] { elements().filter { $0.role == role } }

    func elements(role: ElementRole, event id: Int) -> [LayoutElement] {
        elements().filter { $0.role == role && $0.eventID == id }
    }

    func glyphs(_ g: SMuFLGlyph) -> [LayoutElement] {
        elements().filter {
            if case let .glyph(glyph, _, _, _) = $0.shape { return glyph == g }
            return false
        }
    }

    /// Event IDs in the score order of a voice.
    func eventIDs(_ score: Score, staff: Int = 0, voice: Int = 0) -> [Int] {
        score.staves[staff].voices[voice].events.map(\.id)
    }
}

/// Where snapshot PNGs are written (environment variable or temporary directory).
enum SnapshotDirectory {
    static var url: URL {
        if let p = ProcessInfo.processInfo.environment["PIANOSTRIDE_SNAPSHOT_DIR"], !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("notation-snapshots", isDirectory: true)
    }
}
