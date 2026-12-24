import Foundation
import Testing
@testable import DiagCore
import Recognition

/// Logic of diag-eval without model: export format, replay of the steps, comparison, partial profile.
@Suite("diag-eval")
struct DiagCoreTests {
    static let sr = 48_000.0

    func on(_ midi: Int, _ t: Double, conf: Float = 0.9, sustain: Float = 0.8, ghostOf: Int? = nil, uncertain: Bool = false) -> NoteEvent {
        NoteEvent(kind: .on, midi: midi, time: t, confidence: conf, activation: sustain, salience: 25, sustain: sustain,
                  ghostOf: ghostOf, uncertain: uncertain)
    }

    func run(_ deliveries: [Delivery], duration: Double = 10) -> ChainRun {
        ChainRun(sampleRate: Self.sr, duration: duration, deliveries: deliveries, heard: [], posteriorgram: .empty)
    }

    @Test func decodesAppExportIncludingOlderFormat() throws {
        // Like DiagnosticsService.writeReference (sortedKeys, ISO-date); second sequence without new fields.
        let json = """
        {"app":"Pianostride","createdAt":"2026-10-26T09:30:00Z","inputDevice":"MacBook Pro Microphone","inputProfile":"microphone",
         "keyboard":"Yamaha PSR-F52","sequences":[
          {"bpm":90,"events":[{"midi":36,"onset":1.5}],"file":"einzeltoene.caf","firstBeatOffsetSeconds":0,
           "guidedSteps":[{"left":2.4,"notes":[36],"recognized":1.5,"shown":0.3},{"left":6,"notes":[39],"shown":2.4}],
           "id":"einzeltoene","liveNotes":[{"activation":0.5,"confidence":0.7,"ghostOf":48,"midi":60,"salience":22,"sustain":0.2,"time":1.5,"uncertain":false}],
           "mode":"guided","name":"Single Notes C2–C7","sampleRate":48000,"toleranceSeconds":0.15},
          {"bpm":60,"events":[{"midi":60,"onset":4.6}],"file":"tonleiter-langsam.caf","firstBeatOffsetSeconds":4.6,"id":"tonleiter-langsam",
           "liveNotes":[{"activation":0.5,"confidence":0.7,"midi":60,"salience":22,"time":4.6}],
           "name":"Scale Slow","sampleRate":44100,"toleranceSeconds":0.15}]}
        """
        let ref = try ExportJSON.decoder.decode(ReferenceFile.self, from: Data(json.utf8))
        #expect(ref.sequences.count == 2)
        #expect(ref.createdAt != nil)
        let g = ref.sequences[0]
        #expect(g.isGuided)
        #expect(g.guidedSteps?[1].recognized == nil)
        #expect(g.liveNotes[0].ghostOf == 48)
        let m = ref.sequences[1]
        #expect(m.mode == "metronome")
        #expect(!m.isGuided)
        #expect(m.liveNotes[0].sustain == 0 && !m.liveNotes[0].uncertain)

        // Round trip: The tool reads back what the example generator writes.
        let again = try ExportJSON.decoder.decode(ReferenceFile.self, from: ExportJSON.encoder.encode(ref))
        #expect(again.sequences.map(\.id) == ref.sequences.map(\.id))
        #expect(again.sequences[0].guidedSteps == g.guidedSteps)
    }

