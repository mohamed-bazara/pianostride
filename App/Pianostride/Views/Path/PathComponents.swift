import Learning
import Notation
import SwiftUI

// Building blocks for the path, lesson and today.
//
// Why use custom ring/bar/toggle switch views instead of ProgressView and a segmented picker? Both are based
// on macOS AppKit controls and do not appear in the Snapshot view inspection (ImageRenderer). The custom
// variants are simple, use the theme colors, and look equally clean in light and dark modes.

/// Colors and symbols of the learning path.
enum WegStyle {
    static func color(_ strand: Strand) -> Color {
        switch strand {
        case .reading: return Theme.strandReading
        case .rhythm: return Theme.strandRhythm
        case .technique: return Theme.strandTechnique
        case .ear: return Theme.strandEar
        case .harmony: return Theme.strandHarmony
        case .creative: return Theme.strandCreative
        }
    }

    static func symbol(_ status: StageStatus) -> String {
        switch status {
        case .locked: return "lock.fill"
        case .unlocked: return "circle"
        case .inProgress: return "circle.lefthalf.filled"
        case .completed: return "checkmark.circle.fill"
        case .consolidated: return "checkmark.seal.fill"
        }
    }

    static func tint(_ status: StageStatus) -> Color {
        switch status {
        case .locked: return Theme.Palette.inkFaint
        case .unlocked, .inProgress: return Theme.Palette.brand
        case .completed, .consolidated: return Theme.correct
        }
    }

    static func symbol(_ type: StepType) -> String {
        switch type {
        case .explain: return "text.book.closed"
        case .listen: return "ear"
        case .play: return "pianokeys"
        case .findKeys: return "hand.point.up.left"
        case .quiz: return "questionmark.bubble"
        case .ear: return "ear.badge.waveform"
        case .rhythm: return "metronome"
        case .game: return "gamecontroller"
        case .improvise: return "sparkles"
        case .accompany: return "music.quarternote.3"
        case .setup: return "slider.horizontal.3"
        }
    }

    static func symbol(_ kind: PlanBlockKind) -> String {
        switch kind {
        case .warmUp: return "figure.flexibility"
        case .review: return "arrow.triangle.2.circlepath"
        case .newLesson: return "book"
        case .sightReading: return "eye"
        case .rhythm: return "metronome"
        case .ear: return "ear"
        case .piece: return "music.note"
        case .improvise: return "sparkles"
        case .game: return "gamecontroller"
        }
    }

    static func minutes(_ m: Int) -> String { "\(m) min" }
}

/// Progress ring with optional content in the middle.
struct WegProgressRing<Label: View>: View {
    var fraction: Double
    var lineWidth: CGFloat = 4
    var tint: Color = Theme.Palette.brand
    @ViewBuilder var label: Label

    var body: some View {
        ZStack {
            Circle().stroke(Theme.Palette.track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            label
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// Slim progress bar (wrapper for `TwProgressBar`).
struct WegProgressBar: View {
    var fraction: Double
    var tint: Color = Theme.Palette.brand
    var height: CGFloat = 6

    var body: some View {
        TwProgressBar(value: fraction, tint: tint, height: height)
    }
}

/// Colored dots on the strands (with tooltips and voiceover names).
struct StrandDots: View {
    var strands: [Strand]
    var size: CGFloat = 8

    var body: some View {
        HStack(spacing: 4) {
            ForEach(strands, id: \.self) { s in
                Circle().fill(WegStyle.color(s)).frame(width: size, height: size)
                    .help(s.displayName)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Strands: " + strands.map(\.displayName).joined(separator: ", "))
    }
}

/// Legend of the six strands.
struct StrandLegend: View {
    var body: some View {
        HStack(spacing: Theme.Space.l) {
            ForEach(Strand.allCases, id: \.self) { s in
                HStack(spacing: 5) {
                    Circle().fill(WegStyle.color(s)).frame(width: 8, height: 8)
                    Text(s.displayName)
                }
            }
        }
        .font(Theme.Typo.small)
        .foregroundStyle(Theme.Palette.inkSoft)
        .accessibilityElement(children: .combine)
    }
}

/// Small capsule with icon and text (status, “Final piece”, “Contents to follow”) - cover for `TwBadge`.
struct WegChip: View {
    var text: String
    var symbol: String?
    var tint: Color = .secondary

    var body: some View {
        TwBadge(text: text, symbol: symbol, tone: tint == .secondary ? .neutral : .custom(tint))
    }
}

/// Two-part switch (e.g., 15/30 minutes) - cover for `TwSegmented`.
struct WegSegmented<Value: Hashable>: View {
    var options: [(value: Value, label: String)]
    @Binding var selection: Value

    var body: some View {
        TwSegmented(options.map { .init($0.value, $0.label) }, selection: $selection)
    }
}

/// In snapshot mode: Align content at the top and crop at the bottom (instead of running through the middle).
private struct SnapshotTopAligned: ViewModifier {
    @Environment(\.isSnapshot) private var isSnapshot

    func body(content: Self.Content) -> some View {
        if isSnapshot {
            GeometryReader { geo in
                content.frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .clipped()
        } else {
            content
        }
    }
}

extension View {
    func wegSnapshotTop() -> some View { modifier(SnapshotTopAligned()) }
}

extension WegStyle {
    /// Supplementary sheet for previews and note examples (without title, slightly larger).
    static func previewNotation(staffSpace: CGFloat = 10) -> LayoutOptions {
        var o = LayoutOptions.screen
        o.showTitle = false
        o.staffSpace = staffSpace
        o.noteNaming = .standard
        return o
    }
}

/// Round symbol sticker (head of cards and lines).
struct WegIconBadge: View {
    var symbol: String
    var tint: Color = Theme.Palette.brand
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}
