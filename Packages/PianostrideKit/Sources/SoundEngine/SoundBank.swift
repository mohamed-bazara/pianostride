import Foundation

/// Check SoundFont/DLS files before passing them to `AVAudioUnitSampler`.
///
/// Why at all? `loadSoundBankInstrument` with an SF3 file (SF2 structure with Ogg Vorbis samples) crashes the
/// process via `CAAssertRtn`—no catchable error is returned (tested, see
///T1). A user who later selects their own sound should not be able to
/// crash the app. Only the RIFF header lines and the small `pdta` block are read; the large sample block
/// (`sdta`) is skipped, so the check takes almost no time.
public enum SoundBankInspector {
    public enum Kind: String, Sendable { case soundFont2, dls }

    public struct Preset: Sendable, Hashable {
        public var name: String
        public var bank: Int
        public var program: Int
    }

    public struct Info: Sendable {
        public var kind: Kind
        /// SoundFont version from `ifil` (2.01 for SF2; 3.x means SF3).
        public var versionMajor: Int
        public var versionMinor: Int
        public var name: String?
        public var presets: [Preset]
        public var sampleCount: Int
        /// At least one sample is compressed (Ogg/Vorbis, `sampleType & 0x10`).
        public var hasCompressedSamples: Bool
        public var sampleDataBytes: Int
    }

