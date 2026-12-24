import Foundation
import Recognition

/// How the Expectation Filter evaluated an event.
public enum FilterVerdict: String, Codable, Sendable {
    /// Counts as a played expected key (may be displayed with octave/partial tolerance).
    case played = "played"
    /// Counts as played, but not expected key (“wrong” in lessons).
    case wrong = "missed"
    /// Not evaluated (too weak, partial, uncertain, overtone of a sounding tone ...).
    case ignored = "rejected"
    /// Arrived when no step was active (the app then does not evaluate).
    case outside = "outside"
}

/// A confirmed event of the live chain with scoring.
public struct EventInfo: Codable, Sendable, Hashable {
    public var time: Double
    public var arrival: Double?
    public var midi: Int
    public var name: String
    public var confidence: Float
    public var activation: Float
    public var salience: Float
    public var sustain: Float
    public var ghostOf: Int?
    public var uncertain: Bool
    public var verdict: FilterVerdict?
    /// Expected key for which the event was counted (only if different, e.g., octave lower).
    public var countedAs: Int?
    /// Rating of the same event in the app's live log (only false alarms without the expected sound, only if
    /// the log contains ratings).
    public var app: AppVerdict?

    public init(_ e: NoteEvent, arrival: Double?, verdict: FilterVerdict? = nil, countedAs: Int? = nil) {
        time = e.time
        self.arrival = arrival
        midi = e.midi
        name = PitchLabel.name(e.midi)
        confidence = e.confidence
        activation = e.activation
        salience = e.salience
        sustain = e.sustain
        ghostOf = e.ghostOf
        uncertain = e.uncertain
        self.verdict = verdict
        self.countedAs = countedAs
    }

    public var isTentative: Bool { ghostOf != nil || uncertain }

    /// "partial from C3", "uncertain" or "–".
    public var marking: String {
        if let g = ghostOf { return "partial of \(PitchLabel.name(g))" }
        return uncertain ? "uncertain" : "–"
    }
}

/// Rating of an event in the app's live log (`liveNotes`).
public enum AppVerdict: String, Codable, Sendable {
    /// The app counted it as a (unexpected) key.
    case counted = "also in the app"
    /// The app has recognized it, but didn't count it as a key.
    case notCounted = "app: not counted"
    /// Not present in the app's live log (±50 ms, same key).
    case missing = "not in the live log"
}

// MARK: - Comparison with the app's live log

public struct EventBrief: Codable, Sendable, Hashable {
    public var time: Double
    public var midi: Int
    public var name: String
    public var confidence: Float
    public var sustain: Float
    public var ghostOf: Int?
    public var uncertain: Bool

    public init(time: Double, midi: Int, confidence: Float, sustain: Float, ghostOf: Int?, uncertain: Bool) {
        self.time = time
        self.midi = midi
        name = PitchLabel.name(midi)
        self.confidence = confidence
        self.sustain = sustain
        self.ghostOf = ghostOf
        self.uncertain = uncertain
    }

    var marking: String {
        if let g = ghostOf { return "partial of \(PitchLabel.name(g))" }
        return uncertain ? "uncertain" : "–"
    }
}

public struct MarkingDiff: Codable, Sendable, Hashable {
    public var live: EventBrief
    public var offline: EventBrief
}

/// Does the offline chain match the `liveNotes` in the app?
public struct LiveComparison: Codable, Sendable {
    public var liveCount: Int
    public var offlineCount: Int
    public var matched: Int
    public var meanAbsDeltaMs: Double
    public var maxAbsDeltaMs: Double
    /// Same key and time, but different marking (partial/uncertain).
    public var markingDiffs: [MarkingDiff]
    public var onlyLive: [EventBrief]
    public var onlyOffline: [EventBrief]
    public var toleranceMs: Double

    /// Share of common events in the larger protocol.
    public var agreement: Double {
        let n = max(liveCount, offlineCount)
        return n == 0 ? 1 : Double(matched) / Double(n)
    }

