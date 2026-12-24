import Foundation
import MusicCore
import Notation
import Observation
import SoundEngine

/// A note in the workshop document (source of truth of the editor).
///
/// Why edit raw notes instead of the `Score` directly? A score knows ties across bar lines, second voices,
/// rests and split note values. If the editor changed it directly, every operation (move, lengthen, delete a
/// note) would have to keep this structure consistent. Instead the editor holds simple notes (pitch, start,
/// duration) and lets the tested `ScoreBuilder` lay them out again after every change – exactly as with
/// recording. Undo/redo are then copies of a small value type.
struct WorkshopEditNote: Hashable, Sendable, Identifiable {
    var id: Int
    var midi: Int
    /// Start in full notes from the beginning of the piece.
    var onset: Fraction
    var duration: Fraction
    /// 0 = upper system, 1 = lower; nil = after split point.
    var staff: Int?
    var finger: Int?
    /// Notation from an open score (e.g., A♯ instead of B♭). Applies only as long as the pitch matches –
    /// after transposition, the `ScoreBuilder` writes the correct notation for the key.
    var spelling: SpelledPitch?

    var end: Fraction { onset + duration }
}

/// Chord symbol at a position (from an open score).
struct WorkshopChordSymbol: Hashable, Sendable {
    var offset: Fraction
    var text: String
}

/// The editable piece (value type, basis of the undo stack).
struct WorkshopDocument: Hashable, Sendable {
    var title = "Own Piece"
    var notes: [WorkshopEditNote] = []
    var time: TimeSignature = .common
    var key: KeySignature = .cMajor
    var tempoBPM: Double = 80
    /// MIDI split point: from here the upper system (standard: middle C).
    var splitPoint = 60
    /// The sheet shows at least so many measures (space to insert; for display only).
    var minimumMeasures = 4
    var nextID = 1

    // What an opened score brings and the editor carries with it when resetting it (it does not edit it, but
    // it also does not lose it).
    /// Length of the pickup (shorter first measure).
    var pickup: Fraction?
    /// Time signature and key changes after the beginning.
    var meterChanges: [ScoreBuilder.MeterChange] = []
    /// Tempo change after the beginning (the starting tempo is `tempoBPM`).
    var tempoChanges: [TempoChange] = []
    var chordSymbols: [WorkshopChordSymbol] = []
    /// Repeat signs and double lines, depending on the position of the bar line.
    var barlines: [Fraction: MeasureInfo.Barline] = [:]
    /// End of the open score: Secured at least up to here (including leftovers at the end).
    var originalEnd: Fraction?
    /// Information of the opened score that remains in the file when backing up.
    var composer: String?
    var arranger: String?

    func staffIndex(of n: WorkshopEditNote) -> Int { n.staff ?? (n.midi >= splitPoint ? 0 : 1) }

    mutating func add(midi: Int, onset: Fraction, duration: Fraction, staff: Int?) -> Int {
        let id = nextID
        nextID += 1
        notes.append(WorkshopEditNote(id: id, midi: midi, onset: onset, duration: duration, staff: staff))
        return id
    }

    /// Score to edit (large system): filled in on `minimumMeasures` and a blank measure after the last note,
    /// so that you can continue writing at the end.
    func buildScore() -> Score {
        var score = buildContent()
        let wanted = max(minimumMeasures, notes.isEmpty ? 0 : score.measures.count + 1)
        Self.pad(&score, toMeasures: wanted)
        applyBarlines(&score)
        return score
    }

    /// Score for saving, exporting and practicing: ends with the measure of the last note (or at the end of
    /// the opened score) – without the editor's space measures.
    func buildExportScore() -> Score {
        var score = buildContent()
        if let originalEnd, score.duration < originalEnd, let last = score.measures.last {
            var count = score.measures.count
            var end = score.duration
            while end < originalEnd {
                end += last.time.measureDuration
                count += 1
            }
            Self.pad(&score, toMeasures: count)
            score.measures[score.measures.count - 1].barlineEnd = .final
        }
        applyBarlines(&score)
        return score
    }

