import Foundation
import Learning
import MusicCore
import Recognition
import SoundEngine

// The actual evaluation logic of a pass - without UI state, without clock, without threads.
//
// Why separate from `PracticeSession`? The session is actor-bound and observable; this only contains the
// translation "recognition event → score result." Both classes receive all times from the outside (host time
// seconds) and are therefore deterministically testable.

// MARK: - Wait mode

/// One pass in wait mode: step by step with `StepJudge`.
final class WaitPass {
    enum Update {
        /// Step completed; `firstTry` = without previous failed attempt.
        case advanced(step: TimelineStep, firstTry: Bool, spread: Double)
        case wrong(step: TimelineStep, keys: Set<Int>, octaveMistakes: Set<Int>)
        case incomplete(step: TimelineStep, missing: Set<Int>)
    }

    let steps: [TimelineStep]
    let judge: StepJudge
    let tempoFactor: Double
    let evaluateDuration: Bool
    /// Host time of the start of the passage (reference for `NoteOutcome.time`).
    let startHost: Double

    private(set) var index = 0
    private(set) var completed = 0
    private(set) var firstTryCorrect = 0
    private(set) var outcomes: [NoteOutcome] = []
    private var failedOnce = false
    /// Correctly played notes on the first attempt (still count as hit).
    private var correctAtFirstFailure: Set<Int> = []
    private var stepStart: Double = 0
    /// First strike of each expected key in the current attempt (for duration and next step).
    private var onsets: [Int: Double] = [:]
    /// Played key → expected key (bass octave tolerance), so that the "note out" fits.
    private var aliases: [Int: Int] = [:]
    private var openDurations: [Int: (outcome: Int, onset: Double, expected: Double)] = [:]
    private var lastOff: [Int: Double] = [:]

    init(steps: [TimelineStep], parameters: JudgeParameters, chordWindow: Double, tempoFactor: Double,
         evaluateDuration: Bool, now: Double, sounding: Set<Int>) {
        self.steps = steps
        judge = StepJudge(parameters: parameters)
        judge.chordWindow = chordWindow
        self.tempoFactor = max(0.05, tempoFactor)
        self.evaluateDuration = evaluateDuration
        startHost = now
        beginStep(at: now, sounding: sounding)
    }

    var currentStep: TimelineStep? { steps.indices.contains(index) ? steps[index] : nil }
    var nextStep: TimelineStep? { steps.indices.contains(index + 1) ? steps[index + 1] : nil }
    var isFinished: Bool { index >= steps.count }

    /// Start the same step again (after a pause or listening); a failed attempt stays counted.
    func restartStep(at time: Double, sounding: Set<Int>) {
        guard !isFinished else { return }
        beginStep(at: time, sounding: sounding)
    }

    private func beginStep(at time: Double, sounding: Set<Int>) {
        stepStart = time
        onsets = [:]
        guard let step = currentStep else {
            judge.setStep(nil, at: time)
            return
        }
        judge.setStep(ExpectedStep(id: step.id, midis: step.midiSet), at: time, sounding: sounding)
    }

    /// Processes events in chronological order. Before any strike, the comparison must first determine the
    /// current status (timepoint = this strike): If two steps arrive in a single package, the second tone
    /// otherwise belongs to the first step and is counted as incorrect there.
    func handle(_ events: [NoteEvent], sounding: Set<Int>) -> [Update] {
        var out: [Update] = []
        for e in events.sorted(by: { $0.time < $1.time }) {
            if e.kind == .off {
                noteOff(e)
                continue
            }
            guard !isFinished else { break }
            out += process(judge.tick(time: e.time - 0.001, sounding: sounding), sounding: sounding)
            guard !isFinished else { break }
            noteOn(e)
            out += process(judge.handle([e], sounding: sounding), sounding: sounding)
        }
        return out
    }

    func tick(time: Double, sounding: Set<Int>) -> [Update] {
        guard !isFinished else { return [] }
        return process(judge.tick(time: time, sounding: sounding), sounding: sounding)
    }

    // MARK: Bookkeeping