    /// Reads the file structure. Throws an error if the file is missing or the format is corrupted.
    public static func inspect(url: URL) throws -> Info {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw SoundEngineError.soundBankMissing(url.lastPathComponent)
        }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()).map(Int.init) ?? 0
        try? handle.seek(toOffset: 0)
        guard fileSize >= 12, let header = try? handle.read(upToCount: 12), header.count == 12 else {
            throw SoundEngineError.unsupportedSoundBank("File too short or empty.")
        }
        guard header.prefix(4) == Data("RIFF".utf8) else {
            throw SoundEngineError.unsupportedSoundBank("Not a RIFF file (neither SF2 nor DLS).")
        }
        let form = header.subdata(in: 8..<12)
        if form == Data("DLS ".utf8) {
            return Info(kind: .dls, versionMajor: 0, versionMinor: 0, name: nil, presets: [], sampleCount: 0,
                        hasCompressedSamples: false, sampleDataBytes: 0)
        }
        guard form == Data("sfbk".utf8) else {
            throw SoundEngineError.unsupportedSoundBank("Unknown RIFF type “\(String(decoding: form, as: UTF8.self))”.")
        }

        var info = Info(kind: .soundFont2, versionMajor: 0, versionMinor: 0, name: nil, presets: [], sampleCount: 0,
                        hasCompressedSamples: false, sampleDataBytes: 0)
        var sawPdta = false
        var offset = 12
        while offset + 8 <= fileSize {
            try? handle.seek(toOffset: UInt64(offset))
            guard let ch = try? handle.read(upToCount: 8), ch.count == 8 else { break }
            let id = String(decoding: ch.prefix(4), as: UTF8.self)
            let length = Int(ch.u32(at: 4))
            let bodyStart = offset + 8
            guard length >= 0, bodyStart + length <= fileSize else {
                throw SoundEngineError.unsupportedSoundBank("Damaged section “\(id)” (length outside the file).")
            }
            if id == "LIST" && length >= 4 {
                guard let kindData = try? handle.read(upToCount: 4), kindData.count == 4 else { break }
                let listKind = String(decoding: kindData, as: UTF8.self)
                switch listKind {
                case "INFO", "pdta":
                    // Both blocks are small (few KB); nevertheless, limit them so that a manipulated file
                    // does not trigger a massive read operation.
                    guard length <= 64 * 1024 * 1024, let body = try? handle.read(upToCount: length - 4),
                          body.count == length - 4 else {
                        throw SoundEngineError.unsupportedSoundBank("Section “\(listKind)” unreadable.")
                    }
                    if listKind == "INFO" { parseInfo(body, into: &info) } else { try parsePdta(body, into: &info); sawPdta = true }
                case "sdta":
                    info.sampleDataBytes = length - 4
                default:
                    break
                }
            }
            offset = bodyStart + length + (length & 1)
        }
        guard sawPdta else { throw SoundEngineError.unsupportedSoundBank("Preset data (pdta) is missing.") }
        return info
    }

    /// Throws an error if the file would endanger the sampler (SF3, compressed samples) or does not contain a
    /// preset.
    @discardableResult
    public static func validateForSampler(url: URL) throws -> Info {
        let info = try inspect(url: url)
        guard info.kind == .soundFont2 else { return info }
        if info.versionMajor >= 3 {
            throw SoundEngineError.unsupportedSoundBank(
                "SF3 file (version \(info.versionMajor).\(info.versionMinor)) – the Apple sampler only supports SF2. Please convert it to SF2 first.")
        }
        if info.hasCompressedSamples {
            throw SoundEngineError.unsupportedSoundBank("The file contains compressed (Ogg) samples – only uncompressed SF2 is allowed.")
        }
        if info.presets.isEmpty {
            throw SoundEngineError.unsupportedSoundBank("The file contains no instrument (preset).")
        }
        return info
    }

    private static func parseInfo(_ body: Data, into info: inout Info) {
        forEachChunk(body) { id, chunk in
            switch id {
            case "ifil" where chunk.count >= 4:
                info.versionMajor = Int(chunk.u16(at: 0))
                info.versionMinor = Int(chunk.u16(at: 2))
            case "INAM":
                info.name = chunk.cString()
            default:
                break
            }
        }
    }

    private static func parsePdta(_ body: Data, into info: inout Info) throws {
        var sawShdr = false
        forEachChunk(body) { id, chunk in
            switch id {
            case "phdr":
                // 38 bytes per preset, the last entry is the terminator "EOP".
                let n = chunk.count / 38
                guard n >= 1 else { return }
                for i in 0..<(n - 1) {
                    let rec = chunk.subdata(in: (i * 38)..<(i * 38 + 38))
                    info.presets.append(Preset(name: rec.subdata(in: 0..<20).cString(),
                                               bank: Int(rec.u16(at: 22)), program: Int(rec.u16(at: 20))))
                }
            case "shdr":
                sawShdr = true
                // 46 bytes per sample; sampleType is at byte 44 (bit 0x10 = Ogg/Vorbis in SF3).
                let n = chunk.count / 46
                guard n >= 1 else { return }
                info.sampleCount = n - 1
                for i in 0..<(n - 1) where chunk.u16(at: i * 46 + 44) & 0x10 != 0 {
                    info.hasCompressedSamples = true
                }
            default:
                break
            }
        }
        if !sawShdr { throw SoundEngineError.unsupportedSoundBank("Sample directory (shdr) is missing.") }
    }

    private static func forEachChunk(_ data: Data, _ body: (String, Data) -> Void) {
        var o = 0
        while o + 8 <= data.count {
            let id = String(decoding: data.subdata(in: o..<(o + 4)), as: UTF8.self)
            let len = Int(data.u32(at: o + 4))
            let start = o + 8
            guard start + len <= data.count else { return }
            body(id, data.subdata(in: start..<(start + len)))
            o = start + len + (len & 1)
        }
    }
}

extension Data {
    /// Little-endian reading with range checking (0 for too short data instead of crash).
    func u32(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        let b = startIndex + offset
        return UInt32(self[b]) | UInt32(self[b + 1]) << 8 | UInt32(self[b + 2]) << 16 | UInt32(self[b + 3]) << 24
    }

    func u16(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        let b = startIndex + offset
        return UInt16(self[b]) | UInt16(self[b + 1]) << 8
    }

    func cString() -> String {
        let bytes = prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}
