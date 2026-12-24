import Foundation
import MusicCore

/// Content of a standard MIDI file (SMF 0/1), reduced to what a piano learning app needs: notes with
/// start/end in ticks, tempo, time and key signatures, track names.
///
/// Deliberately ignored: controllers (also the sustain pedal – it would lengthen notes, which would then
/// appear as chains of ties in the score), pitch bend, program changes, SysEx.
public struct MIDIFile: Hashable, Sendable {
    public struct Note: Hashable, Sendable {
        public var channel: Int
        public var midi: Int
        public var velocity: Int
        public var startTick: Int
        public var endTick: Int
    }

    public struct Track: Hashable, Sendable {
        public var name: String?
        public var notes: [Note]
        public var channels: Set<Int> { Set(notes.map(\.channel)) }
    }

    public struct TempoEvent: Hashable, Sendable {
        public var tick: Int
        public var microsecondsPerQuarter: Int
        public var bpm: Double { 60_000_000 / Double(max(1, microsecondsPerQuarter)) }
    }

    public struct TimeSignatureEvent: Hashable, Sendable {
        public var tick: Int
        public var numerator: Int
        public var denominator: Int
    }

    public struct KeySignatureEvent: Hashable, Sendable {
        public var tick: Int
        public var fifths: Int
        public var minor: Bool
    }

    /// 0 = a single trace, 1 = multiple simultaneous traces, 2 = independent sequences (treated as 1).
    public var format: Int
    public var ticksPerQuarter: Int
    public var tracks: [Track]
    public var tempos: [TempoEvent]
    public var timeSignatures: [TimeSignatureEvent]
    public var keySignatures: [KeySignatureEvent]

    public var allNotes: [Note] { tracks.flatMap(\.notes) }
}

/// Reads standard MIDI files (SMF 0/1; format 2 is treated as 1).
///
/// Running status, “note-on with velocity 0 = note-off”, meta events (tempo, time signature, key signature,
/// track name, end of track) and SysEx (skipped) are supported. Equal pitches on the same channel are paired
/// FIFO (the first open note-on ends first); another note-on without a previous note-off ends the sounding
/// note. Missing note-offs end at the end of the track. An SMPTE time base is rejected (unusual for sheet
/// music, no relation to measures).
public enum MIDIFileReader {
    public static func read(data: Data) throws -> MIDIFile {
        var r = ByteReader(bytes: [UInt8](data))
        guard try r.tag() == "MThd" else {
            throw MusicIOError.invalidMIDI("No MIDI file header (“MThd”) found.")
        }
        let headerLength = Int(try r.u32())
        guard headerLength >= 6 else { throw MusicIOError.invalidMIDI("The file header is too short.") }
        let format = Int(try r.u16())
        let trackCount = Int(try r.u16())
        let division = Int(try r.u16())
        try r.skip(headerLength - 6)
        guard format <= 2 else { throw MusicIOError.invalidMIDI("Unknown MIDI format \(format).") }
        guard division & 0x8000 == 0 else {
            throw MusicIOError.invalidMIDI("SMPTE time base is not supported (only ticks per quarter note).")
        }
        guard division > 0 else { throw MusicIOError.invalidMIDI("Invalid resolution (0 ticks per quarter note).") }

        var file = MIDIFile(format: format, ticksPerQuarter: division, tracks: [], tempos: [],
                            timeSignatures: [], keySignatures: [])
        while r.remaining >= 8 && file.tracks.count < max(trackCount, 1) * 4 {
            let tag = try r.tag()
            let length = Int(try r.u32())
            if tag != "MTrk" {
                try r.skip(min(length, r.remaining))
                continue
            }
            let end = min(r.position + length, r.count)
            try readTrack(&r, end: end, into: &file)
            r.position = end
        }
        guard !file.tracks.isEmpty else { throw MusicIOError.invalidMIDI("The file contains no track (“MTrk”).") }
        file.tempos.sort { $0.tick < $1.tick }
        file.timeSignatures.sort { $0.tick < $1.tick }
        file.keySignatures.sort { $0.tick < $1.tick }
        return file
    }

