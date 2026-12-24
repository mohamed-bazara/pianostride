import Foundation
import Recognition

/// Mirror of the app's export format: `reference.json` has been written by the app since version 3.2 with
/// `DiagnosticReferenceFile` (PianostrideKit, Recognition/DiagnosticSessions.swift), `result.json` with
/// `DiagnosticsService.ResultFile` (App-Target).
///
/// Why a separate copy? It is older than the package type and contains the round-trip tests and the example
/// folder of this tool; the keys and meanings must match those of the package. Reading is done deliberately
/// with caution (`decodeIfPresent` with default values): Older exports, for example, do not yet know
/// `sustain`, `ghostOf`, `uncertain`, `mode`, or `counted`. Writing (example folder) is done using the same
/// keys as the app.
public struct ReferenceFile: Codable, Sendable {
    public struct Event: Codable, Sendable, Hashable {
        public var midi: Int
        public var onset: Double
        public init(midi: Int, onset: Double) { self.midi = midi; self.onset = onset }
    }

    /// A step at your own pace (seconds from the start of recording).
    public struct GuidedStep: Codable, Sendable, Hashable {
        public var notes: [Int]
        public var shown: Double
        /// Time at which live recognition had heard all the tones; nil = skipped by "Next".
        public var recognized: Double?
        public var left: Double
        public init(notes: [Int], shown: Double, recognized: Double?, left: Double) {
            self.notes = notes
            self.shown = shown
            self.recognized = recognized
            self.left = left
        }

        /// Step without expected tone (“Sounds” sequence): Every pressed key is a false alarm.
        public var expectsNothing: Bool { notes.isEmpty }
    }

    /// A tone of live detection during recording.
    public struct LiveNote: Codable, Sendable, Hashable {
        public var time: Double
        public var midi: Int
        public var confidence: Float
        public var activation: Float
        public var salience: Float
        public var sustain: Float
        public var ghostOf: Int?
        public var uncertain: Bool
        /// Which Expectation Filter key the app counted the event on (starting with version 3.2; nil = not
        /// counted).
        public var counted: Int?
        /// Counted, but not expected (“wrong” or false alarm); nil = not counted.
        public var unexpected: Bool?

        public init(time: Double, midi: Int, confidence: Float, activation: Float, salience: Float,
                    sustain: Float = 0, ghostOf: Int? = nil, uncertain: Bool = false, counted: Int? = nil, unexpected: Bool? = nil) {
            self.time = time
            self.midi = midi
            self.confidence = confidence
            self.activation = activation
            self.salience = salience
            self.sustain = sustain
            self.ghostOf = ghostOf
            self.uncertain = uncertain
            self.counted = counted
            self.unexpected = unexpected
        }

        enum CodingKeys: String, CodingKey { case time, midi, confidence, activation, salience, sustain, ghostOf, uncertain, counted, unexpected }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = try c.decode(Double.self, forKey: .time)
            midi = try c.decode(Int.self, forKey: .midi)
            confidence = try c.decodeIfPresent(Float.self, forKey: .confidence) ?? 0
            activation = try c.decodeIfPresent(Float.self, forKey: .activation) ?? 0
            salience = try c.decodeIfPresent(Float.self, forKey: .salience) ?? 0
            sustain = try c.decodeIfPresent(Float.self, forKey: .sustain) ?? 0
            ghostOf = try c.decodeIfPresent(Int.self, forKey: .ghostOf)
            uncertain = try c.decodeIfPresent(Bool.self, forKey: .uncertain) ?? false
            counted = try c.decodeIfPresent(Int.self, forKey: .counted)
            unexpected = try c.decodeIfPresent(Bool.self, forKey: .unexpected)
        }

