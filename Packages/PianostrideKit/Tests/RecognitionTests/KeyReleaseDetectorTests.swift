import Foundation
import Testing
@testable import Recognition

/// Recognize releasing a key on the partial energy - without considering fading or clicks as releasing
/// (Rhythm: Hold Half and Whole Notes, Earlier versions).
@Suite("Detecting key release")
struct KeyReleaseDetectorTests {
    static let frame = 1 / 86.13
    static let noise: Float = -95

    /// Envelope curve with a strike at 0 s: `level(t)` in dB, for up to `length` seconds.
    static func samples(length: Double = 3, _ level: (Double) -> Float?) -> [KeyReleaseDetector.Sample] {
        stride(from: 0.0, through: length, by: frame).map { t in
            KeyReleaseDetector.Sample(time: t, db: level(t).map { max(noise, $0) })
        }
    }

    /// Sound at -45 dB, fades out slowly (attack decay 8 dB in 0.1 s, then 6 dB/s).
    static func held(_ t: Double) -> Float {
        t < 0.1 ? Float(-45 - 80 * t) : Float(-53 - 6 * (t - 0.1))
    }

    @Test func releaseWhileAudibleIsDetected() {
        // Released at 0.8 s: ≈ 90 dB/s into noise.
        let s = Self.samples { t in t < 0.8 ? Self.held(t) : Self.held(0.8) - Float(90 * (t - 0.8)) }
        let r = KeyReleaseDetector().detect(samples: s, onset: 0, end: 3, noiseFloorDB: Self.noise)
        guard case .released(let at, let drop) = r else {
            Issue.record("no release detected: \(r)")
            return
        }
        #expect(abs(at - 0.8) < 0.08)
        #expect(drop >= 25)
    }

    @Test func naturalDecayIsNotARelease() {
        let s = Self.samples { Self.held($0) }
        let r = KeyReleaseDetector().detect(samples: s, onset: 0, end: 2.4, noiseFloorDB: Self.noise)
        #expect(r.releaseTime == nil)
    }

    /// Almost faded away: A noise level of 25 dB would no longer be measurable – counts as maintained.
    @Test func quietToneCountsAsHeld() {
        let s = Self.samples { t in t < 0.3 ? -75 : Float(-75 - 90 * (t - 0.3)) }
        let r = KeyReleaseDetector().detect(samples: s, onset: 0, end: 2, noiseFloorDB: Self.noise)
        #expect(r.releaseTime == nil)
        if case .faded = r {} else { Issue.record("expected .faded, was \(r)") }
    }

    /// A metronome click (masked frames) above the decaying note is not a release.
    @Test func maskedClickIsIgnored() {
        let s = Self.samples { t in
            for c in [0.5, 1.0, 1.5, 2.0] where abs(t - c) < 0.08 { return nil }
            return Self.held(t)
        }
        let r = KeyReleaseDetector().detect(samples: s, onset: 0, end: 2.4, noiseFloorDB: Self.noise)
        #expect(r.releaseTime == nil)
    }

    /// A noise (cough, knock) above the quiet note falls back fast and deep afterwards – that is not a
    /// release.
    @Test func noiseBumpIsNotARelease() {
        let s = Self.samples { t in
            let tone = Self.held(t)
            return abs(t - 1.5) < 0.05 ? max(tone, -30) : tone
        }
        let r = KeyReleaseDetector().detect(samples: s, onset: 0, end: 2.4, noiseFloorDB: Self.noise)
        #expect(r.releaseTime == nil)
        // Without the bump check, exactly this counted as a release.
        var p = KeyReleaseDetector.Parameters()
        p.bumpRiseDB = nil
        #expect(KeyReleaseDetector(parameters: p).detect(samples: s, onset: 0, end: 2.4, noiseFloorDB: Self.noise).releaseTime != nil)
    }

    /// Nothing can be confirmed without measurement values until the end of the deep window.
    @Test func missingTailIsNotARelease() {
        let s = Self.samples(length: 0.9) { t in t < 0.8 ? Self.held(t) : Self.held(0.8) - Float(90 * (t - 0.8)) }
        let r = KeyReleaseDetector().detect(samples: s, onset: 0, end: 3, noiseFloorDB: Self.noise)
        #expect(r.releaseTime == nil)
    }
}