    /// Pairs events of the same key within the tolerance (sorted globally by |Δt|).
    public static func compare(live: [ReferenceFile.LiveNote], offline: [NoteEvent], duration: Double,
                               tolerance: Double = 0.05) -> LiveComparison {
        let l = live.filter { $0.time >= -0.05 && $0.time <= duration + 0.05 }
        let o = offline.filter { $0.kind == .on && $0.time >= -0.05 && $0.time <= duration + 0.05 }
        var pairs: [(Int, Int, Double)] = []
        for (i, a) in l.enumerated() {
            for (j, b) in o.enumerated() where a.midi == b.midi {
                let dt = abs(a.time - b.time)
                if dt <= tolerance { pairs.append((i, j, dt)) }
            }
        }
        pairs.sort { $0.2 < $1.2 }
        var usedL = Set<Int>(), usedO = Set<Int>()
        var deltas: [Double] = []
        var diffs: [MarkingDiff] = []
        for (i, j, dt) in pairs where !usedL.contains(i) && !usedO.contains(j) {
            usedL.insert(i)
            usedO.insert(j)
            deltas.append(dt)
            let a = l[i], b = o[j]
            if a.ghostOf != b.ghostOf || a.uncertain != b.uncertain {
                diffs.append(MarkingDiff(live: brief(a), offline: brief(b)))
            }
        }
        return LiveComparison(
            liveCount: l.count, offlineCount: o.count, matched: deltas.count,
            meanAbsDeltaMs: deltas.isEmpty ? 0 : deltas.reduce(0, +) / Double(deltas.count) * 1000,
            maxAbsDeltaMs: (deltas.max() ?? 0) * 1000,
            markingDiffs: diffs.sorted { $0.live.time < $1.live.time },
            onlyLive: l.indices.filter { !usedL.contains($0) }.map { brief(l[$0]) },
            onlyOffline: o.indices.filter { !usedO.contains($0) }.map { brief(o[$0]) },
            toleranceMs: tolerance * 1000)
    }

    static func brief(_ a: ReferenceFile.LiveNote) -> EventBrief {
        EventBrief(time: a.time, midi: a.midi, confidence: a.confidence, sustain: a.sustain, ghostOf: a.ghostOf, uncertain: a.uncertain)
    }

    static func brief(_ e: NoteEvent) -> EventBrief {
        EventBrief(time: e.time, midi: e.midi, confidence: e.confidence, sustain: e.sustain, ghostOf: e.ghostOf, uncertain: e.uncertain)
    }
}

// MARK: - Own pace

public struct GuidedStepReport: Codable, Sendable {
    public var index: Int
    public var notes: [Int]
    public var shown: Double
    public var left: Double
    /// Time according to the app (nil = skipped with “Next”).
    public var appRecognized: Double?
    /// Time according to the offline chain (nil = not all notes heard).
    public var offlineRecognized: Double?
    /// Expected expected keys (offline chain + ExpectationFilter).
    public var heard: [Int]
    public var missing: [Int]
    /// Unexpected keys that the filter has interpreted as being pressed.
    public var wrong: [Int]
    /// All confirmed events that would have arrived in the app during this step.
    public var events: [EventInfo]
    /// No sound expected (Sound sequence): Any event that is considered played is a false alarm.
    public var expectsNothing: Bool
    /// Step without expected tone: all events considered as played (each individually), otherwise empty.
    public var falseAlarms: [EventInfo]

    public var offlineComplete: Bool { offlineRecognized != nil }
    /// There is nothing to be seen with a step without sound - the app and the offline chain then match.
    public var agrees: Bool { expectsNothing || offlineComplete == (appRecognized != nil) }
}

public struct GuidedSummary: Codable, Sendable {
    /// Steps with expected tones (only these count for recognized/skipped/same judgment).
    public var steps: Int
    public var appRecognized: Int
    public var offlineRecognized: Int
    public var agreeing: Int
    /// Steps (1-based) in which the app and the offline chain judge differently.
    public var disagreeingSteps: [Int]
    /// Sum of the “wrong” keys per step (once per key and step).
    public var falseAlarms: Int
    /// False alarms per key (MIDI → number of steps).
    public var falseAlarmKeys: [Int: Int]
    public var events: Int
    public var ghosts: Int
    public var uncertain: Int
    public var ignored: Int
    /// Ø Distance strike (Offline) to "recognized" by the app, only steps that both have recognized.
    public var meanRecognizedDeltaMs: Double?
    /// Steps without expected sound (noise) and their total duration in seconds.
    public var silentSteps: Int
    public var silentSeconds: Double
    /// False alarms in these steps: each event considered as played individually.
    public var silentFalseAlarms: Int
    /// False alarms without the expected tone per key (MIDI → number of events).
    public var silentFalseAlarmKeys: [Int: Int]
    /// The same according to the live log of the app (`liveNotes` with `unexpected`); nil = protocol
    /// without evaluation.
    public var appSilentFalseAlarms: Int?

