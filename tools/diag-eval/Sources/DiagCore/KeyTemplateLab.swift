import Foundation
import Recognition

// `LevelOnsets` (level rises above the RMS envelope curve) is now in the package
// (Recognition/StrikeVerdict.swift) so that the app and evaluation use the same pitch detector.

/// Experiment "Sound Template Comparison": loads exports, searches
/// for the strikes at the level, and outputs tables a-d as Markdown.
public final class KeyTemplateLab {
    public struct Audio {
        public var export: Int
        public var sequence: String
        /// Converted to 22,050 Hz (analysis sampling rate).
        public var samples: [Float]
        public var onsets: [LevelOnsets.Onset]
    }

    public struct Strike {
        public var audio: Int
        public var export: Int
        public var sequence: String
        /// Expected key presses of the step (single press: exactly one).
        public var notes: [Int]
        public var time: Double
        public var peakDB: Float
        /// Step recognized from the app (`recognized` present)?
        public var recognized: Bool
        /// Level increase found directly at `recognized`: Then the app (Basic Pitch) independently confirmed
        /// that exactly this strike was the expected key.
        public var confirmed: Bool
        /// Duration of the step (shown ... left).
        public var shown: Double
        public var left: Double
        public var midi: Int { notes[0] }
    }

    public struct Variant: Hashable, Sendable {
        public var start = 0.03
        public var end: Double
        public var fft: Int
        public var compression = KeyTemplateSettings.Compression.sqrt

        public init(start: Double = 0.03, end: Double, fft: Int, compression: KeyTemplateSettings.Compression = .sqrt) {
            self.start = start
            self.end = end
            self.fft = fft
            self.compression = compression
        }

        public var settings: KeyTemplateSettings {
            var s = KeyTemplateSettings()
            s.start = start
            s.end = end
            s.fftSize = fft
            s.hop = fft / 8
            s.compression = compression
            return s
        }

        public var name: String { "\(Int((start * 1000).rounded()))–\(Int((end * 1000).rounded())) ms · FFT \(fft) · \(compression.rawValue)" }
    }

    public static let analysisRate = 22_050.0
    public static let singleSequences: Set<String> = ["einzeltoene", "tiefe-lage", "tonleiter-langsam", "repetitionen"]
    public static let chordSequences: Set<String> = ["dreiklaenge", "akkorde-bass", "melodie-begleitung"]
    public static let registers: [(name: String, range: ClosedRange<Int>)] = [
        ("C2–B2", 36...47), ("C3–B3", 48...59), ("C4–B4", 60...71), ("C5–B5", 72...83), ("C6–C7", 84...96),
    ]

    public private(set) var labels: [String] = []
    public private(set) var audios: [Audio] = []
    /// Confirmed individual strikes (see `Strike.confirmed`) - the basis of the hit rates.
    public private(set) var singles: [Strike] = []
    /// Steps without a confirmed strike (not detected by the app): the highest level increase in the step. No
    /// one knows if that was the expected key (click on “Next”, wrong keys, cough …).
    public private(set) var unconfirmed: [Strike] = []
    public private(set) var chords: [Strike] = []
    /// Level increases in recordings without sound (sequence "Sounds").
    public private(set) var noise: [(audio: Int, onset: LevelOnsets.Onset)] = []
    public private(set) var recordings: [KeyTemplateBank.Recording] = []
    public private(set) var templateSource = "–"
    public private(set) var notes: [String] = []

    private var spectra: [KeyTemplateSettings: KeySpectrum] = [:]
    private var banks: [KeyTemplateSettings: KeyTemplateBank] = [:]

    public init() {}

    // MARK: Laden

    static func label(for url: URL) -> String {
        let path = url.path
        var text = url.lastPathComponent
        if let r = path.range(of: #"\d{4}-(\d{2})-(\d{2})_(\d{2})-(\d{2})"#, options: .regularExpression) {
            let p = path[r].split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
            if p.count >= 5 { text = "\(p[2]).\(p[1]). \(p[3]):\(p[4])" }
        }
        if let r = path.range(of: #"Test Nr\. \d+"#, options: .regularExpression) {
            text = "Test \(path[r].split(separator: " ").last ?? "") (\(text))"
        }
        return text
    }