        public var isTentative: Bool { ghostOf != nil || uncertain }
    }

    public struct Sequence: Codable, Sendable {
        public var id: String
        public var name: String
        public var file: String
        public var bpm: Double
        public var sampleRate: Double
        public var toleranceSeconds: Double
        public var firstBeatOffsetSeconds: Double
        public var events: [Event]
        /// "guided" (at one's own pace) or "metronome".
        public var mode: String
        public var guidedSteps: [GuidedStep]?
        public var liveNotes: [LiveNote]

        public init(id: String, name: String, file: String, bpm: Double, sampleRate: Double, toleranceSeconds: Double,
                    firstBeatOffsetSeconds: Double, events: [Event], mode: String, guidedSteps: [GuidedStep]?,
                    liveNotes: [LiveNote]) {
            self.id = id
            self.name = name
            self.file = file
            self.bpm = bpm
            self.sampleRate = sampleRate
            self.toleranceSeconds = toleranceSeconds
            self.firstBeatOffsetSeconds = firstBeatOffsetSeconds
            self.events = events
            self.mode = mode
            self.guidedSteps = guidedSteps
            self.liveNotes = liveNotes
        }

        enum CodingKeys: String, CodingKey {
            case id, name, file, bpm, sampleRate, toleranceSeconds, firstBeatOffsetSeconds, events, mode, guidedSteps, liveNotes
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
            file = try c.decodeIfPresent(String.self, forKey: .file) ?? "\(id).caf"
            bpm = try c.decodeIfPresent(Double.self, forKey: .bpm) ?? 0
            sampleRate = try c.decodeIfPresent(Double.self, forKey: .sampleRate) ?? 0
            toleranceSeconds = try c.decodeIfPresent(Double.self, forKey: .toleranceSeconds) ?? 0.15
            firstBeatOffsetSeconds = try c.decodeIfPresent(Double.self, forKey: .firstBeatOffsetSeconds) ?? 0
            events = try c.decodeIfPresent([Event].self, forKey: .events) ?? []
            guidedSteps = try c.decodeIfPresent([GuidedStep].self, forKey: .guidedSteps)
            mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? (guidedSteps == nil ? "metronome" : "guided")
            liveNotes = try c.decodeIfPresent([LiveNote].self, forKey: .liveNotes) ?? []
        }

        public var isGuided: Bool { mode == "guided" && guidedSteps != nil }

        /// Only steps without the expected sound (sequence "Sounds").
        public var isNoiseCheck: Bool {
            guard let steps = guidedSteps, !steps.isEmpty else { return false }
            return steps.allSatisfy(\.expectsNothing)
        }
    }

    public var app: String
    public var keyboard: String
    public var inputProfile: String
    public var inputDevice: String
    public var createdAt: Date?
    /// Background noise of live detection in the app (dBFS) and measured latency, if exported.
    public var trackerNoiseFloorDB: Double?
    public var latencyMs: Double?
    public var sequences: [Sequence]

    public init(app: String = "Pianostride", keyboard: String = "Yamaha PSR-F52", inputProfile: String, inputDevice: String,
                createdAt: Date?, sequences: [Sequence]) {
        self.app = app
        self.keyboard = keyboard
        self.inputProfile = inputProfile
        self.inputDevice = inputDevice
        self.createdAt = createdAt
        self.sequences = sequences
    }

    enum CodingKeys: String, CodingKey { case app, keyboard, inputProfile, inputDevice, createdAt, trackerNoiseFloorDB, latencyMs, sequences }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? "Tastenweg"
        keyboard = try c.decodeIfPresent(String.self, forKey: .keyboard) ?? ""
        inputProfile = try c.decodeIfPresent(String.self, forKey: .inputProfile) ?? InputProfile.microphone.rawValue
        inputDevice = try c.decodeIfPresent(String.self, forKey: .inputDevice) ?? ""
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        trackerNoiseFloorDB = try c.decodeIfPresent(Double.self, forKey: .trackerNoiseFloorDB)
        latencyMs = try c.decodeIfPresent(Double.self, forKey: .latencyMs)
        sequences = try c.decodeIfPresent([Sequence].self, forKey: .sequences) ?? []
    }
}

