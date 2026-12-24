import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// LiveListener without microphone: feed in rendered signals in odd block sizes.
@Suite("LiveListener", .serialized)
struct LiveListenerTests {
    static let notes: [RenderNote] = [
        RenderNote(midi: 60, start: 0.30, duration: 0.40, velocity: 95),
        RenderNote(midi: 64, start: 0.90, duration: 0.40, velocity: 95),
        RenderNote(midi: 67, start: 1.50, duration: 0.40, velocity: 95),
        RenderNote(midi: 72, start: 2.10, duration: 0.40, velocity: 95),
        // Two notes
        RenderNote(midi: 55, start: 2.70, duration: 0.50, velocity: 95),
        RenderNote(midi: 64, start: 2.70, duration: 0.50, velocity: 95),
    ]

    /// Does the signal play in alternating, odd block sizes (as with devices with 441/512/1000-bit buffers)?
    func feed(_ listener: LiveListener, _ audio: [Float], sampleRate: Double, hostStart: Double?) -> [LiveListenerOutput] {
        let sizes = [441, 333, 1_001, 127, 512, 2_049]
        var out: [LiveListenerOutput] = []
        var i = 0, k = 0
        while i < audio.count {
            let n = min(sizes[k % sizes.count], audio.count - i)
            let host = hostStart.map { $0 + Double(i) / sampleRate }
            out += listener.processSynchronously(samples: Array(audio[i..<(i + n)]), sampleRate: sampleRate, hostTime: host)
            i += n
            k += 1
        }
        return out
    }

    func render(sampleRate: Double) throws -> [Float] {
        var audio = DSP.normalized(try OfflineRenderer.render(notes: Self.notes, sampleRate: sampleRate, tail: 1.0), peak: 0.5)
        // Microphone noise (≈ −70 dBFS) – digital silence does not occur in practice.
        var rng = SplitMix64(seed: 11)
        for j in audio.indices { audio[j] += Float(rng.nextGaussian()) * 0.0003 }
        return audio
    }

    @Test(arguments: [44_100.0, 48_000.0])
    func detectsNotesWithHostTimestamps(sampleRate: Double) throws {
        let listener = LiveListener(model: BasicPitchPrototypeTests.model, configuration: .preset(.microphone))
        listener.start()
        let hostStart = 5_000.0
        let audio = try render(sampleRate: sampleRate)
        let out = feed(listener, audio, sampleRate: sampleRate, hostStart: hostStart)
        let ons = out.flatMap { o -> [NoteEvent] in if case .notes(let e) = o { return e.filter { $0.kind == .on } } else { return [] } }

        var deviations: [Double] = []
        for n in Self.notes {
            let expected = hostStart + n.start
            let match = ons.filter { $0.midi == n.midi && abs($0.time - expected) < 0.15 }
                .min { abs($0.time - expected) < abs($1.time - expected) }
            #expect(match != nil, "Note \(n.midi) at \(n.start) s not recognized (\(Int(sampleRate)) Hz)")
            if let m = match { deviations.append(m.time - expected) }
        }
        let mean = deviations.isEmpty ? 0 : deviations.reduce(0, +) / Double(deviations.count)
        print("LIVE \(Int(sampleRate)) Hz: \(deviations.count)/\(Self.notes.count) recognized, time deviation avg. \(String(format: "%.1f", mean * 1000)) ms, max \(String(format: "%.1f", (deviations.map(abs).max() ?? 0) * 1000)) ms, events in total \(ons.count)")
        #expect(abs(mean) < 0.05)
        // The tracker deliberately reports candidates generously (overtones, sub-octaves); the decisive thing
        // is that the comparison with the performance makes exactly the played notes from it.
        let judge = TempoJudge(expected: Self.notes.enumerated().map {
            ExpectedNote(id: $0.offset, midi: $0.element.midi, time: hostStart + $0.element.start, duration: $0.element.duration)
        }, parameters: listener.configuration.judge)
        var sounding: Set<Int> = []
        for o in out {
            switch o {
            case .heard(let h): sounding = h.keys
            case .notes(let e): _ = judge.handle(e, sounding: sounding)
            case .level, .keyLevels, .strikes: break
            }
        }
        _ = judge.tick(time: hostStart + 10, sounding: [])
        let summary = judge.summary
        print("LIVE \(Int(sampleRate)) Hz comparison: hits \(summary.hits)/\(summary.expected), wrong \(summary.wrong), candidates \(ons.count)")
        #expect(summary.hits == Self.notes.count)
        #expect(summary.wrong <= 1)

        // Correct keys: 55 and 64 are held during the two-tone.
        let heard = out.compactMap { o -> HeardKeys? in if case .heard(let h) = o { return h } else { return nil } }
        #expect(heard.contains { $0.keys.isSuperset(of: [55, 64]) && abs($0.hostTime - (hostStart + 2.9)) < 0.4 })
        #expect(heard.allSatisfy { $0.hostTime > hostStart && $0.hostTime < hostStart + 5 })

        // Level ≈ 30×/s, monotonic in time.
        let levels = out.compactMap { o -> LevelReading? in if case .level(let l) = o { return l } else { return nil } }
        let seconds = Double(audio.count) / sampleRate
        #expect(abs(Double(levels.count) - 30 * seconds) <= 2)
        #expect(zip(levels, levels.dropFirst()).allSatisfy { $0.hostTime < $1.hostTime })
        #expect(levels.contains { $0.rmsDB > -30 })
        #expect(!levels.contains { $0.clipping })
    }

