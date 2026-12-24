import Foundation
import Recognition

/// Markdown report (stdout).
public enum MarkdownReport {
    public static func render(_ r: DiagReport, verbose: Bool) -> String {
        var out: [String] = []
        out.append("# Diagnostics Evaluation")
        out.append("")
        var meta = ["Folder: `\(r.folder)`"]
        if let d = r.createdAt { meta.append("Recorded: \(dateText(d))") }
        let input = InputProfile(rawValue: r.inputProfile)?.displayName ?? r.inputProfile
        meta.append("Input: \(input)" + (r.inputDevice.isEmpty ? "" : " (\(r.inputDevice))"))
        if !r.keyboard.isEmpty { meta.append("Keyboard: \(r.keyboard)") }
        out.append(meta.joined(separator: "  \n"))
        out.append("")
        for w in r.warnings { out.append("> Note: \(w)") }
        if !r.warnings.isEmpty { out.append("") }

        out += settings(r.settings)
        if !r.sequences.isEmpty { out += overview(r.sequences) }
        for s in r.sequences { out += sequence(s, verbose: verbose) }
        if let t = r.templates { out += templates(t, verbose: verbose) }
        return out.joined(separator: "\n") + "\n"
    }

    static func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "dd.MM.yyyy HH:mm"
        return f.string(from: d)
    }

    // MARK: Settings

    static func settings(_ s: SettingsReport) -> [String] {
        var out = ["## Live-Kette", ""]
        out.append("Like the app: resampling to 22,050 Hz (stateful, blocks of \(s.blockSize) samples) → StreamingTranscriber "
            + "(hop \(s.hopSamples), rightMargin \(s.rightMargin)) → OnlineNoteTracker → ExpectationFilter (level 0).")
        out.append("")
        out.append(Fmt.header(["Parameter", "Wert"]))
        var floor = "\(Fmt.num(s.noiseFloorDB, 1)) dBFS (\(s.noiseFloorSource)"
        if s.noiseFloorDB != s.presetNoiseFloorDB { floor += "; preset \(Fmt.num(s.presetNoiseFloorDB, 0)) dBFS" }
        if let e = s.noiseFloorEstimateDB, e != s.noiseFloorDB { floor += "; estimate from the recordings \(Fmt.num(e, 1)) dBFS" }
        out.append(Fmt.row(["Noise floor", floor + ")"]))
        out.append(Fmt.row(["Level threshold (gate)", "+\(Fmt.num(s.gateDB, 0)) dB ⇒ \(Fmt.num(s.noiseFloorDB + s.gateDB, 1)) dBFS"]))
        out.append(Fmt.row(["Partial check (min. salience)", s.minSalienceDB.map { "\(Fmt.num($0, 1)) dB" } ?? "off"]))
        out.append(Fmt.row(["Partial detection (ghostRatio)", s.ghostRatio.map { Fmt.num($0, 2) } ?? "off"]))
        out.append(Fmt.row(["Suboctave (subOctaveRatio)", Fmt.num(s.subOctaveRatio, 2)]))
        out.append(Fmt.row(["uncertain below (minSustain)", Fmt.num(s.minSustain, 2)]))
        out.append(Fmt.row(["Candidate from onset", Fmt.num(s.candidateThreshold, 2)]))
        out.append(Fmt.row(["Confirmation after", "\(s.confirmFrames) Frames"]))
        out.append(Fmt.row(["Filter: expected from / unexpected from", "\(Fmt.num(s.expectedThreshold, 2)) / \(Fmt.num(s.unexpectedThreshold, 2))"]))
        out.append(Fmt.row(["Bass tolerance (octave / partials) below",
                            "\(s.bassOctaveToleranceBelow.map { PitchLabel.name($0) } ?? "off") / \(s.bassHarmonicToleranceBelow.map { PitchLabel.name($0) } ?? "off")"]))
        if s.arrivalDelayMs != 0 { out.append(Fmt.row(["additional arrival delay", Fmt.ms(s.arrivalDelayMs)])) }
        out.append("")
        return out
    }

    // MARK: Overview

    static func overview(_ list: [SequenceReport]) -> [String] {
        var out = ["## Overview", ""]
        out.append(Fmt.header(["Sequence", "Modus", "Dauer", "Result (offline chain)", "App", "False alarms", "Partials", "uncertain", "Live log"]))
        for s in list {
            let mode = s.guided?.summary.isNoiseCheck == true ? "without notes (noises)" : (s.mode == "guided" ? "own tempo" : "Metronome")
            if let e = s.error {
                out.append(Fmt.row([s.id, mode, "–", "Error: \(e)", "–", "–", "–", "–", "–"]))
                continue
            }
            let live = s.live.map { "\(Fmt.pct($0.agreement)) (\($0.matched)/\(max($0.liveCount, $0.offlineCount)))" } ?? "–"
            if let g = s.guided {
                let m = g.summary
                let appSilent = m.appSilentFalseAlarms.map { "\($0) false alarms" } ?? "–"
                if m.isNoiseCheck {
                    out.append(Fmt.row([s.id, mode, Fmt.secs(s.duration),
                                        "\(m.silentFalseAlarms) false alarms in \(Fmt.secs(m.silentSeconds))", appSilent,
                                        "\(m.silentFalseAlarms)", "\(m.ghosts)", "\(m.uncertain)", live]))
                } else {
                    out.append(Fmt.row([s.id, mode, Fmt.secs(s.duration),
                                        "\(m.offlineRecognized)/\(m.steps) steps recognized"
                                            + (m.silentSteps > 0 ? " · without notes \(m.silentFalseAlarms) false alarms" : ""),
                                        "\(m.appRecognized)/\(m.steps), \(m.agreeing) the same" + (m.silentSteps > 0 ? " · \(appSilent)" : ""),
                                        "\(m.falseAlarms + m.silentFalseAlarms)", "\(m.ghosts)", "\(m.uncertain)", live]))
                }
            } else if let t = s.metronome {
                let app = s.appResult.map { "F1 \(Fmt.num($0.f1)) (result.json)" } ?? "–"
                out.append(Fmt.row([s.id, mode, Fmt.secs(s.duration),
                                    "P \(Fmt.num(t.precision)) · R \(Fmt.num(t.recall)) · F1 \(Fmt.num(t.f1))", app,
                                    "\(t.tempo.wrong)", "\(t.events.filter { $0.ghostOf != nil }.count)",
                                    "\(t.events.filter(\.uncertain).count)", live]))
            }
        }
        out.append("")
        out.append("False alarms = keys that the ExpectationFilter counts as played but not expected (“missed” in lessons; "
            + "once per key and step). In steps without an expected note (sequence “Noises”) every event counted that way counts. "
            + "Partials/uncertain ones are never shown as a key or counted as a mistake.")
        out.append("")
        return out
    }

    // MARK: Sequence

    static func sequence(_ s: SequenceReport, verbose: Bool) -> [String] {
        let mode = s.guided?.summary.isNoiseCheck == true ? "without expected note" : (s.mode == "guided" ? "own tempo" : "with metronome")
        var out = ["## \(s.name) (`\(s.id)`, \(mode))", ""]
        if let e = s.error {
            out.append("Error: \(e)")
            out.append("")
            return out
        }
        out.append("File `\(s.file)` · \(Fmt.num(s.sampleRate / 1000, 1)) kHz · \(Fmt.secs(s.duration))"
            + (s.noiseFloorEstimateDB.map { " · noise floor estimated at \(Fmt.num($0, 1)) dBFS" } ?? ""))
        out.append("")
        if let l = s.lesson {
            out.append("")
            out.append("**As the lesson “Find Keys”** (targets = steps, immediate change to the next target):")
            out.append("")
            out.append("| Counting | found | “missed” |")
            out.append("|---|---|---|")
            for v in l.variants { out.append("| \(v.name) | \(v.found)/\(v.targets) | \(v.wrong.count) |") }
            for v in l.variants where !v.wrong.isEmpty {
                out.append("")
                out.append("_\(v.name):_")
                out.append("")
                out.append("| Time | Key | Conf. | sustain | Target | last found | Gap | Relation |")
                out.append("|---|---|---|---|---|---|---|---|")
                for w in v.wrong {
                    out.append("| \(Fmt.num(w.time, 2)) | \(w.name) | \(Fmt.num(w.confidence, 2)) | \(Fmt.num(w.sustain, 2)) | \(PitchLabel.name(w.target)) | \(w.previous.map { PitchLabel.name($0) } ?? "–") | \(w.sincePrevious.map { Fmt.num($0 * 1000, 0) + " ms" } ?? "–") | \(w.relation) |")
                }
            }
        }
        if let rows = s.redetections {
            out.append("")
            out.append("**Repeated reports of the same key** (≤ 2.5 s after the previous one; level before avg. / after max, activation before/after):")
            out.append("")
            out.append("| Time | Key | Conf. | sustain | Partial/uncertain | since previous | still sounding | Level before → after | Activation before → after | Note-off near |")
            out.append("|---|---|---|---|---|---|---|---|---|---|")
            for r in rows where (r.sincePrevious ?? 99) <= 2.5 {
                out.append("| \(Fmt.num(r.time, 2)) | \(r.name) | \(Fmt.num(r.confidence, 2)) | \(Fmt.num(r.sustain, 2)) | \(r.tentative ? "yes" : "–") | \(Fmt.num((r.sincePrevious ?? 0) * 1000, 0)) ms | \(r.wasSounding ? "yes" : "–") | \(Fmt.num(r.levelBefore, 1)) → \(Fmt.num(r.levelAfter, 1)) dB | \(Fmt.num(r.activationBefore, 2)) → \(Fmt.num(r.activationAfter, 2)) | \(r.nearOff.map { Fmt.num($0 * 1000, 0) + " ms" } ?? "–") |")
            }
            let firsts = rows.filter { $0.sincePrevious == nil || $0.sincePrevious! > 2.5 }.filter { !$0.tentative }
            if !firsts.isEmpty {
                let rises = firsts.map { $0.levelAfter - $0.levelBefore }.sorted()
                func q(_ p: Double) -> String { Fmt.num(rises[min(rises.count - 1, Int(Double(rises.count) * p))], 1) }
                out.append("")
                out.append("For comparison first reports (\(firsts.count), without partials): level rise 5% \(q(0.05)) dB · median \(q(0.5)) dB · 95% \(q(0.95)) dB")
            }
        }
        if let rel = s.releases { out += releases(rel) }
        if let g = s.guided { out += guided(g, verbose: verbose) }
        if let m = s.metronome { out += metronome(m, verbose: verbose) }
        if let a = s.appResult {
            if a.noiseCheck == true {
                out.append("**App evaluation (result.json):** Basic Pitch offline recognized \(a.falseAlarms ?? a.detected) notes · "
                    + "live recognition counted \(a.liveFalseAlarms.map(String.init) ?? "–") as a key · latency \(Fmt.ms(a.latencyMs))")
            } else {
                out.append("**App evaluation (result.json, Basic Pitch offline – not the live chain):** "
                    + "P \(Fmt.num(a.precision)) · R \(Fmt.num(a.recall)) · F1 \(Fmt.num(a.f1)) · \(a.matched)/\(a.reference) notes · "
                    + "\(a.detected) recognized · octave errors \(a.octaveErrors) · latency \(Fmt.ms(a.latencyMs))"
                    + (a.falseAlarms.map { " · without notes \($0) recognized" } ?? ""))
            }
            out.append("")
        }
        if let l = s.live { out += live(l, verbose: verbose) }
        if let c = s.listenerCheck {
            out.append("**Cross-check LiveListener:** " + (c.identical
                ? "identical (\(c.chainEvents) events)."
                : "\(c.differences) differences (chain \(c.chainEvents), LiveListener \(c.listenerEvents) events)."))
            out.append("")
        }
        return out
    }

    // MARK: Release

    static func releases(_ r: ReleaseAnalysis.Report) -> [String] {
        var out = ["", "**Release of held keys** (reference = steepest drop of the 10 ms fine level in 50 ms ≥ 5 dB; "
            + "broadband noise \(Fmt.num(r.broadbandFloorDB, 1)) dBFS):", ""]
        let withClicks = r.rows.contains { $0.partialWithClicks != nil }
        var head = ["Key", "Strike", "next", "Peak", "after 0.4 s", "max. drop 50 ms", "Reference", "Tracker off",
                    "Partial energy (noise, peak)", "broadband"]
        if withClicks { head += ["with clicks", "with clicks, masked"] }
        out.append(Fmt.header(head))
        func det(_ d: ReleaseAnalysis.Detection?) -> String {
            guard let d else { return "–" }
            var s = d.verdict
            if let t = d.time { s += " \(Fmt.num(t, 2))" }
            if let x = d.dropDB { s += " (−\(Fmt.num(x, 0)) dB)" }
            return s
        }
        for row in r.rows {
            var cells = [row.name, Fmt.num(row.onset, 2), Fmt.num(row.next, 2), "\(Fmt.num(row.peakDB, 1)) dBFS",
                         row.decay400.map { "\(Fmt.db($0)) dB" } ?? "–", "\(Fmt.num(row.maxDrop50, 1)) dB",
                         row.truthTime.map { Fmt.num($0, 2) + (row.truthAboveFloor.map { " (\(Fmt.db($0)) dB above noise)" } ?? "") } ?? "–",
                         Fmt.opt(row.trackerOff),
                         "\(det(row.partial)) (\(Fmt.num(row.partialFloor, 0)), \(Fmt.num(row.partialPeak, 0)))"
                            + (row.partialAfterRelease.map { " · 0.6 s later \(Fmt.db($0)) dB" } ?? ""), det(row.broadband)]
            if withClicks { cells += [det(row.partialWithClicks), det(row.partialWithClicksMasked)] }
            out.append(Fmt.row(cells))
        }
        // Summary: Hit = recognized time of up to 0.1 s next to the reference.
        let truths = r.rows.filter { $0.truthTime != nil }
        let none = r.rows.filter { $0.truthTime == nil }
        func near(_ t: Double?, _ ref: Double?) -> Bool {
            guard let t, let ref else { return false }
            return abs(t - ref) <= 0.1
        }
        func line(_ name: String, _ time: (ReleaseAnalysis.Row) -> Double?) -> String {
            let hit = truths.filter { near(time($0), $0.truthTime) }.count
            let early = truths.filter { r in time(r).map { $0 < r.truthTime! - 0.1 } ?? false }.count
            let falseAlarm = none.filter { time($0) != nil }.count
            return Fmt.row([name, "\(hit)/\(truths.count)", "\(early)", "\(falseAlarm)/\(none.count)"])
        }
        out.append("")
        out.append(Fmt.header(["Signal", "Release detected (±0.1 s)", "too early (> 0.1 s before the reference)", "Release without reference drop"]))
        out.append(line("Tracker off", { $0.trackerOff }))
        out.append(line("Partial energy", { $0.partial.isRelease ? $0.partial.time : nil }))
        out.append(line("broadband (frame level)", { $0.broadband.isRelease ? $0.broadband.time : nil }))
        if withClicks {
            out.append(line("Partial energy with clicks", { ($0.partialWithClicks?.isRelease ?? false) ? $0.partialWithClicks?.time : nil }))
            out.append(line("Partial energy with clicks, masked", { ($0.partialWithClicksMasked?.isRelease ?? false) ? $0.partialWithClicksMasked?.time : nil }))
            let changed = r.rows.filter { $0.partialWithClicksMasked?.isRelease != $0.partial.isRelease }.count
            out.append("")
            out.append("Clicks \(r.clickLevelDB.map { Fmt.db($0) } ?? "–") dB relative to the loudest point, \(Fmt.num(r.clickBPM ?? 0, 0)) bpm: "
                + "Verdict (released yes/no) with click mask differs from the one without clicks for \(changed) of \(r.rows.count) strikes.")
        }
        out.append("")
        return out
    }

    static func keyCounts(_ counts: [Int: Int]) -> String {
        counts.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }
            .map { "\(PitchLabel.name($0.key))\($0.value > 1 ? " ×\($0.value)" : "")" }.joined(separator: ", ")
    }

    static func guided(_ g: GuidedReport, verbose: Bool) -> [String] {
        let m = g.summary
        var out: [String] = []
        if m.steps > 0 {
            out.append("**Summary:** \(m.steps) steps · recognized offline \(m.offlineRecognized) · recognized in the app \(m.appRecognized)"
                + " (skipped \(m.steps - m.appRecognized)) · same verdict \(m.agreeing)/\(m.steps)"
                + (m.disagreeingSteps.isEmpty ? "" : " (different: step \(m.disagreeingSteps.map(String.init).joined(separator: ", ")))"))
        } else {
            out.append("**Summary:** no note expected – nobody played here. Every event that the filter counts as a key "
                + "is a false alarm (in a lesson, a played or wrong key that didn't exist).")
        }
        out.append("")
        if m.steps > 0 {
            let keys = keyCounts(m.falseAlarmKeys)
            out.append("- False alarms (“missed”): \(m.falseAlarms)" + (keys.isEmpty ? "" : " – \(keys)"))
        }
        if m.silentSteps > 0 {
            let keys = keyCounts(m.silentFalseAlarmKeys)
            out.append("- **False alarms without an expected note: \(m.silentFalseAlarms)** in \(Fmt.secs(m.silentSeconds)) "
                + "(≈ \(Fmt.num(m.silentFalseAlarmsPerMinute, 1)) per minute)" + (keys.isEmpty ? "" : " – \(keys)")
                + " · app (live log): \(m.appSilentFalseAlarms.map(String.init) ?? "no counts in the log")")
        }
        out.append("- Events: \(m.events) confirmed · partials \(m.ghosts) · uncertain \(m.uncertain) · rejected by the filter \(m.ignored)")
        if let d = m.meanRecognizedDeltaMs { out.append("- “recognized” app vs. offline: avg. \(Fmt.ms(d)) apart") }
        out.append("")
        if m.silentSteps > 0 { out += falseAlarmTable(g) }
        out.append("### Steps")
        out.append("")
        for s in g.steps {
            if s.expectsNothing {
                out.append("**\(s.index) · no note expected** · \(Fmt.num(s.shown))–\(Fmt.num(s.left)) s · "
                    + "false alarms offline: \(s.falseAlarms.count)")
            } else {
                let app = s.appRecognized.map { "recognized \(Fmt.num($0)) s" } ?? "skipped"
                let off = s.offlineRecognized.map { "recognized \(Fmt.num($0)) s" } ?? "not recognized"
                out.append("**\(s.index) · expected \(PitchLabel.names(s.notes))** · \(Fmt.num(s.shown))–\(Fmt.num(s.left)) s · "
                    + "app: \(app) · offline: \(off) \(s.agrees ? "✓" : "✗")")
            }
            out.append("")
            if s.events.isEmpty {
                out.append("_no confirmed events_")
            } else {
                out += eventTable(s.events, verbose: verbose)
            }
            out.append("")
            if s.expectsNothing {
                var keys: [Int: Int] = [:]
                for e in s.falseAlarms { keys[e.countedAs ?? e.midi, default: 0] += 1 }
                out.append("Filter: false alarms \(keys.isEmpty ? "–" : keyCounts(keys))")
            } else {
                out.append("Filter: heard \(PitchLabel.names(s.heard)) · missing \(PitchLabel.names(s.missing)) · wrong \(PitchLabel.names(s.wrong))")
            }
            out.append("")
        }
        if !g.outside.isEmpty {
            out.append("After the last step: \(g.outside.map { "\($0.name) \(Fmt.num($0.time)) s" }.joined(separator: ", "))")
            out.append("")
        }
        return out
    }

    /// False alarms in steps without the expected sound: each event considered as played individually.
    static func falseAlarmTable(_ g: GuidedReport) -> [String] {
        var out = ["### False Alarms Without an Expected Note", ""]
        let alarms = g.steps.filter(\.expectsNothing).flatMap { s in s.falseAlarms.map { (s.index, $0) } }
        guard !alarms.isEmpty else {
            out.append("_none – the filter counted no event as a key_")
            out.append("")
            return out
        }
        let withApp = alarms.contains { $0.1.app != nil }
        let multiStep = g.summary.silentSteps > 1
        var head = ["Time", "Key", "Conf.", "sustain", "Salience", "Marking"]
        if multiStep { head.insert("Step", at: 1) }
        if withApp { head.append("App") }
        out.append(Fmt.header(head))
        for (index, e) in alarms {
            var row = [Fmt.num(e.time), e.name, Fmt.num(e.confidence), Fmt.num(e.sustain), "\(Fmt.num(e.salience, 1)) dB", e.marking]
            if multiStep { row.insert("\(index)", at: 1) }
            if withApp { row.append(e.app?.rawValue ?? "–") }
            out.append(Fmt.row(row))
        }
        out.append("")
        out.append("Time = strike according to the offline chain (s from the start of the recording). The filter never counts partials and uncertain events "
            + "as a key (that is why the marking here is “–”); they are listed as “rejected” in the event list of the step.")
        out.append("")
        return out
    }

    /// - Metronome parameter: "Match" column (hit/overcounted/not evaluated) instead of "Filter".
    static func eventTable(_ events: [EventInfo], verbose: Bool, metronome: Bool = false) -> [String] {
        var head = ["Time", "Key", "Conf.", "sustain", "Salience", "Marking", metronome ? "Matching" : "Filter"]
        if verbose { head.insert(contentsOf: ["Arrival", "Activ."], at: 2) }
        var out = [Fmt.header(head)]
        let labels: [FilterVerdict: String] = metronome ? [.played: "hit", .wrong: "extra", .ignored: "not counted"] : [:]
        for e in events {
            var verdict = e.verdict.map { labels[$0] ?? $0.rawValue } ?? "–"
            if let c = e.countedAs { verdict += " (as \(PitchLabel.name(c)))" }
            var row = [Fmt.num(e.time), e.name, Fmt.num(e.confidence), Fmt.num(e.sustain), "\(Fmt.num(e.salience, 1)) dB", e.marking, verdict]
            if verbose { row.insert(contentsOf: [Fmt.opt(e.arrival), Fmt.num(e.activation)], at: 2) }
            out.append(Fmt.row(row))
        }
        return out
    }

    static func metronome(_ m: MetronomeReport, verbose: Bool) -> [String] {
        var out: [String] = []
        out.append("**Comparison with the reference onsets** (like the app: TranscriptionScore, tolerance \(Fmt.ms(m.toleranceMs)), "
            + "latency \(Fmt.ms(m.latencyMs)); confirmed events without partials/uncertain ones are counted):")
        out.append("")
        out.append("- Precision \(Fmt.num(m.precision)) · recall \(Fmt.num(m.recall)) · F1 \(Fmt.num(m.f1))")
        out.append("- \(m.matched)/\(m.reference) notes hit · \(m.detected) events · octave errors \(m.octaveErrors) · "
            + "avg. Δt \(Fmt.ms(m.meanOnsetErrorMs)), max \(Fmt.ms(m.maxOnsetErrorMs)) · not counted (partial/uncertain) \(m.tentative)")
        let t = m.tempo
        out.append("- Tempo mode (TempoJudge, level 0): \(t.hits)/\(t.expected) hits, \(t.onTime) of them in time · missed \(t.missed) · "
            + "wrong \(t.wrong)" + (t.wrongKeys.isEmpty ? "" : " (\(PitchLabel.names(Set(t.wrongKeys))))")
            + " · avg. deviation \(Fmt.ms(t.meanDeviationMs))")
        if !m.missedNotes.isEmpty {
            out.append("- Missed: " + m.missedNotes.map { "\($0.name) \(Fmt.num($0.onset)) s" }.joined(separator: ", "))
        }
        if !m.extraEvents.isEmpty {
            out.append("- Extra: " + m.extraEvents.map { "\($0.name) \(Fmt.num($0.time)) s" }.joined(separator: ", "))
        }
        out.append("")
        if verbose, !m.events.isEmpty {
            out.append("Events:")
            out.append("")
            out += eventTable(m.events, verbose: true, metronome: true)
            out.append("")
        }
        return out
    }

    static func live(_ l: LiveComparison, verbose: Bool) -> [String] {
        var out: [String] = []
        out.append("**Comparison with the live log of the app** (same key, ±\(Fmt.ms(l.toleranceMs))): "
            + "\(l.matched) in common of \(l.liveCount) (app) / \(l.offlineCount) (offline) = \(Fmt.pct(l.agreement)) · "
            + "Ø |Δt| \(Fmt.ms(l.meanAbsDeltaMs)), max \(Fmt.ms(l.maxAbsDeltaMs))")
        out.append("")
        let limit = verbose ? Int.max : 12
        func list(_ e: [EventBrief]) -> String {
            let shown = e.prefix(limit).map { "\($0.name) \(Fmt.num($0.time)) s (\(Fmt.num($0.confidence))\($0.marking == "–" ? "" : ", \($0.marking)"))" }
            return shown.joined(separator: ", ") + (e.count > limit ? " … (+\(e.count - limit))" : "")
        }
        if !l.onlyLive.isEmpty { out.append("- only in the app: \(list(l.onlyLive))") }
        if !l.onlyOffline.isEmpty { out.append("- only offline: \(list(l.onlyOffline))") }
        if !l.markingDiffs.isEmpty {
            let d = l.markingDiffs.prefix(limit).map { "\($0.live.name) \(Fmt.num($0.live.time)) s: app \($0.live.marking), offline \($0.offline.marking)" }
            out.append("- different marking: " + d.joined(separator: "; ") + (l.markingDiffs.count > limit ? " …" : ""))
        }
        if l.onlyLive.isEmpty && l.onlyOffline.isEmpty && l.markingDiffs.isEmpty { out.append("- fully matching") }
        out.append("")
        return out
    }

    // MARK: Sound templates

    static func templates(_ t: TemplateReport, verbose: Bool) -> [String] {
        let s = t.summary
        var out = ["## Sound Templates (61 keys)", ""]
        out.append("Every template on its own through the live chain; only the struck key is expected (like the calibration).")
        out.append("")
        out.append("- present: \(s.present)/61" + (s.missing.isEmpty ? "" : " – missing: \(PitchLabel.names(s.missing))"))
        out.append("- recognized: \(s.recognized)/\(s.present)" + (s.notRecognized.isEmpty ? "" : " – **not recognized: \(PitchLabel.names(s.notRecognized))**"))
        if !s.viaOtherKey.isEmpty { out.append("- counted only through another key (bass tolerance): \(PitchLabel.names(s.viaOtherKey))") }
        out.append("- “missed” (false alarm in lessons): " + (s.withWrong.isEmpty ? "none" : "**\(PitchLabel.names(s.withWrong))**"))
        out.append("- additional, unmarked notes: " + (s.withUnmarkedExtras.isEmpty ? "none" : PitchLabel.names(s.withUnmarkedExtras)))
        out.append("- further keys in the “heard” display: " + (s.withHeardExtras.isEmpty ? "none" : PitchLabel.names(s.withHeardExtras)))
        out.append("- weak fundamental (partial 1 > 20 dB below the strongest): " + (s.weakFundamental.isEmpty ? "none" : PitchLabel.names(s.weakFundamental)))
        out.append("")
        if !s.intervals.isEmpty {
            out.append("**Typical extra notes** (distance to the struck key):")
            out.append("")
            out.append(Fmt.header(["Margin", "marked (partial/uncertain)", "not marked"]))
            for i in s.intervals.prefix(verbose ? 50 : 12) {
                out.append(Fmt.row([i.label, "\(i.marked)", "\(i.unmarked)"]))
            }
            out.append("")
        }
        out.append(Fmt.header(["Key", "recognized", "Conf.", "sustain", "Activ.", "Extra notes marked", "not marked", "missed",
                               "Heard extra", "strongest other", "Partials 1–8 (dB rel.)"]))
        for k in t.keys {
            guard k.present else {
                out.append(Fmt.row([k.name, "missing", "", "", "", "", "", "", "", "", ""]))
                continue
            }
            let rec = k.recognized ? (k.recognizedVia.map { "via \(PitchLabel.name($0))" } ?? "yes") : "**no**"
            let marked = k.extras.filter { $0.marked && !$0.countsForTarget }
            let unmarked = k.extras.filter { !$0.marked && !$0.countsForTarget }
            let other = k.strongestOther.map { "\(PitchLabel.name($0)) \(Fmt.num(k.strongestOtherActivation))" } ?? "–"
            let prof = k.partials.map { $0.relativeDB.map { Fmt.db($0) }.joined(separator: " ") } ?? "–"
            out.append(Fmt.row([k.name, rec, k.target.map { Fmt.num($0.confidence) } ?? "–", k.target.map { Fmt.num($0.sustain) } ?? "–",
                                Fmt.num(k.targetActivation), extraList(marked), extraList(unmarked),
                                k.wrong.isEmpty ? "–" : PitchLabel.names(k.wrong), k.heardExtra.isEmpty ? "–" : PitchLabel.names(k.heardExtra),
                                other, prof]))
        }
        out.append("")
        out.append("Extra notes as “key (distance)”; marked = labeled by the tracker as partial (T) or uncertain (u). "
            + "Activ. = highest note activation of the key in the posteriorgram. Partials: level relative to the strongest partial, "
            + "averaged spectrum 30–600 ms after the strike, 22,050 Hz; – = above 10 kHz.")
        out.append("")
        if !s.regionProfiles.isEmpty {
            out.append("**Partial profile by octave** (mean, dB relative to the strongest partial):")
            out.append("")
            out.append(Fmt.header(["Range", "1", "2", "3", "4", "5", "6", "7", "8"]))
            let order = s.regionProfiles.keys.sorted { a, b in regionStart(a) < regionStart(b) }
            for key in order {
                out.append(Fmt.row([key] + (s.regionProfiles[key] ?? []).map { Fmt.db($0) }))
            }
            out.append("")
        }
        if verbose {
            out.append("### Details by Key")
            out.append("")
            for k in t.keys where k.present {
                out.append("**\(k.name)** · \(Fmt.secs(k.duration)) · peak \(Fmt.num(k.peakDB, 1)) dBFS"
                    + (k.target.map { " · strike \(Fmt.num($0.time, 3)) s, salience \(Fmt.num($0.salience, 1)) dB" } ?? ""))
                if let p = k.partials {
                    let hz = p.measuredHz.enumerated().map { i, f in
                        f.map { "\(i + 1): \(Fmt.num($0, 1)) Hz (\(Fmt.db(p.relativeDB[i])) dB, prominence \(Fmt.num(p.prominenceDB[i] ?? 0, 0)) dB)" } ?? "\(i + 1): –"
                    }
                    out.append("- Partials (f0 \(Fmt.num(p.f0, 1)) Hz): " + hz.joined(separator: "; "))
                }
                for e in k.extras {
                    let mark = e.ghostOf.map { "Partial of \(PitchLabel.name($0))" } ?? (e.uncertain ? "uncertain" : "not marked")
                    let filter = e.countsForTarget ? "counts for \(k.name)" : (e.acceptedAsWrong ? "missed" : "rejected")
                    out.append("- \(e.name) \(PitchLabel.interval(e.interval)) · \(Fmt.num(e.time, 3)) s · "
                        + "conf. \(Fmt.num(e.confidence)) · sustain \(Fmt.num(e.sustain)) · \(mark) · \(filter)")
                }
                out.append("")
            }
        }
        return out
    }

    static func extraList(_ e: [ExtraTone]) -> String {
        guard !e.isEmpty else { return "–" }
        var seen = Set<Int>()
        return e.sorted { ($0.interval, $0.time) < ($1.interval, $1.time) }.filter { seen.insert($0.midi).inserted }.map { x in
            let tag = x.ghostOf != nil ? " T" : (x.uncertain ? " u" : "")
            return "\(x.name) (\(x.interval > 0 ? "+" : "−")\(abs(x.interval))\(tag))"
        }.joined(separator: ", ")
    }

    static func regionStart(_ label: String) -> Int {
        (36...96).first { label.hasPrefix(PitchLabel.name($0)) } ?? 0
    }
}
