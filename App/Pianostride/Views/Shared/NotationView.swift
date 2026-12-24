import MusicCore
import Notation
import SwiftUI

/// Displays a score with our own note (Bravura).
///
/// Why Canvas + Core Graphics instead of images? Highlights (current/correct/incorrect) change constantly
/// while playing; only the canvas is newly drawn, while the layout (expensive: spacing, bars, line breaks) is
/// calculated once for each width and score and stored in between.
struct NotationView: View {
    var score: Score
    var options: LayoutOptions = .screen
    var highlights: [Int: HighlightRole] = [:]
    var noteHighlights: [NoteKey: HighlightRole] = [:]
    /// Musical position (full notes from the beginning of the piece) for the cursor; nil = no cursor.
    var cursor: Double?
    /// Fixed height instead of scrolling (e.g., sheet music flashcard, explanation card).
    var scrolls = true
    /// Only full systems are shown (shared view in the player): no system is cut off at the bottom, when
    /// scrolling together the current system is displayed where the first one was.
    var wholeSystems = false
    /// Click on an event (editor, jump in the piece).
    var onTapEvent: ((Int) -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var cache = LayoutCache()
    /// Settings → Display → Note size (only whole note sheets that can be scrolled).
    @AppStorage(SettingsKeys.notationScale) private var notationScale = 1.0

    private var scaledOptions: LayoutOptions {
        guard scrolls, notationScale != 1 else { return options }
        var o = options
        o.staffSpace *= CGFloat(min(1.4, max(0.8, notationScale)))
        return o
    }

    var body: some View {
        GeometryReader { geo in
            let layout = cache.layout(for: score, options: scaledOptions, width: geo.size.width)
            let window = wholeSystems ? systemWindow(layout, height: geo.size.height) : geo.size.height
            if scrolls && !isSnapshot {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        canvas(layout).frame(width: geo.size.width, height: layout.size.height)
                            .id("notation")
                    }
                    .frame(height: window)
                    .onChange(of: cursorSystem(layout)) { _, system in
                        guard let system, layout.systems.indices.contains(system) else { return }
                        let y = wholeSystems ? pagedAnchor(for: system, in: layout, window: window)
                                             : anchor(for: system, in: layout)
                        // Bring the next line into view in time (calm scrolling).
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo("notation", anchor: UnitPoint(x: 0, y: y))
                        }
                    }
                }
            } else {
                canvas(layout).frame(width: geo.size.width, height: min(window, layout.size.height))
                    .clipped()
            }
        }
    }

    private func canvas(_ layout: LayoutResult) -> some View {
        let sweep = cache.sweepPath(for: layout)
        return Canvas { ctx, _ in
            ctx.withCGContext { cg in
                NotationRenderer.draw(layout, in: cg, style: scheme == .dark ? .dark : .light,
                                      highlights: highlights, noteHighlights: noteHighlights, yAxis: .down)
            }
            // Sliding beam without jump at the bar line; path built once per layout.
            if let cursor, let c = sweep.cursor(atPosition: cursor) {
                let r = CGRect(x: c.x - 1.5, y: c.top - 8, width: 3, height: c.bottom - c.top + 16)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(Theme.upcoming.opacity(0.55)))
            }
        }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { v in
            guard let onTapEvent, let hit = layout.hitTest(point: v.location) else { return }
            onTapEvent(hit.eventID)
        })
        .accessibilityLabel("Score: \(score.title)")
    }

    private func cursorSystem(_ layout: LayoutResult) -> Int? {
        guard let cursor else { return nil }
        return cache.sweepPath(for: layout).cursor(atPosition: cursor)?.systemIndex
    }

    /// Height for as many whole systems as fit inside (at least one, otherwise the full height).
    private func systemWindow(_ layout: LayoutResult, height: CGFloat) -> CGFloat {
        guard let first = layout.systems.first else { return height }
        let tallest = layout.systems.map(\.frame.height).max() ?? first.frame.height
        let step = layout.systems.count > 1 ? layout.systems[1].frame.minY - first.frame.minY : tallest
        let window = first.frame.minY + tallest + 6
        guard window <= height else { return height }
        let more = step > 0 ? floor((height - window) / step) : 0
        return min(height, window + max(0, more) * step)
    }

    /// Scroll anchor that positions the system `system` exactly at the position of the first system.
    private func pagedAnchor(for system: Int, in layout: LayoutResult, window: CGFloat) -> CGFloat {
        let scrollable = layout.size.height - window
        guard scrollable > 0, let first = layout.systems.first else { return 0 }
        let offset = layout.systems[system].frame.minY - first.frame.minY
        return max(0, min(1, offset / scrollable))
    }

    private func anchor(for system: Int, in layout: LayoutResult) -> CGFloat {
        guard layout.size.height > 0 else { return 0 }
        let y = layout.systems[system].frame.minY
        return max(0, min(1, (y - 40) / layout.size.height))
    }
}

/// Remembers the most recently calculated layout (score + options + width) and the path of the sliding
/// playback bar associated with it (`SweepPath`, is only rebuilt when a new layout is created).
@MainActor
final class LayoutCache {
    private var score: Score?
    private var options: LayoutOptions?
    private var value: LayoutResult?
    private var sweep: SweepPath?

    /// Path of the bar (without a lead-in: during the count-in the bar waits at the first note) for the
    /// current layout.
    func sweepPath(for layout: LayoutResult) -> SweepPath {
        if let sweep { return sweep }
        let p = SweepPath(layout: layout)
        sweep = p
        return p
    }

    func layout(for score: Score, options: LayoutOptions, width: CGFloat) -> LayoutResult {
        var o = options
        o.width = max(200, width.rounded())
        // Always use English for tone names in the app (docs/GLOSSARY.md), regardless of what the caller
        // sets.
        o.noteNaming = .standard
        if let value, self.options == o, self.score == score { return value }
        let v = NotationLayout.layout(score: score, options: o)
        self.score = score
        self.options = o
        value = v
        sweep = nil
        return v
    }
}
