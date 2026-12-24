import Foundation

/// Markdown report of the mistake analysis (`diag-mistakes`).
public enum MistakesMarkdown {
    static let octaves: [(String, ClosedRange<Int>)] = [("C2–B2", 36...47), ("C3–B3", 48...59), ("C4–B4", 60...71),
                                                       ("C5–B5", 72...83), ("C6–B6", 84...95), ("C7", 96...96)]

    public static func render(_ r: MistakesReport, verbose: Bool) -> String {
        var out: [String] = ["# Wrong Key Analysis “Find Keys”", ""]
        out += BenchmarkMarkdown.section(r)
        // Custom header: `tools/benchmark.sh` cuts out the overall rating up to the next header.
        out += ["## Basis", ""]
        out.append("Exports:")
        out += r.exports.map { "- \($0)" }
        out.append("")
        out.append("Recordings (single notes and noises):")
        out += r.sequences.map { "- \($0)" }
        out.append("")
        out += r.strikeStats.map { "- \($0)" }
        out.append("- Room noise of the test sequences: \(r.noiseSource)")
        out.append("- Sound templates for the verdicts of the matching: \(r.templateSource)")
        if !r.corrections.isEmpty {
            out.append("- Corrected truth (demonstrably another key played than shown): " + r.corrections.joined(separator: "; "))
        }
        for w in r.warnings { out.append("> Note: \(w)") }
        out.append("")
        if let app = r.variants.first {
            out.append("**Check of the replicas** (variant “\(app.variant.name)”): ExpectationFilter "
                + (app.filterMismatches.map { $0 == 0 ? "identical" : "**\($0) differences**" } ?? "not checked")
                + " · FindKeysProgress " + (app.progressMismatches == 0 ? "identical" : "**\(app.progressMismatches) differences**")
                + " · LessonSimulation (new counting) " + (app.lessonSimulationAgrees.map { $0 ? "same numbers" : "**different**" } ?? "–"))
            out.append("")
            out += wrongStrikes(app, detailed: true)
            out += scenarios(app, detailed: true)
            out += regressionCases(app)
            out += BenchmarkMarkdown.noise(app)
        }
        // With sound templates: the same details (with judgment and "what did the simple filter want") - for
        // the first such variant ("App + sound templates"), with --verbose for all; otherwise, others are in
        // the table and in the JSON.
        for v in r.variants.dropFirst().filter(\.variant.usesVerdicts).prefix(verbose ? Int.max : 1) {
            out += wrongStrikes(v, detailed: true)
            out += scenarios(v, detailed: true)
            out += regressionCases(v)
            out += BenchmarkMarkdown.noise(v)
        }
        out += variantTable(r.variants)
        if verbose {
            for v in r.variants.dropFirst() where !v.variant.usesVerdicts {
                out.append("## Variant “\(v.variant.name)” in Detail")
                out.append("")
                out += wrongStrikes(v, detailed: false)
                out += scenarios(v, detailed: false)
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: 1. Every strike is wrong

    static func stageCounts(_ vs: [StrikeVerdict]) -> [LossStage: Int] {
        var c: [LossStage: Int] = [:]
        for v in vs where v.committed == 0 { c[v.stage, default: 0] += 1 }
        return c
    }

    static func wrongStrikes(_ v: VariantReport, detailed: Bool) -> [String] {
        var out = ["## 1. Every Strike Is Wrong (\(v.variant.name))", ""]
        if detailed {
            out.append("Every single-note recording runs as the lesson “Find Keys” with a target that is never played and to which "
                + "no played note is mapped. Every real strike (level rise with a tone in the model) should then give exactly one "
                + "mistake. Stages: a no tracker event ±80 ms · b only partial/uncertain · c confidence below the threshold · "
                + "d explained by the filter · e rejected by the counting · f counted as found · g (only with sound templates) the "
                + "plain filter would have counted, after the verdict of the matching the report was dropped.")
            out.append("")
        }
        let stages = LossStage.allCases.filter { $0 != .counted }
        out.append(Fmt.header(["Export", "Recording", "Target", "Strikes", "counted", "twice"] + stages.map(\.short) + ["mistakes without strike"]))
        var all: [StrikeVerdict] = []
        for s in v.wrongStrikes {
            let c = stageCounts(s.verdicts)
            all += s.verdicts
            out.append(Fmt.row([s.export, s.sequence, PitchLabel.name(s.target), "\(s.verdicts.count)",
                                "\(s.verdicts.filter { $0.committed > 0 }.count)",
                                "\(s.verdicts.filter { $0.committed > 1 }.count)"] + stages.map { "\(c[$0] ?? 0)" } + ["\(s.unassigned)"]))
        }
        let total = stageCounts(all)
        out.append(Fmt.row(["**Total**", "", "", "\(all.count)", "**\(all.filter { $0.committed > 0 }.count)**",
                            "\(all.filter { $0.committed > 1 }.count)"] + stages.map { "\(total[$0] ?? 0)" }
                            + ["\(v.wrongStrikes.reduce(0) { $0 + $1.unassigned })"]))
        out.append("")
        out.append("By range of the strike:")
        out.append("")
        out.append(Fmt.header(["Range", "Strikes", "counted", "Share"] + stages.map(\.short)))
        for (name, range) in octaves {
            let vs = all.filter { range.contains($0.strike.midi) }
            guard !vs.isEmpty else { continue }
            let c = stageCounts(vs)
            let n = vs.filter { $0.committed > 0 }.count
            out.append(Fmt.row([name, "\(vs.count)", "\(n)", Fmt.pct(Double(n) / Double(vs.count))] + stages.map { "\(c[$0] ?? 0)" }))
        }
        out.append("")
        if detailed {
            let lost = all.filter { $0.committed == 0 }
            var rules: [String: Int] = [:]
            for l in lost {
                if let r = l.rule { rules[r.label, default: 0] += 1 }
                if let p = l.progressReason { rules["Counting: " + p, default: 0] += 1 }
            }
            if !rules.isEmpty {
                out.append("Rules (d) and reasons of the counting (e): " + rules.sorted { $0.value > $1.value }.map { "\($0.key) ×\($0.value)" }.joined(separator: " · "))
                out.append("")
            }
            let c = lost.filter { $0.stage == .lowConfidence }
            if !c.isEmpty {
                let conf = c.compactMap(\.bestConfidence).sorted(), sus = c.compactMap(\.bestSustain).sorted()
                func q(_ a: [Float], _ p: Double) -> String { a.isEmpty ? "–" : Fmt.num(a[min(a.count - 1, Int(Double(a.count) * p))], 2) }
                out.append("Stage c, strongest event per strike (n = \(c.count)): confidence median \(q(conf, 0.5)) (10% \(q(conf, 0.1)), 90% \(q(conf, 0.9))) · "
                    + "sustain median \(q(sus, 0.5)) (10% \(q(sus, 0.1)), 90% \(q(sus, 0.9))) · with sustain ≥ 0.5: \(c.filter { ($0.bestSustain ?? 0) >= 0.5 }.count)")
                out.append("")
            }
            if !lost.isEmpty {
                out.append("<details><summary>Strikes not counted (\(lost.count))</summary>")
                out.append("")
                out.append(Fmt.header(["Export", "Recording", "Time", "Key", "Stage", "Detail"]))
                for s in v.wrongStrikes {
                    for l in s.verdicts where l.committed == 0 {
                        out.append(Fmt.row([s.export, s.sequence, Fmt.num(l.strike.time, 2), l.name, l.stage.rawValue, l.fullDetail]))
                    }
                }
                out.append("")
                out.append("</details>")
                out.append("")
            }
        }
        return out
    }

    // MARK: 2. Test sequences

    static func scenarios(_ v: VariantReport, detailed: Bool) -> [String] {
        guard !v.scenarios.isEmpty else { return [] }
        var out = ["## 2. Test Sequences “All Cs” With Wrong Keys (\(v.variant.name))", ""]
        if detailed {
            out.append("Mixed from real strikes (other recordings of the same key per set, if available). Counted = wrong "
                + "strikes with at least one committed mistake; “falsely found” = wrong strike counted as target; "
                + "“additional” = more than one mistake per strike or a mistake at the target C.")
            out.append("")
        }
        let five = v.scenarios.filter { $0.kind == Scenario.Kind.fiveWrong.rawValue }
        if !five.isEmpty {
            out.append("**5 wrong keys per octave, then the C** (total over the sets):")
            out.append("")
            out.append(Fmt.header(["Direction", "Margin", "C2–B2", "C3–B3", "C4–B4", "C5–B5", "C6–B6", "Total", "C found",
                                   "falsely found", "additional", "without strike"]))
            for dir in Scenario.Direction.allCases {
                for gap in Array(Set(five.map(\.gap))).sorted() {
                    let rs = five.filter { $0.direction == dir.rawValue && $0.gap == gap }
                    guard !rs.isEmpty else { continue }
                    out.append(Fmt.row([dir.rawValue, Fmt.num(gap, 2) + " s"] + groupCells(rs) + summaryCells(rs)))
                }
            }
            out.append("")
            if detailed {
                var lostByOct: [Int: [String: Int]] = [:]
                for r in five { for g in r.groups { for l in g.lost { lostByOct[g.octave, default: [:]][l, default: 0] += 1 } } }
                if !lostByOct.isEmpty {
                    out.append("Wrong strikes not counted (key and stage, all gaps and sets):")
                    out.append("")
                    for o in lostByOct.keys.sorted() {
                        out.append("- Octave \(o): " + lostByOct[o]!.sorted { $0.value > $1.value }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
                    }
                    out.append("")
                }
            }
        }
        let neighbors = v.scenarios.filter { $0.kind == Scenario.Kind.neighborD.rawValue || $0.kind == Scenario.Kind.neighborB.rawValue }
        if !neighbors.isEmpty {
            out.append("**Neighboring key instead of C, then the C:**")
            out.append("")
            out.append(Fmt.header(["Direction", "Error", "Margin", "counted", "C found", "falsely found", "additional", "not counted"]))
            for dir in Scenario.Direction.allCases {
                for kind in [Scenario.Kind.neighborD, .neighborB] {
                    for gap in Array(Set(neighbors.map(\.gap))).sorted() {
                        let rs = neighbors.filter { $0.direction == dir.rawValue && $0.kind == kind.rawValue && $0.gap == gap }
                        guard !rs.isEmpty else { continue }
                        let gs = rs.flatMap(\.groups)
                        let n = gs.reduce(0) { $0 + $1.wrongStrikes }, c = gs.reduce(0) { $0 + $1.counted }
                        var lost: [String: Int] = [:]
                        for g in gs { for l in g.lost { lost[l, default: 0] += 1 } }
                        out.append(Fmt.row([dir.rawValue, kind.rawValue, Fmt.num(gap, 2) + " s", "\(c)/\(n)",
                                            "\(rs.reduce(0) { $0 + $1.found })/\(rs.reduce(0) { $0 + $1.targets })",
                                            "\(gs.reduce(0) { $0 + $1.falseFound })", "\(gs.reduce(0) { $0 + $1.extra })",
                                            lost.isEmpty ? "–" : lost.sorted { $0.key < $1.key }.map { "\($0.key)\($0.value > 1 ? " ×\($0.value)" : "")" }.joined(separator: ", ")]))
                    }
                }
            }
            out.append("")
        }
        if detailed {
            // Error cases of the metrics c and d per strike (all consequences with wrong keys).
            var rows: [String] = []
            for r in v.scenarios where r.kind != Scenario.Kind.control.rawValue {
                for (l, wrong) in zip(r.verdicts, r.expectWrong) {
                    let bad = wrong ? (l.committed == 0 || l.stage == .falseFound) : (l.stage != .counted || l.committed > 0)
                    guard bad else { continue }
                    let what = wrong ? (l.stage == .falseFound ? "falsely found" : "not counted")
                        : (l.stage != .counted ? "Target not found" : "Mistakes at the target")
                    rows.append(Fmt.row([r.name, Fmt.num(l.strike.time, 2), l.name + (wrong ? "" : " (target)"), what, l.stage.rawValue, l.fullDetail]))
                }
            }
            if !rows.isEmpty {
                out.append("<details><summary>Error cases of the test sequences by strike (\(rows.count))</summary>")
                out.append("")
                out.append(Fmt.header(["Sequence", "Time", "Key", "Error", "Stage", "Detail"]))
                out += rows
                out.append("")
                out.append("</details>")
                out.append("")
            }
        }
        let control = v.scenarios.filter { $0.kind == Scenario.Kind.control.rawValue }
        if !control.isEmpty {
            let wrong = control.reduce(0) { $0 + $1.verdicts.reduce(0) { $0 + $1.committed } + $1.unassigned }
            out.append("**Control** (only the Cs, played correctly, \(control.count) sequences): found "
                + "\(control.reduce(0) { $0 + $1.found })/\(control.reduce(0) { $0 + $1.targets }) · “missed” \(wrong)")
            out.append("")
        }
        return out
    }

    /// Errors in the metrics a and b (correct play as a lesson).
    static func regressionCases(_ v: VariantReport) -> [String] {
        var out = ["## Correct Playing as a Lesson – Error Cases (\(v.variant.name))", ""]
        let r = v.regression
        out.append("Fixed keys: \(r.fixedFound)/\(r.targets) found, \(r.fixedWrong) false “missed” · every octave counts: "
            + "\(r.anyOctaveFound)/\(r.targets) found, \(r.anyOctaveWrong) false “missed”.")
        out.append("")
        out += v.regressionCases.isEmpty ? ["No error cases."] : v.regressionCases.map { "- \($0)" }
        out.append("")
        return out
    }

    static func groupCells(_ rs: [ScenarioResult]) -> [String] {
        (2...6).map { o in
            let gs = rs.flatMap(\.groups).filter { $0.octave == o && $0.wrongStrikes > 0 }
            guard !gs.isEmpty else { return "–" }
            return "\(gs.reduce(0) { $0 + $1.counted })/\(gs.reduce(0) { $0 + $1.wrongStrikes })"
        }
    }

    static func summaryCells(_ rs: [ScenarioResult]) -> [String] {
        let gs = rs.flatMap(\.groups)
        let n = gs.reduce(0) { $0 + $1.wrongStrikes }, c = gs.reduce(0) { $0 + $1.counted }
        return ["**\(c)/\(n)**", "\(rs.reduce(0) { $0 + $1.found })/\(rs.reduce(0) { $0 + $1.targets })",
                "\(gs.reduce(0) { $0 + $1.falseFound })", "\(gs.reduce(0) { $0 + $1.extra })", "\(rs.reduce(0) { $0 + $1.unassigned })"]
    }

    // MARK: Variants

    static func variantTable(_ vs: [VariantReport]) -> [String] {
        var out = ["## 3./4. Variants Compared", ""]
        out.append("Columns: (1) “Every strike is wrong”, counted strikes by range · (2) test sequences “5 wrong per octave”, "
            + "both directions, all gaps and sets · neighbor = “D/B instead of C” · falsely found = wrong strike counted as target · "
            + "(3) regression: correct playing of all exports as a lesson (false “missed” with fixed keys / every octave counts; "
            + "targets found), noises (false alarms of the filter / as a lesson “missed”+“found”), control = only Cs mixed.")
        out.append("")
        out.append(Fmt.header(["Variant", "Change", "(1) total", "(1) C2–B2", "(1) C3–B3", "(1) ab C4",
                               "(2) C2–B2", "(2) C3–B3", "(2) C4–B4", "(2) C5–B5", "(2) C6–B6", "(2) neighbor", "falsely found",
                               "(3) missed fixed/octave", "(3) found", "(3) noises", "(3) control", "Check"]))
        for v in vs {
            let all = v.wrongStrikes.flatMap(\.verdicts)
            func share(_ range: ClosedRange<Int>) -> String {
                let x = all.filter { range.contains($0.strike.midi) }
                guard !x.isEmpty else { return "–" }
                return "\(x.filter { $0.committed > 0 }.count)/\(x.count)"
            }
            let five = v.scenarios.filter { $0.kind == Scenario.Kind.fiveWrong.rawValue }
            let neighbors = v.scenarios.filter { $0.kind == Scenario.Kind.neighborD.rawValue || $0.kind == Scenario.Kind.neighborB.rawValue }
            let ng = neighbors.flatMap(\.groups)
            let falseFound = (five + neighbors).flatMap(\.groups).reduce(0) { $0 + $1.falseFound }
            let r = v.regression
            let check = (v.filterMismatches.map { $0 == 0 ? "✓" : "Filter \($0)" } ?? "–") + (v.progressMismatches == 0 ? " ✓" : " counting \(v.progressMismatches)")
            out.append(Fmt.row([v.variant.name, v.variant.changes, "\(all.filter { $0.committed > 0 }.count)/\(all.count)",
                                share(36...47), share(48...59), share(60...96)] + groupCells(five)
                                + ["\(ng.reduce(0) { $0 + $1.counted })/\(ng.reduce(0) { $0 + $1.wrongStrikes })", "\(falseFound)",
                                   "\(r.fixedWrong) / \(r.anyOctaveWrong)", "\(r.fixedFound)/\(r.targets) · \(r.anyOctaveFound)/\(r.targets)",
                                   "\(r.noiseFilter) / \(r.noiseLessonWrong)+\(r.noiseLessonFound)",
                                   "\(r.controlWrong) · \(r.controlFound)/\(r.controlTargets)", check]))
        }
        out.append("")
        return out
    }
}
