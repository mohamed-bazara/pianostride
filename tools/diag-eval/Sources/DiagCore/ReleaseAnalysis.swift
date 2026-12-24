import Foundation
import Recognition
import SoundEngine

/// Release held keys (Earlier versions: In Rhythm, a short tap was enough for a Whole Note).
///
/// For each strike of a recording, the analysis compares three signals that could indicate release with a
/// reference from the fine-tune:
/// - **Reference:** steepest drop of the broadband 10 ms RMS level (5 ms grid) within 50 ms between a strike
///   and the next one. From 5 dB on it counts as a release (measured: release 5–16 dB in 50 ms, decay ≈ 1 dB
///   per 100 ms).
/// - **Note-Out of the tracker** (Note activation < 0.3 longer than 2 frames).
/// - **`KeyReleaseDetector` on the partial energy of the key** (`Posteriorgram.partialDB`) and to
///   compare the same detector on the broadband frame level (`Posteriorgram.levelDB`).
///
/// With `clicks`, additional metronome clicks (the same sound as in the app, with room reverb) are mixed into
/// the recording: A release detector must not trigger when a click is fading out.
public enum ReleaseAnalysis {
    public struct Detection: Codable, Sendable, Hashable {
        /// "released", "held", "disappeared" or "unknown".
        public var verdict: String
        public var time: Double?
        public var dropDB: Float?

        init(_ r: KeyReleaseDetector.Result) {
            switch r {
            case .released(let t, let d): verdict = "released"; time = t; dropDB = d
            case .sustained(let t): verdict = "held"; time = t; dropDB = nil
            case .faded(let t): verdict = "faded out"; time = t; dropDB = nil
            case .unknown: verdict = "unknown"; time = nil; dropDB = nil
            }
        }

        public var isRelease: Bool { verdict == "released" }
    }

    public struct Row: Codable, Sendable {
        public var midi: Int
        public var name: String
        public var onset: Double
        /// Next strike (any key) or end of recording.
        public var next: Double
        /// Fine-tuning: Peak in the first 150 ms after the strike (dBFS).
        public var peakDB: Float
        /// Fine level 0.4 s after the strike relative to the peak (natural decay); nil if released or struck
        /// again before that.
        public var decay400: Float?
        /// Largest fine-scale noise within 50 ms (dB) and when.
        public var maxDrop50: Float
        public var maxDropTime: Double?
        /// Reference release (waste ≥ 5 dB), level before relative to the peak and noise.
        public var truthTime: Double?
        public var truthBelowPeak: Float?
        public var truthAboveFloor: Float?
        /// First note-out of the tracker for this key after the strike (before the next).
        public var trackerOff: Double?
        /// Key partial energy: Noise (10% percentile of recording) and peak after strike.
        public var partialFloor: Float
        public var partialPeak: Float
        public var partial: Detection
        public var broadband: Detection
        /// Partial energy detector on the recording with metronome clicks (without or with the click mask).
        public var partialWithClicks: Detection?
        public var partialWithClicksMasked: Detection?
        /// After a recognized release: highest partial energy 0.5–0.7 s after that relative to the value
        /// before (true release: remains low; decay of a held key: only −10 … −18 dB).
        public var partialAfterRelease: Float?
    }

    public struct Report: Codable, Sendable {
        public var rows: [Row]
        public var broadbandFloorDB: Float
        /// Clicks: Level relative to the loudest note (dB) and tempo; nil = without click test.
        public var clickLevelDB: Float?
        public var clickBPM: Double?
    }

    /// One strike: a certain note-on report (no partial, not uncertain, onset ≥ 0.55 as in Rhythm).
    struct Strike { var midi: Int; var time: Double }

    static func strikes(_ run: ChainRun) -> [Strike] {
        var out: [Strike] = []
        for (e, _) in run.onEvents where !e.isTentative && e.confidence >= 0.55 {
            if let last = out.last(where: { $0.midi == e.midi }), e.time - last.time < 0.12 { continue }
            out.append(Strike(midi: e.midi, time: e.time))
        }
        return out.sorted { $0.time < $1.time }
    }

    /// Fine-scale: 10-ms RMS in 5-ms grid (time = center of window).
    static func fineEnvelope(_ audio: MonoAudio) -> (times: [Double], db: [Float]) {
        let win = max(1, Int(0.01 * audio.sampleRate)), hop = max(1, Int(0.005 * audio.sampleRate))
        var times: [Double] = [], db: [Float] = []
        var i = 0
        let x = audio.samples
        while i + win <= x.count {
            db.append(20 * log10(max(DSP.rms(x[i..<(i + win)]), 1e-7)))
            times.append((Double(i) + Double(win) / 2) / audio.sampleRate)
            i += hop
        }
        return (times, db)
    }

    static func percentile(_ xs: [Float], _ p: Double) -> Float {
        let s = xs.filter(\.isFinite).sorted()
        guard !s.isEmpty else { return -120 }
        return s[min(s.count - 1, max(0, Int(Double(s.count - 1) * p)))]
    }