    private func noteOn(_ e: NoteEvent) {
        // Partial presses of other keys are not a strike (no duration, no sound repeat end).
        guard e.ghostOf == nil else { return }
        // Striking the same key again ends the previous note (repeated note).
        closeDuration(midi: aliases[e.midi] ?? e.midi, at: e.time)
        guard let step = currentStep, e.time >= stepStart - 0.02 else { return }
        if let mapped = judge.parameters.mapToExpected(e.midi, expected: step.midiSet), onsets[mapped] == nil {
            onsets[mapped] = e.time
            aliases[e.midi] = mapped
        }
    }

    private func noteOff(_ e: NoteEvent) {
        let midi = aliases[e.midi] ?? e.midi
        lastOff[midi] = e.time
        closeDuration(midi: midi, at: e.time)
    }

    private func closeDuration(midi: Int, at time: Double) {
        guard let open = openDurations[midi], time > open.onset, open.expected > 0 else { return }
        outcomes[open.outcome].durationRatio = (time - open.onset) / open.expected
        openDurations[midi] = nil
    }

    private func process(_ verdicts: [StepVerdict], sounding: Set<Int>) -> [Update] {
        var out: [Update] = []
        for v in verdicts {
            guard let step = currentStep else { break }
            switch v {
            case .correct(let id, let spread, let time):
                guard id == step.id else { continue }
                let firstTry = !failedOnce
                record(step: step, firstTry: firstTry, verdictTime: time)
                completed += 1
                if firstTry { firstTryCorrect += 1 }
                // Next step from the last strike of this step: Whoever plays further quickly is faster than
                // recognition + decision; starting only at the judgment would reject the next tone as “too
                // early.”
                let next = (onsets.values.max() ?? time) + 0.03
                failedOnce = false
                correctAtFirstFailure = []
                index += 1
                beginStep(at: min(next, time), sounding: sounding.union(step.midiSet))
                out.append(.advanced(step: step, firstTry: firstTry, spread: spread))
            case .wrong(let id, let wrong, let correctSoFar, let octave, let time):
                guard id == step.id else { continue }
                noteFailure(correctSoFar: correctSoFar)
                for w in wrong.sorted() {
                    let missing = step.midiSet.subtracting(correctSoFar)
                    let target = (missing.isEmpty ? step.midiSet : missing).min { abs($0 - w) < abs($1 - w) }
                    let note = step.notes.first { $0.midi == target } ?? step.notes.first
                    outcomes.append(NoteOutcome(expectedMIDI: target, playedMIDI: w, result: .wrong,
                                                measureIndex: step.measureIndex, hand: note?.hand,
                                                eventID: note?.eventID, time: time - startHost))
                }
                onsets = [:]
                out.append(.wrong(step: step, keys: wrong, octaveMistakes: octave))
            case .incomplete(let id, let missing, let played, _):
                guard id == step.id else { continue }
                noteFailure(correctSoFar: played)
                onsets = [:]
                out.append(.incomplete(step: step, missing: missing))
            }
        }
        return out
    }

    private func noteFailure(correctSoFar: Set<Int>) {
        guard !failedOnce else { return }
        failedOnce = true
        correctAtFirstFailure = correctSoFar
    }

    /// Result per note: In wait mode, `.hit` means "correct on the first attempt" and `.missed` means "only
    /// after a failed attempt" – there is no timing here, but the error card and hints still show where it's
    /// going wrong.
    private func record(step: TimelineStep, firstTry: Bool, verdictTime: Double) {
        for note in step.notes {
            let ok = firstTry || correctAtFirstFailure.contains(note.midi)
            let onset = onsets[note.midi]
            outcomes.append(NoteOutcome(expectedMIDI: note.midi, playedMIDI: ok ? note.midi : nil,
                                        result: ok ? .hit : .missed, measureIndex: note.measureIndex,
                                        hand: note.hand, eventID: note.eventID,
                                        time: (onset ?? verdictTime) - startHost))
            guard evaluateDuration, let onset else { continue }
            let expected = note.durationSeconds / tempoFactor
            if let off = lastOff[note.midi], off > onset, expected > 0 {
                outcomes[outcomes.count - 1].durationRatio = (off - onset) / expected
            } else {
                openDurations[note.midi] = (outcomes.count - 1, onset, expected)
            }
        }
    }
}

