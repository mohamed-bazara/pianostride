import AppKit
import Learning
import MusicCore
import Notation
import SwiftUI

/// Keyboard heatmap: Error rate per key (last 30 days). Click → hint for targeted practice.
struct KeyHeatmapCard: View {
    var data: DashboardData
    @Binding var selectedKey: Int?
    var onPractice: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keyboard Heat Map").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    Text("Error Rate per Key · Last 30 Days").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
                Spacer()
                HeatLegend()
            }
            HeatKeyboard(stats: data.keys, selected: selectedKey) { midi in
                selectedKey = selectedKey == midi ? nil : midi
            }
            .frame(height: 104)
            detail
        }
        .card()
    }

    @ViewBuilder
    private var detail: some View {
        let naming = PitchNaming.standard
        if data.keys.isEmpty {
            Text("No data yet – the keys take on color after your first pieces.")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
        } else if let midi = selectedKey {
            let name = naming.name(SpelledPitch.spelling(forMIDI: midi))
            HStack(alignment: .center, spacing: Theme.Space.m) {
                Image(systemName: "scope").foregroundStyle(Theme.Palette.brand)
                if let s = data.keys[midi], s.total > 0 {
                    let timing = s.timingErrorRate > 0.2 ? ", often too early or too late as well." : "."
                    Text(LocalizedStringKey("**\(name)**: \(Int((s.errorRate * 100).rounded()))% missed in \(s.total) attempts\(timing)"))
                } else {
                    Text("**\(name)**: too few attempts so far to say anything.")
                }
                Spacer()
                Button("Targeted Practice") { onPractice(midi) }
                    .buttonStyle(.twPrimary)
                    .help("Note Flash around \(name) – without time pressure")
            }
            .font(Theme.Typo.meta)
            .foregroundStyle(Theme.Palette.ink)
            .padding(Theme.Space.m)
            .background(Theme.Palette.brandSoft, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
        } else if !data.weakKeys.isEmpty {
            let names = data.weakKeys.prefix(4).map { naming.name(SpelledPitch.spelling(forMIDI: $0.midi)) }
            Text("Missed most often: \(names.joined(separator: ", ")). Click a key for a matching exercise.")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
        } else {
            Text("No problem keys – clean! Click a key to see its values.")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
        }
    }
}

/// Color scale: green (safe) → yellow → red (often “wrong”).
enum HeatScale {
    static func color(_ rate: Double) -> Color {
        let r = min(1, max(0, rate / 0.5))
        if r < 0.5 { return blend(Theme.correct, Theme.warm, r * 2) }
        return blend(Theme.warm, Theme.wrong, (r - 0.5) * 2)
    }

    private static func blend(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let ca = NSColor(a).usingColorSpace(.sRGB) ?? .gray
        let cb = NSColor(b).usingColorSpace(.sRGB) ?? .gray
        return Color(.sRGB, red: ca.redComponent + (cb.redComponent - ca.redComponent) * t,
                     green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * t,
                     blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * t)
    }
}

private struct HeatLegend: View {
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Text("secure").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            LinearGradient(colors: [HeatScale.color(0), HeatScale.color(0.25), HeatScale.color(0.5)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: 90, height: 8)
                .clipShape(Capsule())
            Text("often missed").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct HeatKeyboard: View {
    var stats: [Int: DashboardData.KeyStat]
    var selected: Int?
    var onTap: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let g = KeyboardGeometry(range: KeyboardRange.range, width: geo.size.width, height: geo.size.height)
            Canvas { ctx, _ in
                let border = Theme.Palette.keyLine
                for key in g.whiteKeys {
                    let r = key.frame.insetBy(dx: 0.5, dy: 0)
                    let shape = Path(roundedRect: r, cornerRadii: RectangleCornerRadii(bottomLeading: 4, bottomTrailing: 4))
                    ctx.fill(shape, with: .color(Theme.Palette.ivoryKey))
                    if let s = stats[key.midi], s.total > 0 {
                        ctx.fill(shape, with: .color(HeatScale.color(s.errorRate).opacity(0.85)))
                    }
                    ctx.stroke(shape, with: .color(border), lineWidth: 0.75)
                    if key.midi % 12 == 0 {
                        ctx.draw(Text(PitchLabel.name(key.midi))
                            .font(.system(size: min(10, r.width * 0.42), weight: .medium)).foregroundStyle(Theme.Palette.keyLabel),
                                 at: CGPoint(x: r.midX, y: r.maxY - 9))
                    }
                }
                for key in g.blackKeys {
                    let r = key.frame
                    let shape = Path(roundedRect: r, cornerRadii: RectangleCornerRadii(bottomLeading: 2.5, bottomTrailing: 2.5))
                    ctx.fill(shape, with: .color(Theme.Palette.ebonyKey))
                    if let s = stats[key.midi], s.total > 0 {
                        ctx.fill(shape.offsetBy(dx: 0, dy: 0), with: .color(HeatScale.color(s.errorRate).opacity(0.9)))
                    }
                }
                if let selected, let key = g.keys.first(where: { $0.midi == selected }) {
                    let shape = Path(roundedRect: key.frame.insetBy(dx: -1, dy: -1), cornerRadius: 3)
                    ctx.stroke(shape, with: .color(Theme.Palette.brand), lineWidth: 2.5)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { v in if let m = g.key(at: v.location) { onTap(m) } })
            .accessibilityElement()
            .accessibilityLabel("Keyboard heat map of the error rate")
            .accessibilityValue(stats.values.filter { $0.errorRate >= 0.15 }.sorted { $0.errorRate > $1.errorRate }.prefix(5)
                .map { "\(PitchLabel.name($0.midi)) \(Int($0.errorRate * 100)) percent" }.joined(separator: ", "))
        }
    }
}