    public func loadTemplates(_ folder: ExportFolder) throws {
        var list: [KeyTemplateBank.Recording] = []
        var detected: [Double] = []
        for midi in folder.templates.keys.sorted() {
            guard let url = folder.templates[midi] else { continue }
            let a = try AudioFiles.readMono(url)
            // The same attack searcher as in the test recordings, so that the pattern and strike see the same
            // piece of sound; the return is the app's target value (0.05 s).
            let on = LevelOnsets.find(a.samples, sampleRate: a.sampleRate).filter { $0.time < 0.3 }.max { $0.riseDB < $1.riseDB }
            if let on { detected.append(on.time) }
            list.append(.init(midi: midi, samples: DSP.resample(a.samples, from: a.sampleRate, to: Self.analysisRate),
                              sampleRate: Self.analysisRate, onset: on?.time ?? 0.05))
        }
        recordings = list
        templateSource = Self.label(for: folder.directory)
        banks = [:]
        let sorted = detected.sorted()
        if !sorted.isEmpty {
            notes.append("Sound templates: \(list.count) keys from “\(templateSource)”; strike found in the level for \(sorted.count) files, "
                + "Median \(Self.f(sorted[sorted.count / 2], 3)) s (min \(Self.f(sorted[0], 3)), max \(Self.f(sorted[sorted.count - 1], 3))).")
        }
    }

    public func load(_ folder: ExportFolder) throws {
        guard let reference = folder.reference else { return }
        let export = labels.count
        labels.append(Self.label(for: folder.directory))
        for s in reference.sequences {
            let single = Self.singleSequences.contains(s.id), chord = Self.chordSequences.contains(s.id)
            guard single || chord || s.isNoiseCheck, let steps = s.guidedSteps else { continue }
            let url = folder.audioURL(for: s)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let a = try AudioFiles.readMono(url)
            let onsets = LevelOnsets.find(a.samples, sampleRate: a.sampleRate)
            let index = audios.count
            audios.append(Audio(export: export, sequence: s.id, samples: DSP.resample(a.samples, from: a.sampleRate, to: Self.analysisRate), onsets: onsets))
            if s.isNoiseCheck {
                noise += onsets.map { (index, $0) }
                continue
            }
            var offsets: [Double] = []
            var missing = 0
            for step in steps where !step.notes.isEmpty {
                guard single ? step.notes.count == 1 : step.notes.count >= 2 else { continue }
                var pick: LevelOnsets.Onset?
                var confirmed = false
                if let r = step.recognized {
                    // `recognized` is the trigger time of the counted event (model grid); the strongest level
                    // increase nearby is the true strike.
                    pick = onsets.filter { $0.time >= r - 0.30 && $0.time <= r + 0.10 }.max { $0.riseDB < $1.riseDB }
                    if let pick { offsets.append(pick.time - r); confirmed = true }
                }
                // Not recognized (or no increase in `recognized`): loudest strike in the step.
                if pick == nil {
                    pick = onsets.filter { $0.time >= step.shown && $0.time < step.left }.max { $0.peakDB < $1.peakDB }
                }
                guard let pick else { missing += 1; continue }
                let strike = Strike(audio: index, export: export, sequence: s.id, notes: step.notes.sorted(), time: pick.time,
                                    peakDB: pick.peakDB, recognized: step.recognized != nil, confirmed: confirmed,
                                    shown: step.shown, left: step.left)
                if !single { chords.append(strike) } else if confirmed { singles.append(strike) } else { unconfirmed.append(strike) }
            }
            let sorted = offsets.sorted()
            let median = sorted.isEmpty ? "–" : Self.f(sorted[sorted.count / 2] * 1000, 0) + " ms"
            notes.append("\(labels[export]) · \(s.id): \(onsets.count) level rises, steps without strike \(missing), strike − recognized (median) \(median).")
        }
    }

    // MARK: Features

    func spectrum(_ s: KeyTemplateSettings) -> KeySpectrum {
        if let x = spectra[s] { return x }
        let x = KeySpectrum(settings: s)
        spectra[s] = x
        return x
    }

    func bank(_ s: KeyTemplateSettings) -> KeyTemplateBank {
        if let b = banks[s] { return b }
        let b = KeyTemplateBank(settings: s, recordings: recordings)
        banks[s] = b
        return b
    }

    func feature(_ s: KeyTemplateSettings, audio: Int, time: Double) -> [Float]? {
        spectrum(s).feature(audios[audio].samples, onset: time)
    }

    struct Outcome {
        var strike: Strike
        var cosine: KeyMatch
        var comb: KeyMatch
        var cosineHit: Bool { cosine.best == strike.midi }
        var combHit: Bool { comb.best == strike.midi }
    }

