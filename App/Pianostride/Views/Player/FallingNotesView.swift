import MusicCore
import Notation
import Practice
import SwiftUI

/// Falling notes ("as in piano videos") exactly above the on-screen keyboard.
///
/// Orientation: The view must be exactly as wide as the `PianoKeyboardView` below; both use
/// `KeyboardGeometry` over the same key area, so the bars hit the keys pixel-perfectly. Movement:
/// `TimelineView` only redraws at the display refresh rate during playback; time is drawn directly from
/// playback in tempo mode (no lagging behind the sound), and in wait mode, the view smoothly slides to the
/// next step (it jumps when "reduce movement" is selected).
struct FallingNotesView: View {
    var timeline: Timeline
    /// Notes of the unpracticed hand (pale, for orientation).
    var otherNotes: [TimelineNote] = []
    var highlights: [Int: HighlightKind] = [:]
    var tempoFactor: Double = 1
    var showNames = false
    var naming: PitchNaming = .standard
    /// Draw new with frame rate (only during gameplay).
    var animating = false
    /// Glide smoothly (waiting mode) instead of following the time source directly (tempo mode).
    var glide = false
    var range: ClosedRange<Int> = KeyboardRange.range
    /// Position in the piece (seconds, original tempo).
    var time: @MainActor () -> Double

