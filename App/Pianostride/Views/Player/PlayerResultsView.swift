import Learning
import MusicCore
import SwiftUI

/// Result after a pass: stars, three bars (pitch · timing · duration), a mistake map over the measures, up to
/// two hints with an action, honest limits of the evaluation.
struct PlayerResultsView: View {
    var results: PlayerResults
    var measureNumbers: [Int]
    var onAction: (HintAction) -> Void
    var onAgain: () -> Void
    var onDone: () -> Void
    var onSetup: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            header
            ScoreBars(attempt: results.attempt)
            ErrorMap(attempt: results.attempt, measureNumbers: measureNumbers)
            if !results.hints.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    ForEach(results.hints.indices, id: \.self) { i in
                        HintRow(hint: results.hints[i], measureNumbers: measureNumbers, onAction: onAction)
                    }
                }
            }
            if let note = results.recognitionNote {
                HStack(alignment: .top, spacing: Theme.Space.s) {
                    InfoBanner(kind: .warning, text: note)
                    Button("Go to Setup", action: onSetup)
                        .buttonStyle(.tw(.secondary, size: .small))
                        .padding(.top, 6)
                }
            }
            buttons
        }
        .padding(Theme.Space.xl)
        .frame(width: 620)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Result")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Theme.Space.l) {
            AnimatedStars(stars: results.stars)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(headline).font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                    InfoTip(text: "Notes, timing and duration are scored. The app can't reliably judge volume and expression (dynamics) through the microphone – listen for those yourself.",
                            title: "What the App Scores")
                }
                Text(detailLine).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private var headline: String {
        if results.guidedComplete { return "Guided Practice Completed" }
        switch results.stars {
        case 3: return "Played Very Cleanly"
        case 2: return "Well Played"
        case 1: return "Completed"
        default: return "Not Quite Yet"
        }
    }

    private var detailLine: String {
        let a = results.attempt
        var parts = [results.title, a.mode.displayName, "\(Int(a.tempoPercent.rounded()))%"]
        if a.hands != .both { parts.append(a.hands.displayName) }
        if let m = a.measures { parts.append(measureText(m)) }
        if results.passCount > 1 { parts.append("\(results.passCount) passes") }
        if results.mistakeRestarts > 0 { parts.append("\(results.mistakeRestarts)× from the start (Death Mode)") }
        return parts.joined(separator: " · ")
    }

    private func measureText(_ r: ClosedRange<Int>) -> String {
        let a = number(r.lowerBound), b = number(r.upperBound)
        return a == b ? "Measure \(a)" : "Measures \(a)–\(b)"
    }

    private func number(_ index: Int) -> Int {
        measureNumbers.indices.contains(index) ? measureNumbers[index] : index + 1
    }

    private var buttons: some View {
        HStack(spacing: Theme.Space.m) {
            Spacer()
            Button(action: onAgain) {
                Label("Again", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(LargeActionStyle())
            .keyboardShortcut("r", modifiers: [])
            .help("Again (R)")
            Button(action: onDone) {
                Text("Done")
            }
            .buttonStyle(LargeActionStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .help("Done (↩)")
        }
    }
}

// MARK: - Building blocks

/// Three stars that appear gently one after another (no animation when "reduce movement" is selected).
private struct AnimatedStars: View {
    var stars: Int
    @ReduceMotion private var reduceMotion
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var shown = 0

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                let earned = i < stars
                let visible = !earned || i < shown || reduceMotion || isSnapshot
                Image(systemName: earned ? "star.fill" : "star")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(earned ? Theme.warm : Theme.Palette.inkSoft.opacity(0.35))
                    .scaleEffect(visible ? 1 : 0.4)
                    .opacity(visible ? 1 : 0.15)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(stars) of 3 stars")
        .onAppear {
            guard !reduceMotion, !isSnapshot else { return }
            for i in 0..<stars {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.6).delay(0.25 + Double(i) * 0.22)) {
                    shown = i + 1
                }
            }
        }
    }
}

