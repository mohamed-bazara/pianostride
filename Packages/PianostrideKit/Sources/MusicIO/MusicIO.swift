import Foundation
import MusicCore

// MusicIO: Input and output of sheet music.
//
// - MusicXML (`MusicXMLReader`, `MusicXMLWriter`) and compressed MusicXML (`MXLArchive`),
// - Standard MIDI files (`MIDIFileReader`, `MIDIFile.toScore`, `MIDIFileWriter`),
// - The handwriting-friendly text format for lesson content (`TNT`),
// - `MusicFileImporter` as a common entry point by file extension or content.
//
// All importers deliver a complete `Score`: voices without gaps (gaps = invisible rests), unique event IDs
// and consistent ties. This way the timeline, the engraving and the practice logic can treat every source
// alike.

/// Error reading or writing music files (messages in German for the interface).
public enum MusicIOError: LocalizedError, Equatable, Sendable {
    case invalidXML(String)
    case invalidMusicXML(String)
    case invalidArchive(String)
    case invalidMIDI(String)
    case unsupportedFormat(String)
    case unreadableFile(String)
    case fileTooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidXML(let d): return "The file is not valid XML: \(d)"
        case .invalidMusicXML(let d): return "The MusicXML file could not be read: \(d)"
        case .invalidArchive(let d): return "The compressed MusicXML file (.mxl) is damaged: \(d)"
        case .invalidMIDI(let d): return "The MIDI file could not be read: \(d)"
        case .unsupportedFormat(let d): return "This file format is not supported: \(d)"
        case .unreadableFile(let d): return "The file could not be opened: \(d)"
        case .fileTooLarge(let bytes):
            return "The file is too large (\(bytes / 1_048_576) MB). Files up to 50 MB are supported."
        }
    }
}

// MARK: - Mini-DOM over XMLParser

/// Lightweight XML tree, built via SAX (`XMLParser`).
///
/// Why not `XMLDocument` (Foundation-DOM)? It's only available on macOS, loads external DTDs depending on the
/// options, and is unnecessarily complex for small MusicXML files. Why not pure SAX without a tree? MusicXML
/// elements depend heavily on context (`<note>` with `<chord/>`, `<notations>`, `<time-modification>` …);
/// evaluation on a small tree is more readable and less error-prone than a state machine over start/end
/// events.
final class XNode {
    let name: String
    let attributes: [String: String]
    var children: [XNode] = []
    var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func child(_ name: String) -> XNode? { children.first { $0.name == name } }
    func all(_ name: String) -> [XNode] { children.filter { $0.name == name } }
    func has(_ name: String) -> Bool { children.contains { $0.name == name } }
    var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    func string(_ name: String) -> String? { child(name)?.value }
    func int(_ name: String) -> Int? { string(name).flatMap { Int($0) ?? Double($0).flatMap(XNode.safeInt) } }
    func double(_ name: String) -> Double? { string(name).flatMap(XNode.number) }
    func path(_ names: String...) -> XNode? {
        var node: XNode? = self
        for n in names { node = node?.child(n) }
        return node
    }

    /// Integer from Double without crashing with NaN/huge values (files are user inputs).
    static func safeInt(_ d: Double) -> Int? {
        guard d.isFinite, abs(d) < 1e12 else { return nil }
        return Int(d.rounded())
    }

    /// Number at the beginning of a text ("c. 100" → 100, "92.5" → 92.5).
    static func number(_ s: String) -> Double? {
        let allowed = Set("0123456789.-")
        let trimmed = s.drop { !allowed.contains($0) }.prefix { allowed.contains($0) }
        return Double(trimmed)
    }

    static func parse(_ data: Data) throws -> XNode {
        let builder = XTreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = builder
        let ok = parser.parse()
        guard ok, let root = builder.root else {
            let err = parser.parserError.map { e -> String in
                "Line \(parser.lineNumber): \((e as NSError).localizedDescription)"
            } ?? "unknown error"
            throw MusicIOError.invalidXML(err)
        }
        return root
    }
}

private final class XTreeBuilder: NSObject, XMLParserDelegate {
    var root: XNode?
    var stack: [XNode] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let node = XNode(name: elementName, attributes: attributeDict)
        if let parent = stack.last { parent.children.append(node) } else if root == nil { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
    }
}

// MARK: - Write XML

/// Minimal XML writer with indentation and escaping (deterministic output for tests).
struct XMLOut {
    private(set) var text = ""
    private var depth = 0

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(c)
            }
        }
        return out
    }

    private static func attrs(_ a: [(String, String)]) -> String {
        a.map { " \($0.0)=\"\(escape($0.1))\"" }.joined()
    }

    mutating func raw(_ line: String) { text += String(repeating: "  ", count: depth) + line + "\n" }
    mutating func open(_ name: String, _ a: [(String, String)] = []) {
        raw("<\(name)\(XMLOut.attrs(a))>")
        depth += 1
    }
    mutating func close(_ name: String) {
        depth -= 1
        raw("</\(name)>")
    }
    mutating func leaf(_ name: String, _ value: String, _ a: [(String, String)] = []) {
        raw("<\(name)\(XMLOut.attrs(a))>\(XMLOut.escape(value))</\(name)>")
    }
    mutating func empty(_ name: String, _ a: [(String, String)] = []) { raw("<\(name)\(XMLOut.attrs(a))/>") }
}

// MARK: - Common helpers for importers