    /// Partial energy curve of a key as detector input (frames from `from` up to before `to`).
    static func samples(_ pg: Posteriorgram, midi: Int, from: Double, to: Double, partial: Bool,
                        masked: [ClosedRange<Double>] = []) -> [KeyReleaseDetector.Sample] {
        let k = midi - Posteriorgram.lowestMIDI
        guard k >= 0, k < 88, pg.frameCount > 0 else { return [] }
        let f0 = max(0, Int(((from - pg.startTime) * Posteriorgram.framesPerSecond).rounded(.down)))
        let f1 = min(pg.frameCount - 1, Int(((to - pg.startTime) * Posteriorgram.framesPerSecond).rounded(.up)))
        guard f1 >= f0 else { return [] }
        return (f0...f1).compactMap { f in
            let t = pg.time(ofFrame: f)
            guard t >= from, t < to else { return nil }
            let v: Float?
            if partial { v = f < pg.partialDB.count ? pg.partialDB[f][k] : nil } else { v = f < pg.levelDB.count ? pg.levelDB[f] : nil }
            return KeyReleaseDetector.Sample(time: t, db: masked.contains { $0.contains(t) } ? nil : v)
        }
    }

    public static func analyze(audio: MonoAudio, run: ChainRun, clickRun: ChainRun? = nil, clickTimes: [Double] = [],
                               clickLevelDB: Float? = nil, clickBPM: Double? = nil,
                               detector: KeyReleaseDetector = KeyReleaseDetector(),
                               trace: ((String) -> Void)? = nil) -> Report {
        let pg = run.posteriorgram
        let env = fineEnvelope(audio)
        let floorBB = percentile(env.db, 0.1)
        let frameFloor = percentile(pg.levelDB, 0.1)
        let all = strikes(run)
        var offs: [Int: [Double]] = [:]
        for d in run.deliveries { for e in d.events where e.kind == .off { offs[e.midi, default: []].append(e.time) } }
        var partialFloors: [Int: Float] = [:]
        func partialFloor(_ midi: Int) -> Float {
            if let v = partialFloors[midi] { return v }
            let k = midi - Posteriorgram.lowestMIDI
            let v = percentile(pg.partialDB.map { $0[k] }, 0.1)
            partialFloors[midi] = v
            return v
        }
        // Click mask as in the rhythm game: from the click to 150 ms afterwards (decay of the click in the
        // room).
        let masks = clickTimes.map { ($0 - 0.03)...($0 + 0.15) }

        var rows: [Row] = []
        for (n, s) in all.enumerated() {
            let next = all.dropFirst(n + 1).first { $0.time > s.time + 0.1 }?.time ?? audio.duration
            let to = next - 0.02
            // Fine level in the interval.
            let idx = env.times.indices.filter { env.times[$0] >= s.time - 0.01 && env.times[$0] <= to }
            guard let firstIdx = idx.first else { continue }
            let peakIdx = idx.filter { env.times[$0] <= s.time + 0.15 }
            let peak = peakIdx.map { env.db[$0] }.max() ?? env.db[firstIdx]
            // Steepest 50-ms drop from 0.15 s after the strike (the hammer portion of the strike drops just
            // as steeply before that), only as long as the level is still 15 dB above the noise -
            // fluctuations in the noise are not a release.
            var maxDrop: Float = 0, maxDropAt: Double?
            for i in idx where env.times[i] >= s.time + 0.15 && env.db[i] >= floorBB + 15 {
                let j = i + 10 // // 50 ms later
                guard j < env.db.count, env.times[j] <= to else { break }
                let d = env.db[i] - env.db[j]
                if d > maxDrop { maxDrop = d; maxDropAt = env.times[i] + 0.025 }
            }
            let truth = maxDrop >= 5 ? maxDropAt : nil
            var truthBelow: Float?, truthAbove: Float?
            if let tt = truth, let i = env.times.firstIndex(where: { $0 >= tt - 0.03 }) {
                truthBelow = env.db[i] - peak
                truthAbove = env.db[i] - floorBB
            }
            var decay400: Float?
            if s.time + 0.4 < (truth ?? to), let i = env.times.firstIndex(where: { $0 >= s.time + 0.4 }) {
                decay400 = env.db[i] - peak
            }
            let off = offs[s.midi]?.first { $0 > s.time + 0.01 && $0 <= next }
            let pf = partialFloor(s.midi)
            let ps = samples(pg, midi: s.midi, from: s.time, to: to, partial: true)
            let pPeak = ps.filter { $0.time <= s.time + 0.15 }.compactMap(\.db).max() ?? -120
            let partial = detector.detect(samples: ps, onset: s.time, end: to, noiseFloorDB: pf)
            let bs = samples(pg, midi: s.midi, from: s.time, to: to, partial: false)
            let broadband = detector.detect(samples: bs, onset: s.time, end: to, noiseFloorDB: frameFloor)
            var withClicks: Detection?, withClicksMasked: Detection?
            if let cr = clickRun {
                let cpg = cr.posteriorgram
                let cs = samples(cpg, midi: s.midi, from: s.time, to: to, partial: true)
                withClicks = Detection(detector.detect(samples: cs, onset: s.time, end: to, noiseFloorDB: pf))
                let csm = samples(cpg, midi: s.midi, from: s.time, to: to, partial: true, masked: masks)
                withClicksMasked = Detection(detector.detect(samples: csm, onset: s.time, end: to, noiseFloorDB: pf))
            }
            var afterRelease: Float?
            if let r = partial.releaseTime {
                let before = ps.filter { $0.time <= r && $0.time >= r - 0.1 }.compactMap(\.db).max()
                let later = samples(pg, midi: s.midi, from: r + 0.5, to: min(to, r + 0.7), partial: true).compactMap(\.db).max()
                if let before, let later { afterRelease = later - before }
            }
            var row = Row(midi: s.midi, name: PitchLabel.name(s.midi), onset: s.time, next: next, peakDB: peak, decay400: decay400,
                          maxDrop50: maxDrop, maxDropTime: maxDropAt, truthTime: truth, truthBelowPeak: truthBelow,
                          truthAboveFloor: truthAbove, trackerOff: off, partialFloor: pf, partialPeak: pPeak,
                          partial: Detection(partial), broadband: Detection(broadband),
                          partialWithClicks: withClicks, partialWithClicksMasked: withClicksMasked)
            row.partialAfterRelease = afterRelease
            rows.append(row)
            if let trace {
                var lines = ["# \(row.name) @ \(Fmt.num(s.time, 3)) … \(Fmt.num(next, 3)) · reference \(Fmt.opt(truth, 3)) (max. drop \(Fmt.num(maxDrop, 1)) dB)"
                             + " · tracker off \(Fmt.opt(off, 3)) · partial \(row.partial.verdict) \(Fmt.opt(row.partial.time, 3))"
                             + " · noise partial \(Fmt.num(pf, 1)) / broad \(Fmt.num(frameFloor, 1))",
                             "t | fine | broad | partial | activ."]
                let k = s.midi - Posteriorgram.lowestMIDI
                let f0 = max(0, Int((s.time - 0.05 - pg.startTime) * Posteriorgram.framesPerSecond))
                let f1 = min(pg.frameCount - 1, Int((min(next, s.time + 2.5) - pg.startTime) * Posteriorgram.framesPerSecond))
                if f1 >= f0 {
                    for f in stride(from: f0, through: f1, by: 2) {
                        let t = pg.time(ofFrame: f)
                        let fine = env.times.firstIndex { $0 >= t }.map { env.db[$0] } ?? -120
                        let pv = f < pg.partialDB.count ? pg.partialDB[f][k] : -120
                        lines.append("\(Fmt.num(t, 3)) | \(Fmt.num(fine, 1)) | \(Fmt.num(pg.levelDB[f], 1)) | \(Fmt.num(pv, 1)) | \(Fmt.num(pg.note[f][k], 2))")
                    }
                }
                trace(lines.joined(separator: "\n"))
            }
        }
        return Report(rows: rows, broadbandFloorDB: floorBB, clickLevelDB: clickLevelDB, clickBPM: clickBPM)
    }