    @Test func timelineWithoutHostTimeContinuesFromZero() throws {
        let listener = LiveListener(model: BasicPitchPrototypeTests.model, configuration: .preset(.cable))
        listener.start()
        let audio = try render(sampleRate: 48_000)
        let out = feed(listener, audio, sampleRate: 48_000, hostStart: nil)
        let ons = out.flatMap { o -> [NoteEvent] in if case .notes(let e) = o { return e.filter { $0.kind == .on } } else { return [] } }
        #expect(ons.contains { $0.midi == 60 && abs($0.time - 0.3) < 0.1 })
        #expect(ons.contains { $0.midi == 72 && abs($0.time - 2.1) < 0.1 })
    }

    @Test func clippingAndStopAndReset() throws {
        let listener = LiveListener(model: BasicPitchPrototypeTests.model)
        // Stopped: Blocks are being ignored.
        listener.process(samples: [Float](repeating: 0.1, count: 4_800), sampleRate: 48_000, hostTime: 1)
        listener.flush()
        #expect(listener.processSynchronously(samples: [], sampleRate: 48_000).isEmpty)

        listener.start()
        let collected = Collector()
        listener.onOutput = { collected.add($0) }
        let loud = (0..<4_800).map { Float(1.2 * sin(Double($0) * 0.05)) }
        listener.process(samples: loud, sampleRate: 48_000, hostTime: 10)
        listener.flush()
        let levels = collected.levels
        #expect(levels.count == 3)
        #expect(levels.allSatisfy { $0.clipping })
        #expect(levels.allSatisfy { $0.peakDB > 0 })

        // Peak from the multi-channel block (channel overridden, no mono center).
        collected.reset()
        let quiet = [Float](repeating: 0.2, count: 1_600)
        listener.process(samples: quiet, sampleRate: 48_000, hostTime: 20, peak: 1.0)
        listener.flush()
        #expect(collected.levels.first?.clipping == true)

        listener.reset()
        listener.stop()
        #expect(!listener.isRunning)
        #expect(listener.soundingNotes.isEmpty)
    }