enum ScoreAssembly {
    /// Distribute events (any order, possibly with gaps/overlaps) across continuous voices: events that
    /// overlap with the previous one are moved to an additional voice (erroneous files should remain readable
    /// instead of being rejected). Gaps and the end up to `end` are filled with pauses (`invisibleGaps` =
    /// invisible placeholders).
    static func lanes(_ events: [VoiceEvent], measures: [MeasureInfo], end: Fraction,
                      invisibleGaps: Bool) -> [Voice] {
        let sorted = events.enumerated().sorted {
            $0.element.offset != $1.element.offset ? $0.element.offset < $1.element.offset : $0.offset < $1.offset
        }.map(\.element)
        var lanes: [[VoiceEvent]] = []
        for ev in sorted {
            if let i = lanes.firstIndex(where: { ($0.last?.end ?? .zero) <= ev.offset }) {
                lanes[i].append(ev)
            } else {
                lanes.append([ev])
            }
        }
        if lanes.isEmpty { lanes = [[]] }
        return lanes.map { lane in Voice(events: filled(lane, measures: measures, end: end, invisible: invisibleGaps)) }
    }

    static func filled(_ lane: [VoiceEvent], measures: [MeasureInfo], end: Fraction, invisible: Bool) -> [VoiceEvent] {
        var out: [VoiceEvent] = []
        var pos = Fraction.zero
        for ev in lane {
            if ev.offset > pos {
                out += ScoreBuilder.restEvents(from: pos, to: ev.offset, measures: measures, invisible: invisible)
            }
            out.append(ev)
            pos = ev.end
        }
        if pos < end { out += ScoreBuilder.restEvents(from: pos, to: end, measures: measures, invisible: invisible) }
        return out
    }

    /// Splits the event that `offset` truly covers into two (linked) parts and returns the index of the event
    /// that starts at `offset` – or `nil` if none is there.
    @discardableResult
    static func split(_ voice: inout Voice, at offset: Fraction, measures: [MeasureInfo]) -> Int? {
        if let i = voice.events.firstIndex(where: { $0.offset == offset }) { return i }
        guard let i = voice.events.firstIndex(where: { $0.offset < offset && $0.end > offset }) else { return nil }
        let ev = voice.events[i]
        guard let mi = measures.lastIndex(where: { $0.offset <= ev.offset }) else { return nil }
        let pickup = mi == 0 && (measures[0].actualDuration.map { $0 < measures[0].time.measureDuration } ?? false)
        let leftValues = ScoreBuilder.notatedValues(for: offset - ev.offset, at: ev.offset, in: measures[mi],
                                                    isPickup: pickup, rest: ev.isRest)
        let rightValues = ScoreBuilder.notatedValues(for: ev.end - offset, at: offset, in: measures[mi],
                                                     isPickup: pickup, rest: ev.isRest)
        let values = leftValues + rightValues
        guard values.reduce(Fraction.zero, { $0 + $1.duration }) == ev.duration else { return nil }
        var pieces: [VoiceEvent] = []
        var p = ev.offset
        for (k, v) in values.enumerated() {
            var piece = ev
            piece.offset = p
            piece.value = v
            if k > 0 {
                piece.dynamic = nil
                piece.chordSymbol = nil
                piece.annotation = nil
            }
            piece.notes = ev.notes.map { h in
                var n = h
                n.tieStop = k == 0 ? h.tieStop : true
                n.tieStart = k == values.count - 1 ? h.tieStart : true
                if k > 0 { n.finger = nil }
                return n
            }
            pieces.append(piece)
            p += v.duration
        }
        voice.events.replaceSubrange(i...i, with: pieces)
        return i + leftValues.count
    }

    /// A chord symbol is attached to the event at `offset` in the first system (preferably voice 1, visible
    /// events); if necessary, a covering event is shared.
    static func attachChordSymbol(_ text: String, at offset: Fraction, staff: inout Staff, measures: [MeasureInfo]) {
        for vi in staff.voices.indices {
            if let i = staff.voices[vi].events.firstIndex(where: { $0.offset == offset && !$0.invisible }) {
                staff.voices[vi].events[i].chordSymbol = text
                return
            }
        }
        guard !staff.voices.isEmpty else { return }
        if let i = split(&staff.voices[0], at: offset, measures: measures) {
            staff.voices[0].events[i].chordSymbol = text
        }
    }

    /// Dynamics from the first sounding event from `offset` (voice 1 preferred).
    static func attachDynamic(_ d: Dynamic, at offset: Fraction, staff: inout Staff) {
        var best: (voice: Int, index: Int, offset: Fraction)?
        for vi in staff.voices.indices {
            guard let i = staff.voices[vi].events.firstIndex(where: { $0.offset >= offset && !$0.isRest }) else { continue }
            let o = staff.voices[vi].events[i].offset
            if let current = best, current.offset <= o { continue }
            best = (vi, i, o)
        }
        if let b = best, staff.voices[b.voice].events[b.index].dynamic == nil {
            staff.voices[b.voice].events[b.index].dynamic = d
        }
    }

    /// Beat index (binary search not necessary: scores have a few hundred measures).
    static func measureIndex(at offset: Fraction, in measures: [MeasureInfo]) -> Int? {
        measures.lastIndex { $0.offset <= offset }
    }

    /// First measure shorter than the time signature = pickup.
    static func hasPickup(_ measures: [MeasureInfo]) -> Bool {
        guard let first = measures.first, let a = first.actualDuration else { return false }
        return a < first.time.measureDuration
    }

    /// Smallest common multiple (for MusicXML divisions).
    static func lcm(_ a: Int, _ b: Int) -> Int {
        func gcd(_ x: Int, _ y: Int) -> Int { y == 0 ? x : gcd(y, x % y) }
        guard a > 0, b > 0 else { return max(a, b, 1) }
        return a / gcd(a, b) * b
    }

    /// Number without unnecessary decimal places ("100", "92.5").
    static func number(_ d: Double) -> String {
        if d.isFinite, d == d.rounded(), abs(d) < 1e9 { return String(Int(d)) }
        var s = String(format: "%.3f", d)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}