    private func buildContent() -> Score {
        let builderNotes = notes.map { n -> BuilderNote in
            let staff = staffIndex(of: n)
            if let p = n.spelling, p.midi == n.midi {
                return BuilderNote(pitch: p, onset: n.onset, duration: n.duration, staff: staff, finger: n.finger)
            }
            return BuilderNote(midi: n.midi, onset: n.onset, duration: n.duration, staff: staff, finger: n.finger)
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var score = ScoreBuilder.build(title: name.isEmpty ? "Untitled" : name, notes: builderNotes, time: time,
                                       key: key, tempo: Tempo(bpm: tempoBPM), pickup: pickup, splitPoint: splitPoint,
                                       chordSymbols: chordSymbols.map { ($0.offset, $0.text) },
                                       meterChanges: meterChanges, tempoChanges: tempoChanges)
        score.composer = composer
        score.arranger = arranger
        return score
    }

    /// Place the accompanying Repeat Signs/double lines where there is still a bar line at the same location.
    private func applyBarlines(_ score: inout Score) {
        guard !barlines.isEmpty else { return }
        for i in score.measures.indices {
            if let b = barlines[score.measures[i].end] { score.measures[i].barlineEnd = b }
        }
    }

    /// Applies empty measures (pauses).
    static func pad(_ score: inout Score, toMeasures count: Int) {
        guard let last = score.measures.last, score.measures.count < count else { return }
        let start = last.end
        var offset = start
        for i in score.measures.indices { score.measures[i].barlineEnd = .regular }
        for i in score.measures.count..<count {
            score.measures.append(MeasureInfo(number: i + 1, offset: offset, time: last.time, key: last.key))
            offset += last.time.measureDuration
        }
        for s in score.staves.indices {
            if score.staves[s].voices.isEmpty { score.staves[s].voices = [Voice()] }
            for v in score.staves[s].voices.indices {
                let from = score.staves[s].voices[v].end
                score.staves[s].voices[v].events += ScoreBuilder.restEvents(
                    from: from, to: offset, measures: score.measures, invisible: v > 0)
            }
        }
        ScoreBuilder.assignEventIDs(&score)
    }

    /// Key after transposition (at most six accidentals; F-major instead of G-major).
    static func transposedKey(_ key: KeySignature, semitones: Int) -> KeySignature {
        var f = ((key.fifths + 7 * semitones) % 12 + 12) % 12
        if f > 6 { f -= 12 }
        return KeySignature(fifths: f, mode: key.mode)
    }

    /// Transpose entire piece: notes, key (including later changes), split point and chord symbols.
    mutating func transpose(_ semitones: Int) {
        guard semitones != 0 else { return }
        for i in notes.indices { notes[i].midi = min(108, max(21, notes[i].midi + semitones)) }
        // Chord symbols follow the key that applies in their place.
        let changes = meterChanges
        let startKey = key
        func keyAt(_ offset: Fraction) -> KeySignature {
            changes.last { $0.offset <= offset && $0.key != nil }?.key ?? startKey
        }
        chordSymbols = chordSymbols.map { c in
            let old = keyAt(c.offset)
            let new = Self.transposedKey(old, semitones: semitones)
            return WorkshopChordSymbol(offset: c.offset, text: ScoreTransform.transposedChordSymbol(
                c.text, from: old, to: new, semitones: semitones))
        }
        key = Self.transposedKey(key, semitones: semitones)
        for i in meterChanges.indices {
            if let k = meterChanges[i].key { meterChanges[i].key = Self.transposedKey(k, semitones: semitones) }
        }
        splitPoint = min(84, max(36, splitPoint + semitones))
    }
}

extension WorkshopDocument {
    /// Document from a finished score (Library, Import): Ties are combined into a single note (`Timeline`),
    /// while the system, fingering, and notation remain unchanged. Pickup, time signature/key/tempo changes,
    /// chord symbols, and repeat signs are included; anything beyond this is referred to as
    /// `unsupportedElements(in:)`.
    init(score: Score) {
        self.init()
        let name = score.title.trimmingCharacters(in: .whitespacesAndNewlines)
        title = name.isEmpty ? "Own Piece" : name
        time = score.measures.first?.time ?? .common
        key = score.initialKey
        tempoBPM = min(240, max(30, score.initialTempo.bpm.rounded()))
        let timeline = Timeline(score: score)
        // Two staffs: top = right hand, bottom = left hand. A single system follows the split point.
        let twoStaves = score.staves.count > 1
        for n in timeline.notes.sorted(by: { ($0.onset, $0.midi) < ($1.onset, $1.midi) }) where n.duration > .zero {
            let id = add(midi: n.midi, onset: n.onset, duration: n.duration, staff: twoStaves ? min(1, n.staff) : nil)
            if let i = notes.lastIndex(where: { $0.id == id }) {
                notes[i].finger = n.finger
                notes[i].spelling = n.pitch
            }
        }
        if let first = score.measures.first, let actual = first.actualDuration, actual < first.time.measureDuration {
            pickup = actual
        }
        for (prev, m) in zip(score.measures, score.measures.dropFirst()) where m.time != prev.time || m.key != prev.key {
            meterChanges.append(ScoreBuilder.MeterChange(offset: m.offset, time: m.time != prev.time ? m.time : nil,
                                                         key: m.key != prev.key ? m.key : nil))
        }
        tempoChanges = score.tempos.dropFirst().filter { $0.offset > .zero }
        var symbols: [Fraction: String] = [:]
        for staff in score.staves {
            for voice in staff.voices {
                for ev in voice.events {
                    if let text = ev.chordSymbol, symbols[ev.offset] == nil { symbols[ev.offset] = text }
                }
            }
        }
        chordSymbols = symbols.map { WorkshopChordSymbol(offset: $0.key, text: $0.value) }.sorted { $0.offset < $1.offset }
        for m in score.measures where m.barlineEnd != .regular && m.barlineEnd != .final {
            barlines[m.end] = m.barlineEnd
        }
        originalEnd = score.duration > .zero ? score.duration : nil
        composer = score.composer
        arranger = score.arranger
        minimumMeasures = max(4, score.measures.count)
    }

