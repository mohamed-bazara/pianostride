import Foundation
import MusicCore

/// Draft of a score recognized from image/PDF for examination and correction.
///
/// Why a flat note list instead of changing the `Score` directly? Corrections such as “change duration” move
/// all following onsets; in the `Score`, measures, ties and rests would have to be split again. The list
/// (pitch, onset, duration, hand) stays simple, and after every change the `ScoreBuilder` turns it into a
/// clean score (bar lines, ties, rests, spelling that fits the key). The recognized version comes from MIDI
/// anyway, so nothing is lost.
struct OMRDraft: Hashable, Sendable {
    struct Note: Hashable, Sendable, Identifiable {
        var id: Int
        var midi: Int
        /// Use from the beginning of the piece in whole notes.
        var onset: Fraction
        var duration: Fraction
        /// 0 = upper system (right hand), 1 = lower system (left hand).
        var staff: Int

        var end: Fraction { onset + duration }
        var hand: Hand { staff == 0 ? .right : .left }
    }

    var title: String
    var composer: String?
    var notes: [Note]
    var time: TimeSignature
    var key: KeySignature
    var tempo: Tempo
    var pickup: Fraction?
    var meterChanges: [ScoreBuilder.MeterChange]
    var tempoChanges: [TempoChange]
    private var nextID: Int

    /// Takes over the sounding notes of a score (ties merged). `key` replaces the key signature (e.g. an
    /// estimated one if the recognition did not read any accidentals).
    init(score: Score, key override: KeySignature? = nil) {
        title = score.title
        composer = score.composer
        let timeline = Timeline(score: score)
        notes = timeline.notes.enumerated().map { i, n in
            Note(id: i + 1, midi: n.midi, onset: n.onset, duration: n.duration, staff: n.hand == .right ? 0 : 1)
        }
        nextID = notes.count + 1
        let first = score.measures.first
        time = first?.time ?? .common
        key = override ?? first?.key ?? .cMajor
        tempo = score.initialTempo
        if let first, let actual = first.actualDuration, actual > .zero, actual < first.time.measureDuration {
            pickup = actual
        } else {
            pickup = nil
        }
        var changes: [ScoreBuilder.MeterChange] = []
        for i in score.measures.indices.dropFirst() {
            let m = score.measures[i], prev = score.measures[i - 1]
            let t: TimeSignature? = m.time != prev.time ? m.time : nil
            let k: KeySignature? = (override == nil && m.key != prev.key) ? m.key : nil
            if t != nil || k != nil { changes.append(.init(offset: m.offset, time: t, key: k)) }
        }
        meterChanges = changes
        tempoChanges = Array(score.tempos.dropFirst())
    }

    var hasTwoHands: Bool { Set(notes.map(\.staff)).count > 1 }

    /// Set the score from the note list.
    func build() -> Score {
        let builderNotes = notes.map { BuilderNote(midi: $0.midi, onset: $0.onset, duration: $0.duration, staff: $0.staff) }
        var score = ScoreBuilder.build(title: title.isEmpty ? "Untitled" : title, notes: builderNotes, time: time, key: key,
                                       tempo: tempo, pickup: pickup, grandStaff: hasTwoHands,
                                       meterChanges: meterChanges, tempoChanges: tempoChanges)
        score.composer = composer
        return score
    }

    /// Which design notes an event in the set score shows (hit test, emphasis).
    func eventMap(for score: Score) -> [Int: [Int]] {
        var map: [Int: [Int]] = [:]
        let grand = score.staves.count > 1
        for (si, staff) in score.staves.enumerated() {
            for voice in staff.voices {
                for event in voice.events where !event.isRest {
                    for head in event.notes {
                        let midi = head.pitch.midi
                        if let n = notes.first(where: { n in
                            n.midi == midi && (!grand || n.staff == si) && n.onset <= event.offset && event.offset < n.end
                        }) {
                            map[event.id, default: []].append(n.id)
                        }
                    }
                }
            }
        }
        return map
    }