    @Test func guidedReplayFollowsArrivalAndFilter() {
        let steps = [
            ReferenceFile.GuidedStep(notes: [60], shown: 0.3, recognized: 1.2, left: 2.0),
            ReferenceFile.GuidedStep(notes: [64, 67], shown: 2.0, recognized: nil, left: 5.0),
        ]
        let deliveries = [
            // Step 1: C4 plus marked partial C5 (never “wrong”) and an uncertain tone.
            Delivery(arrival: 1.4, events: [on(60, 1.2), on(72, 1.2, conf: 0.8, sustain: 0.3, ghostOf: 60),
                                             on(75, 1.21, conf: 0.8, sustain: 0.2, uncertain: true)], sounding: []),
            // Hit before the switch, arrived after: counts for step 2 (as in the app).
            Delivery(arrival: 2.1, events: [on(64, 1.95)], sounding: [60]),
            // Wrong key with clear evidence → “wrong”.
            Delivery(arrival: 3.0, events: [on(66, 2.8, conf: 0.9)], sounding: [64]),
            // After the last step: outside.
            Delivery(arrival: 5.5, events: [on(67, 5.3)], sounding: []),
        ]
        let r = GuidedAnalyzer.analyze(steps: steps, run: run(deliveries), judge: ChainSettings.app(profile: .microphone).judge)
        #expect(r.steps[0].offlineRecognized == 1.2)
        #expect(r.steps[0].wrong.isEmpty)
        #expect(r.steps[0].events.first { $0.midi == 72 }?.verdict == .ignored)
        #expect(r.steps[0].events.first { $0.midi == 75 }?.verdict == .ignored)
        #expect(r.steps[1].heard == [64])
        #expect(r.steps[1].missing == [67])
        #expect(r.steps[1].wrong == [66])
        #expect(r.steps[1].offlineRecognized == nil)
        #expect(r.summary.agreeing == 2)
        #expect(r.summary.ghosts == 1 && r.summary.uncertain == 1)
        #expect(r.outside.count == 1)
    }

    /// Sequence "Sounds": no sound expected – every event that the filter values as a key is a false alarm
    /// (even the same key multiple times); partials, uncertain and weak events never.
    @Test func noiseStepCountsEveryAcceptedEventAsFalseAlarm() throws {
        let steps = [ReferenceFile.GuidedStep(notes: [], shown: 0.3, recognized: nil, left: 10.0)]
        let deliveries = [
            Delivery(arrival: 2.2, events: [on(54, 2.0), on(66, 2.0, conf: 0.8, sustain: 0.3, ghostOf: 54),
                                             on(70, 2.02, conf: 0.9, sustain: 0.1, uncertain: true)], sounding: []),
            Delivery(arrival: 3.2, events: [on(80, 3.0, conf: 0.4)], sounding: []),
            Delivery(arrival: 5.2, events: [on(54, 5.0)], sounding: []),
            Delivery(arrival: 7.2, events: [on(61, 7.0)], sounding: []),
            // After "Done": no longer part of the step (as in the app).
            Delivery(arrival: 10.3, events: [on(62, 10.1)], sounding: []),
        ]
        // Live protocol of the app: the two F♯3 counted, C♯4 is missing, one partially not counted.
        let live = [ReferenceFile.LiveNote(time: 2.0, midi: 54, confidence: 0.9, activation: 0.8, salience: 25, sustain: 0.8, counted: 54, unexpected: true),
                    ReferenceFile.LiveNote(time: 2.0, midi: 66, confidence: 0.8, activation: 0.3, salience: 25, sustain: 0.3, ghostOf: 54),
                    ReferenceFile.LiveNote(time: 5.01, midi: 54, confidence: 0.9, activation: 0.8, salience: 25, sustain: 0.8, counted: 54, unexpected: true)]
        let judge = ChainSettings.app(profile: .microphone).judge
        let r = GuidedAnalyzer.analyze(steps: steps, run: run(deliveries), judge: judge, live: live)
        let s = try #require(r.steps.first)
        #expect(s.expectsNothing && s.agrees)
        #expect(s.falseAlarms.map(\.midi) == [54, 54, 61])
        #expect(s.falseAlarms.map(\.app) == [.counted, .counted, .missing])
        #expect(s.events.filter { $0.verdict == .ignored }.map(\.midi).sorted() == [66, 70, 80])
        let m = r.summary
        #expect(m.isNoiseCheck && m.steps == 0 && m.silentSteps == 1)
        #expect(m.silentFalseAlarms == 3 && m.silentFalseAlarmKeys == [54: 2, 61: 1])
        #expect(m.appSilentFalseAlarms == 2)
        #expect(abs(m.silentSeconds - 9.7) < 1e-9 && abs(m.silentFalseAlarmsPerMinute - 3 / 9.7 * 60) < 1e-9)
        #expect(m.falseAlarms == 0 && m.disagreeingSteps.isEmpty)
        #expect(r.outside.map(\.midi) == [62])

        // Report: Table of false alarms with time, key, confidence, sustain, saliency, marking (+ app).
        let text = MarkdownReport.guided(r, verbose: false).joined(separator: "\n")
        #expect(text.contains("### False Alarms Without an Expected Note"))
        #expect(text.contains("| Time | Key | Conf. | sustain | Salience | Marking | App |"))
        #expect(text.contains("| 7.00 | C♯4 | 0.90 | 0.80 | 25.0 dB | – | not in the live log |"))
        #expect(text.contains("**False alarms without an expected note: 3**"))
        #expect(text.contains("app (live log): 2"))
        #expect(text.contains("**1 · no note expected**"))
        let report = SequenceReport(id: "geraeusche", name: "Noises", file: "geraeusche.caf", mode: "guided", sampleRate: Self.sr,
                                    duration: 11.2, guided: r)
        let overview = MarkdownReport.overview([report]).joined(separator: "\n")
        #expect(overview.contains("| geraeusche | without notes (noises) | 11.20 s | 3 false alarms in 9.70 s | 2 false alarms | 3 |"))
    }

