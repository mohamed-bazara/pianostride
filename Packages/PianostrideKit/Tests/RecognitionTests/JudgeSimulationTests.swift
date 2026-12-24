import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// End-to-end simulation: rendered "player" → alienation → streaming detection → comparison with the
/// template. Measures what matters in the classroom: Are correct steps recognized as correct and errors as
/// errors?
@Suite("Comparison with the template", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TW_AUDIO_TESTS"] != nil))
struct JudgeSimulationTests {
    struct Attempt {
        var midis: [Int]
        var time: Double
        var spread: Double = 0
        var duration: Double = 0.5
        /// Expected verdict: true = correct, false = wrong/incomplete.
        var shouldBeCorrect: Bool
    }

    /// Expected steps: melody, chords, bass + chord, low notes.
    static let steps: [Set<Int>] = [[64], [64], [65], [67], [60, 64, 67], [65, 69, 72], [67, 71, 74], [48, 60, 64, 67],
                                    [43, 59, 62, 67], [45, 57, 60, 64], [41, 53, 57, 60], [36], [40], [43], [72], [76], [79]]

    static func performance(withErrors: Bool) -> (attempts: [Attempt], stepForAttempt: [Int]) {
        var rng = SplitMix64(seed: withErrors ? 11 : 5)
        var t = 0.4
        var attempts: [Attempt] = [], stepIdx: [Int] = []
        for (i, s) in steps.enumerated() {
            let sorted = s.sorted()
            if withErrors && i % 3 == 1 {
                // Kind of mistake in turn: neighboring key, octave off, missing chord tone.
                var wrong = sorted
                switch (i / 3) % 3 {
                case 0: wrong[wrong.count - 1] += 1
                case 1: wrong[0] += 12
                default: if wrong.count > 1 { wrong.removeLast() } else { wrong[0] += 2 }
                }
                attempts.append(Attempt(midis: wrong, time: t, spread: 0.02, shouldBeCorrect: false))
                stepIdx.append(i)
                t += 1.0 + Double(rng.next() % 300) / 1000
            }
            let spread = sorted.count > 1 ? Double(rng.next() % 40) / 1000 : 0
            attempts.append(Attempt(midis: sorted, time: t, spread: spread, shouldBeCorrect: true))
            stepIdx.append(i)
            t += 0.7 + Double(rng.next() % 500) / 1000
        }
        return (attempts, stepIdx)
    }

    static func render(_ attempts: [Attempt], profile: DegradationProfile) throws -> [Float] {
        var notes: [RenderNote] = []
        for a in attempts {
            for (k, m) in a.midis.enumerated() {
                notes.append(RenderNote(midi: m, start: a.time + a.spread * Double(k) / Double(max(1, a.midis.count - 1)),
                                        duration: a.duration, velocity: 88))
            }
        }
        let a48 = SignalDegrader.apply(profile, to: DSP.normalized(try OfflineRenderer.render(notes: notes)), sampleRate: 48_000)
        var a22 = DSP.resample(DSP.normalized(a48), from: 48_000, to: 22_050)
        var rng = SplitMix64(seed: 9)
        for i in a22.indices { a22[i] += Float(rng.nextGaussian()) * 0.0003 }
        return a22
    }

    /// The recording is played through in blocks using streaming + tracker + judge. To ensure that a single
    /// false alarm does not delay all subsequent steps (the recording is pre-rendered), the driver sets the
    /// step before each attempt exactly as a real player would repeat it. Result: Judgments per attempt.
    static func runWaitMode(_ audio: [Float], attempts: [Attempt], stepForAttempt: [Int],
                            tracker parameters: OnlineNoteTracker.Parameters = .init(), log: Bool = false) throws -> [[StepVerdict]] {
        let st = StreamingTranscriber(model: BasicPitchPrototypeTests.model)
        let tracker = OnlineNoteTracker(parameters: parameters, noiseFloorDB: -66)
        let judge = StepJudge(parameters: .forLevel(0))
        judge.setStep(ExpectedStep(id: stepForAttempt[0], midis: steps[stepForAttempt[0]]), at: 0)
        var perAttempt = [[StepVerdict]](repeating: [], count: attempts.count)
        var attemptIdx = 0
        var i = 0
        let block = 512
        let padded = audio + [Float](repeating: 0, count: 22_050)
        while i < padded.count {
            guard let pg = try st.process(Array(padded[i..<min(i + block, padded.count)])) else { i += block; continue }
            i += block
            let now = pg.time(ofFrame: pg.frameCount - 1)
            while attemptIdx + 1 < attempts.count && now >= attempts[attemptIdx + 1].time - 0.25 {
                attemptIdx += 1
                let sid = stepForAttempt[attemptIdx]
                if judge.step?.id != sid {
                    // The display changes before the player strikes (not only upon arrival of the message).
                    judge.setStep(ExpectedStep(id: sid, midis: steps[sid]), at: min(now, attempts[attemptIdx].time - 0.15),
                                  sounding: tracker.soundingNotes)
                }
            }
            let events = tracker.process(pg)
            if log {
                for e in events where e.kind == .on {
                    print(String(format: "LOG @%.3f step %d: %d t=%.3f conf %.2f sus %.2f%@%@", now, judge.step?.id ?? -1, e.midi, e.time,
                                 e.confidence, e.sustain, e.ghostOf.map { " →\($0)" } ?? "", e.uncertain ? " ?" : ""))
                }
            }
            var vs = judge.handle(events, sounding: tracker.soundingNotes)
            vs += judge.tick(time: now, sounding: tracker.soundingNotes)
            if log { for v in vs { print(String(format: "LOG @%.3f URTEIL %@", now, describe(v))) } }
            for v in vs {
                perAttempt[attemptIdx].append(v)
                if case .correct(let id, _, let time) = v {
                    let next = id + 1
                    judge.setStep(next < steps.count ? ExpectedStep(id: next, midis: steps[next]) : nil, at: time,
                                  sounding: tracker.soundingNotes)
                }
            }
        }
        return perAttempt
    }

    static func describe(_ v: StepVerdict) -> String {
        switch v {
        case .correct(let id, let spread, _): return "✓\(id)(\(Int(spread * 1000))ms)"
        case .wrong(let id, let w, _, let o, _): return "✗\(id) wrong \(w.sorted())\(o.isEmpty ? "" : " octave")"
        case .incomplete(let id, let m, _, _): return "…\(id) missing \(m.sorted())"
        }
    }

    static func isCorrect(_ v: StepVerdict) -> Bool { if case .correct = v { return true }; return false }

    @Test func waitModeCorrectPlaying() throws {
        let (attempts, map) = Self.performance(withErrors: false)
        var lines: [String] = []
        for profile in DegradationProfile.standardSet {
            let per = try Self.runWaitMode(try Self.render(attempts, profile: profile), attempts: attempts, stepForAttempt: map)
            let correct = per.filter { $0.contains(where: Self.isCorrect) }.count
            let falseAlarms = per.flatMap { $0 }.filter { !Self.isCorrect($0) }.count
            lines.append("| played correctly | \(profile.name) | \(correct)/\(Self.steps.count) | \(falseAlarms) | \(per.flatMap { $0 }.filter { !Self.isCorrect($0) }.map(Self.describe).joined(separator: " ")) |")
            if profile != .harsh { #expect(correct == Self.steps.count) }
        }
        print("RECOGNITION WAIT MODE\n| Case | Profile | Steps recognized | False alarms | Course |\n|---|---|---|---|---|\n" + lines.joined(separator: "\n"))
    }

    @Test func waitModeDetectsMistakes() throws {
        let (attempts, map) = Self.performance(withErrors: true)
        let mistakes = attempts.filter { !$0.shouldBeCorrect }.count
        var lines: [String] = []
        for profile in DegradationProfile.standardSet {
            let per = try Self.runWaitMode(try Self.render(attempts, profile: profile), attempts: attempts, stepForAttempt: map)
            var caught = 0, wronglyAccepted = 0, correctOK = 0, falseAlarms = 0, neighborCaught = 0, neighborTotal = 0
            for (a, vs) in zip(attempts, per) {
                // Neighbor key error: the wrong note is 1–2 half steps next to the expected one.
                if !a.shouldBeCorrect, let sid = map[attempts.firstIndex { $0.time == a.time }!] as Int?,
                   a.midis.contains(where: { m in !Self.steps[sid].contains(m) && Self.steps[sid].contains { abs($0 - m) <= 2 } }) {
                    neighborTotal += 1
                    if vs.contains(where: { !Self.isCorrect($0) }) && !vs.contains(where: Self.isCorrect) { neighborCaught += 1 }
                }
                if a.shouldBeCorrect {
                    if vs.contains(where: Self.isCorrect) { correctOK += 1 }
                    falseAlarms += vs.filter { !Self.isCorrect($0) }.count
                } else {
                    if vs.contains(where: Self.isCorrect) { wronglyAccepted += 1 }
                    if vs.contains(where: { !Self.isCorrect($0) }) { caught += 1 }
                }
            }
            let alarms = zip(attempts, per).filter { $0.0.shouldBeCorrect }.flatMap { $0.1.filter { !Self.isCorrect($0) } }.map(Self.describe)
            lines.append("| false alarms in correct attempts | \(profile.name) | | | \(alarms.joined(separator: " ")) |")
            lines.append("| \(mistakes) mistakes | \(profile.name) | \(correctOK)/\(Self.steps.count) | \(caught)/\(mistakes) recognized (neighboring keys \(neighborCaught)/\(neighborTotal)), \(wronglyAccepted) slipped through, \(falseAlarms) false alarms | \(zip(attempts, per).filter { !$0.0.shouldBeCorrect }.map { "\($0.0.midis)→" + $0.1.map(Self.describe).joined(separator: ",") }.joined(separator: " ")) |")
            if profile == .livingRoom {
                #expect(correctOK == Self.steps.count)
                // Neighboring-key mistakes (the most common beginner mistake) must be recognized. Known
                // limits: an octave shift within a chord, a missing chord tone that lies on an overtone (G4
                // above C3) and — deliberately tolerated — octave mistakes in the bass.
                #expect(neighborCaught == neighborTotal)
                #expect(caught + wronglyAccepted >= mistakes)
            }
        }
        print("RECOGNITION WAIT MODE ERRORS\n| Case | Profile | Steps correct | Reported errors | Course |\n|---|---|---|---|---|\n" + lines.joined(separator: "\n"))
    }

    @Test func tempoModeClassification() throws {
        // Melody with accompaniment at a steady tempo; players with timing variation, 2 offbeat and 2 wrong
        // notes.
        var rng = SplitMix64(seed: 21)
        var expected: [ExpectedNote] = []
        var played: [RenderNote] = []
        let melody = [64, 64, 65, 67, 67, 65, 64, 62, 60, 60, 62, 64, 64, 62, 62, 64, 64, 65, 67, 67, 65, 64, 62, 60]
        let beat = 0.5
        var missedIDs: Set<Int> = [], wrongCount = 0
        for (i, m) in melody.enumerated() {
            let t = 0.5 + Double(i) * beat
            expected.append(ExpectedNote(id: i, midi: m, time: t, duration: beat * 0.9))
            let jitter = (Double(rng.next() % 120) - 60) / 1000
            if i == 6 || i == 17 { missedIDs.insert(i); continue }
            if i == 9 || i == 20 {
                played.append(RenderNote(midi: m + 2, start: t + jitter, duration: beat * 0.9))
                wrongCount += 1
                continue
            }
            played.append(RenderNote(midi: m, start: t + jitter, duration: beat * 0.9))
        }
        for k in 0..<6 {
            let t = 0.5 + Double(k) * 4 * beat
            let bass = [48, 43, 48, 45, 41, 43][k]
            expected.append(ExpectedNote(id: 100 + k, midi: bass, time: t, duration: 4 * beat * 0.9))
            played.append(RenderNote(midi: bass, start: t, duration: 4 * beat * 0.9, velocity: 70))
        }
        let a48 = SignalDegrader.apply(.livingRoom, to: DSP.normalized(try OfflineRenderer.render(notes: played)), sampleRate: 48_000)
        var audio = DSP.resample(DSP.normalized(a48), from: 48_000, to: 22_050)
        for i in audio.indices { audio[i] += Float(rng.nextGaussian()) * 0.0003 }
        audio += [Float](repeating: 0, count: 22_050)

        let st = StreamingTranscriber(model: BasicPitchPrototypeTests.model)
        let tracker = OnlineNoteTracker(noiseFloorDB: -66)
        let judge = TempoJudge(expected: expected, parameters: .forLevel(0), windows: .forLevel(0))
        var i = 0
        while i < audio.count {
            if let pg = try st.process(Array(audio[i..<min(i + 512, audio.count)])) {
                let ev = tracker.process(pg)
                _ = judge.handle(ev, sounding: tracker.soundingNotes)
                _ = judge.tick(time: pg.time(ofFrame: pg.frameCount - 1), sounding: tracker.soundingNotes)
            }
            i += 512
        }
        let s = judge.summary
        print(String(format: "RECOGNITION TEMPO MODE expected %d, hits %d (in time %d), missed %d (should be %d), wrong %d (should be %d), avg. deviation %.0f ms",
                     s.expected, s.hits, s.onTime, s.missed, missedIDs.count + wrongCount, s.wrong, wrongCount, s.meanDeviation * 1000))
        #expect(s.hits >= expected.count - missedIDs.count - wrongCount - 1)
        #expect(s.missed >= missedIDs.count + wrongCount - 1)
        #expect(s.wrong >= wrongCount - 1 && s.wrong <= wrongCount + 1)
    }
}