/// Tone · Timing · Duration as a quiet bar; Unmeasured is presented as such.
private struct ScoreBars: View {
    var attempt: AttemptResult

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            bar(title: "Note", symbol: "music.note", value: attempt.isScorable ? attempt.accuracy : nil,
                note: attempt.mode == .wait ? "on the first try" : "correct notes",
                missing: "nothing to score")
            bar(title: "Timing", symbol: "metronome", value: attempt.mode.isTimed && attempt.hitCount > 0 ? attempt.timing : nil,
                note: timingNote, missing: attempt.mode.isTimed ? "no hits" : "not scored in wait mode")
            bar(title: "Duration", symbol: "timer", value: attempt.durationScore,
                note: "held notes", missing: "not measured")
        }
    }

    private var timingNote: String {
        let e = attempt.earlyCount, l = attempt.lateCount
        if e == 0 && l == 0 { return "all on time" }
        return "\(e) early · \(l) late"
    }

    private func bar(title: String, symbol: String, value: Double?, note: String, missing: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: symbol).foregroundStyle(Theme.Palette.inkSoft)
                Text(title).font(Theme.Typo.meta.weight(.medium))
                Spacer(minLength: 0)
                Text(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                    .font(Theme.Typo.meta.weight(.semibold).monospacedDigit())
                    .foregroundStyle(value == nil ? Theme.Palette.inkSoft : Theme.Palette.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.Palette.fill)
                    if let v = value {
                        Capsule().fill(color(for: v)).frame(width: max(6, geo.size.width * min(1, max(0, v))))
                    }
                }
            }
            .frame(height: 8)
            Text(value == nil ? missing : note)
                .font(Theme.Typo.small)
                .foregroundStyle(Theme.Palette.inkSoft)
                .lineLimit(1)
        }
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Palette.fill, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value.map { "\(Int(($0 * 100).rounded())) percent" } ?? missing)")
    }

    private func color(for v: Double) -> Color {
        if v >= 0.9 { return Theme.correct }
        if v >= 0.7 { return Theme.warm }
        return Theme.wrong
    }
}

/// Error card: one field per measure, color according to errors (incorrect/omitted), point at timing.
private struct ErrorMap: View {
    var attempt: AttemptResult
    var measureNumbers: [Int]

    private var indices: [Int] {
        if let r = attempt.measures { return Array(r) }
        return Array(0..<measureNumbers.count)
    }

    var body: some View {
        let idx = indices
        if !idx.isEmpty {
            let errors = Dictionary(grouping: attempt.outcomes.filter { $0.result == .missed || $0.result == .wrong },
                                    by: { $0.measureIndex ?? -1 }).mapValues(\.count)
            let timing = Dictionary(grouping: attempt.outcomes.filter { $0.result == .early || $0.result == .late },
                                    by: { $0.measureIndex ?? -1 }).mapValues(\.count)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack {
                    Text("Mistakes per Measure").font(Theme.Typo.meta.weight(.medium))
                    Spacer()
                    legend
                }
                let rows = stride(from: 0, to: idx.count, by: 16).map { Array(idx[$0..<min($0 + 16, idx.count)]) }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows.indices, id: \.self) { r in
                        HStack(spacing: 4) {
                            ForEach(rows[r], id: \.self) { m in
                                cell(m, errors: errors[m] ?? 0, timing: timing[m] ?? 0)
                            }
                            if rows[r].count < 16 && rows.count > 1 { Spacer(minLength: 0) }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(idx, errors: errors))
        }
    }