    /// A step without sound between normal steps: does not count as "not recognized", false alarms separated.
    @Test func silentStepBetweenPlayedSteps() {
        let steps = [ReferenceFile.GuidedStep(notes: [60], shown: 0.3, recognized: 1.2, left: 2.0),
                     ReferenceFile.GuidedStep(notes: [], shown: 2.0, recognized: nil, left: 6.0)]
        let deliveries = [Delivery(arrival: 1.4, events: [on(60, 1.2)], sounding: []),
                          Delivery(arrival: 4.2, events: [on(57, 4.0)], sounding: [])]
        let r = GuidedAnalyzer.analyze(steps: steps, run: run(deliveries), judge: ChainSettings.app(profile: .microphone).judge, live: [])
        #expect(r.summary.steps == 1 && r.summary.offlineRecognized == 1 && r.summary.agreeing == 1)
        #expect(r.summary.silentFalseAlarms == 1 && r.summary.falseAlarms == 0 && !r.summary.isNoiseCheck)
        // Empty protocol without evaluations: no statement about the app.
        #expect(r.summary.appSilentFalseAlarms == nil)
        #expect(r.steps[1].falseAlarms.first?.app == nil)
    }

    @Test func decodesNoiseSequenceAndResult() throws {
        let json = """
        {"app":"Pianostride","inputDevice":"","inputProfile":"microphone","keyboard":"Yamaha PSR-F52","sequences":[
          {"bpm":60,"events":[],"file":"geraeusche.caf","firstBeatOffsetSeconds":0,"guidedSteps":[{"left":25.3,"notes":[],"shown":0.3}],
           "id":"geraeusche","liveNotes":[{"activation":0.6,"confidence":0.8,"counted":54,"midi":54,"salience":30,"sustain":0.6,"time":3.1,"uncertain":false,"unexpected":true}],
           "mode":"guided","name":"Noises","sampleRate":48000,"toleranceSeconds":0.15}]}
        """
        let ref = try ExportJSON.decoder.decode(ReferenceFile.self, from: Data(json.utf8))
        let s = try #require(ref.sequences.first)
        #expect(s.isGuided && s.isNoiseCheck && s.guidedSteps?.first?.expectsNothing == true)
        #expect(s.liveNotes.first?.counted == 54 && s.liveNotes.first?.unexpected == true)
        let again = try ExportJSON.decoder.decode(ReferenceFile.self, from: ExportJSON.encoder.encode(ref))
        #expect(again.sequences.first?.liveNotes == s.liveNotes)

        let result = """
        {"createdAt":"2026-10-26T13:00:00Z","note":"","results":[{"id":"geraeusche","name":"Noises","reference":0,"detected":7,
          "matched":0,"octaveErrors":0,"precision":0,"recall":0,"f1":0,"meanOnsetErrorMs":0,"maxOnsetErrorMs":0,"toleranceMs":0,
          "latencyMs":38,"detectedNotes":[],"noiseCheck":true,"falseAlarms":7,"liveFalseAlarms":3}]}
        """
        let r = try ExportJSON.decoder.decode(ResultFile.self, from: Data(result.utf8))
        #expect(r.results.first?.noiseCheck == true && r.results.first?.falseAlarms == 7 && r.results.first?.liveFalseAlarms == 3)
    }