    func outcomes(_ v: Variant, strikes: [Strike]? = nil, bank custom: KeyTemplateBank? = nil) -> [Outcome] {
        let s = v.settings
        let b = custom ?? bank(s)
        let keys = Array(36...96)
        return (strikes ?? singles).compactMap { strike in
            guard let f = feature(s, audio: strike.audio, time: strike.time), let c = b.match(feature: f),
                  let k = HarmonicComb.match(feature: f, settings: s, keys: keys) else { return nil }
            return Outcome(strike: strike, cosine: c, comb: k)
        }
    }

    // MARK: Formatting

    static func f(_ v: Double, _ digits: Int) -> String {
        String(format: "%.\(digits)f", v)
    }

    static func share(_ k: Int, _ n: Int) -> String {
        n == 0 ? "–" : "\(f(100 * Double(k) / Double(n), 1)) % (\(k)/\(n))"
    }

    static func table(_ header: [String], _ rows: [[String]]) -> String {
        var out = "| " + header.joined(separator: " | ") + " |\n|" + header.map { _ in "---" }.joined(separator: "|") + "|\n"
        for r in rows { out += "| " + r.joined(separator: " | ") + " |\n" }
        return out
    }

    static func quantiles(_ values: [Float]) -> [String] {
        let s = values.sorted()
        guard !s.isEmpty else { return Array(repeating: "–", count: 5) }
        return [0.05, 0.25, 0.5, 0.75, 0.95].map { q in f(Double(s[min(s.count - 1, Int((q * Double(s.count - 1)).rounded()))]), 3) }
    }

    static func register(_ midi: Int) -> Int { registers.firstIndex { $0.range.contains(midi) } ?? 0 }

    static func errorKind(_ got: Int, _ expected: Int) -> String {
        let d = abs(got - expected)
        if d % 12 == 0 { return "Octave" }
        if d == 1 { return "half step" }
        if d % 12 == 7 || d % 12 == 5 { return "fifth/fourth (also across octaves)" }
        return "other"
    }

    /// Best threshold between two distributions (`low` should be below, `high` above): the smallest sum of
    /// the two error rates.
    static func bestThreshold(low: [Float], high: [Float]) -> (threshold: Float, lowAbove: Int, highBelow: Int) {
        var best: (Float, Int, Int) = (0, low.count, 0)
        var bestCost = Double.infinity
        for t in Set(low + high).sorted() {
            let la = low.filter { $0 >= t }.count, hb = high.filter { $0 < t }.count
            let cost = Double(la) / Double(max(1, low.count)) + Double(hb) / Double(max(1, high.count))
            if cost < bestCost { bestCost = cost; best = (t, la, hb) }
        }
        return best
    }

    // MARK: A) Individual attacks

    public static let standardVariants: [Variant] = {
        var list: [Variant] = []
        for fft in [4_096, 2_048] { for end in [0.25, 0.15, 0.10, 0.06] { list.append(Variant(end: end, fft: fft)) } }
        // Early start (strike noise inside the window) and a different compression as a cross-check.
        list.append(Variant(start: 0.01, end: 0.06, fft: 4_096))
        list.append(Variant(start: 0.01, end: 0.10, fft: 4_096))
        list.append(Variant(end: 0.15, fft: 4_096, compression: .none))
        list.append(Variant(end: 0.15, fft: 4_096, compression: .log))
        list.append(Variant(end: 0.25, fft: 4_096, compression: .log))
        list.append(Variant(end: 0.40, fft: 4_096))
        list.append(Variant(end: 0.25, fft: 8_192))
        return list
    }()

