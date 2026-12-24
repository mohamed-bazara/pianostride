import Foundation

/// Was a depressed key released – and when? The basis is the energy flow to the partials exactly at this key
/// (`Posteriorgram.partialDB`, live `KeyLevelFrames`).
///
/// Why not disable note output on the tracker? A keyboard without a sustain pedal also stops sounding when
/// the key is held down (earlier versions: “almost nothing left to hear by the end”). The tracker reports note
/// output disabled as soon as the note activation drops below 0.3 – this happens both when the sound fades
/// out and when the key is released (measurement `tools/diag-eval --releases`: in `tiefe-lage`, test version
/// 4, in 20 of 21 sections without releasing the key).
///
/// What characterizes the release on the PSR-F52 (measurement on `repetitionen`, earlier versions, and
/// recordings from earlier versions), each at the partial energy:
/// - **Release:** The tone drops with ≈ 70–100 dB/s into noise – about 10 dB after 0.15 s, 30 dB and more
///   after 0.4 s.
/// - **strike:** Immediately after the strike, the level drops quickly as well (hammer component, “prompt
///   sound”), but only by 6–15 dB; after that, it fades out slowly (≈ 10–25 dB/s).
/// - **Damping of held tones:** ≈ 10–25 dB/s, becoming flatter. Therefore, a release requires a *fast and
///   deep* decay: at least `fastDropDB` in the `fastWindow`, and at least `deepDropDB` in the `deepWindow`.
///
/// If the sound is already so low that such waste would no longer be measurable, it is not possible to
/// distinguish a release from a late release. In that case, the key is considered held (`.faded`) – in doubt,
/// for the player.
public struct KeyReleaseDetector: Sendable {
    public struct Parameters: Sendable, Hashable {
        /// Level before release: highest value in this period before the tested time (s).
        public var referenceWindow: Double = 0.08
        /// Faster waste: Window (s after the tested time), whose maximum value must be at least `fastDropDB`
        /// below the reference.
        public var fastWindow: ClosedRange<Double> = 0.10...0.20
        public var fastDropDB: Float = 8
        /// Deep drop: A window whose maximum value must be at least `deepDropDB` below the reference. Maximum
        /// value instead of a mean: The level must remain at the bottom across the entire window (a return –
        /// click, sound – is not letting go). 25 dB after 0.35–0.5 s: Letting go falls with 70–100 dB/s into
        /// the noise (C4/G4/C3 in `repetitionen`: 30–40 dB); the attack decay ends after 6–17 dB in a slow
        /// decay (B5 in `tonleiter-langsam`, earlier versions: −17 dB after 0.3 s, then remaining 20 dB above
        /// the noise – with 18 dB this was considered letting go).
        public var deepWindow: ClosedRange<Double> = 0.35...0.5
        public var deepDropDB: Float = 25
        /// Before the waste, the tone must still be at least that much (dB) above the key noise for a waste
        /// of `deepDropDB` to be measurable at all (with a reserve). Deep keys (C2/C♯2: noise only 17–20 dB
        /// below the tone) are practically not checked by the detector – they are considered held.
        public var minimumAudibleDB: Float = 28
        /// Earliest testing time after the strike (s).
        public var attackSkip: Double = 0.03
        /// Reported time: the first value that is so far (dB) below the reference.
        public var onsetOfFallDB: Float = 3
        /// No bump before the drop: the reference may be at most this much (dB) above the *quietest* value in
        /// the `bumpWindow` before it (nil = off). A noise during a held note (a cough, a knock on the table)
        /// raises the energy briefly, and it then falls “fast and deep” back to the quiet note – that is not
        /// a release. A note, in contrast, decays evenly: its quietest value before is never below the
        /// reference. Only applies once the window lies completely after the strike (the strike itself is the
        /// allowed rise).
        public var bumpRiseDB: Float? = 6
        public var bumpWindow: ClosedRange<Double> = 0.1...0.3
        public init() {}
    }

    /// One measured value: time (s, any shared clock) and energy (dB); nil = not usable (e.g. a metronome
    /// click of the app in the microphone).
    public struct Sample: Sendable, Hashable {
        public var time: Double
        public var db: Float?
        public init(time: Double, db: Float?) {
            self.time = time
            self.db = db
        }
    }

