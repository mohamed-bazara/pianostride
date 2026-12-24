import Foundation
import Testing
import SoundEngine
@testable import Recognition

/// Diagnosis sessions are retained after restarts (earlier versions: "forgot to click Export - now everything
/// is gone") and the "Sounds" sequence counts false alarms.
@Suite("Diagnostic sessions", .serialized)
struct DiagnosticSessionTests {
    static let sr = 48_000.0

    // MARK: Aids

    final class TempDir {
        let url: URL
        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("tw-diag-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: url) }

        func session(_ name: String) throws -> URL {
            let d = url.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            return d
        }
    }

    static func writeCAF(_ seconds: Double, to url: URL) throws {
        let recorder = Recorder()
        try recorder.start(url: url, format: .caf, sampleRate: sr)
        recorder.append((0..<Int(seconds * sr)).map { Float(sin(Double($0) * 0.05)) * 0.1 })
        _ = recorder.stop()
    }

    static func sequence(_ id: String, steps: [DiagnosticReferenceFile.GuidedStep]? = nil,
                         live: [DiagnosticReferenceFile.LiveNote] = []) -> DiagnosticReferenceFile.Sequence {
        .init(id: id, name: id, file: "\(id).caf", bpm: 90, sampleRate: sr, toleranceSeconds: 0.15, firstBeatOffsetSeconds: 0,
              events: steps?.flatMap { s in s.notes.map { .init(midi: $0, onset: s.shown) } } ?? [.init(midi: 60, onset: 1)],
              mode: steps == nil ? "metronome" : "guided", guidedSteps: steps, liveNotes: live)
    }

    static func writeReference(_ sequences: [DiagnosticReferenceFile.Sequence], in dir: URL, createdAt: Date? = nil) throws {
        let file = DiagnosticReferenceFile(inputProfile: "microphone", inputDevice: "Test", createdAt: createdAt, sequences: sequences)
        try DiagnosticSessionStore.encoder.encode(file).write(to: dir.appendingPathComponent("reference.json"))
    }

    func on(_ midi: Int, _ t: Double, conf: Float = 0.9, sustain: Float = 0.8, ghostOf: Int? = nil, uncertain: Bool = false) -> NoteEvent {
        NoteEvent(kind: .on, midi: midi, time: t, confidence: conf, activation: sustain, salience: 25, sustain: sustain,
                  ghostOf: ghostOf, uncertain: uncertain)
    }

    // MARK: Format

    @Test func readsCurrentAndOlderFormat() throws {
        // Format of Version 3.1 (sortedKeys, ISO date); second sequence like Version 2 (without
        // sustain/uncertain/mode).
        let json = """
        {"app":"Pianostride","createdAt":"2026-10-26T12:01:44Z","inputDevice":"MacBook Air-Mikrofon","inputProfile":"microphone",
         "keyboard":"Yamaha PSR-F52","latencyMs":52.3,"trackerNoiseFloorDB":-52.0,"sequences":[
          {"bpm":90,"events":[{"midi":36,"onset":1.5}],"file":"einzeltoene.caf","firstBeatOffsetSeconds":0,
           "guidedSteps":[{"left":2.4,"notes":[36],"recognized":1.5,"shown":0.3},{"left":6,"notes":[39],"shown":2.4}],
           "id":"einzeltoene","liveNotes":[{"activation":0.5,"confidence":0.7,"ghostOf":48,"midi":60,"salience":22,"sustain":0.2,"time":1.5,"uncertain":false}],
           "mode":"guided","name":"Single notes C2–C7","sampleRate":48000,"toleranceSeconds":0.15},
          {"bpm":60,"events":[{"midi":60,"onset":4.6}],"file":"tonleiter-langsam.caf","firstBeatOffsetSeconds":4.6,"id":"tonleiter-langsam",
           "liveNotes":[{"activation":0.5,"confidence":0.7,"midi":60,"salience":22,"time":4.6}],
           "name":"Slow scale","sampleRate":44100,"toleranceSeconds":0.15},
          {"id":"broken","guidedSteps":"not an array"},
          {"name":"without id"}]}
        """
        let r = try DiagnosticSessionStore.decoder.decode(DiagnosticReferenceFile.self, from: Data(json.utf8))
        #expect(r.sequences.map(\.id) == ["einzeltoene", "tonleiter-langsam", "broken"])
        #expect(r.unreadableSequences == 1)
        #expect(r.latencyMs == 52.3 && r.trackerNoiseFloorDB == -52.0)
        let g = r.sequences[0]
        #expect(g.isGuided && !g.isNoiseCheck)
        #expect(g.guidedSteps?[1].recognized == nil)
        #expect(g.liveNotes[0].ghostOf == 48 && g.liveNotes[0].isTentative && g.liveNotes[0].counted == nil)
        let m = r.sequences[1]
        #expect(m.mode == "metronome" && !m.isGuided)
        #expect(m.liveNotes[0].sustain == 0 && !m.liveNotes[0].uncertain)
        // A record with broken steps remains as a sequence without steps.
        #expect(r.sequences[2].guidedSteps == nil && r.sequences[2].file == "broken.caf")

        // Round trip with the same keys; empty additional fields will not be written.
        let data = try DiagnosticSessionStore.encoder.encode(r)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("unreadableSequences") && !text.contains("\"counted\""))
        #expect(text.contains("\"guidedSteps\"") && text.contains("\"liveNotes\"") && text.contains("\"trackerNoiseFloorDB\""))
        let again = try DiagnosticSessionStore.decoder.decode(DiagnosticReferenceFile.self, from: data)
        #expect(again.sequences == r.sequences)
        #expect(again.createdAt == r.createdAt)
    }

