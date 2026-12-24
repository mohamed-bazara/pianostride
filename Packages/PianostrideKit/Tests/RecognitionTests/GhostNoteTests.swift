import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// A tone must not appear as multiple keys (earlier versions on the real PSR-F52: C♯2 plus two high notes, C3
/// as E5, when playing "every second key is gray" and red false alarms).
///
/// All 61 keys individually, once per profile with the old logic (no partial recognition, only
/// octave/duodecimal/double octave as the overtone) and once with the new one. What the user sees is
/// measured:
/// - Detected: The pressed key counts (ExpectationFilter with exactly this expectation).
/// - Next to: additional keys that the filter reports as played (false alarm in lessons).
/// - Gray: additional keys in the Hearing display (sounds from the tracker).
@Suite("One note stays one note", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TW_AUDIO_TESTS"] != nil))
struct GhostNoteTests {
    static let sr = BasicPitchModel.sampleRate
    static let spacing = 1.0

    struct Result {
        var recognized = 0
        var falseWrong = 0
        var extraHeard = 0
        var details: [String] = []
        /// Activation (sustain) of the played key or all other events that are not marked as partial.
        var playedSustain: [Float] = []
        var otherSustain: [Float] = []
    }

    static func render(_ profile: DegradationProfile) throws -> [Float] {
        let notes = KeyboardKeys.all.enumerated().map { i, m in
            RenderNote(midi: m, start: 0.4 + Double(i) * spacing, duration: 0.6, velocity: 90)
        }
        let a48 = SignalDegrader.apply(profile, to: DSP.normalized(try OfflineRenderer.render(notes: notes)), sampleRate: 48_000)
        var a = DSP.resample(DSP.normalized(a48), from: 48_000, to: sr)
        var rng = SplitMix64(seed: 4)
        for i in a.indices { a[i] += Float(rng.nextGaussian()) * 0.0003 }
        return a
    }

    static func run(_ audio: [Float], newLogic: Bool) throws -> Result {
        var tp = OnlineNoteTracker.Parameters()
        var jp = LiveListenerConfiguration.preset(.microphone).judge
        jp.unexpectedThreshold = JudgeParameters.forLevel(0).unexpectedThreshold
        if !newLogic {
            tp.ghostRatio = nil
            jp.harmonicIntervals = [12, 19, 24]
            jp.bassHarmonicToleranceBelow = nil
        }
        let st = StreamingTranscriber(model: BasicPitchPrototypeTests.model)
        let tracker = OnlineNoteTracker(parameters: tp, noiseFloorDB: -66)
        var events: [NoteEvent] = []
        var heardAt: [Int: Set<Int>] = [:]
        var i = 0
        let padded = audio + [Float](repeating: 0, count: 22_050)
        while i < padded.count {
            if let pg = try st.process(Array(padded[i..<min(i + 512, padded.count)])) {
                events += tracker.process(pg)
                let now = pg.time(ofFrame: pg.frameCount - 1)
                // Capture the status display shortly after each strike (after confirmation).
                let k = Int(((now - 0.4 - 0.3) / spacing).rounded(.down))
                if k >= 0, k < KeyboardKeys.all.count, heardAt[k] == nil, now - (0.4 + Double(k) * spacing) >= 0.3 {
                    heardAt[k] = tracker.soundingNotes
                }
            }
            i += 512
        }
        var r = Result()
        for (k, played) in KeyboardKeys.all.enumerated() {
            let t0 = 0.4 + Double(k) * spacing
            let window = events.filter { $0.time >= t0 - 0.05 && $0.time < t0 + spacing - 0.1 }
            for e in window where e.kind == .on && e.ghostOf == nil {
                if e.midi == played || (played < 48 && e.midi == played + 12) { r.playedSustain.append(e.sustain) } else { r.otherSustain.append(e.sustain) }
            }
            var filter = ExpectationFilter(parameters: jp)
            let accepted = filter.accept(window, expected: [played], sounding: [])
            if accepted.contains(played) { r.recognized += 1 }
            let wrong = Set(accepted.filter { $0 != played })
            r.falseWrong += wrong.count
            let heard = (heardAt[k] ?? []).subtracting([played, played + 12])
            r.extraHeard += heard.count
            if !accepted.contains(played) || !wrong.isEmpty || !heard.isEmpty {
                let ons = window.filter { $0.kind == .on }.map { e in
                    "\(PitchLabel.name(e.midi))\(e.ghostOf.map { "→\(PitchLabel.name($0))" } ?? "")(\(String(format: "%.2f/%.2f", e.confidence, e.sustain)))"
                }
                r.details.append("\(PitchLabel.name(played)): recognized \(accepted.contains(played) ? "yes" : "NO"), others \(wrong.sorted().map(PitchLabel.name)), gray \(heard.sorted().map(PitchLabel.name)) · events \(ons.joined(separator: " "))")
            }
        }
        return r
    }

    @Test func singleKeysStaySingle() throws {
        var lines: [String] = []
        var detail: [String] = []
        for profile in [DegradationProfile.clean, .livingRoom, .keyboardSpeaker] {
            let audio = try Self.render(profile)
            let old = try Self.run(audio, newLogic: false)
            let new = try Self.run(audio, newLogic: true)
            lines.append("| \(profile.name) | \(old.recognized)/61 → \(new.recognized)/61 | \(old.falseWrong) → \(new.falseWrong) | \(old.extraHeard) → \(new.extraHeard) |")
            detail += new.details.prefix(25).map { "  [\(profile.name)] " + $0 }
            func q(_ v: [Float], _ p: Double) -> String { let s = v.sorted(); return s.isEmpty ? "–" : String(format: "%.2f", s[min(s.count - 1, Int(Double(s.count) * p))]) }
            lines.append("| \(profile.name) activation | played min \(q(new.playedSustain, 0)) / 5 % \(q(new.playedSustain, 0.05)) | others 95 % \(q(new.otherSustain, 0.95)) / max \(q(new.otherSustain, 1)) | n=\(new.playedSustain.count)/\(new.otherSustain.count) |")
            #expect(new.recognized >= old.recognized - 1, "\(profile.name): fewer recognized")
            #expect(new.falseWrong <= old.falseWrong, "\(profile.name): more false alarms")
            #expect(new.extraHeard <= old.extraHeard, "\(profile.name): more gray keys")
            if profile != .keyboardSpeaker { #expect(new.recognized >= 59) }
        }
        print("RECOGNITION SINGLE KEYS (old → new)\n| Profile | recognized | missed | gray |\n|---|---|---|---|\n" + lines.joined(separator: "\n"))
        print("RECOGNITION SINGLE KEYS DETAILS (new)\n" + detail.joined(separator: "\n"))
    }
}

/// The 61 keys of the PSR-F52.
enum KeyboardKeys {
    static let all = Array(36...96)
}

/// English note names for test editions (such as the app: C, C♯, ..., B).
enum PitchLabel {
    static func name(_ midi: Int) -> String {
        let n = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return n[((midi % 12) + 12) % 12] + "\(midi / 12 - 1)"
    }
}