    public func reportSingles(detail: Variant? = nil) -> String {
        var out = "## a) Single Strikes\n\n"
        out += "\(singles.count) confirmed strikes from \(labels.count) exports (einzeltoene, tiefe-lage, tonleiter-langsam, repetitionen; "
        out += "confirmed = step recognized by the app and level rise at the recognized strike time); "
        out += "patterns from the sound templates “\(templateSource)” (\(recordings.count) keys).\n\n"
        var counts = [[Int]](repeating: [Int](repeating: 0, count: Self.registers.count), count: labels.count)
        for s in singles { counts[s.export][Self.register(s.midi)] += 1 }
        out += Self.table(["Export"] + Self.registers.map(\.name) + ["Total"], labels.indices.map { e in
            [labels[e]] + counts[e].map(String.init) + ["\(counts[e].reduce(0, +))"]
        })
        out += "\n### Variants (top 1 over all exports)\n\n"
        var rowsCos: [[String]] = [], rowsComb: [[String]] = []
        var best: (Variant, Int)?
        var all: [Variant: [Outcome]] = [:]
        for v in Self.standardVariants {
            let o = outcomes(v)
            all[v] = o
            let hits = o.filter(\.cosineHit).count
            if best == nil || hits > best!.1 { best = (v, hits) }
            let top2 = o.filter { ($0.cosine.rank(of: $0.strike.midi) ?? 99) <= 2 }.count
            var rc = [v.name, Self.share(hits, o.count), Self.share(top2, o.count)]
            var rk = [v.name, Self.share(o.filter(\.combHit).count, o.count)]
            for r in Self.registers.indices {
                let part = o.filter { Self.register($0.strike.midi) == r }
                rc.append(Self.share(part.filter(\.cosineHit).count, part.count))
                rk.append(Self.share(part.filter(\.combHit).count, part.count))
            }
            rowsCos.append(rc)
            rowsComb.append(rk)
        }
        out += "Kosinus-Muster:\n\n" + Self.table(["Variant", "Top-1", "among the best 2"] + Self.registers.map(\.name), rowsCos)
        out += "\nComb (without templates):\n\n" + Self.table(["Variant", "Top-1"] + Self.registers.map(\.name), rowsComb)

        let v = detail ?? best?.0 ?? Self.standardVariants[0]
        let o = all[v] ?? outcomes(v)
        out += "\n### Details for “\(v.name)”\n\n"
        for (title, hit) in [("Kosinus-Muster", { (x: Outcome) in x.cosineHit }), ("Comb", { (x: Outcome) in x.combHit })] {
            out += "\(title) – top 1 by export and range:\n\n"
            out += Self.table(["Export"] + Self.registers.map(\.name) + ["total"], (labels.indices.map { Optional($0) } + [nil]).map { e in
                let part = o.filter { e == nil || $0.strike.export == e }
                return [e.map { labels[$0] } ?? "**all**"] + Self.registers.indices.map { r in
                    let p = part.filter { Self.register($0.strike.midi) == r }
                    return Self.share(p.filter(hit).count, p.count)
                } + [Self.share(part.filter(hit).count, part.count)]
            })
            out += "\n"
        }
        out += "Top 1 by sequence (cosine pattern):\n\n"
        out += Self.table(["Sequence", "Muster", "Comb"], Self.singleSequences.sorted().map { id in
            let p = o.filter { $0.strike.sequence == id }
            return [id, Self.share(p.filter(\.cosineHit).count, p.count), Self.share(p.filter(\.combHit).count, p.count)]
        })
        out += "\nKinds of errors:\n\n"
        let kinds = ["Octave", "half step", "fifth/fourth (also across octaves)", "other"]
        out += Self.table(["Method", "Error"] + kinds, [
            ("Kosinus-Muster", o.filter { !$0.cosineHit }.map { Self.errorKind($0.cosine.best, $0.strike.midi) }),
            ("Comb", o.filter { !$0.combHit }.map { Self.errorKind($0.comb.best, $0.strike.midi) }),
        ].map { name, list in [name, "\(list.count)"] + kinds.map { k in "\(list.filter { $0 == k }.count)" } })

        let right = o.filter(\.cosineHit), wrong = o.filter { !$0.cosineHit }
        out += "\nMargin to the second-best key and similarity (cosine pattern; quantiles 5/25/50/75/95%):\n\n"
        out += Self.table(["Group", "n", "Quantity", "5 %", "25 %", "50 %", "75 %", "95 %"], [
            ["right", "\(right.count)", "Margin"] + Self.quantiles(right.map(\.cosine.margin)),
            ["wrong", "\(wrong.count)", "Margin"] + Self.quantiles(wrong.map(\.cosine.margin)),
            ["right", "\(right.count)", "Similarity"] + Self.quantiles(right.map(\.cosine.bestScore)),
            ["wrong", "\(wrong.count)", "Similarity"] + Self.quantiles(wrong.map(\.cosine.bestScore)),
        ])
        out += "\nConfident decisions: only strikes with margin ≥ threshold are decided.\n\n"
        out += Self.table(["Margin ≥", "decided", "of these wrong"], [0.0, 0.01, 0.02, 0.03, 0.05, 0.08, 0.12].map { m in
            let d = o.filter { Double($0.cosine.margin) >= m }
            return [Self.f(m, 2), Self.share(d.count, o.count), Self.share(d.filter { !$0.cosineHit }.count, d.count)]
        })
        out += "\nThe same with similarity as the threshold (below it: “no certain tone”, no decision):\n\n"
        out += Self.table(["Similarity ≥", "decided", "of these wrong"], [0.80, 0.85, 0.88, 0.90, 0.92].map { m in
            let d = o.filter { Double($0.cosine.bestScore) >= m }
            return [Self.f(m, 2), Self.share(d.count, o.count), Self.share(d.filter { !$0.cosineHit }.count, d.count)]
        })
        if !wrong.isEmpty {
            out += "\nAll errors of the cosine pattern:\n\n"
            out += Self.table(["Export", "Sequence", "Time (s)", "played", "recognized", "Art", "Similarity", "Margin", "Rank of the played key", "Comb"], wrong.prefix(80).map { x in
                [labels[x.strike.export], x.strike.sequence, Self.f(x.strike.time, 2), PitchLabel.name(x.strike.midi), PitchLabel.name(x.cosine.best),
                 Self.errorKind(x.cosine.best, x.strike.midi), Self.f(Double(x.cosine.bestScore), 3), Self.f(Double(x.cosine.margin), 3),
                 "\(x.cosine.rank(of: x.strike.midi) ?? 0)", PitchLabel.name(x.comb.best)]
            })
        }
        out += reportUnconfirmed(v)
        return out
    }