    /// What the editor cannot take over from a score (so that the note when opening and thus “saving” does
    /// not overwrite the original). Empty = nothing is lost.
    static func unsupportedElements(in score: Score) -> [String] {
        let events = score.staves.flatMap { $0.voices.flatMap(\.events) }
        var out: [String] = []
        if events.contains(where: { $0.dynamic != nil }) { out.append("dynamics") }
        if events.contains(where: { !($0.annotation ?? "").isEmpty }) { out.append("text markings") }
        if score.staves.contains(where: { $0.clefs.count > 1 }) { out.append("clef changes") }
        if score.staves.count > 2 || score.staves.contains(where: { $0.voices.count > 2 }) {
            out.append("more than two staves or voices")
        }
        // The editor always uses a grand staff: a piece with only one staff would look different afterwards.
        if score.staves.count == 1 { out.append("single staff – becomes a grand staff") }
        if events.contains(where: { $0.notes.contains(where: \.forceAccidental) }) { out.append("courtesy accidentals") }
        let handOverride = score.staves.contains { staff in
            staff.voices.contains { $0.events.contains { $0.notes.contains { $0.hand != nil && $0.hand != staff.hand } } }
        }
        if handOverride { out.append("hand assignments of individual notes") }
        return out
    }
}

/// Assignment of score ↔ Editor notes (a note can have several heads over ties).
struct WorkshopEditorMapping {
    var keysByNote: [Int: [NoteKey]] = [:]
    var noteByKey: [NoteKey: Int] = [:]

    init() {}

