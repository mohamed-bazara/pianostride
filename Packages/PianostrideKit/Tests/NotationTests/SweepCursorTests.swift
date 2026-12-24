import CoreGraphics
import Foundation
import MusicCore
import Testing
@testable import Notation

/// Sliding position bar (Rhythm, earlier versions: the bar appeared only at the first note and jumped at the
/// bar line to the first note of the next measure).
@Suite("Sweeping cursor")
struct SweepCursorTests {
    static let twoBars = TestScore.make(staves: [.init(.treble, nil, "B4/4 B4/4 B4/2 | B4/2 B4/8 B4/8 B4/4")])

    private func layout(width: CGFloat = 700, measuresPerSystem: Int? = nil) -> LayoutResult {
        var o = LayoutOptions.snippet
        o.width = width
        o.measuresPerSystem = measuresPerSystem
        return NotationLayout.layout(score: Self.twoBars, options: o)
    }

    @Test func hitsEveryNoteAtItsOnset() throws {
        let l = layout()
        try #require(l.systems.count == 1)
        for col in l.systems[0].columns {
            let c = try #require(l.sweepCursor(atPosition: col.offset.doubleValue, leadIn: 1))
            #expect(abs(c.x - col.x) < 0.01, "column \(col.offset)")
        }
    }

    /// The lead-in starts after the head of the system – not through clef and time signature.
    @Test func leadInStartsAfterTheSystemHeader() throws {
        let l = layout()
        let sys = l.systems[0]
        let firstNote = try #require(sys.columns.min { $0.offset < $1.offset }).x
        let left = try #require(sys.measures.first).contentStartX
        #expect(left > (try #require(sys.staffFrames.first).minX))
        #expect(left < firstNote)
        let start = try #require(l.sweepCursor(atPosition: -1, leadIn: 1))
        #expect(abs(start.x - left) < 0.01)
        let half = try #require(l.sweepCursor(atPosition: -0.5, leadIn: 1))
        #expect(half.x > left + (firstNote - left) * 0.3 && half.x < left + (firstNote - left) * 0.7)
        // Before the lead-in it stays at the start; without a lead-in it waits at the first note.
        #expect(abs((l.sweepCursor(atPosition: -3, leadIn: 1)?.x ?? 0) - left) < 0.01)
        #expect(abs((l.sweepCursor(atPosition: -0.5)?.x ?? 0) - firstNote) < 0.01)
    }

    /// Over the bar line without jump: In small intervals, x changes only slightly, and x grows continuously.
    @Test func crossesBarLinesWithoutJumping() throws {
        let l = layout()
        let sys = l.systems[0]
        let barline = try #require(sys.measures.first).endX
        let step = 1.0 / 400
        var previous = try #require(l.sweepCursor(atPosition: -1, leadIn: 1)).x
        var maxStep: CGFloat = 0
        var crossed = false
        var t = -1 + step
        while t <= 2 {
            let x = try #require(l.sweepCursor(atPosition: t, leadIn: 1)).x
            #expect(x >= previous - 0.001, "backwards at \(t)")
            maxStep = max(maxStep, x - previous)
            if previous < barline && x >= barline { crossed = true }
            previous = x
            t += step
        }
        #expect(crossed)
        // Largest step ever 1/400 whole note: small compared to the width (no jump to the next note).
        #expect(maxStep < 8, "largest step \(maxStep)")
        // Just before the second measure, the beam is already positioned between the last note and the first
        // note of measure 2 - that is, also at/behind the bar line, not held in front of it.
        let lastOfBar1 = try #require(sys.columns.filter { $0.measureIndex == 0 }.max { $0.offset < $1.offset }).x
        let firstOfBar2 = try #require(sys.columns.filter { $0.measureIndex == 1 }.min { $0.offset < $1.offset }).x
        let nearBar = try #require(l.sweepCursor(atPosition: 0.99, leadIn: 1)).x
        #expect(nearBar > lastOfBar1 && nearBar < firstOfBar2)
    }