    /// Steps that the app didn't recognize: Did the comparison find the expected key?
    func reportUnconfirmed(_ v: Variant, minSimilarity: Float = 0.9) -> String {
        guard !unconfirmed.isEmpty else { return "" }
        var out = "\n### Steps not recognized by the app (\(unconfirmed.count), “\(v.name)”)\n\n"
        out += "Here there is no independent confirmation of which level rise was the strike. “loudest” = matching at the loudest "
        out += "level rise of the step; “any” = at least one level rise in the step gives the expected key with "
        out += "similarity ≥ \(Self.f(Double(minSimilarity), 2)); “other key” = level rises in the step that with similarity ≥ "
        out += "\(Self.f(Double(minSimilarity), 2)) give another key (wrong key by the player or an error of the matching).\n\n"
        let s = v.settings, b = bank(s)
        var rows: [[String]] = []
        var others: [[String]] = []
        for r in Self.registers.indices {
            let part = unconfirmed.filter { Self.register($0.midi) == r }
            guard !part.isEmpty else { continue }
            var loudest = 0, any = 0, tonal = 0, other = 0
            for x in part {
                let m = feature(s, audio: x.audio, time: x.time).flatMap { b.match(feature: $0) }
                if m?.best == x.midi { loudest += 1 }
                if (m?.bestScore ?? 0) >= minSimilarity { tonal += 1 }
                var hit = false
                for on in audios[x.audio].onsets where on.time >= x.shown && on.time < x.left {
                    guard let k = feature(s, audio: x.audio, time: on.time).flatMap({ b.match(feature: $0) }), k.bestScore >= minSimilarity else { continue }
                    if k.best == x.midi { hit = true } else {
                        other += 1
                        others.append([labels[x.export], x.sequence, Self.f(on.time, 2), PitchLabel.name(x.midi), PitchLabel.name(k.best),
                                       Self.f(Double(k.bestScore), 3), Self.f(Double(k.margin), 3)])
                    }
                }
                if hit { any += 1 }
            }
            rows.append([Self.registers[r].name, "\(part.count)", Self.share(loudest, part.count), Self.share(tonal, part.count),
                         Self.share(any, part.count), "\(other)"])
        }
        out += Self.table(["Range", "Steps", "loudest = expected key", "loudest is a tone (similarity ≥ \(Self.f(Double(minSimilarity), 2)))",
                           "any = expected key", "other key"], rows)
        if !others.isEmpty {
            out += "\nLevel rises with another key:\n\n"
            out += Self.table(["Export", "Sequence", "Time (s)", "expected", "Matching", "Similarity", "Margin"], Array(others.prefix(40)))
        }
        return out
    }