    @Test func folderNamesRoundTrip() {
        let tz = TimeZone(identifier: "Europe/Berlin")!
        let d = Date(timeIntervalSince1970: 1_793_018_732) // 2026-10-26 13:45:32 MEZ
        let name = DiagnosticSessionStore.folderName(for: d, timeZone: tz)
        #expect(name == "2026-10-26_13-45-32")
        #expect(DiagnosticSessionStore.date(fromFolderName: name, timeZone: tz) == d)
        #expect(DiagnosticSessionStore.date(fromFolderName: "Export") == nil)
    }

    // MARK: List and load sessions

    @Test func listsSessionsNewestFirstAndSkipsEmptyOnes() throws {
        let root = try TempDir()
        let older = try root.session("2026-10-26_13-01-44")
        try Self.writeReference([Self.sequence("einzeltoene", steps: [.init(notes: [36], shown: 0.3, recognized: 1, left: 2)]),
                                 Self.sequence("tiefe-lage", steps: [.init(notes: [36], shown: 0.3, recognized: nil, left: 2)])],
                                in: older)
        try Self.writeCAF(0.5, to: older.appendingPathComponent("einzeltoene.caf"))
        try Self.writeCAF(0.5, to: older.appendingPathComponent("tiefe-lage.caf"))
        try Data("{}".utf8).write(to: older.appendingPathComponent("result.json"))

        let newer = try root.session("2026-10-26_13-45-32")
        try Self.writeReference([Self.sequence("dreiklaenge"), Self.sequence("repetitionen")], in: newer)
        try Self.writeCAF(0.4, to: newer.appendingPathComponent("dreiklaenge.caf"))

        let broken = try root.session("2026-10-25_09-00-00")
        try Data("{\"sequences\": [".utf8).write(to: broken.appendingPathComponent("reference.json"))
        try Self.writeCAF(0.3, to: broken.appendingPathComponent("einzeltoene.caf"))

        _ = try root.session("2026-10-26_14-00-00") // // Aborted first capture: empty folder
        try Data("x".utf8).write(to: root.url.appendingPathComponent("note.txt"))

        let list = DiagnosticSessionStore.list(in: root.url)
        #expect(list.map(\.id) == ["2026-10-26_13-45-32", "2026-10-26_13-01-44", "2026-10-25_09-00-00"])
        let n = list[0]
        #expect(n.sequenceIDs == ["dreiklaenge"] && n.missingAudio == ["repetitionen"])
        #expect(n.reference == .ok && !n.hasResult && n.audioFileCount == 1)
        #expect(list[1].sequenceIDs == ["einzeltoene", "tiefe-lage"] && list[1].hasResult)
        #expect(list[1].byteCount > list[0].byteCount)
        #expect(list[2].reference == .unreadable && list[2].audioFileCount == 1 && list[2].sequenceIDs.isEmpty)

        #expect(DiagnosticSessionStore.list(in: root.url.appendingPathComponent("gibt-es-nicht")).isEmpty)
    }