    static func readTrack(_ r: inout ByteReader, end: Int, into file: inout MIDIFile) throws {
        var track = MIDIFile.Track(name: nil, notes: [])
        var tick = 0
        var running: UInt8?
        var open: [Int: [(tick: Int, velocity: Int)]] = [:]

        func close(_ key: Int, at t: Int) {
            guard var list = open[key], !list.isEmpty else { return }
            let start = list.removeFirst()
            open[key] = list
            track.notes.append(MIDIFile.Note(channel: key / 128, midi: key % 128, velocity: start.velocity,
                                             startTick: start.tick, endTick: t))
        }

        loop: while r.position < end {
            tick += try r.vlq()
            guard r.position < end else { break }
            var status = try r.byte()
            if status < 0x80 {
                guard let rs = running else {
                    throw MusicIOError.invalidMIDI("Data byte without a preceding status byte (running status) at tick \(tick).")
                }
                status = rs
                r.position -= 1
            }
            switch status {
            case 0xFF:
                running = nil
                let type = try r.byte()
                let length = try r.vlq()
                let payload = try r.bytes(length)
                switch type {
                case 0x03:
                    if track.name == nil {
                        track.name = String(bytes: payload, encoding: .utf8) ?? String(bytes: payload, encoding: .isoLatin1)
                    }
                case 0x51 where payload.count >= 3:
                    let us = Int(payload[0]) << 16 | Int(payload[1]) << 8 | Int(payload[2])
                    if us > 0 { file.tempos.append(.init(tick: tick, microsecondsPerQuarter: us)) }
                case 0x58 where payload.count >= 2:
                    let den = 1 << min(Int(payload[1]), 6)
                    if payload[0] > 0 { file.timeSignatures.append(.init(tick: tick, numerator: Int(payload[0]), denominator: den)) }
                case 0x59 where payload.count >= 2:
                    let sf = Int(Int8(bitPattern: payload[0]))
                    file.keySignatures.append(.init(tick: tick, fifths: max(-7, min(7, sf)), minor: payload[1] == 1))
                case 0x2F:
                    break loop
                default:
                    break
                }
            case 0xF0, 0xF7:
                running = nil
                try r.skip(try r.vlq())
            case 0xF1, 0xF3:
                running = nil
                try r.skip(1)
            case 0xF2:
                running = nil
                try r.skip(2)
            case 0xF4...0xFE:
                running = nil
            default:
                running = status
                let kind = status & 0xF0
                let channel = Int(status & 0x0F)
                let d1 = Int(try r.byte() & 0x7F)
                let d2 = (kind == 0xC0 || kind == 0xD0) ? 0 : Int(try r.byte() & 0x7F)
                let key = channel * 128 + d1
                if kind == 0x90 && d2 > 0 {
                    if let list = open[key], !list.isEmpty { close(key, at: tick) }
                    open[key, default: []].append((tick, d2))
                } else if kind == 0x80 || kind == 0x90 {
                    close(key, at: tick)
                }
            }
        }
        for key in open.keys.sorted() {
            while let list = open[key], !list.isEmpty { close(key, at: tick) }
        }
        track.notes.sort { ($0.startTick, $0.midi) < ($1.startTick, $1.midi) }
        file.tracks.append(track)
    }
}

/// Safe byte reader (big endian); throws if data is too short instead of crashing.
struct ByteReader {
    let bytes: [UInt8]
    var position = 0
    var count: Int { bytes.count }
    var remaining: Int { max(0, bytes.count - position) }

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func byte() throws -> UInt8 {
        guard position < bytes.count else { throw MusicIOError.invalidMIDI("The file ends unexpectedly.") }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func bytes(_ n: Int) throws -> [UInt8] {
        guard n >= 0, position + n <= bytes.count else { throw MusicIOError.invalidMIDI("The file ends unexpectedly.") }
        defer { position += n }
        return Array(bytes[position..<(position + n)])
    }

    mutating func skip(_ n: Int) throws { _ = try bytes(n) }

    mutating func u16() throws -> UInt16 {
        let b = try bytes(2)
        return UInt16(b[0]) << 8 | UInt16(b[1])
    }

    mutating func u32() throws -> UInt32 {
        let b = try bytes(4)
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    mutating func tag() throws -> String {
        String(decoding: try bytes(4), as: UTF8.self)
    }

    /// Variable-Length Quantity (max. 4 Bytes).
    mutating func vlq() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let b = try byte()
            value = (value << 7) | Int(b & 0x7F)
            if b & 0x80 == 0 { return value }
        }
        throw MusicIOError.invalidMIDI("Invalid length (more than 4 bytes).")
    }
}

// MARK: - Conversion into a score