    public enum Result: Sendable, Hashable {
        /// Clear release while the sound was still clearly audible. `dropDB` = Drop waste into the bottom of
        /// the window.
        case released(at: Double, dropDB: Float)
        /// Until `until` no release, the sound was good to hear until then.
        case sustained(until: Double)
        /// From `at` on, the note is so quiet that a release could no longer be detected – counts as held.
        case faded(at: Double)
        /// No usable measurement values.
        case unknown

        /// Time of release, if detected.
        public var releaseTime: Double? {
            if case .released(let t, _) = self { return t }
            return nil
        }
    }

    public var parameters: Parameters

    public init(parameters: Parameters = Parameters()) {
        self.parameters = parameters
    }

    /// Look for the first clear release between `onset` + `attackSkip` and `end`.
    /// - Parameters:
    ///   - samples: The course of the partial energy of the key, time-sorted. To confirm, the detector
    ///     requires values up to `end` + `deepWindow.upperBound`; values that no longer exist after that
    ///     (e.g., because the key was struck again) are not checked.
    ///   - onset: strike (same time as `samples`).
    ///   - End: This is where the search ends (e.g., ¾ of the note value or the next strike).
    ///   - noiseFloorDB: Energy of this key without sound (noise), dB.
    public func detect(samples: [Sample], onset: Double, end: Double, noiseFloorDB: Float) -> Result {
        let p = parameters
        let usable = samples.filter { $0.db != nil && $0.time >= onset - 1e-9 }
        guard !usable.isEmpty, end > onset else { return .unknown }
        let times = usable.map(\.time)
        let values = usable.map { $0.db! }
        guard let lastTime = times.last else { return .unknown }
        let audible = noiseFloorDB + p.minimumAudibleDB
        let start = onset + p.attackSkip
        var lastChecked: Double?

        // Index of the first value with time ≥ a.
        func lowerIndex(_ a: Double) -> Int {
            var lo = 0, hi = times.count
            while lo < hi { let mid = (lo + hi) / 2; if times[mid] < a - 1e-9 { lo = mid + 1 } else { hi = mid } }
            return lo
        }
        // Highest value in the period [a, b] (nil = no measured values).
        func maxValue(_ a: Double, _ b: Double) -> Float? {
            var best: Float?
            var i = lowerIndex(a)
            while i < times.count, times[i] <= b + 1e-9 {
                best = max(best ?? values[i], values[i])
                i += 1
            }
            return best
        }
        // Lowest value in the period [a, b] (nil = no measurement values).
        func minValue(_ a: Double, _ b: Double) -> Float? {
            var best: Float?
            var i = lowerIndex(a)
            while i < times.count, times[i] <= b + 1e-9 {
                best = min(best ?? values[i], values[i])
                i += 1
            }
            return best
        }

        for (i, t) in times.enumerated() where t >= start - 1e-9 {
            guard t <= end + 1e-9 else { break }
            // If the deep window is not yet available (or no longer available), nothing can be confirmed.
            guard lastTime >= t + p.deepWindow.lowerBound else { break }
            guard let ref = maxValue(max(onset, t - p.referenceWindow), t) else { continue }
            if ref < audible {
                // Too quiet: from here on a release can no longer be told apart from the decay.
                return .faded(at: t)
            }
            lastChecked = t
            if let rise = p.bumpRiseDB, t - p.bumpWindow.upperBound >= onset + p.attackSkip,
               let before = minValue(t - p.bumpWindow.upperBound, t - p.bumpWindow.lowerBound), ref > before + rise {
                continue
            }
            guard let fast = maxValue(t + p.fastWindow.lowerBound, t + p.fastWindow.upperBound),
                  ref - fast >= p.fastDropDB,
                  let deep = maxValue(t + p.deepWindow.lowerBound, t + p.deepWindow.upperBound),
                  ref - deep >= p.deepDropDB else { continue }
            // Timepoint: Beginning of the decline (first value from t that is significantly below the
            // reference).
            var at = t
            for k in i..<times.count where times[k] <= t + p.fastWindow.upperBound + 1e-9 {
                if values[k] <= ref - p.onsetOfFallDB { at = times[k]; break }
            }
            return .released(at: at, dropDB: ref - deep)
        }
        if let lastChecked { return .sustained(until: lastChecked) }
        return .unknown
    }
}