    /// Only steps without the expected sound (sequence "Sounds").
    public var isNoiseCheck: Bool { steps == 0 && silentSteps > 0 }

    /// False alarms without the expected tone per minute.
    public var silentFalseAlarmsPerMinute: Double { silentSeconds > 0 ? Double(silentFalseAlarms) / silentSeconds * 60 : 0 }
}

public struct GuidedReport: Codable, Sendable {
    public var steps: [GuidedStepReport]
    public var summary: GuidedSummary
    /// Events after the last step.
    public var outside: [EventInfo]
}

/// Does the recording play back at its own pace as `DiagnosticsService.runGuidedRecording` experienced it: an
/// ExpectationFilter over the entire recording, the sounds of the step that was displayed at *arrival* of the
/// events are expected, `sounding` = Heard display.
///
/// Steps without an expected note (sequence “noises”, `runNoiseRecording`): the empty set is expected; every
/// event the filter counts as played is a false alarm (it never counts partials and uncertain events). `live`
/// = live log of the app for comparing the false alarms.
public enum GuidedAnalyzer {
    public static func analyze(steps: [ReferenceFile.GuidedStep], run: ChainRun, judge: JudgeParameters,
                               live: [ReferenceFile.LiveNote]? = nil) -> GuidedReport {
        var filter = ExpectationFilter(parameters: judge)
        var events: [[EventInfo]] = Array(repeating: [], count: steps.count)
        var heard: [[Int: Double]] = Array(repeating: [:], count: steps.count)
        var outside: [EventInfo] = []

        func stepIndex(_ arrival: Double) -> Int? {
            guard let last = steps.last, arrival < last.left else { return nil }
            return steps.lastIndex { $0.shown <= arrival } ?? 0
        }

        for d in run.deliveries {
            let ons = d.events.filter { $0.kind == .on }.sorted { ($0.time, $0.midi) < ($1.time, $1.midi) }
            guard let idx = stepIndex(d.arrival) else {
                outside += ons.map { EventInfo($0, arrival: d.arrival, verdict: .outside) }
                continue
            }
            let expected = Set(steps[idx].notes)
            // Like the app: the whole block at once (the filter evaluates the tones of a block together),
            // with assignment of event → evaluation via `evaluate`.
            for decision in filter.evaluate(d.events, expected: expected, sounding: d.sounding) {
                let e = decision.event
                let verdict: FilterVerdict
                var counted: Int?
                if let m = decision.counted {
                    verdict = expected.contains(m) ? .played : .wrong
                    if m != e.midi { counted = m }
                    if expected.contains(m), heard[idx][m] == nil {
                        // Like the app: Time of the first event of this key (or an octave above) in the
                        // block.
                        heard[idx][m] = d.events.first { $0.kind == .on && ($0.midi == m || $0.midi == m + 12) }?.time ?? d.arrival
                    }
                } else {
                    verdict = .ignored
                }
                events[idx].append(EventInfo(e, arrival: d.arrival, verdict: verdict, countedAs: counted))
            }
        }

        // Use the live log for comparison only if it contains ratings.
        let verdictLog = appSilentFalseAlarms(steps: steps, live: live) == nil ? nil : live
        var reports: [GuidedStepReport] = []
        for (i, s) in steps.enumerated() {
            let expected = Set(s.notes)
            let h = heard[i]
            let complete = !s.expectsNothing && expected.isSubset(of: h.keys)
            let wrong = Set(events[i].filter { $0.verdict == .wrong }.map { $0.countedAs ?? $0.midi })
            reports.append(GuidedStepReport(
                index: i + 1, notes: s.notes.sorted(), shown: s.shown, left: s.left, appRecognized: s.recognized,
                offlineRecognized: complete ? h.values.min() : nil, heard: h.keys.sorted(),
                missing: expected.subtracting(h.keys).sorted(), wrong: wrong.sorted(), events: events[i],
                expectsNothing: s.expectsNothing,
                falseAlarms: s.expectsNothing ? events[i].filter { $0.verdict == .wrong }.map { annotated($0, live: verdictLog) } : []))
        }

        let all = events.flatMap { $0 }
        let playable = reports.filter { !$0.expectsNothing }
        let silent = reports.filter(\.expectsNothing)
        var falseKeys: [Int: Int] = [:]
        for r in playable { for w in r.wrong { falseKeys[w, default: 0] += 1 } }
        var silentKeys: [Int: Int] = [:]
        for e in silent.flatMap(\.falseAlarms) { silentKeys[e.countedAs ?? e.midi, default: 0] += 1 }
        let both = playable.compactMap { r -> Double? in
            guard let a = r.appRecognized, let o = r.offlineRecognized else { return nil }
            return abs(a - o)
        }
        let summary = GuidedSummary(
            steps: playable.count,
            appRecognized: playable.filter { $0.appRecognized != nil }.count,
            offlineRecognized: playable.filter(\.offlineComplete).count,
            agreeing: playable.filter(\.agrees).count,
            disagreeingSteps: playable.filter { !$0.agrees }.map(\.index),
            falseAlarms: playable.reduce(0) { $0 + $1.wrong.count },
            falseAlarmKeys: falseKeys,
            events: all.count,
            ghosts: all.filter { $0.ghostOf != nil }.count,
            uncertain: all.filter { $0.uncertain }.count,
            ignored: all.filter { $0.verdict == .ignored }.count,
            meanRecognizedDeltaMs: both.isEmpty ? nil : both.reduce(0, +) / Double(both.count) * 1000,
            silentSteps: silent.count,
            silentSeconds: silent.reduce(0) { $0 + max(0, $1.left - $1.shown) },
            silentFalseAlarms: silent.reduce(0) { $0 + $1.falseAlarms.count },
            silentFalseAlarmKeys: silentKeys,
            appSilentFalseAlarms: appSilentFalseAlarms(steps: steps, live: live))
        return GuidedReport(steps: reports, summary: summary, outside: outside)
    }