    /// Even: the speed changes only gently – no change of tempo of the bar at the notes either (notes are not
    /// spaced proportionally to time).
    @Test func speedChangesSmoothly() throws {
        let l = layout()
        let step = 1.0 / 800
        var xs: [CGFloat] = []
        var t = -1.0
        while t <= 2 {
            xs.append(try #require(l.sweepCursor(atPosition: t, leadIn: 1)).x)
            t += step
        }
        let dx = zip(xs.dropFirst(), xs).map { $0 - $1 }
        let maxChange = zip(dx.dropFirst(), dx).map { abs($0 - $1) }.max() ?? 0
        let meanStep = (xs.last! - xs.first!) / CGFloat(dx.count)
        // From step to step, at most a small fraction of the average step width.
        #expect(maxChange < meanStep * 0.1, "speed jump \(maxChange) at step \(meanStep)")
        #expect(dx.allSatisfy { $0 >= -0.001 })
    }

    @Test func endsAtTheFinalBarLine() throws {
        let l = layout()
        let end = try #require(l.systems[0].measures.last).endX
        #expect(abs((l.sweepCursor(atPosition: 2)?.x ?? 0) - end) < 0.01)
        #expect(abs((l.sweepCursor(atPosition: 5)?.x ?? 0) - end) < 0.01)
    }

    @Test func wrapsCleanlyToTheNextSystem() throws {
        let l = layout(width: 360, measuresPerSystem: 1)
        try #require(l.systems.count == 2)
        let lastOfLine1 = try #require(l.systems[0].columns.max { $0.offset < $1.offset })
        let firstOfLine2 = try #require(l.systems[1].columns.min { $0.offset < $1.offset })
        // After the last note of the line it moves on toward the end of line 1.
        let before = try #require(l.sweepCursor(atPosition: lastOfLine1.offset.doubleValue + 0.05))
        #expect(before.systemIndex == 0 && before.x > lastOfLine1.x)
        // Never backwards within each line.
        var last: (system: Int, x: CGFloat)?
        for i in 0...400 {
            let c = try #require(l.sweepCursor(atPosition: Double(i) / 200))
            if let p = last, p.system == c.systemIndex { #expect(c.x >= p.x - 0.001) }
            if let p = last { #expect(c.systemIndex >= p.system) }
            last = (c.systemIndex, c.x)
        }
        // At the use of the first note of the second line: right there.
        let at = try #require(l.sweepCursor(atPosition: firstOfLine2.offset.doubleValue))
        #expect(at.systemIndex == 1 && abs(at.x - firstOfLine2.x) < 0.01)
        // Just before: already in line 2, behind the system header.
        let justBefore = try #require(l.sweepCursor(atPosition: firstOfLine2.offset.doubleValue - 0.001))
        #expect(justBefore.systemIndex == 1)
        #expect(justBefore.x >= (l.systems[1].measures.first?.startX ?? 0) - 0.01 && justBefore.x <= firstOfLine2.x)
        // The system configuration is correct (beams in the correct row).
        #expect(at.top >= l.systems[1].frame.minY - 0.01)
    }

    /// Players/listeners now use the sliding bar. Full piano score (grand staff, multiple systems,
    /// screen options such as `NotationView`): At each bar line within a line, x changes by ±1e-3; whole
    /// notes change only by a few points—the old `cursor(atPosition:)` jumped there from the bar line to the
    /// first note of the new measure.
    @Test func grandStaffMeasureBoundariesDoNotJump() throws {
        let rh = Array(repeating: "C5/4 E5/4 G5/2", count: 12).joined(separator: " | ")
        let lh = Array(repeating: "C3/2 G2/2", count: 12).joined(separator: " | ")
        let score = TestScore.make(staves: [.init(.treble, nil, rh), .init(.bass, nil, lh)])
        var o = LayoutOptions.screen
        o.width = 800
        let l = NotationLayout.layout(score: score, options: o)
        try #require(l.systems.count >= 2)
        let path = SweepPath(layout: l)
        var checked = 0
        for sys in l.systems {
            for slot in sys.measures.dropFirst() {
                let t = slot.offset.doubleValue
                let a = try #require(path.cursor(atPosition: t - 1e-3))
                let b = try #require(path.cursor(atPosition: t + 1e-3))
                #expect(a.systemIndex == b.systemIndex)
                #expect(b.x >= a.x - 0.001 && b.x - a.x < 3, "Measure \(slot.measureIndex): \(a.x) → \(b.x)")
                // The intermediate path provides the same as `sweepCursor`.
                #expect(abs((l.sweepCursor(atPosition: t + 1e-3)?.x ?? 0) - b.x) < 0.001)
                checked += 1
            }
        }
        #expect(checked >= 8)
        // Counterexample: The old cursor jumps here (so that the test really covers the error).
        let slot = try #require(l.systems[0].measures.dropFirst().first)
        let oldA = try #require(l.cursor(atPosition: slot.offset.doubleValue - 1e-3)).x
        let oldB = try #require(l.cursor(atPosition: slot.offset.doubleValue + 1e-3)).x
        #expect(abs(oldB - oldA) > 3)
    }
}
