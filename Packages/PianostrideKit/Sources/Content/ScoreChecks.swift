import Foundation
import MusicCore

/// Content review of a score for teaching.
///
/// Why a check of its own although TNT already checks measure totals? The library also accepts MusicXML/MIDI
/// imports and pieces edited in the editor; this check works on the shared `Score` model and is therefore
/// independent of the format. It also checks what a parser cannot know: the 61-key range of the PSR-F52,
/// fingerings 1–5, ties with a target.
public enum ScoreChecks {
    /// All findings as plain sentences (empty = in order).
    public static func problems(in score: Score) -> [String] {
        var out: [String] = []
        let measures = score.measures
        if measures.isEmpty { return ["The score has no measures."] }

        // Rhythm structure: seamless, positive, incomplete, only as a pickup or supplementary closing rhythm.
        var expectedOffset = Fraction.zero
        for (i, m) in measures.enumerated() {
            let label = "Measure \(m.number)"
            if m.offset != expectedOffset {
                out.append("\(label) starts at \(m.offset), expected \(expectedOffset).")
            }
            if m.duration <= .zero {
                out.append("\(label) has no length.")
            } else if m.duration > m.time.measureDuration {
                out.append("\(label) is longer than the time signature \(m.time) allows.")
            } else if m.duration < m.time.measureDuration && i != 0 && i != measures.count - 1 {
                out.append("\(label) is incomplete (\(length(m.duration, m.time)) instead of \(length(m.time.measureDuration, m.time))).")
            }
            expectedOffset = m.end
        }

        var noteCount = 0
        for staff in score.staves {
            for (vi, voice) in staff.voices.enumerated() where !voice.events.isEmpty {
                let suffix = score.staves.count > 1 || staff.voices.count > 1
                    ? " (\(staff.hand.shortName), voice \(vi + 1))" : ""
                out += voiceProblems(voice, measures: measures, scoreEnd: score.duration, suffix: suffix)
                for event in voice.events {
                    for head in event.notes {
                        noteCount += 1
                        let measure = measureIndex(at: event.offset, in: measures).map { "Measure \(measures[$0].number)" }
                            ?? "After the last measure"
                        if !KeyboardRange.contains(head.pitch.midi) {
                            out.append("\(measure)\(suffix): \(PitchNaming.standard.name(head.pitch)) is outside the 61 keys (C2–C7).")
                        }
                        if let f = head.finger, !(1...5).contains(f) {
                            out.append("\(measure)\(suffix): there is no finger \(f) (allowed 1–5).")
                        }
                    }
                }
            }
        }
        if noteCount == 0 { out.append("The score contains no notes.") }
        return out
    }

    /// Seamless voice, measure totals, no events over bar line, ties with target.
    static func voiceProblems(_ voice: Voice, measures: [MeasureInfo], scoreEnd: Fraction, suffix: String) -> [String] {
        var out: [String] = []
        let events = voice.events.sorted { $0.offset < $1.offset }
        var cursor = Fraction.zero
        for e in events {
            if e.offset != cursor {
                let kind = e.offset > cursor ? "Gap" : "Overlap"
                out.append("\(kind) in the voice\(suffix) at \(cursor) – next event starts at \(e.offset).")
            }
            cursor = max(cursor, e.end)
            if let mi = measureIndex(at: e.offset, in: measures), e.end > measures[mi].end {
                out.append("Measure \(measures[mi].number)\(suffix): a note or rest extends past the bar line (split it with a tie).")
            }
        }
        if cursor != scoreEnd {
            out.append("The voice\(suffix) ends at \(cursor), the score at \(scoreEnd).")
        }
        // Rhythm hums (clear text for authors, even though the gap test is already starting above).
        for m in measures {
            let sum = events.filter { $0.offset >= m.offset && $0.offset < m.end }
                .reduce(Fraction.zero) { $0 + $1.duration }
            if sum != m.duration {
                out.append("Measure \(m.number)\(suffix): sum \(length(sum, m.time)) instead of \(length(m.duration, m.time)).")
            }
        }
        // ties: Start needs the same pitch with `tieStop` in the immediately following event.
        for (i, e) in events.enumerated() {
            let next = i + 1 < events.count ? events[i + 1] : nil
            let previous = i > 0 ? events[i - 1] : nil
            for head in e.notes {
                let midi = head.pitch.midi
                if head.tieStart, !(next?.notes.contains { $0.pitch.midi == midi && $0.tieStop } ?? false) {
                    out.append("Tie\(suffix) on \(PitchNaming.standard.name(head.pitch)) (at \(e.offset)) has no target.")
                }
                if head.tieStop, !(previous?.notes.contains { $0.pitch.midi == midi && $0.tieStart } ?? false) {
                    out.append("Tie\(suffix) ends on \(PitchNaming.standard.name(head.pitch)) (at \(e.offset)) without a start.")
                }
            }
        }
        return out
    }

    /// Length in the unit of the time signature (“3/4” instead of “3/4 of a whole” or “5/8” in a 6/8 time
    /// signature), as authors count measures. Unrepresentable lengths (triplet rests) as fractions of the
    /// whole.
    static func length(_ f: Fraction, _ time: TimeSignature) -> String {
        let n = f * time.beatType
        return n.denominator == 1 ? "\(n.numerator)/\(time.beatType)" : "\(f) of a whole note"
    }

    static func measureIndex(at offset: Fraction, in measures: [MeasureInfo]) -> Int? {
        measures.lastIndex { $0.offset <= offset && offset < $0.end }
    }

    /// Beat indices (0-based) for printed beat numbers – such as `PlayStep.measureIndexRange(in:)`, but also
    /// for `listen` steps. nil if no measure of the score is in the range.
    public static func measureIndexRange(_ numbers: ClosedRange<Int>, in score: Score) -> ClosedRange<Int>? {
        let indices = score.measures.indices.filter { numbers.contains(score.measures[$0].number) }
        guard let first = indices.first, let last = indices.last else { return nil }
        return first...last
    }
}