    /// False alarms without the expected sound according to the app's live log. Only if the protocol
    /// contains ratings (starting with version 3.2; always for "Sounds"); otherwise, none.
    static func appSilentFalseAlarms(steps: [ReferenceFile.GuidedStep], live: [ReferenceFile.LiveNote]?) -> Int? {
        guard let live else { return nil }
        let silent = steps.filter(\.expectsNothing)
        guard !silent.isEmpty else { return nil }
        let onlySilent = silent.count == steps.count
        guard onlySilent || live.contains(where: { $0.counted != nil }) else { return nil }
        // The app evaluates upon arrival; an event arrives ~0.2 s after its strike.
        return live.filter { n in
            n.counted != nil && n.unexpected == true
                && (onlySilent || silent.contains { n.time >= $0.shown - 0.3 && n.time < $0.left })
        }.count
    }

    static func annotated(_ e: EventInfo, live: [ReferenceFile.LiveNote]?) -> EventInfo {
        guard let live else { return e }
        var out = e
        if let m = liveMatch(e, in: live) {
            out.app = m.counted != nil && m.unexpected == true ? .counted : .notCounted
        } else {
            out.app = .missing
        }
        return out
    }

    /// Event of the app's live log to an event of the offline chain (same key, ±`tolerance`).
    public static func liveMatch(_ e: EventInfo, in live: [ReferenceFile.LiveNote], tolerance: Double = 0.05) -> ReferenceFile.LiveNote? {
        live.filter { $0.midi == e.midi && abs($0.time - e.time) <= tolerance }.min { abs($0.time - e.time) < abs($1.time - e.time) }
    }
}

// MARK: - Metronome

public struct ReferenceNote: Codable, Sendable, Hashable {
    public var midi: Int
    public var name: String
    public var onset: Double
}

public struct TempoReport: Codable, Sendable {
    public var expected: Int
    public var hits: Int
    public var onTime: Int
    public var missed: Int
    public var wrong: Int
    public var wrongKeys: [Int]
    public var meanDeviationMs: Double
}

