import Foundation

/// Base note value (whole to 64ths).
public enum BaseValue: Int, CaseIterable, Codable, Sendable {
    case whole = 1, half = 2, quarter = 4, eighth = 8, sixteenth = 16, thirtySecond = 32, sixtyFourth = 64

    /// Fraction of a whole note.
    public var fraction: Fraction { Fraction(1, rawValue) }

    /// Number of flags/beams.
    public var flagCount: Int {
        switch self {
        case .whole, .half, .quarter: return 0
        case .eighth: return 1
        case .sixteenth: return 2
        case .thirtySecond: return 3
        case .sixtyFourth: return 4
        }
    }

    public var hasStem: Bool { self != .whole }

    /// Display name according to the glossary, for example, "Quarter Note".
    public var displayName: String {
        switch self {
        case .whole: return "Whole Note"
        case .half: return "Half Note"
        case .quarter: return "Quarter Note"
        case .eighth: return "Eighth Note"
        case .sixteenth: return "Sixteenth Note"
        case .thirtySecond: return "Thirty-Second Note"
        case .sixtyFourth: return "Sixty-Fourth Note"
        }
    }

    /// Name of the appropriate break, for example, "Quarter Rest".
    public var restName: String { displayName.replacingOccurrences(of: " Note", with: " Rest") }

    /// Deprecated: same as `displayName`.
}

/// Tuplet ratio, e.g., triplet = 3 in the space of 2.
public struct Tuplet: Hashable, Codable, Sendable {
    public var actual: Int
    public var normal: Int
    public init(actual: Int, normal: Int) { self.actual = actual; self.normal = normal }
    public static let triplet = Tuplet(actual: 3, normal: 2)
}

/// Noted note value: base value + points + optional tuple.
public struct NoteValue: Hashable, Codable, Sendable, CustomStringConvertible {
    public var base: BaseValue
    public var dots: Int
    public var tuplet: Tuplet?

    public init(_ base: BaseValue, dots: Int = 0, tuplet: Tuplet? = nil) {
        self.base = base
        self.dots = dots
        self.tuplet = tuplet
    }

    /// Sound duration in whole notes.
    public var duration: Fraction {
        var d = base.fraction
        var add = base.fraction
        for _ in 0..<dots {
            add = add / 2
            d += add
        }
        if let t = tuplet { d = d * Fraction(t.normal, t.actual) }
        return d
    }

    /// Advertisement name according to the glossary, e.g., "Dotted Half Note", "Eighth Note (3:2)".
    public var description: String {
        let dotted = dots == 1 ? "Dotted " : dots == 2 ? "Double-Dotted " : dots > 2 ? "\(dots)× Dotted " : ""
        return "\(dotted)\(base.displayName)\(tuplet.map { " (\($0.actual):\($0.normal))" } ?? "")"
    }

    public static let whole = NoteValue(.whole)
    public static let half = NoteValue(.half)
    public static let quarter = NoteValue(.quarter)
    public static let eighth = NoteValue(.eighth)
    public static let sixteenth = NoteValue(.sixteenth)

    /// Splits any duration into notatable values (without tuplets), largest first. Needed when quantizing and
    /// when splitting at bar lines.
    public static func decompose(_ duration: Fraction, allowDots: Bool = true) -> [NoteValue] {
        var rest = duration
        var result: [NoteValue] = []
        let candidates: [NoteValue] = BaseValue.allCases.flatMap { base -> [NoteValue] in
            allowDots ? [NoteValue(base, dots: 2), NoteValue(base, dots: 1), NoteValue(base)] : [NoteValue(base)]
        }.sorted { $0.duration > $1.duration }
        while rest > .zero {
            guard let v = candidates.first(where: { $0.duration <= rest }) else { break }
            result.append(v)
            rest -= v.duration
        }
        return result
    }

    /// Exact note value for a duration, if possible (including trills).
    public static func exact(_ duration: Fraction) -> NoteValue? {
        for base in BaseValue.allCases {
            for dots in 0...2 {
                let v = NoteValue(base, dots: dots)
                if v.duration == duration { return v }
                let t = NoteValue(base, dots: dots, tuplet: .triplet)
                if t.duration == duration { return t }
            }
        }
        return nil
    }
}