    /// Calls from the outgoing return call (running on the work queue) must not be queued.
    @Test func reentrantCallsFromCallbackDoNotDeadlock() {
        let listener = LiveListener(model: BasicPitchPrototypeTests.model)
        listener.start()
        let collected = Collector()
        listener.onOutput = { [listener] o in
            _ = listener.soundingNotes
            listener.flush()
            collected.add(o)
        }
        listener.processSynchronously(samples: [Float](repeating: 0.05, count: 4_800), sampleRate: 48_000, hostTime: 1)
        #expect(collected.levels.count == 3)

        let tap = InputTap()
        let done = Collector()
        tap.addConsumer { [tap] b in
            tap.flush()
            done.add(.level(LevelReading(hostTime: b.hostTime, rmsDB: 0, peakDB: 0, clipping: false)))
        }
        tap.inject(InputBlock(samples: [0.1, 0.2], sampleRate: 48_000, sampleTime: 0, hostTime: 2, hostTimeValid: true))
        tap.flush()
        #expect(done.levels.count == 1)
    }

    @Test func outputsStreamDeliversLevels() async throws {
        let listener = LiveListener(model: BasicPitchPrototypeTests.model)
        listener.start()
        let stream = listener.outputs()
        listener.process(samples: [Float](repeating: 0.01, count: 3_200), sampleRate: 32_000, hostTime: 100)
        var got: LevelReading?
        for await o in stream {
            if case .level(let l) = o { got = l; break }
        }
        #expect(got.map { abs($0.rmsDB - (-40)) < 0.5 } ?? false)
        #expect(got.map { $0.hostTime > 100 && $0.hostTime <= 100.1 } ?? false)
    }

    @Test func resamplerKeepsTimeAlignment() {
        // Sinus burst at 0.5 s: After streaming resampling in odd blocks, the usage must be at 0.5 s × 22,050
        // (no filter delay, no gaps).
        let sr = 44_100.0
        var x = [Float](repeating: 0, count: Int(sr))
        for i in Int(0.5 * sr)..<Int(0.6 * sr) { x[i] = Float(0.5 * sin(2 * Double.pi * 1_000 * Double(i) / sr)) }
        let r = StreamResampler(inputRate: sr, outputRate: 22_050)
        var y: [Float] = []
        var i = 0
        for n in [441, 100, 3_001, 77, 5_000, 999] + [Int](repeating: 4_096, count: 20) where i < x.count {
            let m = min(n, x.count - i)
            y += r.process(Array(x[i..<(i + m)]))
            i += m
        }
        #expect(abs(y.count - x.count / 2) < 64, "Output \(y.count) instead of \(x.count / 2)")
        let onset = y.firstIndex { abs($0) > 0.05 } ?? -1
        #expect(abs(onset - 11_025) <= 3, "Onset at \(onset)")
    }
}