    init(score: Score, document: WorkshopDocument) {
        var buckets: [Int: [WorkshopEditNote]] = [:]
        for n in document.notes { buckets[document.staffIndex(of: n) * 1000 + n.midi, default: []].append(n) }
        for k in buckets.keys { buckets[k]?.sort { $0.onset < $1.onset } }
        for (si, staff) in score.staves.enumerated() {
            for voice in staff.voices {
                for ev in voice.events where !ev.isRest {
                    for head in ev.notes {
                        let candidates = buckets[si * 1000 + head.pitch.midi] ?? []
                        guard let n = candidates.last(where: { $0.onset <= ev.offset && ev.offset < $0.end })
                            ?? candidates.min(by: { abs(($0.onset - ev.offset).doubleValue) < abs(($1.onset - ev.offset).doubleValue) })
                        else { continue }
                        let key = NoteKey(eventID: ev.id, pitch: head.pitch)
                        keysByNote[n.id, default: []].append(key)
                        noteByKey[key] = n.id
                    }
                }
            }
        }
    }
}

/// Workshop editor state: Document, selection, Undo/Redo, step input, playback.
@MainActor
@Observable
final class WorkshopEditor {
    enum Tool: String, CaseIterable, Identifiable {
        case select, insert
        var id: String { rawValue }
        var title: String { self == .select ? "Choose" : "Insert" }
        var symbol: String { self == .select ? "cursorarrow" : "plus.circle" }
    }

    /// Input note value (digits 7 6 5 4 3 as in note-writing programs).
    enum InputValue: Int, CaseIterable, Identifiable {
        case whole = 7, half = 6, quarter = 5, eighth = 4, sixteenth = 3
        var id: Int { rawValue }
        var base: BaseValue {
            switch self {
            case .whole: return .whole
            case .half: return .half
            case .quarter: return .quarter
            case .eighth: return .eighth
            case .sixteenth: return .sixteenth
            }
        }
        var fraction: Fraction { base.fraction }
        /// Name according to the glossary, for example, "Quarter Note" (a source: `BaseValue.displayName`).
        var title: String { base.displayName }
        /// Impeccable presentation over SF Symbols or text.
        var shortTitle: String {
            switch self {
            case .whole: return "1/1"
            case .half: return "1/2"
            case .quarter: return "1/4"
            case .eighth: return "1/8"
            case .sixteenth: return "1/16"
            }
        }
    }

    private(set) var document: WorkshopDocument
    private(set) var score: Score
    private(set) var mapping: WorkshopEditorMapping
    var selection: Set<Int> = []
    var tool: Tool = .select
    var inputValue: InputValue = .quarter
    var inputDotted = false
    /// Grid for ←/→ and click-paste.
    var grid = Fraction(1, 8)
    var stepInputActive = false {
        didSet { if stepInputActive && !oldValue { stepCursor = document.notes.map(\.end).max() ?? .zero } }
    }
    /// Insertion position of the step input (full notes).
    var stepCursor: Fraction = .zero
    private(set) var isDirty = false
    /// Library ID after the first save (overwrites subsequent save operations).
    var savedLibraryID: String?
    var statusMessage: String?
    /// Permanent note about the document (e.g., what is missing from an opened score).
    var notice: String?

    // Playback
    private(set) var isPlaying = false
    var playbackTempoPercent: Double = 100 {
        didSet { handle?.setTempoFactor(playbackTempoPercent / 100) }
    }
    var playbackMetronome = false
    @ObservationIgnored private var handle: PlaybackHandle?
    @ObservationIgnored private var tempoMap: TempoMap
    @ObservationIgnored private var playbackEnd: Double = 0
    /// End of last playback (release tail: the microphone input is not counted until then).
    @ObservationIgnored private(set) var playbackStoppedAt = Date.distantPast