    @Environment(\.colorScheme) private var scheme
    @ReduceMotion private var reduceMotion
    /// Settings → Display → Colorize hands.
    @AppStorage(SettingsKeys.colorByHand) private var colorByHand = true
    @State private var smoother = TimeSmoother()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animating)) { context in
            let target = time()
            let t = glide && animating && !reduceMotion ? smoother.value(toward: target, at: context.date) : smoother.snap(target)
            Canvas { ctx, size in draw(in: &ctx, size: size, time: t) }
        }
        .accessibilityElement()
        .accessibilityLabel("Falling Notes")
        .accessibilityValue(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let current = highlights.filter { $0.value == .current }.count
        return current > 0 ? "\(current) notes to play now" : ""
    }

    // MARK: Drawing

    private func draw(in ctx: inout GraphicsContext, size: CGSize, time t: Double) {
        guard size.width > 10, size.height > 10 else { return }
        let keyboard = KeyboardGeometry(range: range, width: size.width, height: 100, origin: CGPoint(x: 0, y: size.height))
        let area = CGRect(origin: .zero, size: size)
        // About three seconds of real waiting time visible - enough preview without rushing.
        let pps = max(60, size.height / 3)
        let geometry = FallingNotesGeometry(notes: timeline.notes, keyboard: keyboard, area: area,
                                            pixelsPerSecond: pps, tempoFactor: tempoFactor, timeline: timeline)

        drawLanes(keyboard, in: &ctx, size: size)
        for line in geometry.measureLines(at: t) { drawMeasureLine(line, in: &ctx, width: size.width) }

        if !otherNotes.isEmpty {
            let other = FallingNotesGeometry(notes: otherNotes, keyboard: keyboard, area: area,
                                             pixelsPerSecond: pps, tempoFactor: tempoFactor)
            for n in other.visibleNotes(at: t) {
                let path = Path(roundedRect: n.frame, cornerRadius: min(4, n.frame.width / 3))
                ctx.fill(path, with: .color(handColor(n.hand).opacity(0.18)))
                ctx.stroke(path, with: .color(handColor(n.hand).opacity(0.35)), lineWidth: 0.75)
            }
        }

        let pitches: [Int: SpelledPitch] = showNames
            ? Dictionary(timeline.notes.map { ($0.id, $0.pitch) }, uniquingKeysWith: { a, _ in a }) : [:]
        for n in geometry.visibleNotes(at: t) {
            drawNote(n, pitch: pitches[n.id], in: &ctx)
        }
        drawHitLine(y: geometry.hitLineY, width: size.width, in: &ctx)
    }

    private func drawLanes(_ keyboard: KeyboardGeometry, in ctx: inout GraphicsContext, size: CGSize) {
        // Black keys as delicate lines, octave boundaries (C) as hair lines – orientation without
        // disturbance.
        let laneColor = Theme.Palette.ink.opacity(scheme == .dark ? 0.035 : 0.03)
        for key in keyboard.blackKeys {
            ctx.fill(Path(CGRect(x: key.frame.minX, y: 0, width: key.frame.width, height: size.height)), with: .color(laneColor))
        }
        for key in keyboard.whiteKeys where key.midi % 12 == 0 {
            let x = key.frame.minX
            ctx.fill(Path(CGRect(x: x - 0.25, y: 0, width: 0.5, height: size.height)), with: .color(Theme.Palette.line))
        }
    }

    private func drawMeasureLine(_ line: FallingGridLine, in ctx: inout GraphicsContext, width: CGFloat) {
        ctx.fill(Path(CGRect(x: 0, y: line.y - 0.5, width: width, height: 1)), with: .color(Theme.Palette.ink.opacity(0.09)))
        let label = Text("\(line.measureNumber)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
            .foregroundStyle(Theme.Palette.inkSoft)
        ctx.draw(label, at: CGPoint(x: 6, y: line.y - 3), anchor: .bottomLeading)
    }

    private func drawNote(_ n: FallingNoteRect, pitch: SpelledPitch?, in ctx: inout GraphicsContext) {
        let r = n.frame
        let path = Path(roundedRect: r, cornerRadius: min(5, r.width / 3))
        let role = highlights[n.eventID]
        let base: Color
        var stroke: Color?
        switch role {
        case .correct: base = Theme.Palette.correct
        case .wrong: base = Theme.Palette.wrong
        case .missed: base = Theme.Palette.heard.opacity(0.55)
        case .current:
            base = handColor(n.hand)
            stroke = scheme == .dark ? .white.opacity(0.9) : .white
        case .upcoming, .none: base = handColor(n.hand).opacity(0.88)
        }
        if role == .correct && n.isSounding {
            // Hits light up briefly in green.
            var glow = ctx
            glow.addFilter(.shadow(color: Theme.Palette.correct.opacity(0.85), radius: 9))
            glow.fill(path, with: .color(base))
        } else {
            ctx.fill(path, with: .color(base))
        }
        // Easier upward course for depth.
        ctx.fill(path, with: .linearGradient(Gradient(colors: [.white.opacity(0.0), .white.opacity(0.16)]),
                                             startPoint: CGPoint(x: r.midX, y: r.maxY), endPoint: CGPoint(x: r.midX, y: r.minY)))
        if let stroke { ctx.stroke(path, with: .color(stroke), lineWidth: 1.5) }

        if let pitch, r.height >= 18, r.width >= 11 {
            let name = naming.letterName(pitch)
            let size = min(12, r.width * 0.62)
            // Contrast color on Petrol/Green/Red: light white, dark Petrol Night (the colors are light
            // there). On amber (left hand, “color hands”), white only works for about 3:1 → dark ink.
            let onAmber = colorByHand && n.hand == .left && (role == .current || role == .upcoming || role == nil)
            let text = Text(name).font(.system(size: size, weight: .bold))
                .foregroundStyle(onAmber ? Theme.Palette.onBrass : Theme.Palette.onBrand)
            ctx.draw(text, at: CGPoint(x: r.midX, y: r.maxY - size * 0.85))
        }
    }

    private func drawHitLine(y: CGFloat, width: CGFloat, in ctx: inout GraphicsContext) {
        let glowRect = CGRect(x: 0, y: y - 22, width: width, height: 22)
        ctx.fill(Path(glowRect), with: .linearGradient(Gradient(colors: [Theme.Palette.brand.opacity(0), Theme.Palette.brand.opacity(0.14)]),
                                                       startPoint: CGPoint(x: 0, y: glowRect.minY),
                                                       endPoint: CGPoint(x: 0, y: glowRect.maxY)))
        ctx.fill(Path(CGRect(x: 0, y: y - 2, width: width, height: 2)), with: .color(Theme.Palette.brand.opacity(0.55)))
    }

    private func handColor(_ hand: Hand) -> Color {
        guard colorByHand else { return Theme.Palette.brand }
        return hand == .left ? Theme.Palette.leftHand : Theme.Palette.rightHand
    }
}

/// Soft time follow-up (waiting mode: jump to the next step as a short slide).
@MainActor
final class TimeSmoother {
    private var current: Double?
    private var last: Date?

    func snap(_ target: Double) -> Double {
        current = target
        last = nil
        return target
    }

    func value(toward target: Double, at date: Date) -> Double {
        guard let c = current, let l = last, abs(target - c) < 4 else {
            current = target
            last = date
            return target
        }
        let dt = max(0, min(0.1, date.timeIntervalSince(l)))
        let next = c + (target - c) * (1 - exp(-dt * 10))
        current = abs(target - next) < 0.001 ? target : next
        last = date
        return current ?? target
    }
}