    func note(_ id: Int) -> Note? { notes.first { $0.id == id } }

    /// Obvious measures that no longer see the automatic inspection after the new installation.
    ///
    /// The `ScoreBuilder` fills in every measure correctly—so a rhythmic sum check will never trigger.
    /// Instead, a wrongly read note value appears as follows: From this point on, notes extend above the bar
    /// line (in the new score, as a tie). This is rare in beginner sheet music, so it’s a good sign that
    /// “something is wrong here.” The first affected measure for each hand is reported.
    func barlineIssues(measures: [MeasureInfo]) -> [(measure: Int, noteID: Int, message: String)] {
        guard !measures.isEmpty else { return [] }
        var out: [(measure: Int, noteID: Int, message: String)] = []
        var flaggedStaff: Set<Int> = []
        for n in notes.sorted(by: { $0.onset < $1.onset }) where !flaggedStaff.contains(n.staff) {
            guard let m = measures.lastIndex(where: { $0.offset <= n.onset }) else { continue }
            if n.end > measures[m].end {
                flaggedStaff.insert(n.staff)
                let hand = hasTwoHands ? (n.staff == 0 ? "right hand" : "left hand") : ""
                let where_ = hand.isEmpty ? "" : " (\(hand))"
                out.append((m, n.id, "Measure \(measures[m].number)\(where_): the note \(LibraryText.pitchName(n.midi)) extends past the bar line. Often a note value just before it was recognized incorrectly – check the durations in this measure."))
            }
        }
        return out.sorted { $0.measure < $1.measure }
    }

    // MARK: Corrections

    /// Shifts the selected notes by half steps (octave = 12), within the range of the piano.
    mutating func transpose(_ ids: Set<Int>, by semitones: Int) {
        for i in notes.indices where ids.contains(notes[i].id) {
            notes[i].midi = min(108, max(21, notes[i].midi + semitones))
        }
    }

    mutating func delete(_ ids: Set<Int>) {
        notes.removeAll { ids.contains($0.id) }
    }

    /// Switches the hand (system) of the selected notes.
    mutating func switchHand(_ ids: Set<Int>) {
        for i in notes.indices where ids.contains(notes[i].id) { notes[i].staff = notes[i].staff == 0 ? 1 : 0 }
    }

    /// Changes the note value. With `shiftFollowing`, all subsequent notes of the same hand are shifted
    /// backward – this precisely fixes the typical recognition error where a misread note value shifts all
    /// subsequent entries (docs/PROTOTYPE-OMR.md).
    mutating func setDuration(_ ids: Set<Int>, to value: Fraction, shiftFollowing: Bool) {
        guard value > .zero else { return }
        for staff in Set(notes.filter { ids.contains($0.id) }.map(\.staff)) {
            let selected = notes.filter { ids.contains($0.id) && $0.staff == staff }
            guard let onset = selected.map(\.onset).min(), let oldEnd = selected.map(\.end).max() else { continue }
            let delta = (onset + value) - oldEnd
            for i in notes.indices where ids.contains(notes[i].id) && notes[i].staff == staff {
                notes[i].duration = value
            }
            guard shiftFollowing, !delta.isZero else { continue }
            for i in notes.indices where !ids.contains(notes[i].id) && notes[i].staff == staff && notes[i].onset >= oldEnd {
                let moved = notes[i].onset + delta
                notes[i].onset = moved < .zero ? .zero : moved
            }
        }
    }

    /// Adds a note (e.g., missing chord tone) and provides its ID.
    @discardableResult
    mutating func add(midi: Int, onset: Fraction, duration: Fraction, staff: Int) -> Int {
        let id = nextID
        nextID += 1
        notes.append(Note(id: id, midi: midi, onset: onset, duration: duration, staff: staff))
        return id
    }
}