    /// Mixes metronome clicks (app sound, with room reverb) into the recording in the `bpm` grid. `levelDB`:
    /// peak level of the clicks relative to the loudest part of the recording.
    public static func withClicks(_ audio: MonoAudio, bpm: Double, levelDB: Float) -> (audio: MonoAudio, times: [Double]) {
        let sr = audio.sampleRate
        let beat = 60 / max(1, bpm)
        var track = [Float](repeating: 0, count: audio.samples.count)
        var times: [Double] = []
        let normal = Metronome.clickSamples(accent: false, sampleRate: sr)
        let accent = Metronome.clickSamples(accent: true, sampleRate: sr)
        var t = 0.25, i = 0
        while t < audio.duration - 0.1 {
            let c = i % 4 == 0 ? accent : normal
            let s0 = Int(t * sr)
            for (j, v) in c.enumerated() where s0 + j < track.count { track[s0 + j] += v }
            times.append(t)
            t += beat
            i += 1
        }
        // Room: Hall like `DegradationProfile.livingRoom` (0.5 s, 25%), without speaker filters and noise.
        let room = DegradationProfile(name: "Room", reverbSeconds: 0.5, reverbMix: 0.25)
        track = SignalDegrader.apply(room, to: track, sampleRate: sr)
        let peakAudio = DSP.peak(audio.samples)
        let peakClick = max(DSP.peak(track), 1e-9)
        let g = peakAudio / peakClick * Float(pow(10, Double(levelDB) / 20))
        var mixed = audio.samples
        for k in mixed.indices { mixed[k] += g * track[k] }
        return (MonoAudio(samples: mixed, sampleRate: sr), times)
    }
}