    /// All level increases of a time period with adjustment (to check individual errors).
    public func inspect(export: String, sequence: String, from: Double, to: Double, variant v: Variant) -> String {
        let s = v.settings, b = bank(s)
        var rows: [[String]] = []
        for (i, a) in audios.enumerated() where a.sequence == sequence && labels[a.export].contains(export) {
            for on in a.onsets where on.time >= from && on.time <= to {
                guard let f = feature(s, audio: i, time: on.time), let m = b.match(feature: f),
                      let k = HarmonicComb.match(feature: f, settings: s, keys: Array(36...96)) else { continue }
                rows.append([Self.f(on.time, 3), Self.f(Double(on.riseDB), 1), Self.f(Double(on.peakDB), 1), PitchLabel.name(m.best),
                             Self.f(Double(m.bestScore), 3), PitchLabel.name(m.second), Self.f(Double(m.margin), 3), PitchLabel.name(k.best)])
            }
        }
        return "Level rises \(export) · \(sequence) · \(Self.f(from, 1))–\(Self.f(to, 1)) s (“\(v.name)”):\n\n"
            + Self.table(["Time (s)", "Rise (dB)", "Peak (dBFS)", "Muster", "Similarity", "second", "Margin", "Comb"], rows)
    }

    // MARK: C) Sounds

    public func reportNoise() -> String {
        var out = "## c) Noises Versus Real Strikes\n\n"
        out += "\(noise.count) level rises (≥ 6 dB in 10 ms, peak ≥ 12 dB above the noise floor) in the noise recordings, "
        out += "\(singles.count) confirmed single strikes. “Similarity” = highest cosine over all 61 patterns.\n\n"
        var rows: [[String]] = [], thresholds: [[String]] = [], fixed: [[String]] = []
        for end in [0.06, 0.10, 0.15, 0.25] {
            let v = Variant(end: end, fft: 4_096)
            let s = v.settings, b = bank(s)
            let n = noise.compactMap { item in feature(s, audio: item.audio, time: item.onset.time).flatMap { b.match(feature: $0) } }
            let t = outcomes(v)
            let ns = n.map(\.bestScore), ts = t.map(\.cosine.bestScore)
            rows.append([v.name, "Noises", "\(ns.count)"] + Self.quantiles(ns) + [Self.f(Double(ns.max() ?? 0), 3)])
            rows.append([v.name, "Strikes", "\(ts.count)"] + Self.quantiles(ts) + [Self.f(Double(ts.min() ?? 0), 3) + " (min)"])
            let cut = Self.bestThreshold(low: ns, high: ts)
            thresholds.append([v.name, Self.f(Double(cut.threshold), 3), Self.share(cut.lowAbove, ns.count), Self.share(cut.highBelow, ts.count)])
            fixed.append([v.name] + [Float(0.85), 0.88, 0.90, 0.92].map { t in
                "\(ns.filter { $0 >= t }.count)/\(ns.count) · \(ts.filter { $0 < t }.count)/\(ts.count)"
            })
        }
        out += Self.table(["Variant", "Group", "n", "5 %", "25 %", "50 %", "75 %", "95 %", "Maximum"], rows)
        out += "\nBest separating threshold (smallest sum of the error rates):\n\n"
        out += Self.table(["Variant", "Threshold", "Noises above it (false alarm)", "Strikes below it (missed)"], thresholds)
        out += "\nFixed thresholds (false alarms among the noises · missed strikes):\n\n"
        out += Self.table(["Variant", "≥ 0,85", "≥ 0,88", "≥ 0,90", "≥ 0,92"], fixed)
        let v = Variant(end: 0.15, fft: 4_096)
        let s = v.settings, b = bank(s)
        let scored = noise.compactMap { item -> (Int, LevelOnsets.Onset, KeyMatch)? in
            guard let m = feature(s, audio: item.audio, time: item.onset.time).flatMap({ b.match(feature: $0) }) else { return nil }
            return (item.audio, item.onset, m)
        }.sorted { $0.2.bestScore > $1.2.bestScore }
        out += "\nThe most similar noises (“\(v.name)”):\n\n"
        out += Self.table(["Export", "Time (s)", "Peak (dBFS)", "Rise (dB)", "most similar key", "Similarity", "Margin"], scored.prefix(10).map { a, on, m in
            [labels[audios[a].export], Self.f(on.time, 2), Self.f(Double(on.peakDB), 1), Self.f(Double(on.riseDB), 1), PitchLabel.name(m.best),
             Self.f(Double(m.bestScore), 3), Self.f(Double(m.margin), 3)]
        })
        // By location: Deep keys are the critical ones (tap sound made an expected C3 green).
        let t = outcomes(v)
        out += "\nSimilarity of real strikes by range (“\(v.name)”):\n\n"
        out += Self.table(["Range", "n", "5 %", "25 %", "50 %", "75 %", "95 %", "Minimum"], Self.registers.indices.map { r in
            let p = t.filter { Self.register($0.strike.midi) == r }.map(\.cosine.bestScore)
            return [Self.registers[r].name, "\(p.count)"] + Self.quantiles(p) + [Self.f(Double(p.min() ?? 0), 3)]
        })
        return out
    }

