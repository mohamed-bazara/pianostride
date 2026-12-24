import Foundation

/// Deterministic random generator (SplitMix64) for planners and practice generators.
///
/// Why not `SystemRandomNumberGenerator` or the standard library helpers (`Int.random(in:using:)`,
/// `shuffled(using:)`)? The same seed must produce the same result on every Mac and after every Swift update
/// (tests, “repeat exercise,” weekly check). The standard library does not guarantee a permanent mapping from
/// random number → result; therefore, integer ranges, selection, and mixing are implemented here ourselves.
/// (Recognition has its own `SplitMix64` – the name is deliberately different so that modules that import
/// both do not encounter ambiguity.)
public struct SeededRandom: RandomNumberGenerator, Sendable, Hashable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniformly distributed in [0, 1).
    public mutating func nextDouble() -> Double {
        Double(next() >> 11) / Double(UInt64(1) << 53)
    }

    /// Distributed evenly in the closed area (without module distortion, by discarding).
    public mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(bitPattern: Int64(range.upperBound &- range.lowerBound)) &+ 1
        if span == 0 { return Int(bitPattern: UInt(next())) }  // full 64-bit range
        let limit = UInt64.max - (UInt64.max % span)
        var x = next()
        while x >= limit { x = next() }
        return range.lowerBound &+ Int(x % span)
    }

    /// `true` with probability `p`.
    public mutating func chance(_ p: Double) -> Bool { nextDouble() < p }

    /// Random element (nil for an empty collection).
    public mutating func pick<C: Collection>(_ items: C) -> C.Element? {
        guard !items.isEmpty else { return nil }
        let offset = nextInt(in: 0...(items.count - 1))
        return items[items.index(items.startIndex, offsetBy: offset)]
    }

    /// Weighted selection. Non-positive weights count as 0; if all are 0, the selection is made uniformly
    /// distributed (so that a incorrectly configured weight never produces "nothing").
    public mutating func pickWeighted<T>(_ items: [T], weight: (T) -> Double) -> T? {
        guard !items.isEmpty else { return nil }
        let weights = items.map { max(0, weight($0).isFinite ? weight($0) : 0) }
        let total = weights.reduce(0, +)
        guard total > 0 else { return pick(items) }
        var r = nextDouble() * total
        for (item, w) in zip(items, weights) {
            if r < w { return item }
            r -= w
        }
        return items.last
    }

    /// Fisher–Yates shuffle.
    public mutating func shuffle<T>(_ items: inout [T]) {
        guard items.count > 1 else { return }
        for i in stride(from: items.count - 1, to: 0, by: -1) {
            let j = nextInt(in: 0...i)
            if i != j { items.swapAt(i, j) }
        }
    }

    public mutating func shuffled<T>(_ items: [T]) -> [T] {
        var copy = items
        shuffle(&copy)
        return copy
    }

    /// Stable seed from a text (FNV-1a), e.g., from date + profile. `String.hashValue` is random per process
    /// and therefore unsuitable.
    public static func seed(from text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    /// Mixes a seed with another number (e.g., day number, task index).
    public static func combine(_ seed: UInt64, _ value: UInt64) -> UInt64 {
        var g = SeededRandom(seed: seed ^ (value &* 0x9E37_79B9_7F4A_7C15))
        return g.next()
    }
}