    @ObservationIgnored private var undoStack: [WorkshopDocument] = []
    @ObservationIgnored private var redoStack: [WorkshopDocument] = []
    private(set) var canUndo = false
    private(set) var canRedo = false
    @ObservationIgnored private var lastStepInput: (time: Date, onset: Fraction)?

    init(document: WorkshopDocument) {
        self.document = document
        let s = document.buildScore()
        score = s
        mapping = WorkshopEditorMapping(score: s, document: document)
        tempoMap = TempoMap(s.tempos)
    }

    var inputDuration: Fraction { inputDotted ? inputValue.fraction * Fraction(3, 2) : inputValue.fraction }

    /// Score for saving, exporting and practicing (without the space measures of the display).
    var exportScore: Score { document.buildExportScore() }
    var selectedNotes: [WorkshopEditNote] { document.notes.filter { selection.contains($0.id) } }

    /// Highlights of the selected note heads.
    var noteHighlights: [NoteKey: HighlightRole] {
        var out: [NoteKey: HighlightRole] = [:]
        for id in selection { for k in mapping.keysByNote[id] ?? [] { out[k] = .current } }
        return out
    }

    // MARK: Changes (with Undo)

    /// Apply a change; `undoable == false` e.g. for pure title changes when typing.
    func apply(undoable: Bool = true, _ change: (inout WorkshopDocument) -> Void) {
        var next = document
        change(&next)
        guard next != document else { return }
        if undoable {
            undoStack.append(document)
            if undoStack.count > 200 { undoStack.removeFirst(undoStack.count - 200) }
            redoStack.removeAll()
        }
        setDocument(next)
    }

    /// The title is not part of the Undo history (typing is not a editing step): Undo/Repeat leaves the
    /// current title unchanged.
    func undo() {
        guard var previous = undoStack.popLast() else { return }
        redoStack.append(document)
        previous.title = document.title
        setDocument(previous)
    }

    func redo() {
        guard var next = redoStack.popLast() else { return }
        undoStack.append(document)
        next.title = document.title
        setDocument(next)
    }

    /// Replace the document (e.g., after re-quantization) - reversible.
    func replaceDocument(_ new: WorkshopDocument) {
        apply { $0 = new }
        selection.removeAll()
    }

    func markSaved() { isDirty = false }

    private func setDocument(_ d: WorkshopDocument) {
        document = d
        score = d.buildScore()
        mapping = WorkshopEditorMapping(score: score, document: d)
        tempoMap = TempoMap(score.tempos)
        let ids = Set(d.notes.map(\.id))
        selection = selection.intersection(ids)
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        isDirty = true
    }

    // MARK: Selection

