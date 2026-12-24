import AVFoundation
import Foundation
import Testing
import MusicCore
@testable import SoundEngine

/// SoundEngine without audio device: Offline manual rendering of the real graph.
@Suite("SoundEngine (offline)", .serialized)
struct AudioEngineTests {
    static let sr = 48_000.0

    func makeEngine(block: Int = 256) throws -> AudioEngine {
        let e = AudioEngine(mode: .offline(sampleRate: Self.sr, maximumFrameCount: block))
        // System sound loads faster than the 57-MB SF2; the SF2 has its own test.
        try e.loadInstrument(.systemPiano)
        e.metronomeVolume = 1
        return e
    }

    /// First sample from `from` whose amount exceeds `threshold`.
    func onset(_ x: [Float], from: Int, threshold: Float = 0.001) -> Int? {
        var i = max(0, from)
        while i < x.count {
            if abs(x[i]) > threshold { return i }
            i += 1
        }
        return nil
    }

    /// Checks click intervals against the expected seconds (±1 ms).
    func expectClicks(_ audio: [Float], at seconds: [Double], sourceLocation: SourceLocation = #_sourceLocation) {
        var searchFrom = 0
        for t in seconds {
            let expected = Int((t * Self.sr).rounded())
            let found = onset(audio, from: max(searchFrom, expected - Int(0.02 * Self.sr)))
            #expect(found != nil, "Click at \(t) s is missing", sourceLocation: sourceLocation)
            if let f = found {
                #expect(abs(f - expected) <= 48, "Click at \(t) s: off by \(f - expected) samples", sourceLocation: sourceLocation)
                searchFrom = f + Int(0.06 * Self.sr) // // Click duration 60 ms
            }
        }
    }

    @Test func clicksAreSampleAccurate() throws {
        let e = try makeEngine()
        let times = [0.1, 0.35371, 0.61, 0.9013]
        e.play(times.enumerated().map { .click(at: $0.element, accent: $0.offset == 0) })
        let audio = try e.renderOfflineMono(seconds: 1.1)
        expectClicks(audio, at: times)
        // Log: each event with sample time (offline: host time = sample time / rate).
        let log = e.playedLog
        #expect(log.count == times.count)
        for (p, t) in zip(log, times) {
            #expect(abs(p.sampleTime - t * Self.sr) < 1)
            #expect(abs(p.hostTime - t) < 1e-4)
            #expect(!p.hostTimeValid)
        }
    }

    @Test func tempoFactorAndStartDelay() throws {
        let e = try makeEngine()
        e.play([.click(at: 0, accent: true), .click(at: 0.2, accent: false)], tempoFactor: 0.5, startDelay: 0.25)
        let audio = try e.renderOfflineMono(seconds: 1.0)
        expectClicks(audio, at: [0.25, 0.65])
    }

    @Test func tempoChangeDuringPlaybackKeepsPosition() throws {
        let e = try makeEngine()
        let h = e.play([.click(at: 0.1, accent: true), .click(at: 1.0, accent: false)])
        let first = try e.renderOfflineMono(seconds: 0.5)
        let pos = h.position ?? -1
        #expect(abs(pos - 0.5) < 0.002, "Position after 0.5 s: \(pos)")
        e.setTempoFactor(2)
        let second = try e.renderOfflineMono(seconds: 0.5)
        // Remaining 0.5 s pieces at double speed ⇒ click 0.25 s after switching.
        expectClicks(first + second, at: [0.1, 0.75])
        #expect(abs(e.sequencer.tempoFactor - 2) < 1e-9)
    }

