import Learning
import MusicCore
import Notation
import SwiftUI

// Common building blocks of training games.

// MARK: - Score image from the finished layout

/// Draw a pre-calculated note layout, proportionally sized and centered.
///
/// Why not `NotationView`? The Note Flash uses `NotationLayout.singleNote` (its own layout without measures)
/// and is intended to display the note as large as possible – the layout is calculated once and only scaled,
/// and highlights do not require a new layout.
struct LayoutCanvas: View {
    var layout: LayoutResult
    var highlights: [Int: HighlightRole] = [:]
    var noteHighlights: [NoteKey: HighlightRole] = [:]
    var maxScale: CGFloat = 1.6
    /// Musical position (full notes) for a cursor; nil = none. Negative = count-in.
    var cursor: Double?
    /// Length of the count-in in whole notes: How long the cursor sweeps from the left edge of the note
    /// system to the first note (`LayoutResult.sweepCursor`).
    var cursorLeadIn: Double = 0
    var label: String

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, size in
            guard layout.size.width > 0, layout.size.height > 0 else { return }
            let s = min(size.width / layout.size.width, size.height / layout.size.height, maxScale)
            ctx.translateBy(x: (size.width - layout.size.width * s) / 2, y: (size.height - layout.size.height * s) / 2)
            ctx.scaleBy(x: s, y: s)
            var style: NotationStyle = scheme == .dark ? .dark : .light
            style.background = nil
            ctx.withCGContext { cg in
                NotationRenderer.draw(layout, in: cg, style: style,
                                      highlights: highlights, noteHighlights: noteHighlights, yAxis: .down)
            }
            // Gliding over time, over bar line without jump (not from note to note).
            if let cursor, let c = layout.sweepCursor(atPosition: cursor, leadIn: cursorLeadIn) {
                let r = CGRect(x: c.x - 1.5, y: c.top - 8, width: 3, height: c.bottom - c.top + 16)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(Theme.upcoming.opacity(0.6)))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}

/// Small scores for the games (tasks, resolutions).
enum TrainingScores {
    static func clef(for midi: Int) -> Clef { midi >= 60 ? .treble : .bass }

    /// Layout of a note flash card: Single note large; interval/pattern as whole notes next to each other.
    static func flashLayout(_ task: NoteFlashTask) -> LayoutResult {
        if task.notes.count == 1, let n = task.notes.first {
            return NotationLayout.singleNote(pitch: n.pitch, clef: n.clef)
        }
        return sequenceLayout(task.notes.map(\.pitch), clef: task.clef, staffSpace: 14)
    }

    /// Sounds sequentially as whole notes without measures (event IDs 1...n).
    static func sequenceLayout(_ pitches: [SpelledPitch], clef: Clef, key: KeySignature = .cMajor,
                               staffSpace: CGFloat = 12) -> LayoutResult {
        let events = pitches.enumerated().map { i, p in
            VoiceEvent(id: i + 1, offset: Fraction(i), value: .whole, notes: [NoteHead(p)])
        }
        let n = max(1, pitches.count)
        let measure = MeasureInfo(number: 1, offset: .zero, time: .common, key: key, actualDuration: Fraction(n))
        let score = Score(title: "", measures: [measure],
                          staves: [Staff(clef: clef, hand: clef == .bass ? .left : .right, voices: [Voice(events: events)])],
                          tempos: [])
        return NotationLayout.layoutSnippet(score: score, options: options(staffSpace: staffSpace, width: 180 + CGFloat(n) * 90),
                                            showTimeSignature: false)
    }

    /// A chord (all notes at the same time) as a whole note.
    static func chordLayout(_ pitches: [SpelledPitch], clef: Clef, staffSpace: CGFloat = 13) -> LayoutResult {
        let event = VoiceEvent(id: 1, offset: .zero, value: .whole, notes: pitches.map { NoteHead($0) })
        let measure = MeasureInfo(number: 1, offset: .zero, time: .common, key: .cMajor)
        let score = Score(title: "", measures: [measure],
                          staves: [Staff(clef: clef, hand: clef == .bass ? .left : .right, voices: [Voice(events: [event])])],
                          tempos: [])
        return NotationLayout.layoutSnippet(score: score, options: options(staffSpace: staffSpace, width: 260),
                                            showTimeSignature: false)
    }

