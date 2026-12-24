import Foundation
import MusicCore

/// Types of fact cards.
public enum CardKind: String, Codable, Sendable, CaseIterable {
    /// Note name per key: "note:treble:C5", "note:bass:F3".
    case note
    /// Chord (symbol, international): "chord:Am", "chord:G7", "chord:C/E".
    case chord
    /// Interval (short code): "interval:m3", "interval:P5", "interval:TT".
    case interval
    /// Key/Signatures: "key:G", "key:Dm", "key:Bb".
    case key
    /// Note value/rhythm: "rhythm:quarter", "rhythm:dotted-half", "rhythm:eighth-triplet".
    case rhythm
    /// Free term with its own title (`CardSpec.label`): "term:medium-c".
    case term

    public var displayName: String {
        switch self {
        case .note: return "Note"
        case .chord: return "Chord"
        case .interval: return "Interval"
        case .key: return "Key"
        case .rhythm: return "Note Value"
        case .term: return "Term"
        }
    }

    /// Strang, on which the card is inserted (interleaving in the daily plan, radar).
    public var strand: Strand {
        switch self {
        case .note, .key, .term: return .reading
        case .chord: return .harmony
        case .interval: return .ear
        case .rhythm: return .rhythm
        }
    }
}

/// Parsed card ID.
///
/// Why text IDs instead of an embedded JSON object? The same ID appears in the learning path
/// (`introducesCards`), in the database (primary key), and in the note-flash weighting; a short, readable
/// text is the same everywhere and is easy to verify in Git diffs. The ID is canonical:
/// `CardID(text)?.canonical == text` for valid, properly written IDs.
public enum CardID: Hashable, Sendable {
    case note(clef: Clef, pitch: SpelledPitch)
    case chord(Chord)
    case interval(Interval)
    case key(KeySignature)
    case rhythm(NoteValue)
    case term(String)

    /// Short codes of the intervals (as is customary in English-language theory).
    public static let intervalCodes: [(String, Interval)] = [
        ("P1", .unison), ("m2", .minorSecond), ("M2", .majorSecond), ("m3", .minorThird),
        ("M3", .majorThird), ("P4", .perfectFourth), ("TT", .tritone), ("P5", .perfectFifth),
        ("m6", .minorSixth), ("M6", .majorSixth), ("m7", .minorSeventh), ("M7", .majorSeventh),
        ("P8", .octave),
    ]

    private static let rhythmBases: [(String, BaseValue)] = [
        ("whole", .whole), ("half", .half), ("quarter", .quarter), ("eighth", .eighth),
        ("sixteenth", .sixteenth),
    ]

    public init?(_ text: String) {
        let parts = text.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let kind = CardKind(rawValue: parts[0]) else { return nil }
        switch kind {
        case .note:
            guard parts.count == 3, let clef = Clef(rawValue: parts[1]), let pitch = SpelledPitch(parts[2]),
                  KeyboardRange.contains(pitch.midi) else { return nil }
            self = .note(clef: clef, pitch: pitch)
        case .chord:
            let symbol = parts.dropFirst().joined(separator: ":")
            guard let chord = Chord(symbol: symbol) else { return nil }
            self = .chord(chord)
        case .interval:
            guard parts.count == 2, let i = CardID.intervalCodes.first(where: { $0.0 == parts[1] })?.1 else { return nil }
            self = .interval(i)
        case .key:
            guard parts.count == 2, let k = TheoryNames.keySignature(parts[1]) else { return nil }
            self = .key(k)
        case .rhythm:
            guard parts.count == 2, let v = CardID.parseRhythm(parts[1]) else { return nil }
            self = .rhythm(v)
        case .term:
            let slug = parts.dropFirst().joined(separator: ":")
            guard !slug.isEmpty, !slug.contains(where: \.isWhitespace) else { return nil }
            self = .term(slug)
        }
    }

    private static func parseRhythm(_ text: String) -> NoteValue? {
        var rest = text
        var dots = 0
        while rest.hasPrefix("dotted-") { dots += 1; rest.removeFirst("dotted-".count) }
        var tuplet: Tuplet?
        if rest.hasSuffix("-triplet") { tuplet = .triplet; rest.removeLast("-triplet".count) }
        guard let base = rhythmBases.first(where: { $0.0 == rest })?.1, dots <= 2 else { return nil }
        return NoteValue(base, dots: dots, tuplet: tuplet)
    }

    public var kind: CardKind {
        switch self {
        case .note: return .note
        case .chord: return .chord
        case .interval: return .interval
        case .key: return .key
        case .rhythm: return .rhythm
        case .term: return .term
        }
    }

    /// Canonical text ID.
    public var canonical: String {
        switch self {
        case .note(let clef, let p):
            let acc = p.alter > 0 ? String(repeating: "#", count: p.alter) : String(repeating: "b", count: -p.alter)
            return "note:\(clef.rawValue):\(p.step.letter)\(acc)\(p.octave)"
        case .chord(let c): return "chord:" + c.symbol
        case .interval(let i): return "interval:" + (CardID.intervalCodes.first { $0.1 == i }?.0 ?? "P1")
        case .key(let k): return "key:" + TheoryNames.keyName(k)
        case .rhythm(let v):
            let base = CardID.rhythmBases.first { $0.1 == v.base }?.0 ?? "quarter"
            return "rhythm:" + String(repeating: "dotted-", count: v.dots) + base + (v.tuplet != nil ? "-triplet" : "")
        case .term(let slug): return "term:" + slug
        }
    }

    /// MIDI number on score cards (for note flash weights).
    public var midi: Int? {
        if case .note(_, let p) = self { return p.midi }
        return nil
    }

    /// Display title according to the glossary ("Note C5 in Treble Clef", "Chord A minor").
    public var titleText: String {
        switch self {
        case .note(let clef, let p):
            return "Note \(PitchNaming.standard.name(p)) in the \(clef.displayName)"
        case .chord(let c):
            return "Chord " + CardID.chordName(c)
        case .interval(let i):
            return "Interval: " + i.displayName
        case .key(let k):
            return "Key " + k.displayName
        case .rhythm(let v):
            return "Note Value: " + v.description
        case .term(let slug):
            return slug.replacingOccurrences(of: "-", with: " ").capitalizedFirst
        }
    }

    /// Chord name according to the glossary: "C major", "A minor", "G7", "B♭7".
    public static func chordName(_ c: Chord) -> String {
        let root = PitchNaming.standard.letterName(SpelledPitch(c.rootStep, c.rootAlter, octave: 4))
        switch c.quality {
        case .major: return "\(root) major"
        case .minor: return "\(root) minor"
        default: return root + c.quality.symbolSuffix
        }
    }
}