/// `result.json` of the app (offline analysis with Basic Pitch, not the live chain).
public struct ResultFile: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var id: String
        public var name: String
        public var reference: Int
        public var detected: Int
        public var matched: Int
        public var octaveErrors: Int
        public var precision: Double
        public var recall: Double
        public var f1: Double
        public var meanOnsetErrorMs: Double
        public var maxOnsetErrorMs: Double
        public var toleranceMs: Double
        public var latencyMs: Double
        public var detectedNotes: [DetectedNote]
        /// "Sounds" (from version 3.2): no expected tones; falseAlarms = offline detected tones,
        /// liveFalseAlarms = counted by the app's live detection as a key press.
        public var noiseCheck: Bool?
        public var falseAlarms: Int?
        public var liveFalseAlarms: Int?

        public init(id: String, name: String, reference: Int, detected: Int, matched: Int, octaveErrors: Int,
                    precision: Double, recall: Double, f1: Double, meanOnsetErrorMs: Double, maxOnsetErrorMs: Double,
                    toleranceMs: Double, latencyMs: Double, detectedNotes: [DetectedNote], noiseCheck: Bool? = nil,
                    falseAlarms: Int? = nil, liveFalseAlarms: Int? = nil) {
            self.id = id
            self.name = name
            self.reference = reference
            self.detected = detected
            self.matched = matched
            self.octaveErrors = octaveErrors
            self.precision = precision
            self.recall = recall
            self.f1 = f1
            self.meanOnsetErrorMs = meanOnsetErrorMs
            self.maxOnsetErrorMs = maxOnsetErrorMs
            self.toleranceMs = toleranceMs
            self.latencyMs = latencyMs
            self.detectedNotes = detectedNotes
            self.noiseCheck = noiseCheck
            self.falseAlarms = falseAlarms
            self.liveFalseAlarms = liveFalseAlarms
        }

        enum CodingKeys: String, CodingKey {
            case id, name, reference, detected, matched, octaveErrors, precision, recall, f1, meanOnsetErrorMs,
                 maxOnsetErrorMs, toleranceMs, latencyMs, detectedNotes, noiseCheck, falseAlarms, liveFalseAlarms
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
            reference = try c.decodeIfPresent(Int.self, forKey: .reference) ?? 0
            detected = try c.decodeIfPresent(Int.self, forKey: .detected) ?? 0
            matched = try c.decodeIfPresent(Int.self, forKey: .matched) ?? 0
            octaveErrors = try c.decodeIfPresent(Int.self, forKey: .octaveErrors) ?? 0
            precision = try c.decodeIfPresent(Double.self, forKey: .precision) ?? 0
            recall = try c.decodeIfPresent(Double.self, forKey: .recall) ?? 0
            f1 = try c.decodeIfPresent(Double.self, forKey: .f1) ?? 0
            meanOnsetErrorMs = try c.decodeIfPresent(Double.self, forKey: .meanOnsetErrorMs) ?? 0
            maxOnsetErrorMs = try c.decodeIfPresent(Double.self, forKey: .maxOnsetErrorMs) ?? 0
            toleranceMs = try c.decodeIfPresent(Double.self, forKey: .toleranceMs) ?? 0
            latencyMs = try c.decodeIfPresent(Double.self, forKey: .latencyMs) ?? 0
            detectedNotes = (try? c.decodeIfPresent([DetectedNote].self, forKey: .detectedNotes)) ?? []
            noiseCheck = try? c.decodeIfPresent(Bool.self, forKey: .noiseCheck)
            falseAlarms = try? c.decodeIfPresent(Int.self, forKey: .falseAlarms)
            liveFalseAlarms = try? c.decodeIfPresent(Int.self, forKey: .liveFalseAlarms)
        }
    }

    public var createdAt: Date?
    public var note: String
    public var results: [Entry]

    public init(createdAt: Date?, note: String, results: [Entry]) {
        self.createdAt = createdAt
        self.note = note
        self.results = results
    }

    enum CodingKeys: String, CodingKey { case createdAt, note, results }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        results = try c.decodeIfPresent([Entry].self, forKey: .results) ?? []
    }
}

/// JSON like the app (.prettyPrinted, .sortedKeys, ISO-8601 date values).
public enum ExportJSON {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