    static func options(staffSpace: CGFloat, width: CGFloat) -> LayoutOptions {
        var o = LayoutOptions.snippet
        o.staffSpace = staffSpace
        o.width = width
        o.margins = LayoutInsets(all: 14)
        return o
    }

    /// Screen options without titles/beat numbers for practice scores in the game.
    static var gameOptions: LayoutOptions {
        var o = LayoutOptions.screen
        o.showTitle = false
        o.staffSpace = 10
        o.measureNumbers = .none
        return o
    }

    /// Notation of a MIDI note (C major context, black keys as ♯).
    static func pitch(_ midi: Int) -> SpelledPitch { SpelledPitch.spelling(forMIDI: midi) }
}

// MARK: - Frame of a game

/// Header + content of a game in the entire window (`ActivityHost`): left "‹ End" (Esc), “wrong” symbol and
/// title, right spacebar and microphone.
struct GameShell<Stats: View, Content: View>: View {
    var game: TrainingGame
    var title: String
    var subtitle: String?
    var closeTitle = "End"
    var onClose: () -> Void
    @ViewBuilder var stats: Stats
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.m) {
                ActivityBackButton(title: closeTitle, help: "\(closeTitle) (Esc)", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .padding(.trailing, Theme.Space.xs)
                Image(systemName: game.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(game.tint)
                    .frame(width: 38, height: 38)
                    .background(game.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: Theme.smallCorner + 2, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.Typo.titleSmall).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).lineLimit(1)
                    }
                }
                Spacer(minLength: Theme.Space.l)
                stats
                MicStatus()
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.vertical, Theme.Space.m)
            TwDivider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.Palette.page)
    }
}

/// Condition of the microphone in the header (honestly: it also shows when nothing is being heard).
struct MicStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        let audio = model.audio
        let (text, color, symbol): (String, Color, String) = {
            if isSnapshot || audio.isListening { return ("Listening", Theme.correct, "mic.fill") }
            if audio.isPreparing { return ("Starting …", Theme.warm, "mic") }
            if audio.lastError != nil || audio.permission == .denied { return ("No Microphone", Theme.wrong, "mic.slash") }
            return ("Off", Theme.Palette.inkSoft, "mic.slash")
        }()
        Label(text, systemImage: symbol)
            .font(Theme.Typo.meta.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
            .help(audio.lastError ?? "The app is listening via \(audio.inputProfile.displayName).")
            .accessibilityLabel("Microphone: \(text)")
    }
}

/// Identifier in the header row (points, combo, round ...).
struct HeaderStat: View {
    var value: String
    var label: String
    var tint: Color = Theme.Palette.ink

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(value).font(Theme.Typo.number(size: 18)).foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Quiet feedback under the task (green/red, with symbol).
struct FeedbackLine: View {
    enum Tone { case neutral, correct, wrong, info }
    var tone: Tone
    var text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 17, weight: tone == .neutral ? .regular : .semibold))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .accessibilityLabel(text)
    }

    private var symbol: String {
        switch tone {
        case .neutral: return "pianokeys"
        case .correct: return "checkmark.circle.fill"
        case .wrong: return "xmark.circle.fill"
        case .info: return "info.circle"
        }
    }

    private var color: Color {
        switch tone {
        case .neutral, .info: return Theme.Palette.inkSoft
        case .correct: return Theme.correct
        case .wrong: return Theme.wrong
        }
    }
}