// MARK: - Tempo-Modus

/// Time representation per piece (seconds at original tempo) ↔ Host time (seconds), linearly per piece.
struct PieceClock: Hashable {
    var anchorHost: Double
    var anchorPiece: Double
    var factor: Double

    func host(_ piece: Double) -> Double { anchorHost + (piece - anchorPiece) / factor }
    func piece(_ host: Double) -> Double { anchorPiece + (host - anchorHost) * factor }
}

/// A pass in tempo mode: expected notes on the host time axis and `TempoJudge`.
///
/// Expected time = host time, at which the position *sounds* (from the time graph) + latency compensation.
/// The graph is initially estimated as "now + lead time" and corrected with the first actually played event
/// (usually the first counting click): Its host time includes buffers and output latency, i.e., the exact
/// moment the user reacts.
final class TempoPass {
    enum Resolution {
        case resolved(TimelineNote, NoteOutcome)
        case wrong(NoteOutcome, near: TimelineNote?)
    }

    let notes: [TimelineNote]
    let startPiece: Double
    let endPiece: Double
    let latency: Double
    let parameters: JudgeParameters
    let windows: TimingWindows
    let evaluateDuration: Bool
    let startedHost: Double
    var playbackID: Int?

    private let notesByID: [Int: TimelineNote]
    private let measures: [MeasureInfo]
    private let tempoMap: TempoMap
    private(set) var clock: PieceClock
    private(set) var judge: TempoJudge
    private(set) var minFactor: Double
    private(set) var outcomes: [Int: NoteOutcome] = [:]
    private(set) var wrongOutcomes: [NoteOutcome] = []
    private(set) var anchoredFromPlayback = false
    private var expectedTimes: [Int: Double] = [:]
    private var selfSounds: [ExpectedNote] = []
    private var accepted: [NoteEvent] = []
    private var openDurations: [Int: (noteID: Int, onset: Double)] = [:]

    init(notes: [TimelineNote], startPiece: Double, endPiece: Double, clock: PieceClock, latency: Double,
         parameters: JudgeParameters, windows: TimingWindows, evaluateDuration: Bool,
         measures: [MeasureInfo], tempos: [TempoChange], startedHost: Double) {
        self.notes = notes.sorted { ($0.onsetSeconds, $0.midi) < ($1.onsetSeconds, $1.midi) }
        self.startPiece = startPiece
        self.endPiece = endPiece
        self.clock = clock
        self.latency = latency
        self.parameters = parameters
        self.windows = windows
        self.evaluateDuration = evaluateDuration
        self.measures = measures
        tempoMap = TempoMap(tempos)
        self.startedHost = startedHost
        minFactor = clock.factor
        notesByID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        judge = TempoJudge(expected: [], parameters: parameters, windows: windows)
        for n in self.notes { expectedTimes[n.id] = clock.host(n.onsetSeconds) + latency }
        rebuildJudge()
    }

    /// Host time at which the section (or starting point) plays.
    var startHost: Double { clock.host(startPiece) }
    var endHost: Double { clock.host(endPiece) }
    /// Strikes before belong to the count-in and are not counted.
    var acceptFrom: Double { startHost + latency - windows.early - 0.05 }
    var resolvedCount: Int { outcomes.count }

    func expectedTime(of note: TimelineNote) -> Double? { expectedTimes[note.id] }

    /// Did you decide all the expected notes (including waiting time for wrong notes)?
    func isComplete(judgeTime: Double) -> Bool {
        judgeTime > endHost + latency + windows.late + parameters.wrongNoteDelay
    }

    private func rebuildJudge() {
        let open = notes.filter { outcomes[$0.id] == nil }.map { n in
            ExpectedNote(id: n.id, midi: n.midi, time: expectedTimes[n.id] ?? clock.host(n.onsetSeconds) + latency,
                         duration: n.durationSeconds / clock.factor)
        }
        judge = TempoJudge(expected: open, parameters: parameters, windows: windows)
    }

    // MARK: Playback log

