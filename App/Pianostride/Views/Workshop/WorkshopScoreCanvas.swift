import AppKit
import MusicCore
import Notation
import SwiftUI

/// Editor's score sheet: Drawing (own note), selection by click/frame, insertion by click (time via
/// `offsetForX`, pitch via `staffPosition`), step input marker and playback cursor.
///
/// Why not the shared `NotationView`? It only reports hit events; the editor needs the click point (for
/// insertion), frame selection, and a preview of the note to be inserted.
struct WorkshopScoreCanvas: View {
    @Bindable var editor: WorkshopEditor
    var options: LayoutOptions
    /// Without scrolling, cropped to the available height (snapshots).
    var isStatic = false

    @Environment(\.colorScheme) private var scheme
    @State private var cache = LayoutCache()
    @State private var dragStart: CGPoint?
    @State private var dragRect: CGRect?
    @State private var hover: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let layout = cache.layout(for: editor.score, options: options, width: geo.size.width)
            if isStatic {
                content(layout, position: nil)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    .clipped()
            } else {
                ScrollView(.vertical) {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !editor.isPlaying)) { _ in
                        content(layout, position: editor.playbackPosition())
                    }
                    .frame(width: geo.size.width, height: max(layout.size.height, geo.size.height), alignment: .top)
                }
            }
        }
    }

    private func content(_ layout: LayoutResult, position: Double?) -> some View {
        let sweep = cache.sweepPath(for: layout)
        return Canvas { ctx, size in
            ctx.withCGContext { cg in
                NotationRenderer.draw(layout, in: cg, style: style,
                                      noteHighlights: editor.noteHighlights, yAxis: .down)
            }
            if editor.stepInputActive, let c = layout.cursor(at: editor.stepCursor) {
                let r = CGRect(x: c.x - 1, y: c.top - 10, width: 2, height: c.bottom - c.top + 20)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1), with: .color(Theme.upcoming))
                let tag = CGRect(x: c.x - 5, y: c.top - 16, width: 10, height: 8)
                ctx.fill(Path(roundedRect: tag, cornerRadius: 2), with: .color(Theme.upcoming))
            }
            // Playback: gliding bar; the insertion mark at the top stays in its column.
            if let position, let c = sweep.cursor(atPosition: position) {
                let r = CGRect(x: c.x - 1.5, y: c.top - 8, width: 3, height: c.bottom - c.top + 16)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(Theme.correct.opacity(0.7)))
            }
            if let ghost = ghost(in: layout) {
                let w = layout.staffSpace * 1.3, h = layout.staffSpace
                let head = CGRect(x: ghost.point.x - w / 2, y: ghost.point.y - h / 2, width: w, height: h)
                ctx.fill(Path(ellipseIn: head), with: .color(Theme.upcoming.opacity(0.45)))
                ctx.stroke(Path(ellipseIn: head), with: .color(Theme.upcoming), lineWidth: 1)
                let label = Text(ghost.name).font(.caption2.weight(.semibold)).foregroundStyle(Theme.upcoming)
                ctx.draw(label, at: CGPoint(x: ghost.point.x, y: ghost.point.y - h * 1.6))
            }
            if let dragRect {
                let p = Path(roundedRect: dragRect, cornerRadius: 3)
                ctx.fill(p, with: .color(Theme.Palette.brand.opacity(0.10)))
                ctx.stroke(p, with: .color(Theme.Palette.brand.opacity(0.7)), lineWidth: 1)
            }
            _ = size
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if dragStart == nil { dragStart = v.startLocation }
                    let dx = v.location.x - v.startLocation.x, dy = v.location.y - v.startLocation.y
                    if hypot(dx, dy) > 4 {
                        dragRect = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                                          width: abs(dx), height: abs(dy))
                    }
                }
                .onEnded { v in
                    let flags = NSEvent.modifierFlags
                    if let rect = dragRect {
                        let keys = layout.notePlacements.values.filter { rect.intersects($0.frame) }.map(\.key)
                        editor.select(keys: keys, extend: flags.contains(.shift))
                    } else {
                        click(at: v.location, layout: layout, shift: flags.contains(.shift), option: flags.contains(.option))
                    }
                    dragRect = nil
                    dragStart = nil
                }
        )
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): hover = p
            case .ended: hover = nil
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Score “\(editor.score.title)”, \(editor.document.notes.count) notes")
        .accessibilityHint("Arrow keys change the selected notes, digits 7 to 3 set the note value.")
    }

    /// Without a custom background: The card underneath provides the background. Otherwise, a visible edge
    /// will appear in dark mode (note surface #1C1C1E on card #1E1E1E).
    private var style: NotationStyle {
        var s: NotationStyle = scheme == .dark ? .dark : .light
        s.background = nil
        return s
    }

    private var inserting: Bool { editor.tool == .insert || NSEvent.modifierFlags.contains(.option) }

    private func click(at p: CGPoint, layout: LayoutResult, shift: Bool, option: Bool) {
        if editor.tool == .select && !option, let hit = layout.hitTest(point: p), let key = hit.note {
            editor.select(noteKey: key, extend: shift)
            return
        }
        if editor.tool == .insert || option, let target = insertTarget(at: p, layout: layout) {
            editor.insert(midi: target.midi, at: target.offset, staff: target.staff)
            return
        }
        if let system = layout.systemIndex(at: p), let offset = layout.offsetForX(system: system, x: p.x, grid: editor.grid) {
            editor.stepCursor = offset
        }
        if !shift { editor.clearSelection() }
    }

    private struct InsertTarget {
        var midi: Int
        var offset: Fraction
        var staff: Int
        var point: CGPoint
        var name: String
    }

    private func insertTarget(at p: CGPoint, layout: LayoutResult) -> InsertTarget? {
        guard let system = layout.systemIndex(at: p),
              let hit = layout.staffPosition(forY: p.y, x: p.x, system: system),
              let offset = layout.offsetForX(system: system, x: p.x, grid: editor.grid),
              layout.systems.indices.contains(hit.systemIndex),
              layout.systems[hit.systemIndex].staffFrames.indices.contains(hit.staffIndex) else { return nil }
        let frame = layout.systems[hit.systemIndex].staffFrames[hit.staffIndex]
        // Not too far outside the system (at most five ledger lines).
        guard hit.position >= -12, hit.position <= 20 else { return nil }
        let y = frame.maxY - CGFloat(hit.position) * layout.staffSpace / 2
        let x = layout.cursor(at: offset)?.x ?? p.x
        let pitch = hit.pitchInKey
        return InsertTarget(midi: pitch.midi, offset: offset, staff: hit.staffIndex, point: CGPoint(x: x, y: y),
                            name: PitchNaming.standard.name(pitch))
    }

    private func ghost(in layout: LayoutResult) -> InsertTarget? {
        guard let hover, dragRect == nil, inserting else { return nil }
        return insertTarget(at: hover, layout: layout)
    }
}