extension MIDIFile {
    /// Build a score using the `ScoreBuilder`.
    ///
    /// - Times: Ticks are converted exactly to fractions and rounded to `grid` (default 1/48 quarter = 1/192
    ///   whole). This smooths out small inaccuracies (479 instead of 480 ticks), but it includes both the
    ///   1/64 and triplet grids. Freely played MIDI files without grids should be processed with the
    ///   `Quantizer` beforehand.
    /// - Staves: if exactly two tracks (or, with one track, exactly two channels) contain notes, each becomes
    ///   one hand – by track name (“right”, “RH”, “left”, “Bass” …), otherwise by mean pitch. Otherwise the
    ///   split point decides. If all notes are on one side, a single staff is created. Channel 10 (drums) is
    ///   ignored.
    /// - pickup: A first time signature that is valid for exactly one shorter measure (e.g., 1/4, then 4/4)
    ///   is read as a pickup – this is how `MIDIFileWriter` writes starts.
    public func toScore(title: String? = nil, splitPoint: Int = 60, grid: Fraction = Fraction(1, 192)) -> Score {
        let ppq = max(1, ticksPerQuarter)
        let g = grid > .zero ? grid : Fraction(1, 192)
        func pos(_ tick: Int) -> Fraction {
            // Exact integer rounding of tick / (4·ppq) to multiples of g.
            let num = Int64(tick) * Int64(g.denominator)
            let den = Int64(4 * ppq) * Int64(g.numerator)
            let steps = (2 * num + den) / (2 * den)
            return g * Int(steps)
        }

        // Traces/channels → groups.
        struct Group { var name: String?; var notes: [Note] }
        var groups: [Group] = tracks.compactMap { t in
            let n = t.notes.filter { $0.channel != 9 }
            return n.isEmpty ? nil : Group(name: t.name, notes: n)
        }
        if groups.count == 1 {
            let byChannel = Dictionary(grouping: groups[0].notes, by: \.channel)
            if byChannel.count == 2 {
                groups = byChannel.keys.sorted().compactMap { ch in byChannel[ch].map { Group(name: nil, notes: $0) } }
            }
        }
        var staffOf: [Int: Int] = [:] // group index → staff
        if groups.count == 2 {
            let hints = groups.map { MIDIFile.handHint($0.name) }
            if hints[0] != nil || hints[1] != nil {
                let first = hints[0] ?? (hints[1] == 0 ? 1 : 0)
                staffOf = [0: first, 1: 1 - first]
            } else {
                let avg = groups.map { g in Double(g.notes.map(\.midi).reduce(0, +)) / Double(max(1, g.notes.count)) }
                staffOf = avg[0] >= avg[1] ? [0: 0, 1: 1] : [0: 1, 1: 0]
            }
        }

        var notes: [BuilderNote] = []
        for (gi, group) in groups.enumerated() {
            for n in group.notes {
                let on = pos(n.startTick)
                var end = pos(n.endTick)
                if end <= on { end = on + g }
                notes.append(BuilderNote(midi: n.midi, onset: on, duration: end - on, staff: staffOf[gi],
                                         velocity: max(1, n.velocity)))
            }
        }
        let grand = !staffOf.isEmpty || (notes.contains { $0.midi >= splitPoint } && notes.contains { $0.midi < splitPoint })

        // Time signatures (same tick: the last one wins), pickup detection.
        var sigs: [TimeSignatureEvent] = []
        for s in timeSignatures {
            if let last = sigs.last, last.tick == s.tick { sigs[sigs.count - 1] = s } else { sigs.append(s) }
        }
        func timeSig(_ s: TimeSignatureEvent) -> TimeSignature { TimeSignature(s.numerator, s.denominator) }
        var time = TimeSignature.common
        var pickup: Fraction?
        var remainingSigs = sigs
        if let first = sigs.first, first.tick <= 0 {
            time = timeSig(first)
            remainingSigs.removeFirst()
            if let second = remainingSigs.first {
                let len = timeSig(first).measureDuration
                if pos(second.tick) == len && len < timeSig(second).measureDuration {
                    pickup = len
                    time = timeSig(second)
                    remainingSigs.removeFirst()
                }
            }
        }
        var key = KeySignature.cMajor
        var changes: [ScoreBuilder.MeterChange] = remainingSigs.map { .init(offset: pos($0.tick), time: timeSig($0)) }
        for k in keySignatures {
            let ks = KeySignature(fifths: k.fifths, mode: k.minor ? .minor : .major)
            if k.tick <= 0 { key = ks } else { changes.append(.init(offset: pos(k.tick), key: ks)) }
        }
        changes.sort { $0.offset < $1.offset }

        func tempo(_ t: TempoEvent) -> Tempo { Tempo(bpm: (t.bpm * 1000).rounded() / 1000) }
        let initial = tempos.first(where: { $0.tick <= 0 }).map(tempo) ?? Tempo(bpm: 120)
        let tempoChanges = tempos.filter { $0.tick > 0 }.map { TempoChange(offset: pos($0.tick), tempo: tempo($0)) }

        let name = title ?? tracks.first?.name?.nonEmpty ?? "MIDI Import"
        return ScoreBuilder.build(title: name, notes: notes, time: time, key: key, tempo: initial, pickup: pickup,
                                  splitPoint: splitPoint, grandStaff: grand, meterChanges: changes,
                                  tempoChanges: tempoChanges)
    }

    /// 0 = right hand, 1 = left hand, `nil` = no hint in the track name.
    static func handHint(_ name: String?) -> Int? {
        guard let n = name?.lowercased() else { return nil }
        let words = n.split { !$0.isLetter }.map(String.init)
        let right: Set<String> = ["rh", "right", "rechts", "rechte", "treble", "melodie", "melody", "oben", "upper"]
        let left: Set<String> = ["lh", "left", "links", "linke", "bass", "unten", "lower", "begleitung"]
        if words.contains(where: right.contains) { return 0 }
        if words.contains(where: left.contains) { return 1 }
        return nil
    }
}