    @Test func loopRepeatsSection() throws {
        let e = try makeEngine()
        e.play([.click(at: 0.1, accent: true), .click(at: 0.3, accent: false), .click(at: 0.7, accent: false)],
               loop: 0...0.5)
        let audio = try e.renderOfflineMono(seconds: 1.45)
        expectClicks(audio, at: [0.1, 0.3, 0.6, 0.8, 1.1, 1.3])
        // The click at 0.7 s is outside the loop and should never be heard.
        #expect(!e.playedLog.contains { $0.event.time == 0.7 })
        if let p = e.currentPosition { #expect(p >= 0 && p < 0.5) } else { Issue.record("Position is missing") }
    }

    @Test func countInPrecedesStart() throws {
        let e = try makeEngine()
        let ci = e.countIn(beats: 2, bpm: 120)
        #expect(ci.events.count == 2)
        #expect(ci.events.first?.time == -1.0)
        if case .click(let accent)? = ci.events.first?.kind { #expect(accent) }
        e.play([.click(at: 0, accent: false)], countIn: ci)
        let audio = try e.renderOfflineMono(seconds: 1.3)
        expectClicks(audio, at: [0.0, 0.5, 1.0])
    }

    /// Notes are triggered with sample offset via `scheduleMIDIEventBlock`: Two notes with very different
    /// pitches in the render block must maintain their distance exactly.
    @Test func notesUseSampleOffsets() throws {
        let e = try makeEngine()
        e.metronomeVolume = 0
        // Measure dry and set the second note later: otherwise release (0.9 s) and room sound of the grand
        // piano would still be above the threshold at the second onset (they do not move onsets, they only
        // mask the measurement).
        e.pianoReverbMix = 0
        let t1 = Double(37 * 256 + 10) / Self.sr
        let t2 = Double(330 * 256 + 240) / Self.sr
        e.play([.note(60, at: t1, duration: 0.2, velocity: 110), .note(60, at: t2, duration: 0.2, velocity: 110)])
        let audio = try e.renderOfflineMono(seconds: 2.2)
        let o1 = onset(audio, from: Int((t1 - 0.01) * Self.sr), threshold: 0.002)
        let o2 = onset(audio, from: Int((t2 - 0.01) * Self.sr), threshold: 0.002)
        guard let o1, let o2 else { Issue.record("Notes not audible"); return }
        let d1 = Double(o1) / Self.sr - t1, d2 = Double(o2) / Self.sr - t2
        print("NOTE TIMING onset after schedule: \(String(format: "%.2f", d1 * 1000)) ms / \(String(format: "%.2f", d2 * 1000)) ms")
        #expect(abs(d2 - d1) <= 0.001)
        #expect(d1 > -0.001 && d1 < 0.01)
        let log = e.playedLog.filter { $0.event.midi == 60 }
        #expect(log.count == 2)
        #expect(abs((log.first?.wallDuration ?? 0) - 0.2) < 1e-9)
    }

    @Test func immediateNoteIsPlayedAndLogged() throws {
        let e = try makeEngine()
        e.playNote(midi: 67, velocity: 100, duration: 0.3)
        let audio = try e.renderOfflineMono(seconds: 0.5)
        #expect((onset(audio, from: 0, threshold: 0.002) ?? Int.max) < Int(0.02 * Self.sr))
        let log = e.sequencer.takeNewPlayedEvents()
        #expect(log.count == 1)
        #expect(log.first?.playbackID == 0)
        #expect(e.sequencer.takeNewPlayedEvents().isEmpty)
    }

    @Test func stopSilencesPlayback() throws {
        let e = try makeEngine()
        let h = e.play([.note(48, at: 0.0, duration: 5), .click(at: 0.8, accent: true)])
        _ = try e.renderOfflineMono(seconds: 0.3)
        #expect(h.isPlaying)
        h.stop()
        #expect(!h.isPlaying)
        let tail = try e.renderOfflineMono(seconds: 1.0)
        // Sampler sounds out briefly (release), then silence and no click at 0.8 s.
        let late = tail[Int(0.6 * Self.sr)...]
        #expect(late.allSatisfy { abs($0) < 0.001 })
    }

    @Test func bundledPianoLoadsAndSounds() throws {
        guard let url = PianoInstrument.bundledPianoURL else { Issue.record("SF2 is missing from the bundle"); return }
        let info = try SoundBankInspector.validateForSampler(url: url)
        #expect(info.kind == .soundFont2)
        #expect(info.versionMajor == 2)
        #expect(!info.hasCompressedSamples)
        #expect(!info.presets.isEmpty)

        let e = AudioEngine(mode: .offlineDefault)
        let result = try e.loadInstrument(.bundledPiano)
        #expect(!result.usedFallback, "Fallback: \(result.fallbackReason ?? "")")
        let midis = [36, 60, 84, 96]
        e.play(midis.enumerated().map { .note($0.element, at: Double($0.offset) * 0.6, duration: 0.4, velocity: 100) })
        let audio = try e.renderOfflineMono(seconds: Double(midis.count) * 0.6 + 0.2)
        for k in midis.indices {
            let lo = Int((Double(k) * 0.6 + 0.02) * Self.sr), hi = Int((Double(k) * 0.6 + 0.4) * Self.sr)
            let seg = audio[lo..<hi]
            let rms = (seg.reduce(0) { $0 + $1 * $1 } / Float(seg.count)).squareRoot()
            #expect(rms > 0.003, "Key \(midis[k]) too quiet: \(rms)")
        }
    }

    @Test func missingSoundBankFallsBackToSystem() throws {
        // Own AVAudioEngine: like all engines, it is serialized during the test process (otherwise CoreAudio
        // occasionally crashes when running suites in parallel, see OfflineRenderer.lock).
        OfflineRenderer.lock.lock()
        defer { OfflineRenderer.lock.unlock() }
        let sampler = AVAudioUnitSampler()
        let engine = AVAudioEngine()
        engine.attach(sampler)
        let bogus = PianoInstrument.soundBank(url: URL(fileURLWithPath: "/not/there.sf2"), program: 0, bankMSB: 0x79, bankLSB: 0)
        #expect(throws: SoundEngineError.self) { try bogus.load(into: sampler) }
    }

    /// The Belonging panel detects from the consumer whether another area (recording, calibration) still
    /// needs the input - even when the input is stopped.
    @Test func inputTapCountsConsumers() {
        let tap = InputTap()
        #expect(tap.consumerCount == 0)
        let a = tap.addConsumer { _ in }
        let b = tap.addConsumer { _ in }
        #expect(tap.consumerCount == 2)
        tap.removeConsumer(a)
        tap.removeConsumer(a)
        #expect(tap.consumerCount == 1)
        tap.removeConsumer(b)
        #expect(tap.consumerCount == 0)
    }

    @Test func inputTapMixesChannelsAndMergesChunks() throws {
        let tap = InputTap()
        tap.configure(sampleRate: 44_100, inputLatency: 0.004)
        final class Box: @unchecked Sendable { var blocks: [InputBlock] = [] }
        let box = Box()
        tap.addConsumer { box.blocks.append($0) }
        // Stereo, not interleaved, uneven block sizes; channel 0 = 0.5, channel 1 = -0.1.
        var sampleTime = 1_000.0
        for frames in [333, 127, 1_001] {
            var l = [Float](repeating: 0.5, count: frames), r = [Float](repeating: -0.1, count: frames)
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    let abl = AudioBufferList.allocate(maximumBuffers: 2)
                    defer { free(abl.unsafeMutablePointer) }
                    abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: lp.baseAddress)
                    abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: rp.baseAddress)
                    tap.ingest(abl, frames: frames, sampleTime: sampleTime, hostTicks: 0, hostValid: false)
                }
            }
            sampleTime += Double(frames)
        }
        tap.flush()
        #expect(box.blocks.count == 1, "gapless cycles are merged")
        guard let b = box.blocks.first else { return }
        #expect(b.samples.count == 333 + 127 + 1_001)
        #expect(abs(b.samples[500] - 0.2) < 1e-6)
        #expect(abs(b.peak - 0.5) < 1e-6)
        #expect(b.sampleRate == 44_100)
        #expect(abs(b.hostTime - 1_000 / 44_100) < 1e-9)

        // Individual channel; gap in the sample time ⇒ new block.
        tap.channelSelection = .channel(1)
        box.blocks = []
        for start in [5_000.0, 9_000.0] {
            var l = [Float](repeating: 0.5, count: 64), r = [Float](repeating: -0.1, count: 64)
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    let abl = AudioBufferList.allocate(maximumBuffers: 2)
                    defer { free(abl.unsafeMutablePointer) }
                    abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 256, mData: lp.baseAddress)
                    abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 256, mData: rp.baseAddress)
                    tap.ingest(abl, frames: 64, sampleTime: start, hostTicks: 0, hostValid: false)
                }
            }
        }
        tap.flush()
        #expect(box.blocks.count == 2)
        #expect(box.blocks.first.map { abs($0.samples[0] + 0.1) < 1e-6 } ?? false)
    }

    @Test(arguments: [Recorder.FileFormat.caf, .m4a])
    func recorderWritesFile(format: Recorder.FileFormat) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("probe.\(format.fileExtension)")
        let rec = Recorder()
        try rec.start(url: url, format: format, sampleRate: 48_000)
        #expect(rec.isRecording)
        let tone = (0..<48_000).map { Float(0.3 * sin(2 * Double.pi * 440 * Double($0) / 48_000)) }
        var i = 0
        while i < tone.count {
            let n = min([1_000, 4_097, 777][i % 3], tone.count - i)
            rec.append(InputBlock(samples: Array(tone[i..<(i + n)]), sampleRate: 48_000, sampleTime: Double(i),
                                  hostTime: 10 + Double(i) / 48_000, hostTimeValid: true, inputLatency: 0.005))
            i += n
        }
        let r = rec.stop()
        #expect(!rec.isRecording)
        #expect(abs((r?.duration ?? 0) - 1.0) < 1e-6)
        #expect(abs((r?.startHostTime ?? 0) - 9.995) < 1e-9)
        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        #expect(abs(seconds - 1.0) < 0.05, "File length \(seconds) s")
        #expect(throws: SoundEngineError.self) { try Recorder().start(url: url, format: .m4a, sampleRate: 96_000) }
    }

    @Test func deviceListingWorksWithoutHardware() {
        let devices = AudioDevices.all()
        for d in devices {
            #expect(!d.uid.isEmpty)
            #expect(d.inputChannels >= 0 && d.outputChannels >= 0)
        }
        print("DEVICES: " + devices.map { "\($0.name) [\($0.transport.displayName)] in \($0.inputChannels) / out \($0.outputChannels)\($0.headphonesConnected.map { $0 ? " headphones" : " speakers" } ?? "")" }.joined(separator: "; "))
        if let out = AudioDevices.defaultOutput() { #expect(out.isDefaultOutput) }
        _ = MicrophonePermission.current
    }

    @Test func monitoringAdvice() {
        func dev(_ t: AudioDevice.Transport, name: String = "Device", headphones: Bool? = nil) -> AudioDevice {
            AudioDevice(id: 1, uid: "x", name: name, manufacturer: nil, inputChannels: 0, outputChannels: 2, transport: t,
                        nominalSampleRate: 48_000, bufferFrameSize: 512, isDefaultInput: false, isDefaultOutput: true,
                        headphonesConnected: headphones)
        }
        #expect(!AudioEngine.monitoringAdvice(for: dev(.builtIn, name: "MacBook-Lautsprecher", headphones: false)).isOn)
        #expect(AudioEngine.monitoringAdvice(for: dev(.builtIn, headphones: true)) == .on)
        #expect(AudioEngine.monitoringAdvice(for: dev(.builtIn, name: "Externe Kopfhörer")) == .on)
        #expect(AudioEngine.monitoringAdvice(for: dev(.usb)) == .on)
        if case .onWithWarning = AudioEngine.monitoringAdvice(for: dev(.bluetooth)) {} else { Issue.record("Bluetooth warning is missing") }
        #expect(!AudioEngine.monitoringAdvice(for: nil).isOn)
        // Offline there is neither input nor monitoring - with understandable error instead of crash.
        let e = AudioEngine(mode: .offlineDefault)
        #expect(!e.setMonitoring(true).isOn)
        #expect(throws: SoundEngineError.self) { try e.startInput() }
    }

    /// 3/4 with pickup (one quarter): The opening click is the unaccented "3", followed by emphasis on 1.
    func pickupScore() -> Score {
        let time = TimeSignature(3, 4)
        let measures = [
            MeasureInfo(number: 0, offset: .zero, time: time, key: .cMajor, actualDuration: Fraction(1, 4)),
            MeasureInfo(number: 1, offset: Fraction(1, 4), time: time, key: .cMajor),
            MeasureInfo(number: 2, offset: Fraction(1), time: time, key: .cMajor),
        ]
        var staff = Staff(clef: .treble, hand: .right)
        staff.voices[0].events = [
            VoiceEvent(id: 1, offset: .zero, value: .quarter, notes: [NoteHead(SpelledPitch(.g, octave: 4))]),
            VoiceEvent(id: 2, offset: Fraction(1, 4), value: .half, notes: [NoteHead(SpelledPitch(.c, octave: 5))]),
            VoiceEvent(id: 3, offset: Fraction(3, 4), value: .quarter, notes: [NoteHead(SpelledPitch(.e, octave: 5))]),
        ]
        return Score(title: "Auftakt", measures: measures, staves: [staff],
                     tempos: [TempoChange(offset: .zero, tempo: Tempo(bpm: 120))])
    }

    @Test func metronomeFollowsPickupMeasure() {
        let timeline = Timeline(score: pickupScore())
        let clicks = Metronome.clicks(for: timeline)
        #expect(clicks.map(\.time) == [0, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0])
        let accents = clicks.map { if case .click(let a) = $0.kind { return a } else { return false } }
        #expect(accents == [false, true, false, false, true, false, false])
    }

    /// Self-tone mask in Rhythm mode: The clicks are on fixed keys in the recognition area.
    @Test func clickPitchForSelfToneMask() {
        #expect(Metronome.clickMIDI(accent: false) == 90)
        #expect(Metronome.clickMIDI(accent: true) == 96)
        // Root note of the sound = specified frequency: Zero crossings after the noise impulse and the decay
        // of the second partial (10–30 ms) are counted.
        for accent in [false, true] {
            let x = Metronome.clickSamples(accent: accent, sampleRate: Self.sr)
            let a = Int(0.010 * Self.sr), b = Int(0.030 * Self.sr)
            let crossings = (a..<b).filter { (x[$0] < 0) != (x[$0 + 1] < 0) }.count
            let measured = Double(crossings) / 2 / 0.020
            #expect(abs(measured - Metronome.clickFrequency(accent: accent)) < 100, "\(measured) Hz")
        }
    }

    @Test func timelinePlaybackWithCountIn() throws {
        let e = try makeEngine()
        let timeline = Timeline(score: pickupScore())
        // Start at 1.0 s (2nd beat in the first full measure) with a count-in of 2 beats (1 s lead-in): the
        // pickup note (0 s) and the half note (0.5 s) lie before the start and must not sound during the
        // lead-in; E5 (piece time 1.5 s) sounds at 1.0 + 0.5 = 1.5 s of render time.
        e.sequencer.play(timeline: timeline, tempoFactor: 1, from: 1.0, metronome: true, countInBeats: 2)
        let audio = try e.renderOfflineMono(seconds: 2.0)
        expectClicks(audio, at: [0.0, 0.5, 1.0])
        let played = e.playedLog
        #expect(!played.contains { $0.event.midi == 67 || $0.event.midi == 72 })
        #expect(played.contains { $0.event.midi == 76 && abs($0.sampleTime / Self.sr - 1.5) < 0.001 })
        #expect(played.first { $0.event.midi == 76 }?.selfSound?.duration ?? 0 > 0.4)
        #expect(Sequencer.pulseSeconds(in: timeline, atSeconds: 1.0) == 0.5)
    }
    /// Percentage of energy in the overtones 2…8 of the total energy of the harmonics (Goertzel). Sine ≈ 0,
    /// piano significantly higher.
    func overtoneShare(_ x: [Float], f0: Double, sr: Double) -> Double {
        func power(_ f: Double) -> Double {
            let w = 2 * Double.pi * f / sr, c = 2 * cos(w)
            var s1 = 0.0, s2 = 0.0
            for v in x { let s0 = Double(v) + c * s1 - s2; s2 = s1; s1 = s0 }
            return s1 * s1 + s2 * s2 - c * s1 * s2
        }
        let fundamental = power(f0)
        let overtones = (2...8).map { power(f0 * Double($0)) }.reduce(0, +)
        return overtones / max(1e-12, fundamental + overtones)
    }

    /// V11 (wings "Pianostride Grand"): The standard sound color is a slight high-end boost with level
    /// equalization and a subtle room sound - no longer the +14 dB of the dull uprights.
    @Test func grandPianoToneDefaults() throws {
        let e = try makeEngine()
        #expect(AudioEngine.defaultBrightnessDB <= 4)
        #expect(e.pianoBrightnessDB == AudioEngine.defaultBrightnessDB)
        #expect(e.pianoEQ.globalGain == AudioEngine.pianoMakeupGainDB)
        #expect(e.pianoReverbMix == AudioEngine.defaultReverbMix)
        #expect(AudioEngine.defaultReverbMix > 0 && AudioEngine.defaultReverbMix <= 15)
        e.pianoReverbMix = 0
        #expect(e.pianoReverb.bypass)
        #expect(e.pianoReverbMix == 0)
        e.pianoReverbMix = 80
        #expect(e.pianoReverbMix == 50)
        e.pianoBrightnessDB = 0
        #expect(e.pianoEQ.globalGain == AudioEngine.pianoMakeupGainDB, "Level compensation also applies without treble boost")
        // Brightness at most 9 dB (formerly 18): stored larger values are limited.
        e.pianoBrightnessDB = 18
        #expect(e.pianoBrightnessDB == AudioEngine.maxBrightnessDB)
        #expect(AudioEngine.maxBrightnessDB == 9)
    }

    /// Level equalization (+4 dB) and room acoustics must not overpower loud chords: eight notes with
    /// velocity 127 across the entire range, peak in each channel with reserve at full control. (Offline, the
    /// piano volume runs at 1.0, in the app it is standardly 0.9 – so strict.)
    @Test func loudChordStaysBelowFullScale() throws {
        let e = try makeEngine()
        e.metronomeVolume = 0
        for m in [36, 48, 52, 55, 60, 64, 67, 72] { e.playNote(midi: m, velocity: 127, duration: 1.0) }
        let frames = Int(1.5 * Self.sr)
        var peak: Float = 0
        var done = 0
        while done < frames {
            let buffer = try e.renderOffline(frames: min(4_800, frames - done))
            guard let data = buffer.floatChannelData else { break }
            for c in 0..<Int(buffer.format.channelCount) {
                for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[c][i])) }
            }
            done += Int(buffer.frameLength)
            if buffer.frameLength == 0 { break }
        }
        print("PEAK loud chord (8 × v127): \(peak) (\(String(format: "%.1f", 20 * log10(Double(peak)))) dBFS)")
        #expect(peak > 0.05, "Chord not audible")
        #expect(peak < 0.8, "Loud chord almost clips (\(peak))")
    }

    /// Earlier versions: "Preview just beeps." After rebuilding the graph (happens as soon as the microphone is
    /// turned on or the device switches), the piano must continue to sound.
    @Test func instrumentSurvivesGraphRebuild() throws {
        let e = try makeEngine()
        func share() throws -> Double {
            e.playNote(midi: 60, velocity: 100, duration: 0.4)
            let x = try e.renderOfflineMono(seconds: 0.5)
            return overtoneShare(x, f0: 261.63, sr: Self.sr)
        }
        let before = try share()
        try e.rebuildGraph(sampleRate: Self.sr)
        let after = try share()
        print("OVERTONE SHARE before \(before) after \(after)")
        #expect(before > 0.05)
        #expect(after > before * 0.5, "After the rebuild the sampler sounds like a sine (\(after) instead of \(before)).")
    }

    /// Earlier versions: "The microphone is on all the time." After listening, `stopInput` attaches the
    /// playback graph to a fresh engine with no input side. After that, the piano (no sine wave), metronome
    /// (sample-accurate), and all volumes must work just like before.
    @Test func playbackSurvivesEngineReplacement() throws {
        let e = try makeEngine()
        e.pianoVolume = 0.7
        e.metronomeVolume = 0.6
        e.masterVolume = 0.9
        e.pianoBrightnessDB = 6
        e.pianoReverbMix = 20
        func share() throws -> Double {
            e.playNote(midi: 60, velocity: 100, duration: 0.4)
            let x = try e.renderOfflineMono(seconds: 0.5)
            return overtoneShare(x, f0: 261.63, sr: Self.sr)
        }
        let before = try share()
        let old = ObjectIdentifier(e.engine)
        try e.replaceEngine()
        #expect(ObjectIdentifier(e.engine) != old)
        #expect(!e.inputConnected)
        #expect(e.pianoVolume == 0.7)
        #expect(e.metronomeVolume == 0.6)
        #expect(e.masterVolume == 0.9)
        #expect(e.monitoringVolume == 0)
        #expect(e.pianoBrightnessDB == 6)
        #expect(e.pianoReverbMix == 20)
        let after = try share()
        print("OVERTONE SHARE before the swap \(before) after \(after)")
        #expect(after > before * 0.5, "After the swap the sampler sounds like a sine (\(after) instead of \(before)).")
        // Metronome on the new engine: clicks sample-accurate (relative to the start of the render). Let the
        // piano decay: release of the harp (0.9 s) plus ambient sound, hence 1.5 s.
        _ = try e.renderOfflineMono(seconds: 1.5)
        let times = [0.1, 0.35, 0.6]
        e.play(times.map { .click(at: $0, accent: false) })
        expectClicks(try e.renderOfflineMono(seconds: 0.8), at: times)
        // A second exchange (second lesson) is the same.
        try e.replaceEngine()
        #expect(try share() > before * 0.5)
    }

    /// Without a connected input, `stopInput` remains ineffective (the engine will not be replaced).
    @Test func stopInputWithoutInputKeepsEngine() throws {
        let e = try makeEngine()
        let old = ObjectIdentifier(e.engine)
        e.stopInput()
        #expect(ObjectIdentifier(e.engine) == old)
    }
}
