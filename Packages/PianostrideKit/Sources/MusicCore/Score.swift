import Foundation

/// Hand that plays a note. In a piano score, this usually corresponds to the system (upper right, lower left
/// hand), but it can be overridden for each note.
public enum Hand: String, Codable, Sendable, CaseIterable {
    case right, left

    public var displayName: String { self == .right ? "right hand" : "left hand" }
    public var shortName: String { self == .right ? "RH" : "LH" }
}

/// A note head within an event (single note or chord tone).
public struct NoteHead: Hashable, Codable, Sendable {
    public var pitch: SpelledPitch
    /// A tie starts here (to the next note of the same pitch).
    public var tieStart: Bool
    /// A tie ends here — the note is not struck again.
    public var tieStop: Bool
    /// Fingering 1 (thumb) … 5 (little finger).
    public var finger: Int?
    /// Overwrites the system's hand (e.g., LH grabs the top system).
    public var hand: Hand?
    /// Force time signatures (warning time signatures); otherwise automatically from key/time signature.
    public var forceAccidental: Bool

    public init(_ pitch: SpelledPitch, tieStart: Bool = false, tieStop: Bool = false,
                finger: Int? = nil, hand: Hand? = nil, forceAccidental: Bool = false) {
        self.pitch = pitch
        self.tieStart = tieStart
        self.tieStop = tieStop
        self.finger = finger
        self.hand = hand
        self.forceAccidental = forceAccidental
    }
}

/// Dynamics designation (the PSR-F52 is not attack-dynamic; dynamics are used there for theory and for
/// reproducing the score).
public enum Dynamic: String, Codable, Sendable, CaseIterable {
    case ppp, pp, p, mp, mf, f, ff, fff

    public var velocity: Int {
        switch self {
        case .ppp: return 20
        case .pp: return 35
        case .p: return 50
        case .mp: return 64
        case .mf: return 80
        case .f: return 96
        case .ff: return 112
        case .fff: return 124
        }
    }
}

/// A rhythmic event of a voice: a pause or one or more simultaneously struck notes (chord) with the same note
/// value.
public struct VoiceEvent: Hashable, Codable, Sendable, Identifiable {
    public var id: Int
    /// Start time from the beginning of the piece in whole notes.
    public var offset: Fraction
    public var value: NoteValue
    /// Empty = Pause.
    public var notes: [NoteHead]
    public var dynamic: Dynamic?
    /// Optional chord name for display (e.g., "Am"), regardless of the notes.
    public var chordSymbol: String?
    /// Free text (e.g., song lyric syllable is deliberately NOT provided — no song lyrics).
    public var annotation: String?
    /// Hide the rest in polyphony (placeholder).
    public var invisible: Bool

    public init(id: Int, offset: Fraction, value: NoteValue, notes: [NoteHead] = [],
                dynamic: Dynamic? = nil, chordSymbol: String? = nil, annotation: String? = nil,
                invisible: Bool = false) {
        self.id = id
        self.offset = offset
        self.value = value
        self.notes = notes
        self.dynamic = dynamic
        self.chordSymbol = chordSymbol
        self.annotation = annotation
        self.invisible = invisible
    }

    public var isRest: Bool { notes.isEmpty }
    public var duration: Fraction { value.duration }
    public var end: Fraction { offset + duration }
}

/// One voice: a continuous sequence of events (pauses fill in gaps).
public struct Voice: Hashable, Codable, Sendable {
    public var events: [VoiceEvent]
    public init(events: [VoiceEvent] = []) { self.events = events }

    public var end: Fraction { events.last?.end ?? .zero }
}

/// Key change within a system.
public struct ClefChange: Hashable, Codable, Sendable {
    public var offset: Fraction
    public var clef: Clef
    public init(offset: Fraction, clef: Clef) { self.offset = offset; self.clef = clef }
}

/// A note system (violin or bass clef) with up to several voices.
public struct Staff: Hashable, Codable, Sendable {
    public var clefs: [ClefChange]
    public var voices: [Voice]
    /// Standard hand of this system.
    public var hand: Hand

    public init(clef: Clef, hand: Hand, voices: [Voice] = [Voice()]) {
        self.clefs = [ClefChange(offset: .zero, clef: clef)]
        self.voices = voices
        self.hand = hand
    }