public struct MetronomeReport: Codable, Sendable {
    public var reference: Int
    /// Confirmed events without partials/uncertain.
    public var detected: Int
    public var matched: Int
    public var octaveErrors: Int
    public var precision: Double
    public var recall: Double
    public var f1: Double
    public var meanOnsetErrorMs: Double
    public var maxOnsetErrorMs: Double
    public var toleranceMs: Double
    public var latencyMs: Double
    /// Unvalued events (partial or uncertain).
    public var tentative: Int
    /// What the tempo mode (TempoJudge, stage 0) would have made of it.
    public var tempo: TempoReport
    public var missedNotes: [ReferenceNote]
    public var extraEvents: [EventInfo]
    public var events: [EventInfo]
}

/// Compare with reference onsets like `DiagnosticsService.evaluate` (TranscriptionScore), but with the
/// confirmed events from the live stream instead of offline score extraction.
public enum MetronomeAnalyzer {
    public static func analyze(sequence s: ReferenceFile.Sequence, run: ChainRun, judge: JudgeParameters,
                               latencyMs: Double) -> MetronomeReport {
        let latency = latencyMs / 1000
        let tolerance = s.toleranceSeconds > 0 ? s.toleranceSeconds : 0.15
        let reference = s.events.map { (midi: $0.midi, onset: $0.onset) }
        let ons = run.onEvents
        let solid = ons.filter { !$0.event.isTentative }
        let detected = solid.map { DetectedNote(midi: $0.event.midi, onset: $0.event.time, offset: $0.event.time + 0.1,
                                                confidence: $0.event.confidence) }
        let score = TranscriptionScore.evaluate(reference: reference, detected: detected, tolerance: tolerance, latency: latency)

        // Same assignment as TranscriptionScore, to name missed and extra notes.
        var used = Set<Int>()
        var missed: [ReferenceNote] = []
        for r in reference {
            var best: (Int, Double)?
            for (i, d) in detected.enumerated() where !used.contains(i) && d.midi == r.midi {
                let dt = abs(d.onset - latency - r.onset)
                if dt <= tolerance && (best == nil || dt < best!.1) { best = (i, dt) }
            }
            if let b = best { used.insert(b.0) } else { missed.append(ReferenceNote(midi: r.midi, name: PitchLabel.name(r.midi), onset: r.onset)) }
        }
        let extra = solid.indices.filter { !used.contains($0) }.map { EventInfo(solid[$0].event, arrival: solid[$0].arrival, verdict: .wrong) }
        // Rating per event for the list: Hit (.played), overhit (.wrong), not rated (.ignored).
        var solidIndex = 0
        let listed = ons.map { o -> EventInfo in
            guard !o.event.isTentative else { return EventInfo(o.event, arrival: o.arrival, verdict: .ignored) }
            defer { solidIndex += 1 }
            return EventInfo(o.event, arrival: o.arrival, verdict: used.contains(solidIndex) ? .played : .wrong)
        }

        // Tempo mode: TempoJudge with the expected notes on the recording time axis.
        let expected = reference.enumerated().map { ExpectedNote(id: $0.offset, midi: $0.element.midi, time: $0.element.onset + latency, duration: 0.4) }
        let tj = TempoJudge(expected: expected, parameters: judge, windows: .forLevel(0))
        for d in run.deliveries {
            _ = tj.handle(d.events, sounding: d.sounding)
            _ = tj.tick(time: d.arrival, sounding: d.sounding)
        }
        _ = tj.tick(time: run.duration + 5, sounding: [])
        let sum = tj.summary
        let wrongKeys = tj.feedback.compactMap { f -> Int? in if case .wrong(let m, _, _) = f { return m } else { return nil } }

        return MetronomeReport(
            reference: score.reference, detected: score.detected, matched: score.matched, octaveErrors: score.octaveErrors,
            precision: score.precision, recall: score.recall, f1: score.f1,
            meanOnsetErrorMs: score.meanOnsetError * 1000, maxOnsetErrorMs: score.maxOnsetError * 1000,
            toleranceMs: tolerance * 1000, latencyMs: latencyMs, tentative: ons.count - solid.count,
            tempo: TempoReport(expected: sum.expected, hits: sum.hits, onTime: sum.onTime, missed: sum.missed, wrong: sum.wrong,
                               wrongKeys: wrongKeys, meanDeviationMs: sum.meanDeviation * 1000),
            missedNotes: missed, extraEvents: extra,
            events: listed)
    }
}
