import CoreGraphics
import Foundation
import MusicCore

/// Geometry of a keyboard (on-screen keyboard, falling notes lanes, “heard” display).
///
/// Coordinates as in the score: points, y grows DOWNWARDS, the keys start at the top at `origin.y` (the black
/// keys sit there too).
///
/// Proportions based on a real keyboard (white 23.5 × 150 mm, black ≈ 13.7 × 95 mm): black keys are 58% as
/// wide and 63% as long as white ones. They are NOT centered on the joint between two white keys, but are
/// offset outward as on a real instrument: the C–E group (3 white keys) is divided into 5 equal parts, and
/// the F–H group (4 white keys) into 7, and each black key is centered on its own part. The simple
/// center-on-the-joint variant has been discarded: it looks childish, and above all, falling notes do not
/// land where the finger rests on the real key.
public struct KeyboardGeometry: Sendable, Equatable {
    /// A key with its rectangle.
    public struct Key: Sendable, Equatable, Identifiable {
        public var midi: Int
        public var isBlack: Bool
        public var frame: CGRect
        public var id: Int { midi }
    }

    /// Actual area. If the desired area starts or ends on a black key, it is expanded to the next white key —
    /// there is no half black key on the edge on any instrument.
    public let range: ClosedRange<Int>
    public let origin: CGPoint
    public let size: CGSize
    public let whiteKeyWidth: CGFloat
    public let blackKeyWidth: CGFloat
    public let blackKeyHeight: CGFloat
    public let whiteKeys: [Key]
    public let blackKeys: [Key]
    private let framesByMIDI: [Int: CGRect]

    /// Percentage of black keys to white keys in the width or length of the keyboard (real piano).
    public static let blackWidthRatio: CGFloat = 0.58
    public static let blackHeightRatio: CGFloat = 0.63

    /// - Parameters:
    ///   - range: MIDI range (default: PSR-F52, C2–C7 = 36…96).
    ///   - width, height: total size in points; negative values count as 0.
    ///   - Origin: top left corner.
    public init(range: ClosedRange<Int> = KeyboardRange.range, width: CGFloat, height: CGFloat,
                origin: CGPoint = .zero, blackHeightRatio: CGFloat = KeyboardGeometry.blackHeightRatio) {
        var lo = max(0, range.lowerBound)
        var hi = min(127, max(lo, range.upperBound))
        if KeyboardRange.isBlackKey(lo) { lo -= 1 }
        if KeyboardRange.isBlackKey(hi) { hi = min(127, hi + 1) }
        self.range = lo...hi
        self.origin = origin
        let w = max(0, width)
        let h = max(0, height)
        size = CGSize(width: w, height: h)

        let whiteMIDIs = (lo...hi).filter { !KeyboardRange.isBlackKey($0) }
        let ww = whiteMIDIs.isEmpty ? 0 : w / CGFloat(whiteMIDIs.count)
        whiteKeyWidth = ww
        blackKeyWidth = ww * Self.blackWidthRatio
        blackKeyHeight = h * min(1, max(0, blackHeightRatio))

        var whites: [Key] = []
        var whiteLeft: [Int: CGFloat] = [:]
        for (i, m) in whiteMIDIs.enumerated() {
            let x = origin.x + CGFloat(i) * ww
            whiteLeft[m] = x
            whites.append(Key(midi: m, isBlack: false, frame: CGRect(x: x, y: origin.y, width: ww, height: h)))
        }
        var blacks: [Key] = []
        for m in lo...hi where KeyboardRange.isBlackKey(m) {
            // In the middle of the black key relative to the beginning of its group (C or F), in white key
            // spacing.
            let pc = ((m % 12) + 12) % 12
            let groupStart = pc < 5 ? m - pc : m - (pc - 5)
            guard let gx = whiteLeft[groupStart] ?? whiteLeft[m - 1].map({ $0 - Self.relativeCenter(pc - 1) * ww })
            else { continue }
            let center = gx + Self.relativeCenter(pc) * ww
            blacks.append(Key(midi: m, isBlack: true,
                              frame: CGRect(x: center - blackKeyWidth / 2, y: origin.y, width: blackKeyWidth,
                                            height: blackKeyHeight)))
        }
        whiteKeys = whites
        blackKeys = blacks
        var map: [Int: CGRect] = [:]
        for k in whites + blacks { map[k.midi] = k.frame }
        framesByMIDI = map
    }

    /// In the middle of a key relative to the group start (C or F) in white key spacing. For white keys, the
    /// center of the key; for black keys, the offset position (see Type document).
    static func relativeCenter(_ pitchClass: Int) -> CGFloat {
        switch pitchClass {
        case 0: return 0.5
        case 1: return 0.9      // // Cis: 2/5 of 3 white keys → 1.5 · 3/5
        case 2: return 1.5
        case 3: return 2.1      // // Dis: 4th fifth → 3.5 · 3/5
        case 4: return 2.5
        case 5: return 0.5
        case 6: return 6.0 / 7  // // Fis: 2/7 of 4 white keys → 1.5 · 4/7
        case 7: return 1.5
        case 8: return 2.0      // G♯: 4th seventh → 3.5 · 4/7
        case 9: return 2.5
        case 10: return 22.0 / 7 // A♯: 6th seventh → 5.5 · 4/7
        case 11: return 3.5
        default: return 0.5
        }
    }

    /// All keys, first the white ones (character order: black is on top).
    public var keys: [Key] { whiteKeys + blackKeys }

    public var frame: CGRect { CGRect(origin: origin, size: size) }

    public func contains(midi: Int) -> Bool { framesByMIDI[midi] != nil }

    /// Rectangle of a key (`nil` outside the area).
    public func frame(midi: Int) -> CGRect? { framesByMIDI[midi] }

    /// Horizontal center of a key (`nil` outside the range).
    public func centerX(midi: Int) -> CGFloat? { framesByMIDI[midi]?.midX }

    /// Visible part of a white key below the black (for labels).
    public func lowerWhiteFrame(midi: Int) -> CGRect? {
        guard let f = framesByMIDI[midi], !KeyboardRange.isBlackKey(midi) else { return nil }
        return CGRect(x: f.minX, y: f.minY + blackKeyHeight, width: f.width, height: f.height - blackKeyHeight)
    }

    /// Press under a dot. Press the black keys first because they are on top of the white ones.
    public func key(at point: CGPoint) -> Int? {
        for k in blackKeys where k.frame.contains(point) { return k.midi }
        guard point.y >= origin.y, point.y <= origin.y + size.height, whiteKeyWidth > 0 else { return nil }
        let i = Int(((point.x - origin.x) / whiteKeyWidth).rounded(.down))
        guard whiteKeys.indices.contains(i) else {
            // The right outer edge still belongs to the last key.
            if point.x == origin.x + size.width { return whiteKeys.last?.midi }
            return nil
        }
        return whiteKeys[i].midi
    }
}