    /// Correct the time display once for a actually played event. Only as long as nothing has been decided
    /// yet – after that the results would shift.
    func anchor(using played: PlayedEvent) {
        guard !anchoredFromPlayback, played.hostTimeValid, played.hostTime.isFinite else { return }
        anchoredFromPlayback = true
        let host = played.hostTime - (played.event.time - clock.anchorPiece) / clock.factor
        guard abs(host - clock.anchorHost) > 0.000_5, outcomes.isEmpty, wrongOutcomes.isEmpty else { return }
        clock.anchorHost = host
        for n in notes { expectedTimes[n.id] = clock.host(n.onsetSeconds) + latency }
        rebuildJudge()
        // Replay strikes that were already accepted (border area at the end of the count-in).
        let replay = accepted
        accepted = []
        _ = handle(replay, sounding: [])
    }

    /// App sound (other hand, preview): cannot be counted as a user's game.
    ///
    /// The mask checks the session itself instead of passing it to `TempoJudge.addSelfSounds`: Its mask also
    /// swallows overtones (octave, duotone, double octave) of an app tone—even when exactly that key is being
    /// expected by the user. With the usual accompaniment (LH root note an octave below the melody), so many
    /// melody notes would never be hit. Here the rule is: A note within the time window of an app tone is
    /// discarded if it is equally high or an overtone—unless the user is currently playing that key
    /// themselves. In that case, the strike counts (in the rare unisono case, it is better to be generous
    /// than unreachable). Uncertain undertones (sub-octave, etc., confidence < 0.9—as in
    /// `JudgeParameters.isHarmonicArtifact`) are happily added by the model to app tones; they are also
    /// discarded (otherwise, Death Mode with “other hand” would trigger an incorrect restart).
    func addSelfSound(midi: Int, hostTime: Double, duration: Double) {
        let s = ExpectedNote(id: -(selfSounds.count + 1), midi: midi, time: hostTime + latency, duration: duration)
        selfSounds.append(s)
        if selfSounds.count > 4_096 { selfSounds.removeFirst(selfSounds.count - 4_096) }
    }

    /// Window: [start − 0.05 s, end + decay]. The duration is capped at 1.5 s (long bass notes fade on the
    /// grand piano anyway); the decay (`PianoSound.tailSeconds`: release and room sound) is always added –
    /// otherwise the fading of the accompanying hand could count as a wrong note in tempo mode.
    private func isSelfSound(_ e: NoteEvent) -> Bool {
        let masking = selfSounds.contains { s in
            let related = s.midi == e.midi || parameters.harmonicIntervals.contains(e.midi - s.midi)
                || (e.confidence < 0.9 && parameters.subharmonicIntervals.contains(s.midi - e.midi))
            return related && e.time >= s.time - 0.05
                && e.time <= s.time + min(max(0, s.duration), 1.5) + PianoSound.tailSeconds
        }
        return masking && !expectsKey(e.midi, near: e.time)
    }

    /// Does the passage expect this key (or, with bass octave tolerance, the octave below) to be played
    /// `time` faster?
    private func expectsKey(_ midi: Int, near time: Double) -> Bool {
        var keys = [midi]
        if let limit = parameters.bassOctaveToleranceBelow, midi - 12 < limit { keys.append(midi - 12) }
        if let limit = parameters.bassHarmonicToleranceBelow {
            keys += parameters.bassHarmonicIntervals.map { midi - $0 }.filter { $0 < limit }
        }
        return notes.contains { n in
            guard outcomes[n.id] == nil, keys.contains(n.midi), let t = expectedTimes[n.id] else { return false }
            return time >= t - windows.early && time <= t + windows.late
        }
    }

    // MARK: Tempo

    /// New pace from `now`: Notes from the current position will have new expected times, already due ones
    /// will keep their (they were expected at the old pace).
    func changeTempo(at now: Double, factor: Double) {
        let f = max(0.05, factor)
        let p = clock.piece(now)
        clock = PieceClock(anchorHost: now, anchorPiece: p, factor: f)
        minFactor = min(minFactor, f)
        for n in notes where outcomes[n.id] == nil && n.onsetSeconds >= p {
            expectedTimes[n.id] = clock.host(n.onsetSeconds) + latency
        }
        rebuildJudge()
    }

    // MARK: Events

