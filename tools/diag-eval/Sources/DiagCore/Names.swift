import Foundation
import MusicCore

/// Note names as in the app (`PitchLabel` in the app target): English, scientific octave (C4 = Middle C),
/// exclusively via `PitchNaming.standard` (docs/GLOSSARY.md).
public enum PitchLabel {
    public static func name(_ midi: Int, withOctave: Bool = true) -> String {
        PitchNaming.standard.name(SpelledPitch.spelling(forMIDI: midi), withOctave: withOctave)
    }

    public static func names(_ midis: some Sequence<Int>) -> String {
        let list = midis.sorted().map { name($0) }
        return list.isEmpty ? "–" : list.joined(separator: " ")
    }

    /// Distance in half steps with interval name (`Interval.displayName`) and - where applicable - the number
    /// of the partial, e.g. “+19 (Octave + Perfect Fifth, partial 3)”.
    public static func interval(_ semitones: Int) -> String {
        guard semitones != 0 else { return "±0" }
        let sign = semitones > 0 ? "+" : "−"
        let n = abs(semitones)
        let octaves = n / 12, rest = n % 12
        let restName = Interval(rawValue: rest)?.displayName ?? "\(rest)"
        var name: String
        switch (octaves, rest) {
        case (0, _): name = restName
        case (1, 0): name = "Octave"
        case (_, 0): name = "\(octaves) Octaves"
        case (1, _): name = "Octave + \(restName)"
        default: name = "\(octaves) Octaves + \(restName)"
        }
        if semitones > 0, let h = partialNumber(semitones) { name += ", partial \(h)" }
        return "\(sign)\(n) (\(name))"
    }

    /// partial (2…16), whose distance to the root note is rounded to `semitones` Half Steps.
    public static func partialNumber(_ semitones: Int) -> Int? {
        (2...16).first { Int((12 * log2(Double($0))).rounded()) == semitones }
    }
}

/// Numbers for the Markdown report (German decimal point).
public enum Fmt {
    public static func num(_ x: Double, _ digits: Int = 2) -> String {
        guard x.isFinite else { return "–" }
        let text = String(format: "%.\(digits)f", x)
        // No “-0.00”; a real minus sign as in the rest of the report.
        if text.hasPrefix("-"), text.dropFirst().allSatisfy({ $0 == "0" || $0 == "." }) { return String(text.dropFirst()) }
        return text.replacingOccurrences(of: "-", with: "−")
    }

    public static func num(_ x: Float, _ digits: Int = 2) -> String { num(Double(x), digits) }

    public static func opt(_ x: Double?, _ digits: Int = 2) -> String { x.map { num($0, digits) } ?? "–" }

    public static func pct(_ x: Double) -> String { x.isFinite ? "\(Int((x * 100).rounded()))%" : "–" }

    public static func secs(_ x: Double?) -> String { x.map { num($0, 2) + " s" } ?? "–" }

    public static func ms(_ x: Double) -> String { x.isFinite ? "\(Int(x.rounded())) ms" : "–" }

    /// Entire dB with sign; 0 without sign.
    public static func db(_ x: Float?) -> String {
        guard let x, x.isFinite else { return "–" }
        let r = Int(x.rounded())
        return r == 0 ? "0" : (r > 0 ? "+\(r)" : "−\(-r)")
    }

    /// Line of a Markdown table (pipe characters in the content are replaced).
    public static func row(_ cells: [String]) -> String {
        "| " + cells.map { $0.replacingOccurrences(of: "|", with: "/") }.joined(separator: " | ") + " |"
    }

    public static func header(_ cells: [String]) -> String {
        row(cells) + "\n" + "|" + String(repeating: "---|", count: cells.count)
    }
}