/// Start card before a game: short instructions and a large button (Return).
struct GameIntro<Extra: View>: View {
    var game: TrainingGame
    var heading: String
    var lines: [String]
    var startTitle = "Let's Go"
    var onStart: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(spacing: Theme.Space.xl) {
            Spacer(minLength: 0)
            Image(systemName: game.symbol)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(game.tint)
                .frame(width: 84, height: 84)
                .background(game.tint.opacity(0.12), in: Circle())
            VStack(spacing: Theme.Space.s) {
                Text(heading).font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                ForEach(lines, id: \.self) { line in
                    Text(line).font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 560)
            extra
            Button(action: onStart) {
                Label(startTitle, systemImage: "play.fill").frame(minWidth: 160)
            }
            .buttonStyle(.twPrimary)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Evaluation framework: title, tiles, own content, "Again" and "Done".
struct GameResultView<Details: View>: View {
    var title: String
    var message: String?
    var badge: String?
    var tiles: [ResultTile]
    var onAgain: (() -> Void)?
    var onDone: () -> Void
    @ViewBuilder var details: Details

    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if isSnapshot {
                inner
            } else {
                ScrollView { inner }
            }
        }
        // A displayed storage warning only applies to this round.
        .onDisappear { model.training.clearSaveError() }
    }

    private var inner: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                Text(title).font(Theme.Typo.display).foregroundStyle(Theme.Palette.ink)
                if let badge { TwBadge(text: badge, symbol: "trophy.fill", tone: .reward) }
            }
            if let message {
                Text(message).font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            if !tiles.isEmpty {
                // At most four tiles (all games) - a row of equally high tiles.
                StatTileRow {
                    ForEach(tiles) { t in StatTile(value: t.value, label: t.label, symbol: t.symbol, tint: t.tint) }
                }
            }
            details
            if let error = model.training.lastSaveError {
                InfoBanner(kind: .warning, text: "The result could not be saved completely. \(error)")
            }
            HStack {
                Spacer()
                if let onAgain {
                    Button(action: onAgain) { Label("Again", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(.twSecondary)
                        .controlSize(.large)
                        .keyboardShortcut("r", modifiers: .command)
                }
                Button(action: onDone) { Text("Done").frame(minWidth: 90) }
                    .buttonStyle(.twPrimary)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.xxl)
        .frame(maxWidth: 860)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct ResultTile: Identifiable {
    var value: String
    var label: String
    var symbol: String
    var tint: Color = Theme.Palette.brand
    var id: String { label }
}

// MARK: - Formatting

enum TrainingFormat {
    static func seconds(_ s: Double?, digits: Int = 2) -> String {
        guard let s, s.isFinite else { return "–" }
        return decimalText(s, digits: digits) + " s"
    }

    static func percent(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "–" }
        return "\(Int((min(1, max(0, v)) * 100).rounded()))%"
    }

    static func points(_ p: Int) -> String { p.formatted(.number.locale(Locale(identifier: "en_GB"))) }

    /// Key according to the glossary ("G major", "B♭ major", "D minor").
    static func keyName(_ key: KeySignature) -> String { TrainingTerms.key(key) }

    static func milliseconds(_ s: Double) -> String {
        "\(s >= 0 ? "+" : "−")\(Int(abs(s * 1000).rounded())) ms"
    }
}

// MARK: - Small helpers

/// Align and crop the top snapshot (ImageRenderer would center excessively long sides).
private struct TrainingSnapshotTop: ViewModifier {
    @Environment(\.isSnapshot) private var isSnapshot

    func body(content: Content) -> some View {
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
    func trainingSnapshotTop() -> some View { modifier(TrainingSnapshotTop()) }

    /// Feedback animation only if “Reduce motion” is off.
    func feedbackAnimation<V: Equatable>(_ value: V, reduceMotion: Bool) -> some View {
        animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: value)
    }
}

/// Progress in points ("Task 3 of 8").
struct RoundDots: View {
    var total: Int
    var current: Int
    var results: [Bool]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<max(0, total), id: \.self) { i in
                // Completed tasks with ✓/✕ (correct/incorrect, never just about the color), open as an empty
                // dot.
                Group {
                    if i < results.count {
                        Image(systemName: results[i] ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(results[i] ? Theme.Palette.correct : Theme.Palette.wrong)
                    } else {
                        Circle().fill(Theme.Palette.track).frame(width: 9, height: 9)
                    }
                }
                .frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(i == current ? Theme.Palette.brand : .clear, lineWidth: 2).padding(-2))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Task \(min(total, current + 1)) of \(total)")
        .accessibilityValue("\(results.filter { $0 }.count) correct, \(results.filter { !$0 }.count) missed")
    }
}
