import Foundation
@testable import MusicCore

/// Compact score building block for tests.
///
/// Format per event: `notes/value`, separated by spaces:
/// - Notes: `C4`, `F#3`, `Bb2`, chords with `+` (`C4+E4+G4`), `r` = pause, `x` = invisible pause. Fingering
///   with `@` (`C4@3`).
/// - Value: `1 2 4 8 16 32 64`, optionally followed by `.` (period), `t` (triplet), `~` (tie to the next
///   event; the tie end is automatically set there). Example: `"C4/4 D4/8. E4/16 C4+E4+G4/2~ |
///   C4+E4+G4/1"` (`|` is ignored, only for reading aid).
enum TB {
    static func p(_ s: String) -> SpelledPitch {
        guard let pitch = SpelledPitch(s) else { fatalError("Test pitch \(s) unreadable") }
        return pitch
    }

    static func value(_ s: Substring) -> (NoteValue, tie: Bool) {
        var text = String(s)
        let tie = text.hasSuffix("~")
        if tie { text.removeLast() }
        var dots = 0
        var tuplet: Tuplet?
        while let last = text.last, last == "." || last == "t" {
            if last == "." { dots += 1 } else { tuplet = .triplet }
            text.removeLast()
        }
        guard let n = Int(text), let base = BaseValue(rawValue: n) else { fatalError("Note value \(s) unreadable") }
        return (NoteValue(base, dots: dots, tuplet: tuplet), tie)
    }

    /// Events of a voice from `start` with continuous IDs from `firstID`.
    static func events(_ text: String, start: Fraction = .zero, firstID: Int = 1) -> [VoiceEvent] {
        var out: [VoiceEvent] = []
        var t = start
        var id = firstID
        var tiedMIDIs = Set<Int>()
        for token in text.split(separator: " ") where token != "|" {
            let parts = token.split(separator: "/")
            guard parts.count == 2 else { fatalError("Token \(token) unreadable") }
            let (v, tie) = value(parts[1])
            var ev = VoiceEvent(id: id, offset: t, value: v)
            if parts[0] == "x" {
                ev.invisible = true
            } else if parts[0] != "r" {
                ev.notes = parts[0].split(separator: "+").map { n in
                    let bits = n.split(separator: "@")
                    var head = NoteHead(p(String(bits[0])))
                    if bits.count > 1 { head.finger = Int(bits[1]) }
                    head.tieStart = tie
                    head.tieStop = tiedMIDIs.contains(head.pitch.midi)
                    return head
                }
            }
            tiedMIDIs = tie ? Set(ev.notes.map(\.pitch.midi)) : []
            out.append(ev)
            t += v.duration
            id += 1
        }
        return out
    }

    /// Score with right hand (violin clef) and optionally left hand (bass clef). The time signature is
    /// determined by the longest voice (or `measures`).
    static func score(_ rh: String, rh2: String? = nil, lh: String? = nil, lh2: String? = nil,
                      time: TimeSignature = .common, key: KeySignature = .cMajor,
                      pickup: Fraction? = nil, lastMeasure: Fraction? = nil,
                      measures: Int? = nil, bpm: Double = 80) -> Score {
        var staves: [Staff] = []
        var rhVoices = [Voice(events: events(rh, firstID: 1))]
        if let rh2 { rhVoices.append(Voice(events: events(rh2, firstID: 500))) }
        staves.append(Staff(clef: .treble, hand: .right, voices: rhVoices))
        if let lh {
            var lhVoices = [Voice(events: events(lh, firstID: 1000))]
            if let lh2 { lhVoices.append(Voice(events: events(lh2, firstID: 1500))) }
            staves.append(Staff(clef: .bass, hand: .left, voices: lhVoices))
        }
        let end = staves.flatMap { $0.voices.map(\.end) }.max() ?? .zero
        var infos: [MeasureInfo] = []
        var offset = Fraction.zero
        var number = 1
        if let pickup {
            infos.append(MeasureInfo(number: number, offset: .zero, time: time, key: key, actualDuration: pickup))
            offset = pickup
            number += 1
        }
        while (measures.map { infos.count < $0 } ?? (offset < end)) {
            infos.append(MeasureInfo(number: number, offset: offset, time: time, key: key))
            offset += time.measureDuration
            number += 1
        }
        if infos.isEmpty { infos.append(MeasureInfo(number: 1, offset: .zero, time: time, key: key)) }
        if let lastMeasure, infos.count > 1 { infos[infos.count - 1].actualDuration = lastMeasure }
        return Score(title: "Test", measures: infos, staves: staves,
                     tempos: [TempoChange(offset: .zero, tempo: Tempo(bpm: bpm))])
    }

    /// MIDI numbers of all events of a voice (pauses = empty list).
    static func midis(_ score: Score, staff: Int = 0, voice: Int = 0) -> [[Int]] {
        score.staves[staff].voices[voice].events.map { $0.notes.map(\.pitch.midi).sorted() }
    }

    /// Only the sounding events (without pauses) as MIDI lists.
    static func soundingMIDIs(_ score: Score, staff: Int = 0, voice: Int = 0) -> [[Int]] {
        midis(score, staff: staff, voice: voice).filter { !$0.isEmpty }
    }
}
