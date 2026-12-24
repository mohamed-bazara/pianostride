import CoreGraphics
import Foundation
import MusicCore

public extension LayoutResult {
    /// Gliding position bar for a running playback or a play-along game: the x position follows the time,
    /// without jumps at bar lines.
    ///
    /// Why not `cursor(atPosition:)`? It only interpolates within a measure—from the first note to the right
    /// bar line. When changing time signatures, it jumps from the bar line to the first note of the next
    /// measure, and it doesn't exist at all before the first note (Earlier versions, Rhythm: "spawns out of
    /// nowhere at the first note ... jumps directly to the first note of the second after the first
    /// section"). Here, the path connects all note columns across the bar line; it reaches each note exactly
    /// at its intended position.
    ///
    /// Uniform: The neume does not assign notes on a time-proportional basis (a half note is wider than a
    /// quarter note, but not twice as wide). Straight pieces from note to note would therefore have a tempo
    /// change in the beam at every note. The path is a monotone cubic curve (Fritsch–Butland/PCHIP) through
    /// the note spaces: it corresponds to each note at its intended use, changes the speed only slightly, and
    /// never goes backward.
    ///
    /// - Parameters:
    ///   - Position: musical position in full notes; negative = before the start (count-in).
    ///   - leadIn: Length of the introduction in whole notes (e.g., a count-in measures). In the
    ///     introduction, the bar runs from the end of the system head (behind the clef and time signature,
    ///     not through them) to the first note. 0 = no introduction, the bar waits at the first note.
    /// - Returns: `nil` only for a layout without systems. Before the scrollbar, the bar is at the beginning;
    ///   after the end, it is at the right edge of the last measure.
    ///
    /// When switching systems, the bar runs to the end of the line and resumes in the next line behind the
    /// system header; the time between the last note of the line and the first of the next one is divided
    /// accordingly after the two distances traveled (no jump within a line).
    func sweepCursor(atPosition position: Double, leadIn: Double = 0) -> CursorPosition? {
        SweepPath(layout: self, leadIn: leadIn).cursor(atPosition: position)
    }
}

/// The fully calculated path from `LayoutResult.sweepCursor` – build it once per layout and reuse it for each
/// image. For large pieces (many systems, ~30 images/s), it would otherwise be expensive to look up the
/// support points from all columns together at every position tick.
public struct SweepPath: Sendable {
    /// Outline in full notes, with which the path was built.
    public let leadIn: Double
    let chains: [SweepChain]
    /// Per system: Side and vertical extension of the beam.
    private let frames: [Int: SystemSpan]

    private struct SystemSpan: Sendable {
        var page: Int
        var top: CGFloat
        var bottom: CGFloat
    }

    public init(layout: LayoutResult, leadIn: Double = 0) {
        self.leadIn = leadIn
        chains = layout.sweepChains(leadIn: leadIn)
        var f: [Int: SystemSpan] = [:]
        for sys in layout.systems {
            f[sys.index] = SystemSpan(page: sys.pageIndex, top: sys.staffFrames.first?.minY ?? sys.frame.minY,
                                      bottom: sys.staffFrames.last?.maxY ?? sys.frame.maxY)
        }
        frames = f
    }

    /// Bar for the musical position `position` (full notes); behavior like `sweepCursor`.
    public func cursor(atPosition position: Double) -> CursorPosition? {
        guard let first = chains.first, let last = chains.last,
              let start = first.points.first, let end = last.points.last else { return nil }
        let point: (system: Int, x: CGFloat)
        if position <= start.t {
            point = (first.system, start.x)
        } else if position >= end.t {
            point = (last.system, end.x)
        } else if let chain = chain(containing: position) {
            point = (chain.system, chain.x(at: position))
        } else {
            point = (last.system, end.x)
        }
        guard let sys = frames[point.system] else { return nil }
        return CursorPosition(systemIndex: point.system, pageIndex: sys.page, x: point.x,
                              top: sys.top, bottom: sys.bottom)
    }

    /// The first piece whose end is not before `t` (binary search; the pieces are sorted chronologically).
    private func chain(containing t: Double) -> SweepChain? {
        var lo = 0, hi = chains.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if t <= (chains[mid].points.last?.t ?? -.infinity) { hi = mid } else { lo = mid + 1 }
        }
        return lo < chains.count ? chains[lo] : nil
    }
}

/// A connected piece of the cursor path within one system: support points (x, time) in time order with slopes
/// for the monotone cubic interpolation.
struct SweepChain: Sendable {
    struct Point: Sendable, Equatable {
        var x: CGFloat
        var t: Double
    }

    let system: Int
    private(set) var points: [Point] = []
    /// dx/dt at the support points (after `finish()`).
    private(set) var slopes: [Double] = []

    init(system: Int) { self.system = system }

    /// Attach point; at the same time as the last one, it replaces it (the later location applies).
    mutating func append(x: CGFloat, t: Double) {
        if let last = points.last, t <= last.t + 1e-12 {
            points[points.count - 1] = Point(x: max(last.x, x), t: last.t)
        } else {
            points.append(Point(x: x, t: t))
        }
    }