    // MARK: B) Sample from one day, test on other days

    public func reportCrossDay(_ v: Variant) -> String {
        var out = "## b) Patterns Only From the Single Strikes of One Export (“\(v.name)”)\n\n"
        out += "Row = export whose strikes the patterns are built from (mean per key); column = tested export. "
        out += "Only keys that have a pattern are tested; the matching chooses only among these keys. "
        out += "Second number per cell: the same strikes with the sound templates, limited to the same keys.\n\n"
        let s = v.settings
        let official = bank(s)
        var rows: [[String]] = []
        for src in labels.indices {
            var features: [Int: [[Float]]] = [:]
            for x in singles where x.export == src {
                if let f = feature(s, audio: x.audio, time: x.time) { features[x.midi, default: []].append(f) }
            }
            let own = KeyTemplateBank(settings: s, features: features)
            guard own.keys.count >= 2 else { continue }
            var restricted: [Int: [[Float]]] = [:]
            for (i, k) in official.keys.enumerated() where features[k] != nil { restricted[k] = [official.templates[i]] }
            let ref = KeyTemplateBank(settings: s, features: restricted)
            var row = ["\(labels[src]) (\(own.keys.count) keys)"]
            var sumOwn = (0, 0), sumRef = 0
            for dst in labels.indices {
                if dst == src { row.append("–"); continue }
                let test = singles.filter { $0.export == dst && features[$0.midi] != nil }
                let a = outcomes(v, strikes: test, bank: own), b = outcomes(v, strikes: test, bank: ref)
                let ha = a.filter(\.cosineHit).count, hb = b.filter(\.cosineHit).count
                sumOwn.0 += ha; sumOwn.1 += a.count; sumRef += hb
                row.append(a.isEmpty ? "–" : "\(Self.share(ha, a.count)) · templates \(Self.f(100 * Double(hb) / Double(max(1, b.count)), 1))%")
            }
            row.append("\(Self.share(sumOwn.0, sumOwn.1)) · templates \(Self.f(100 * Double(sumRef) / Double(max(1, sumOwn.1)), 1))%")
            rows.append(row)
        }
        out += Self.table(["Patterns from"] + labels + ["all others"], rows)
        return out
    }

    // MARK: D) Chords