/// Sound templates in the LiveListener: Every strike receives a verdict (`.strikes`) on the event clock.
@Suite("LiveListener with sound templates", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TW_AUDIO_TESTS"] != nil))
struct LiveListenerStrikeTests {
    /// Individual tones such as the sound calibration it records (strike shortly after the beginning), here
    /// C3–E5.
    static func templates(sampleRate: Double) throws -> [KeyTemplateBank.Recording] {
        try (48...76).map { midi in
            let tone = try OfflineRenderer.render(notes: [RenderNote(midi: midi, start: 0.05, duration: 0.5, velocity: 95)],
                                                  sampleRate: sampleRate, tail: 0.3)
            return StrikeVerdictComputer.recording(midi: midi, samples: DSP.normalized(tone, peak: 0.5), sampleRate: sampleRate)
        }
    }

    @Test func strikeVerdictsNameThePlayedKeysAtTheEventTimes() throws {
        let sampleRate = 48_000.0, hostStart = 5_000.0
        let played = Array(LiveListenerTests.notes.prefix(4))   // 60, 64, 67, 72 one by one
        let listener = LiveListener(model: BasicPitchPrototypeTests.model, configuration: .preset(.microphone))
        #expect(listener.keyTemplateKeys.isEmpty)
        listener.setKeyTemplates(try Self.templates(sampleRate: sampleRate))
        #expect(listener.keyTemplateKeys == Array(48...76))
        listener.start()

        var audio = DSP.normalized(try OfflineRenderer.render(notes: played, sampleRate: sampleRate, tail: 1.0), peak: 0.3)
        var rng = SplitMix64(seed: 11)
        for j in audio.indices { audio[j] += Float(rng.nextGaussian()) * 0.0003 }
        let out = LiveListenerTests().feed(listener, audio, sampleRate: sampleRate, hostStart: hostStart)
        let ons = out.flatMap { o -> [NoteEvent] in if case .notes(let e) = o { return e.filter { $0.kind == .on } } else { return [] } }
        let verdicts = out.flatMap { o -> [StrikeVerdict] in if case .strikes(let v) = o { return v } else { return [] } }

        // Every judgment bears exactly the time of a note-on (which it requested).
        #expect(!verdicts.isEmpty)
        for v in verdicts {
            #expect(ons.contains { $0.time == v.time }, "Verdict at \(v.time - hostStart) s without an event at the same time")
        }
        for n in played {
            let expected = hostStart + n.start
            let near = verdicts.filter { abs($0.time - expected) < 0.12 }
            #expect(near.count == 1, "Onset \(n.midi) at \(n.start) s: \(near.count) verdicts")
            guard let v = near.first else { continue }
            print("STRIKE \(n.midi): key \(v.key), similarity \(v.similarity), margin \(v.margin), tone \(v.toneSimilarity), Δt \(Int(((v.time - expected) * 1000).rounded())) ms")
            #expect(v.key == n.midi, "Onset \(n.midi) judged as \(v.key)")
            #expect(v.isConfident(), "Onset \(n.midi): similarity \(v.similarity), margin \(v.margin)")
            #expect(!v.isNoise())
        }

        // No verdicts without templates; after `reset`, the time axis of the comparison starts anew.
        listener.reset()
        listener.setKeyTemplates(nil)
        #expect(listener.keyTemplateKeys.isEmpty)
        let plain = LiveListenerTests().feed(listener, audio, sampleRate: sampleRate, hostStart: hostStart + 100)
        #expect(!plain.contains { if case .strikes = $0 { return true } else { return false } })
    }

    /// After `reset` (new timeline), the verdicts continue to the events of the new axis.
    @Test func verdictsContinueAfterReset() throws {
        let sampleRate = 44_100.0
        let listener = LiveListener(model: BasicPitchPrototypeTests.model, configuration: .preset(.microphone))
        listener.setKeyTemplates(try Self.templates(sampleRate: sampleRate))
        listener.start()
        let audio = DSP.normalized(try OfflineRenderer.render(notes: [RenderNote(midi: 62, start: 0.4, duration: 0.4, velocity: 95)],
                                                             sampleRate: sampleRate, tail: 0.8), peak: 0.3)
        for hostStart in [10.0, 700.0] {
            let out = LiveListenerTests().feed(listener, audio, sampleRate: sampleRate, hostStart: hostStart)
            let verdicts = out.flatMap { o -> [StrikeVerdict] in if case .strikes(let v) = o { return v } else { return [] } }
            #expect(verdicts.contains { $0.key == 62 && abs($0.time - (hostStart + 0.4)) < 0.12 }, "no verdict for D4 from \(hostStart)")
            listener.reset()
        }
    }
}

final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LiveListenerOutput] = []
    func add(_ o: LiveListenerOutput) { lock.lock(); items.append(o); lock.unlock() }
    func reset() { lock.lock(); items = []; lock.unlock() }
    var levels: [LevelReading] {
        lock.lock(); defer { lock.unlock() }
        return items.compactMap { if case .level(let l) = $0 { return l } else { return nil } }
    }
}