    func handle(_ events: [NoteEvent], sounding: Set<Int>) -> [Resolution] {
        let from = acceptFrom
        let fresh = events.filter { $0.time >= from && ($0.kind == .off || !isSelfSound($0)) }
            .sorted { $0.time < $1.time }
        guard !fresh.isEmpty else { return [] }
        accepted += fresh.filter { $0.kind == .on }
        if accepted.count > 2_048 { accepted.removeFirst(accepted.count - 2_048) }
        let resolutions = map(judge.handle(fresh, sounding: sounding))
        if evaluateDuration {
            for e in fresh where e.kind == .off { closeDuration(e) }
        }
        return resolutions
    }

    func tick(judgeTime: Double, sounding: Set<Int>) -> [Resolution] {
        map(judge.tick(time: judgeTime, sounding: sounding))
    }

    /// Ends the passage: Open notes are considered missed, and pending notes are reported.
    func finalize() -> [NoteOutcome] {
        _ = map(judge.tick(time: .greatestFiniteMagnitude, sounding: []))
        let expected = notes.compactMap { outcomes[$0.id] }
        return (expected + wrongOutcomes).sorted { ($0.time ?? 0) < ($1.time ?? 0) }
    }

    private func closeDuration(_ e: NoteEvent) {
        let key = openDurations[e.midi] != nil ? e.midi : e.midi - 12
        guard let open = openDurations[key], e.time > open.onset, let note = notesByID[open.noteID],
              var outcome = outcomes[open.noteID] else { return }
        let expected = note.durationSeconds / clock.factor
        guard expected > 0 else { return }
        outcome.durationRatio = (e.time - open.onset) / expected
        outcomes[open.noteID] = outcome
        openDurations[key] = nil
    }

    private func map(_ feedback: [TempoFeedback]) -> [Resolution] {
        var out: [Resolution] = []
        for f in feedback {
            switch f {
            case .hit(let id, let midi, let deviation):
                guard let note = notesByID[id], outcomes[id] == nil else { continue }
                let result: NoteResult = abs(deviation) <= windows.good ? .hit : (deviation < 0 ? .early : .late)
                let expected = expectedTimes[id] ?? 0
                let outcome = NoteOutcome(expectedMIDI: note.midi, playedMIDI: midi, result: result, deviation: deviation,
                                          measureIndex: note.measureIndex, hand: note.hand, eventID: note.eventID,
                                          time: expected + deviation - startedHost)
                outcomes[id] = outcome
                if evaluateDuration { openDurations[note.midi] = (id, expected + deviation) }
                out.append(.resolved(note, outcome))
            case .missed(let id, _):
                guard let note = notesByID[id], outcomes[id] == nil else { continue }
                let outcome = NoteOutcome(expectedMIDI: note.midi, playedMIDI: nil, result: .missed,
                                          measureIndex: note.measureIndex, hand: note.hand, eventID: note.eventID,
                                          time: (expectedTimes[id] ?? startedHost) - startedHost)
                outcomes[id] = outcome
                out.append(.resolved(note, outcome))
            case .wrong(let midi, let time, let octaveOf):
                let near = octaveOf.flatMap { notesByID[$0] } ?? nearestNote(to: time)
                let outcome = NoteOutcome(expectedMIDI: near?.midi, playedMIDI: midi, result: .wrong,
                                          measureIndex: near?.measureIndex ?? measureIndex(atHost: time),
                                          hand: near?.hand, eventID: near?.eventID, time: time - startedHost)
                wrongOutcomes.append(outcome)
                out.append(.wrong(outcome, near: near))
            }
        }
        return out
    }

    /// Expected note that is closest in time (for "F instead of G"); only within reach.
    private func nearestNote(to time: Double) -> TimelineNote? {
        let reach = max(0.5, windows.late * 2)
        return notes.compactMap { n -> (TimelineNote, Double)? in
            guard let t = expectedTimes[n.id] else { return nil }
            let d = abs(t - time)
            return d <= reach ? (n, d) : nil
        }.min { $0.1 < $1.1 }?.0
    }

    private func measureIndex(atHost time: Double) -> Int? {
        let whole = tempoMap.position(atSeconds: max(0, clock.piece(time - latency)))
        return measures.lastIndex { $0.offset.doubleValue <= whole + 1e-9 }
    }
}