    @Test func loadsTakesAndReportsMissingOrDamagedFiles() throws {
        let root = try TempDir()
        let dir = try root.session("2026-10-26_13-01-44")
        let noise = Self.sequence("geraeusche", steps: [.init(notes: [], shown: 0.3, recognized: nil, left: 25)],
                                  live: [.init(time: 3, midi: 54, confidence: 0.9, activation: 0.6, salience: 30, sustain: 0.7,
                                               counted: 54, unexpected: true),
                                         .init(time: 3, midi: 66, confidence: 0.6, activation: 0.3, salience: 21, sustain: 0.2,
                                               ghostOf: 54)])
        try Self.writeReference([Self.sequence("einzeltoene", steps: [.init(notes: [36], shown: 0.3, recognized: 1, left: 2)]),
                                 noise, Self.sequence("tiefe-lage"), Self.sequence("empty")],
                                in: dir, createdAt: Date(timeIntervalSince1970: 0))
        try Self.writeCAF(1.5, to: dir.appendingPathComponent("einzeltoene.caf"))
        try Self.writeCAF(0.5, to: dir.appendingPathComponent("geraeusche.caf"))
        try Data().write(to: dir.appendingPathComponent("empty.caf"))          // // App crashed while writing
        try Self.writeCAF(0.2, to: dir.appendingPathComponent("fremd.caf"))   // // Without an entry in reference.json
        try Data("not json".utf8).write(to: dir.appendingPathComponent("result.json"))

        let s = DiagnosticSessionStore.load(dir)
        #expect(s.referenceState == .ok)
        #expect(s.takes.map(\.sequence.id) == ["einzeltoene", "geraeusche"])
        #expect(abs((s.takes.first?.duration ?? 0) - 1.5) < 0.01 && s.takes.first?.sampleRate == Self.sr)
        #expect(s.takes.first?.recordedAt != nil)
        #expect(s.missingAudio == ["tiefe-lage", "empty"])
        #expect(s.unreferencedAudio == ["fremd.caf"])
        #expect(s.resultData != nil) // // Raw; whether it is readable is determined by the app.
        // Date from the folder name takes precedence over createdAt.
        #expect(s.date == DiagnosticSessionStore.date(fromFolderName: "2026-10-26_13-01-44"))

        let n = try #require(s.takes.last?.sequence)
        #expect(n.isNoiseCheck)
        #expect(n.liveFalseAlarms.map(\.midi) == [54])

        // Broken reference.json: no recordings available, all CAF reported as "no entry".
        try Data("{\"sequences\": [".utf8).write(to: dir.appendingPathComponent("reference.json"))
        let b = DiagnosticSessionStore.load(dir)
        #expect(b.referenceState == .unreadable && b.takes.isEmpty)
        #expect(b.unreferencedAudio == ["einzeltoene.caf", "empty.caf", "fremd.caf", "geraeusche.caf"])
        // Missing reference.json.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("reference.json"))
        #expect(DiagnosticSessionStore.load(dir).referenceState == .missing)
    }