    /// Steepening according to Fritsch–Butland: at interior points the weighted harmonic mean of the
    /// neighboring secants (at most three times the smaller ⇒ monotonic), at the endpoints the secant.
    mutating func finish() {
        let n = points.count
        guard n >= 2 else { slopes = Array(repeating: 0, count: n); return }
        var h: [Double] = [], d: [Double] = []
        for k in 0..<(n - 1) {
            let dt = points[k + 1].t - points[k].t
            h.append(dt)
            d.append(Double(points[k + 1].x - points[k].x) / dt)
        }
        var m = Array(repeating: 0.0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        if n > 2 {
            for k in 1..<(n - 1) {
                guard d[k - 1] > 0, d[k] > 0 else { m[k] = 0; continue }
                let w1 = 2 * h[k] + h[k - 1], w2 = h[k] + 2 * h[k - 1]
                m[k] = (w1 + w2) / (w1 / d[k - 1] + w2 / d[k])
            }
        }
        slopes = m
    }

    /// x at time `t` (inside the piece; outside on the edge).
    func x(at t: Double) -> CGFloat {
        guard let first = points.first, let last = points.last else { return 0 }
        if t <= first.t || points.count < 2 { return first.x }
        if t >= last.t { return last.x }
        // Segment k with points[k].t < t <= points[k+1].t (binary search, long lines).
        var lo = 0, hi = points.count - 2
        while lo < hi {
            let mid = (lo + hi) / 2
            if t > points[mid + 1].t { lo = mid + 1 } else { hi = mid }
        }
        let k = lo
        let a = points[k], b = points[k + 1]
        let hk = b.t - a.t
        let s = (t - a.t) / hk
        let s2 = s * s, s3 = s2 * s
        let h00 = 2 * s3 - 3 * s2 + 1, h10 = s3 - 2 * s2 + s
        let h01 = -2 * s3 + 3 * s2, h11 = s3 - s2
        let x = h00 * Double(a.x) + h10 * hk * slopes[k] + h01 * Double(b.x) + h11 * hk * slopes[k + 1]
        // Rounding must not extend beyond the support points (monotony remains visible exactly).
        return CGFloat(min(max(x, Double(a.x)), Double(b.x)))
    }
}

extension LayoutResult {
    /// The cursor path: a contiguous piece for each system (the basis of `sweepCursor`).
    func sweepChains(leadIn: Double = 0) -> [SweepChain] {
        struct Anchor { var system: Int; var x: CGFloat; var t: Double }
        let ordered = systems.sorted { $0.index < $1.index }
        var anchors: [Anchor] = []
        for sys in ordered {
            for slot in sys.measures {
                let cols = sys.columns.filter { $0.measureIndex == slot.measureIndex }.sorted { $0.offset < $1.offset }
                if cols.isEmpty {
                    anchors.append(Anchor(system: sys.index, x: slot.contentStartX, t: slot.offset.doubleValue))
                } else {
                    for c in cols { anchors.append(Anchor(system: sys.index, x: c.x, t: c.offset.doubleValue)) }
                }
            }
        }
        guard let a0 = anchors.first, let firstSystem = ordered.first else { return [] }
        func end(of system: Int) -> (x: CGFloat, t: Double)? {
            guard let slot = ordered.first(where: { $0.index == system })?.measures.last else { return nil }
            return (slot.endX, (slot.offset + slot.duration).doubleValue)
        }
        func entry(of system: Int) -> CGFloat? {
            ordered.first(where: { $0.index == system })?.measures.first?.startX
        }

        var chains: [SweepChain] = []
        var chain = SweepChain(system: a0.system)
        if leadIn > 0 {
            let left = firstSystem.measures.first?.contentStartX
                ?? firstSystem.staffFrames.first?.minX ?? firstSystem.frame.minX
            chain.append(x: min(left, a0.x), t: a0.t - leadIn)
        }
        chain.append(x: a0.x, t: a0.t)
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            if a.system == b.system {
                chain.append(x: b.x, t: b.t)
                continue
            }
            // System break: until the end of the line, then from the system head of the next line.
            let lineEnd = max(end(of: a.system)?.x ?? a.x, a.x)
            let lineStart = min(entry(of: b.system) ?? b.x, b.x)
            let d1 = Double(lineEnd - a.x), d2 = Double(b.x - lineStart)
            let share = d1 + d2 > 0 ? d1 / (d1 + d2) : 0.5
            let split = a.t + (b.t - a.t) * share
            chain.append(x: lineEnd, t: split)
            chain.finish()
            chains.append(chain)
            chain = SweepChain(system: b.system)
            chain.append(x: lineStart, t: split)
            chain.append(x: b.x, t: b.t)
        }
        if let z = anchors.last, let e = end(of: z.system), e.t > z.t {
            chain.append(x: max(z.x, e.x), t: e.t)
        }
        chain.finish()
        chains.append(chain)
        return chains
    }
}