    private var legend: some View {
        HStack(spacing: Theme.Space.m) {
            legendItem(Theme.correct.opacity(0.35), symbol: "checkmark", "clean")
            legendItem(Theme.wrong.opacity(0.6), symbol: "xmark", "Mistakes")
            HStack(spacing: 4) {
                Circle().fill(Theme.warm).frame(width: 6, height: 6)
                Text("Timing").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
    }

    private func legendItem(_ color: Color, symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color).frame(width: 14, height: 14)
                .overlay(Image(systemName: symbol).font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.Palette.ink.opacity(0.8)))
            Text(text).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
        }
    }

    private func cell(_ m: Int, errors: Int, timing: Int) -> some View {
        let fill = errors == 0 ? Theme.correct.opacity(0.28) : Theme.wrong.opacity(min(0.9, 0.35 + 0.15 * Double(errors)))
        return ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: Theme.smallCorner - 2, style: .continuous).fill(fill)
            // Never just color: ✓ clean, ✕ Errors before the measure number.
            HStack(spacing: 2) {
                Image(systemName: errors == 0 ? "checkmark" : "xmark").font(.system(size: 8, weight: .bold))
                Text("\(measureNumbers.indices.contains(m) ? measureNumbers[m] : m + 1)")
                    .font(Theme.Typo.small.weight(.semibold).monospacedDigit())
            }
            .foregroundStyle(errors > 1 ? Color.white : Theme.Palette.ink.opacity(0.8))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if timing > 0 {
                Circle().fill(Theme.warm).frame(width: 6, height: 6).padding(3)
            }
        }
        .frame(maxWidth: 34)
        .frame(height: 26)
    }

    private func accessibilityText(_ idx: [Int], errors: [Int: Int]) -> String {
        let bad = idx.filter { (errors[$0] ?? 0) > 0 }
            .map { "Measure \(measureNumbers.indices.contains($0) ? measureNumbers[$0] : $0 + 1)" }
        return bad.isEmpty ? "Mistake map: all measures clean" : "Mistakes in " + bad.joined(separator: ", ")
    }
}

/// A note with the appropriate action.
private struct HintRow: View {
    var hint: FeedbackHint
    var measureNumbers: [Int]
    var onAction: (HintAction) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(hint.message).font(Theme.Typo.meta).fixedSize(horizontal: false, vertical: true)
                if let extra { Text(extra).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft) }
            }
            Spacer(minLength: Theme.Space.s)
            if let action = hint.action, let title = title(for: action) {
                Button(title) { onAction(action) }
                    .buttonStyle(ChipButtonStyle(isOn: true))
            }
        }
        .padding(Theme.Space.m)
        .background(Theme.Palette.fill, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
    }

    private var symbol: String {
        switch hint.rule {
        case .praise: return "hand.thumbsup"
        case .fatigue: return "cup.and.saucer"
        case .nothingHeard: return "ear.trianglebadge.exclamationmark"
        case .handLag, .weakHand: return "hand.raised"
        case .slowDown: return "tortoise"
        case .confusion: return "bolt"
        default: return "lightbulb"
        }
    }

    private var tint: Color {
        switch hint.rule {
        case .praise: return Theme.correct
        case .nothingHeard: return Theme.wrong
        default: return Theme.warm
        }
    }

    private var extra: String? {
        switch hint.action {
        case .noteFlash: return "You will find Note Flash under Training (⌘4)."
        case .thumbUnderExercise: return "You will find this exercise under Training → Scales & Technique."
        default: return nil
        }
    }

    private func number(_ i: Int) -> Int { measureNumbers.indices.contains(i) ? measureNumbers[i] : i + 1 }

    private func title(for action: HintAction) -> String? {
        switch action {
        case .loop(let m, let tempo):
            let a = number(m.lowerBound), b = number(m.upperBound)
            return a == b ? "Measure \(a) at \(tempo)%" : "Measures \(a)–\(b) at \(tempo)%"
        case .handsSeparately(let hand): return hand == .left ? "Practice Left Hand Only" : "Practice Right Hand Only"
        case .slowDown(let p): return "Practice at \(p)%"
        case .takeBreak: return "Take a Break"
        case .checkFingering(let m): return "View measure \(number(m))"
        case .noteFlash, .thumbUnderExercise: return nil
        }
    }
}

/// Larger buttons for the closing actions.
struct LargeActionStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        TwButtonBody(kind: prominent ? .primary : .secondary, size: .large, pressed: configuration.isPressed) {
            configuration.label.frame(minWidth: 74)
        }
    }
}