    func select(noteKey: NoteKey, extend: Bool) {
        guard let id = mapping.noteByKey[noteKey] else { return }
        if extend {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        if let n = document.notes.first(where: { $0.id == id }) { stepCursor = n.end }
    }

    func select(keys: [NoteKey], extend: Bool) {
        let ids = Set(keys.compactMap { mapping.noteByKey[$0] })
        selection = extend ? selection.union(ids) : ids
    }

    func selectAll() { selection = Set(document.notes.map(\.id)) }
    func clearSelection() { selection.removeAll() }

    // MARK: Editing

    func transposeSelection(_ semitones: Int) {
        guard !selection.isEmpty else { return }
        let sel = selection
        apply { d in
            for i in d.notes.indices where sel.contains(d.notes[i].id) {
                d.notes[i].midi = min(108, max(21, d.notes[i].midi + semitones))
            }
        }
        if let first = selectedNotes.first { preview(first.midi) }
    }

    func moveSelection(steps: Int) {
        guard !selection.isEmpty else { return }
        let sel = selection
        let delta = grid * steps
        let minOnset = selectedNotes.map(\.onset).min() ?? .zero
        let shift = minOnset + delta < .zero ? -minOnset : delta
        guard !shift.isZero else { return }
        apply { d in
            for i in d.notes.indices where sel.contains(d.notes[i].id) { d.notes[i].onset += shift }
        }
    }

    func setDuration(_ value: InputValue) {
        inputValue = value
        inputDotted = false
        guard !selection.isEmpty else { return }
        let sel = selection
        apply { d in
            for i in d.notes.indices where sel.contains(d.notes[i].id) { d.notes[i].duration = value.fraction }
        }
    }

    /// Point on/off: punctuated = 1.5 × base value.
    func toggleDot() {
        guard !selection.isEmpty else {
            inputDotted.toggle()
            return
        }
        let sel = selection
        apply { d in
            for i in d.notes.indices where sel.contains(d.notes[i].id) {
                let dur = d.notes[i].duration
                let undotted = dur * Fraction(2, 3)
                if InputValue.allCases.contains(where: { $0.fraction == undotted }) {
                    d.notes[i].duration = undotted
                } else {
                    d.notes[i].duration = dur * Fraction(3, 2)
                }
            }
        }
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        let sel = selection
        apply { d in d.notes.removeAll { sel.contains($0.id) } }
        selection.removeAll()
    }

    /// Enter a note with the input note value and select it.
    @discardableResult
    func insert(midi: Int, at onset: Fraction, staff: Int?) -> Int? {
        guard (21...108).contains(midi), onset >= .zero else { return nil }
        var newID = 0
        let duration = inputDuration
        apply { d in newID = d.add(midi: midi, onset: onset, duration: duration, staff: staff) }
        selection = [newID]
        stepCursor = onset + duration
        preview(midi)
        return newID
    }

    /// Step input: Add the played key(s) to the keyboard, then move the keyboard forward. Notes that arrive
    /// within 80 ms land as a chord on the same position.
    func stepInput(midi: Int, at date: Date = Date()) {
        guard stepInputActive, (21...108).contains(midi) else { return }
        let onset: Fraction
        if let last = lastStepInput, date.timeIntervalSince(last.time) < 0.08 {
            onset = last.onset
        } else {
            onset = stepCursor
        }
        let duration = inputDuration
        var newID = 0
        apply { d in newID = d.add(midi: midi, onset: onset, duration: duration, staff: nil) }
        if lastStepInput?.onset == onset, date.timeIntervalSince(lastStepInput?.time ?? .distantPast) < 0.08 {
            selection.insert(newID)
        } else {
            selection = [newID]
        }
        lastStepInput = (date, onset)
        stepCursor = onset + duration
    }

    /// Step input: Pause (move the marker around the input value).
    func stepRest() {
        stepCursor += inputDuration
        lastStepInput = nil
    }

    func stepBack() {
        stepCursor = max(.zero, stepCursor - inputDuration)
        lastStepInput = nil
    }

    // MARK: Piece

    /// Fingering (1–5) of the selected notes; nil removes it.
    func setFinger(_ finger: Int?) {
        let ids = selection
        guard !ids.isEmpty else { return }
        apply { d in
            for i in d.notes.indices where ids.contains(d.notes[i].id) { d.notes[i].finger = finger }
        }
    }

    /// Common fingering of the selection (nil if there is none or it differs).
    var selectedFinger: Int? {
        let fingers = Set(selectedNotes.map(\.finger))
        return fingers.count == 1 ? fingers.first ?? nil : nil
    }

    func setTitle(_ title: String) { apply(undoable: false) { $0.title = title } }
    func setTime(_ time: TimeSignature) { apply { $0.time = time } }
    func setKey(_ key: KeySignature) { apply { $0.key = key } }
    func setTempo(_ bpm: Double) { apply { $0.tempoBPM = min(240, max(30, bpm.rounded())) } }
    func setSplitPoint(_ midi: Int) { apply { $0.splitPoint = min(84, max(36, midi)) } }

    /// Transpose an entire piece (key and chord symbols move with it).
    func transposeAll(_ semitones: Int) {
        guard semitones != 0 else { return }
        apply { $0.transpose(semitones) }
    }

    func addMeasures(_ count: Int) {
        apply { d in d.minimumMeasures = max(d.minimumMeasures, score.measures.count) + count }
    }

    // MARK: Keyboard

    enum Key { case up, down, left, right, delete, digit(Int), dot, escape, selectAll }

    /// Editor keyboard shortcuts; true = processed.
    func handle(_ key: Key, shift: Bool) -> Bool {
        switch key {
        case .up: transposeSelection(shift ? 12 : 1)
        case .down: transposeSelection(shift ? -12 : -1)
        case .left: if stepInputActive && selection.isEmpty { stepBack() } else { moveSelection(steps: -1) }
        case .right: if stepInputActive && selection.isEmpty { stepRest() } else { moveSelection(steps: 1) }
        case .delete: deleteSelection()
        case .digit(let d):
            guard let v = InputValue(rawValue: d) else { return false }
            setDuration(v)
        case .dot: toggleDot()
        case .escape:
            if stepInputActive { stepInputActive = false } else { clearSelection() }
        case .selectAll: selectAll()
        }
        return true
    }

    // MARK: Playback

    func togglePlayback(engine: AudioEngine) {
        isPlaying ? stopPlayback() : startPlayback(engine: engine)
    }

    func startPlayback(engine: AudioEngine) {
        guard !SnapshotRunner.isActive else { return }
        let timeline = Timeline(score: score)
        guard !timeline.notes.isEmpty else {
            statusMessage = "No notes to play yet."
            return
        }
        let fromNote = selectedNotes.map(\.onset).min()
        let from = fromNote.map { tempoMap.seconds(at: $0) } ?? 0
        let events = SequencedEvent.events(from: timeline, metronome: playbackMetronome)
        handle = engine.play(events, tempoFactor: playbackTempoPercent / 100, startDelay: 0.05, from: from)
        playbackEnd = timeline.totalSeconds
        isPlaying = true
    }

    func stopPlayback() {
        if isPlaying { playbackStoppedAt = Date() }
        handle?.stop()
        handle = nil
        isPlaying = false
    }

    /// Playback position in whole notes (for the cursor); ends playback at the end.
    func playbackPosition() -> Double? {
        guard isPlaying, let handle else { return nil }
        guard handle.isPlaying, let seconds = handle.position else {
            if !handle.isPlaying { Task { @MainActor in self.stopPlayback() } }
            return nil
        }
        if seconds > playbackEnd + 0.3 {
            Task { @MainActor in self.stopPlayback() }
            return nil
        }
        return tempoMap.position(atSeconds: max(0, seconds))
    }

    @ObservationIgnored var previewNote: ((Int) -> Void)?
    private func preview(_ midi: Int) { previewNote?(midi) }
}

extension WorkshopEditor {
    /// Example piece for snapshots and first impression: "Ode to Joy" (public domain), double-sided.
    static func sampleDocument() -> WorkshopDocument {
        var d = WorkshopDocument()
        d.title = "Ode to Joy"
        d.tempoBPM = 96
        let q = Fraction(1, 4), h = Fraction(1, 2)
        let melody: [(Int, Fraction)] = [
            (64, q), (64, q), (65, q), (67, q), (67, q), (65, q), (64, q), (62, q),
            (60, q), (60, q), (62, q), (64, q), (64, q * 3 / 2), (62, Fraction(1, 8)), (62, h),
        ]
        var t = Fraction.zero
        for (m, dur) in melody {
            _ = d.add(midi: m, onset: t, duration: dur, staff: 0)
            t += dur
        }
        let bass: [(Int, Fraction, Fraction)] = [
            (48, .zero, h), (55, h, h), (48, Fraction(1), h), (53, Fraction(3, 2), h),
            (48, Fraction(2), h), (55, Fraction(5, 2), h), (43, Fraction(3), h), (55, Fraction(7, 2), h),
        ]
        for (m, on, dur) in bass { _ = d.add(midi: m, onset: on, duration: dur, staff: 1) }
        return d
    }
}