    public func reportChords() -> String {
        var out = "## d) Chords (decomposition into the 61 patterns)\n\n"
        out += "\(chords.count) steps with at least two expected keys (dreiklaenge, akkorde-bass, melodie-begleitung), "
        out += "\(chords.filter { !$0.recognized }.count) of them not recognized by the app (there: loudest strike in the step). "
        out += "N = number of expected keys.\n\n"
        var rows: [[String]] = []
        var detail: [(Strike, KeyMatch)] = []
        let variants = [Variant(end: 0.15, fft: 4_096, compression: .sqrt), Variant(end: 0.25, fft: 4_096, compression: .sqrt),
                        Variant(end: 0.40, fft: 4_096, compression: .sqrt), Variant(end: 0.25, fft: 8_192, compression: .sqrt),
                        Variant(end: 0.25, fft: 4_096, compression: .log), Variant(end: 0.25, fft: 4_096, compression: .none)]
        for (vi, v) in variants.enumerated() {
            let s = v.settings, b = bank(s)
            var topN = 0, topN2 = 0, n = 0, found = 0, expected = 0
            for c in chords {
                guard let d = feature(s, audio: c.audio, time: c.time).flatMap({ b.decompose(feature: $0) }) else { continue }
                let order = zip(d.keys, d.scores).sorted { $0.1 > $1.1 }.map(\.0)
                let a = Set(order.prefix(c.notes.count)), a2 = Set(order.prefix(c.notes.count + 2))
                n += 1
                expected += c.notes.count
                found += c.notes.filter { a.contains($0) }.count
                if c.notes.allSatisfy(a.contains) { topN += 1 }
                if c.notes.allSatisfy(a2.contains) { topN2 += 1 }
                if vi == 1 { detail.append((c, d)) }
            }
            rows.append([v.name, Self.share(topN, n), Self.share(topN2, n), Self.share(found, expected)])
        }
        out += Self.table(["Variant", "all expected among the N strongest", "… among the N+2 strongest", "expected keys among the N strongest"], rows)
        let v = variants[1]
        out += "\n### Details for “\(v.name)”\n\n"
        out += Self.table(["Sequence", "Steps", "all among N", "all among N+2"], Self.chordSequences.sorted().map { id in
            let p = detail.filter { $0.0.sequence == id }
            func ok(_ extra: Int) -> Int {
                p.filter { c, d in
                    let top = Set(zip(d.keys, d.scores).sorted { $0.1 > $1.1 }.prefix(c.notes.count + extra).map(\.0))
                    return c.notes.allSatisfy(top.contains)
                }.count
            }
            return [id, "\(p.count)", Self.share(ok(0), p.count), Self.share(ok(2), p.count)]
        })
        // Which keys are missing? For each chord: how often is it played fully, and which expected key is not
        // played as often under N+2.
        var byChord: [[Int]: (n: Int, full: Int, full2: Int, missing: [Int: Int], extra: [Int: Int], unrecognized: Int)] = [:]
        var missingByRegister = [Int](repeating: 0, count: Self.registers.count), expectedByRegister = missingByRegister
        for (c, d) in detail {
            let order = zip(d.keys, d.scores).sorted { $0.1 > $1.1 }.map(\.0)
            let a = Set(order.prefix(c.notes.count)), a2 = Set(order.prefix(c.notes.count + 2))
            var e = byChord[c.notes] ?? (0, 0, 0, [:], [:], 0)
            e.n += 1
            if c.notes.allSatisfy(a.contains) { e.full += 1 }
            if c.notes.allSatisfy(a2.contains) { e.full2 += 1 }
            if !c.recognized { e.unrecognized += 1 }
            for k in c.notes {
                expectedByRegister[Self.register(k)] += 1
                if !a2.contains(k) { e.missing[k, default: 0] += 1; missingByRegister[Self.register(k)] += 1 }
            }
            for k in order.prefix(c.notes.count) where !c.notes.contains(k) { e.extra[k, default: 0] += 1 }
            byChord[c.notes] = e
        }
        out += "\nBy chord (missing = expected key not among the N+2 strongest; foreign = among the N strongest but not expected):\n\n"
        out += Self.table(["Chord", "Steps", "not recognized (app)", "all among N", "all among N+2", "missing", "fremd"],
                          byChord.keys.sorted { $0.lexicographicallyPrecedes($1) }.map { k in
            let e = byChord[k]!
            func list(_ d: [Int: Int]) -> String {
                d.isEmpty ? "–" : d.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(5).map { "\(PitchLabel.name($0.key)) ×\($0.value)" }.joined(separator: ", ")
            }
            return [PitchLabel.names(k), "\(e.n)", "\(e.unrecognized)", "\(e.full)", "\(e.full2)", list(e.missing), list(e.extra)]
        })
        let skipped = detail.filter { !$0.0.recognized }
        if !skipped.isEmpty {
            out += "\nChord steps not recognized by the app (loudest strike in the step; strongest activations, expected keys in bold):\n\n"
            out += Self.table(["Export", "Sequence", "Time (s)", "Chord", "N+2 strongest activations"], skipped.map { c, d in
                let top = zip(d.keys, d.scores).sorted { $0.1 > $1.1 }.prefix(c.notes.count + 2)
                return [labels[c.export], c.sequence, Self.f(c.time, 2), PitchLabel.names(c.notes), top.map { k, a in
                    let name = PitchLabel.name(k) + " " + Self.f(Double(a), 2)
                    return c.notes.contains(k) ? "**\(name)**" : name
                }.joined(separator: ", ")]
            })
        }
        out += "\nMissing expected keys by range (not among the N+2 strongest):\n\n"
        out += Self.table(Self.registers.map(\.name), [Self.registers.indices.map { Self.share(missingByRegister[$0], expectedByRegister[$0]) }])
        return out
    }

    public func reportNotes() -> String {
        "## Appendix: Strike Search\n\n" + notes.map { "- \($0)" }.joined(separator: "\n") + "\n"
    }
}
