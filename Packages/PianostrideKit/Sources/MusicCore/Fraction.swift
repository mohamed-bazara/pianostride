import Foundation

/// Exact rational number for musical time (in whole notes).
///
/// Why no `Double` time axis? Checking measure totals, triplets and quantization need exact arithmetic: 3 ×
/// (1/12) must be exactly 1/4, otherwise validation and bar line logic report phantom errors. Seconds/beats
/// as `Double` only appear in the playback timeline.
public struct Fraction: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public private(set) var numerator: Int
    public private(set) var denominator: Int

    public init(_ numerator: Int, _ denominator: Int = 1) {
        precondition(denominator != 0, "Denominator must not be 0")
        let sign = denominator < 0 ? -1 : 1
        let g = Fraction.gcd(abs(numerator), abs(denominator))
        self.numerator = sign * numerator / max(g, 1)
        self.denominator = sign * denominator / max(g, 1)
    }

    public static let zero = Fraction(0)
    public static let one = Fraction(1)

    public var doubleValue: Double { Double(numerator) / Double(denominator) }
    public var isZero: Bool { numerator == 0 }
    public var description: String { denominator == 1 ? "\(numerator)" : "\(numerator)/\(denominator)" }

    /// Nearest fraction with the given denominator (for quantization).
    public static func nearest(to value: Double, denominator: Int) -> Fraction {
        Fraction(Int((value * Double(denominator)).rounded()), denominator)
    }

    static func gcd(_ a: Int, _ b: Int) -> Int {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }

    public static func + (l: Fraction, r: Fraction) -> Fraction {
        Fraction(l.numerator * r.denominator + r.numerator * l.denominator, l.denominator * r.denominator)
    }
    public static func - (l: Fraction, r: Fraction) -> Fraction {
        Fraction(l.numerator * r.denominator - r.numerator * l.denominator, l.denominator * r.denominator)
    }
    public static func * (l: Fraction, r: Fraction) -> Fraction {
        Fraction(l.numerator * r.numerator, l.denominator * r.denominator)
    }
    public static func / (l: Fraction, r: Fraction) -> Fraction {
        Fraction(l.numerator * r.denominator, l.denominator * r.numerator)
    }
    public static func * (l: Fraction, r: Int) -> Fraction { Fraction(l.numerator * r, l.denominator) }
    public static func / (l: Fraction, r: Int) -> Fraction { Fraction(l.numerator, l.denominator * r) }
    public static func += (l: inout Fraction, r: Fraction) { l = l + r }
    public static func -= (l: inout Fraction, r: Fraction) { l = l - r }
    public static prefix func - (f: Fraction) -> Fraction { Fraction(-f.numerator, f.denominator) }

    public static func < (l: Fraction, r: Fraction) -> Bool {
        l.numerator * r.denominator < r.numerator * l.denominator
    }

    // Codable as a compact string "3/8" so that content files remain readable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { self.init(i); return }
        let s = try c.decode(String.self)
        let parts = s.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let n = parts.first ?? nil else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid fraction: \(s)")
        }
        let d = parts.count > 1 ? (parts[1] ?? 1) : 1
        self.init(n, d)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