    @Test func rewritingKeepsUnknownEntriesAndSetsAsideDamagedFile() throws {
        let old = DiagnosticReferenceFile(inputProfile: "microphone", inputDevice: "", createdAt: nil,
                                          sequences: [Self.sequence("a"), Self.sequence("unknown")])
        let new = DiagnosticReferenceFile(inputProfile: "microphone", inputDevice: "", createdAt: nil,
                                          sequences: [Self.sequence("a", steps: [.init(notes: [60], shown: 0.3, recognized: nil, left: 1)]),
                                                      Self.sequence("b")])
        let m = DiagnosticSessionStore.merged(new, keeping: old)
        #expect(m.sequences.map(\.id) == ["a", "b", "unknown"])
        #expect(m.sequences[0].isGuided) // // Newly recorded replaces the old entry
        #expect(DiagnosticSessionStore.merged(new, keeping: nil).sequences.map(\.id) == ["a", "b"])

        let root = try TempDir()
        let dir = try root.session("s")
        try Self.writeReference([Self.sequence("a")], in: dir)
        #expect(try DiagnosticSessionStore.setAsideUnreadableReference(in: dir) == nil) // readable: stays
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("reference.json"))
        let saved = try DiagnosticSessionStore.setAsideUnreadableReference(in: dir)
        #expect(saved?.lastPathComponent == "reference-beschaedigt.json")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("reference.json").path))
        try Data("{even more broken".utf8).write(to: dir.appendingPathComponent("reference.json"))
        #expect(try DiagnosticSessionStore.setAsideUnreadableReference(in: dir)?.lastPathComponent == "reference-beschaedigt-2.json")
    }

    // MARK: Sounds

    @Test func liveLogCountsOnlyCredibleUnexpectedNotesAsFalseAlarms() {
        var log = DiagnosticLiveLog(parameters: JudgeParameters.forLevel(0), origin: 100)
        // Before the first step: just log it.
        log.record([on(60, 100.1)], expected: nil, sounding: [])
        // Step without sound: a clear sound counts, partial/uncertain/weak never.
        log.record([on(54, 101.0), on(66, 101.0, conf: 0.8, sustain: 0.3, ghostOf: 54),
                    on(70, 101.02, conf: 0.9, sustain: 0.1, uncertain: true), on(80, 101.05, conf: 0.4)],
                   expected: [], sounding: [])
        // Step with tone: the expected one does not count as a false alarm, a false one does.
        log.record([on(60, 102.0), on(62, 102.5)], expected: [60], sounding: [])
        #expect(log.notes.count == 7)
        #expect(log.notes[0].counted == nil && log.notes[0].unexpected == nil && abs(log.notes[0].time - 0.1) < 1e-9)
        #expect(log.falseAlarms.map(\.midi) == [54, 62])
        #expect(log.notes.first { $0.midi == 60 && $0.time > 1 }?.counted == 60)
        #expect(log.notes.first { $0.midi == 60 && $0.time > 1 }?.unexpected == false)
        #expect(log.notes.filter(\.isTentative).allSatisfy { $0.counted == nil })
    }

    @Test func guidedScoringCountsEveryNoteInSilentSteps() {
        let steps: [DiagnosticReferenceFile.GuidedStep] = [
            .init(notes: [60], shown: 0.3, recognized: 1.0, left: 2.0),
            .init(notes: [], shown: 2.0, recognized: nil, left: 10.0),
        ]
        let notes = [DetectedNote(midi: 60, onset: 1.0, offset: 1.4, confidence: 0.9),
                     DetectedNote(midi: 72, onset: 1.0, offset: 1.4, confidence: 0.5), // // Octave above: explained by C4
                     DetectedNote(midi: 61, onset: 1.2, offset: 1.4, confidence: 0.5), // // Neighbor key: wrong
                     DetectedNote(midi: 54, onset: 3.0, offset: 3.2, confidence: 0.6),
                     DetectedNote(midi: 54, onset: 5.0, offset: 5.2, confidence: 0.6), // // Press the same key again: counts again
                     DetectedNote(midi: 47, onset: 9.0, offset: 9.1, confidence: 0.5),
                     DetectedNote(midi: 50, onset: 10.5, offset: 10.6, confidence: 0.5)] // // After the end
        let s = DiagnosticScoring.guided(steps: steps, notes: notes, latency: 0)
        #expect(s.reference == 1 && s.matched == 1 && s.octaveErrors == 0)
        #expect(s.falseAlarms == 3)
        #expect(s.detected == 5)
        #expect(abs(s.recall - 1) < 1e-9 && abs(s.precision - 0.2) < 1e-9)

        let latency = DiagnosticScoring.guided(steps: steps, notes: notes.map { var n = $0; n.onset += 0.05; return n }, latency: 0.05)
        #expect(latency == s)
        #expect(DiagnosticScoring.guided(steps: [steps[1]], notes: [], latency: 0).falseAlarms == 0)
    }
}