    @Test func liveComparisonPairsBySameKeyWithinTolerance() {
        let live = [ReferenceFile.LiveNote(time: 1.000, midi: 60, confidence: 0.9, activation: 0.8, salience: 20, sustain: 0.8),
                    ReferenceFile.LiveNote(time: 1.010, midi: 72, confidence: 0.6, activation: 0.3, salience: 20, sustain: 0.2, ghostOf: 60),
                    ReferenceFile.LiveNote(time: 3.000, midi: 64, confidence: 0.9, activation: 0.8, salience: 20)]
        let offline = [on(60, 1.012), on(72, 1.0, conf: 0.6, sustain: 0.2), on(65, 3.0)]
        let c = LiveComparison.compare(live: live, offline: offline, duration: 5)
        #expect(c.matched == 2)
        #expect(c.markingDiffs.count == 1)
        #expect(c.onlyLive.map(\.midi) == [64])
        #expect(c.onlyOffline.map(\.midi) == [65])
        #expect(abs(c.agreement - 2.0 / 3.0) < 1e-9)
    }

    @Test func intervalLabelsNamePartials() {
        #expect(PitchLabel.interval(12) == "+12 (Octave, partial 2)")
        #expect(PitchLabel.interval(19) == "+19 (Octave + Perfect Fifth, partial 3)")
        #expect(PitchLabel.interval(28) == "+28 (2 Octaves + Major Third, partial 5)")
        #expect(PitchLabel.interval(-1) == "−1 (Minor Second)")
        #expect(PitchLabel.partialNumber(34) == 7)
        #expect(PitchLabel.partialNumber(13) == nil)
        #expect(PitchLabel.name(61) == "C♯4")
    }

    @Test func numberFormatting() {
        #expect(Fmt.num(-0.001) == "0.00")
        #expect(Fmt.num(-62.14, 1) == "−62.1")
        #expect(Fmt.db(-0.4) == "0")
        #expect(Fmt.db(-12.6) == "−13")
    }

    @Test func partialProfileMeasuresSyntheticTone() {
        // A2 (110 Hz) with partials 1, ½, ¼ …: −6 dB per partial, root note the strongest.
        let f0 = 110.0
        let n = Int(0.8 * Self.sr)
        var x = [Float](repeating: 0, count: n)
        for h in 1...8 {
            let a = pow(0.5, Double(h - 1))
            for i in 0..<n { x[i] += Float(a * sin(2 * .pi * f0 * Double(h) * Double(i) / Self.sr)) * 0.2 }
        }
        let p = PartialAnalyzer.profile(midi: 45, audio: MonoAudio(samples: x, sampleRate: Self.sr), onset: 0.05)
        #expect(p?.strongest == 1)
        for h in 2...6 {
            let rel = p?.relativeDB[h - 1] ?? nil
            #expect(rel.map { abs($0 - Float(-6.02 * Double(h - 1))) < 1.5 } == true, "Partial \(h): \(String(describing: rel))")
        }
        #expect(p.map { abs(($0.measuredHz[2] ?? 0) - 330) < 1.5 } == true)
        #expect(p?.weakFundamental == false)
    }

    @Test func noiseFloorGuessUsesQuietParts() {
        var rng = SplitMix64(seed: 3)
        // 4 s of noise at ≈ -60 dBFS, followed by 2 s of louder sound.
        var x = (0..<Int(4 * Self.sr)).map { _ in Float(rng.nextGaussian()) * 0.001 }
        for i in Int(1 * Self.sr)..<Int(3 * Self.sr) { x[i] += 0.3 * Float(sin(2 * Double.pi * 440 * Double(i) / Self.sr)) }
        let est = NoiseFloorGuess.estimate(levels: NoiseFloorGuess.windowLevels(MonoAudio(samples: x, sampleRate: Self.sr)))
        #expect(est.map { abs($0 + 60) < 2 } == true, "\(String(describing: est))")
    }
}