    public func clef(at offset: Fraction) -> Clef {
        clefs.last(where: { $0.offset <= offset })?.clef ?? clefs.first?.clef ?? .treble
    }
}

/// Tempo information (global for all systems, as is customary for the piano set).
public struct MeasureInfo: Hashable, Codable, Sendable {
    public var number: Int
    public var offset: Fraction
    public var time: TimeSignature
    public var key: KeySignature
    /// Pickup: shorter first measure.
    public var actualDuration: Fraction?
    /// Repetitions/double underline for display only; the exercise logic works linearly.
    public var barlineEnd: Barline

    public enum Barline: String, Codable, Sendable { case regular, double, final, repeatEnd, repeatStart }

    public init(number: Int, offset: Fraction, time: TimeSignature, key: KeySignature,
                actualDuration: Fraction? = nil, barlineEnd: Barline = .regular) {
        self.number = number
        self.offset = offset
        self.time = time
        self.key = key
        self.actualDuration = actualDuration
        self.barlineEnd = barlineEnd
    }

    public var duration: Fraction { actualDuration ?? time.measureDuration }
    public var end: Fraction { offset + duration }
}

/// Change of speed at a position.
public struct TempoChange: Hashable, Codable, Sendable {
    public var offset: Fraction
    public var tempo: Tempo
    public init(offset: Fraction, tempo: Tempo) { self.offset = offset; self.tempo = tempo }
}

/// The complete score of a piece or exercise.
///
/// Modeling decision: Events carry absolute start times (`offset`) instead of just relative order like
/// MusicXML (backup/forward). This makes timelines, loops over measures, editor operations, and validation
/// simple; MusicXML import/export does the conversion.
public struct Score: Hashable, Codable, Sendable {
    public var title: String
    public var composer: String?
    public var arranger: String?
    public var measures: [MeasureInfo]
    public var staves: [Staff]
    public var tempos: [TempoChange]

    public init(title: String, composer: String? = nil, arranger: String? = nil,
                measures: [MeasureInfo], staves: [Staff], tempos: [TempoChange]) {
        self.title = title
        self.composer = composer
        self.arranger = arranger
        self.measures = measures
        self.staves = staves
        self.tempos = tempos
    }

    public var duration: Fraction { measures.last?.end ?? .zero }
    public var initialTempo: Tempo { tempos.first?.tempo ?? Tempo(bpm: 80) }
    public var initialKey: KeySignature { measures.first?.key ?? .cMajor }
    public var initialTime: TimeSignature { measures.first?.time ?? .common }

    public func measureIndex(at offset: Fraction) -> Int? {
        measures.lastIndex(where: { $0.offset <= offset })
    }

    /// All sounding note heads with start time, system and voice.
    public func allNotes() -> [(staff: Int, voice: Int, event: VoiceEvent, note: NoteHead)] {
        var out: [(Int, Int, VoiceEvent, NoteHead)] = []
        for (si, staff) in staves.enumerated() {
            for (vi, voice) in staff.voices.enumerated() {
                for ev in voice.events { for n in ev.notes { out.append((si, vi, ev, n)) } }
            }
        }
        return out
    }

    /// Next available event ID (IDs are unique within a score).
    public var nextEventID: Int {
        (staves.flatMap { $0.voices.flatMap { $0.events.map(\.id) } }.max() ?? 0) + 1
    }

    /// Empty score (piano piece with two systems) with `count` measures whole-time rests.
    public static func empty(title: String, measures count: Int, time: TimeSignature = .common,
                             key: KeySignature = .cMajor, tempo: Tempo = Tempo(bpm: 80),
                             grandStaff: Bool = true) -> Score {
        var infos: [MeasureInfo] = []
        var offset = Fraction.zero
        for i in 0..<count {
            infos.append(MeasureInfo(number: i + 1, offset: offset, time: time, key: key))
            offset += time.measureDuration
        }
        var staves = [Staff(clef: .treble, hand: .right)]
        if grandStaff { staves.append(Staff(clef: .bass, hand: .left)) }
        return Score(title: title, measures: infos, staves: staves, tempos: [TempoChange(offset: .zero, tempo: tempo)])
    }
}
