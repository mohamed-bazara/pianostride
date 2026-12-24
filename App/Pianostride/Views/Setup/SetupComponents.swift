import MusicCore
import Notation
import Recognition
import SwiftUI

/// Key/button on the keyboard casing, such as [SHIFT] or [VOICE].
struct KeyCap: View {
    var label: String
    /// Keyboard key (instead of control button): white background.
    var isPianoKey = false

    var body: some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isPianoKey ? Theme.upcoming.opacity(0.14) : Theme.subtleFill,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isPianoKey ? Theme.upcoming.opacity(0.5) : Color.primary.opacity(0.18)))
            .foregroundStyle(isPianoKey ? Theme.upcoming : .primary)
    }
}

/// Part of a user manual.
enum OperationPart: Hashable {
    /// Button on the case.
    case button(String)
    /// Keyboard key (scientific notation, C4 = middle C).
    case key(String)
    case text(String)
    case plus
}

/// Control panel with buttons, keys, and text (“[SHIFT] + [F♯3] (Yamaha: F♯2)”).
struct OperationLine: View {
    var parts: [OperationPart]

    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .button(let s): KeyCap(label: s)
                case .key(let s): KeyCap(label: s, isPianoKey: true)
                case .text(let s): Text(s).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                case .plus: Image(systemName: "plus").font(Theme.Typo.small.weight(.bold)).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Simple line break stack (for command lines and features).
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, width: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxWidth { x = 0; y += lineHeight + lineSpacing; lineHeight = 0 }
            x += s.width + spacing
            width = max(width, x - spacing)
            lineHeight = max(lineHeight, s.height)
        }
        return CGSize(width: width, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        var line: [(LayoutSubview, CGSize, CGFloat)] = []
        func flush() {
            for (v, s, px) in line {
                v.place(at: CGPoint(x: px, y: y + (lineHeight - s.height) / 2), proposal: ProposedViewSize(s))
            }
            line = []
        }
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX {
                flush()
                x = bounds.minX; y += lineHeight + lineSpacing; lineHeight = 0
            }
            line.append((v, s, x))
            x += s.width + spacing
            lineHeight = max(lineHeight, s.height)
        }
        flush()
    }
}

/// Screen keyboard with a marked key and label above it ("F♯3 · in the Yamaha manual F♯2" - Yamaha numbering
/// only as an addition, docs/GLOSSARY.md Rule 5).
struct MarkedKeyboard: View {
    var midi: Int
    var height: CGFloat = 96

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                let g = KeyboardGeometry(width: geo.size.width, height: height)
                let x = g.keys.first { $0.midi == midi }?.frame.midX ?? geo.size.width / 2
                let label = Text(caption).font(Theme.Typo.small.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Theme.Palette.brand, in: Capsule())
                    .foregroundStyle(Theme.Palette.onBrand)
                    .fixedSize()
                ZStack {
                    label.position(x: min(max(x, 150), geo.size.width - 150), y: 12)
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 10)).foregroundStyle(Theme.upcoming)
                        .position(x: x, y: 28)
                }
            }
            .frame(height: 34)
            PianoKeyboardView(marks: [midi: .next(nil)], labels: .cOnly)
                .frame(height: height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Key \(caption)")
    }

    var caption: String {
        let y = CalibrationService.yamahaName(midi), s = CalibrationService.scientificName(midi)
        return midi == KeyboardRange.middleC
            ? "Middle C (\(s)) · \(y) in the Yamaha manual"
            : "\(s) · \(y) in the Yamaha manual"
    }
}

/// Simple progress bar - wrapper for `TwProgressBar`.
struct SoftProgressBar: View {
    var value: Double
    var tint: Color = Theme.Palette.brand

    var body: some View {
        TwProgressBar(value: value, tint: tint, minimumVisible: false)
    }
}

/// Older name for `.tw(.inlineLink)` (Petrol text without padding); new work uses `.tw(.inlineLink)`.
struct TextLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TwButtonBody(kind: .inlineLink, pressed: configuration.isPressed) { configuration.label }
    }
}

/// Segmented selection across the full width - cover for `TwSegmented`.
struct SegmentedChoice<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [(Value, String, String)]

    var body: some View {
        TwSegmented(options.map { .init($0.0, $0.1, symbol: $0.2) }, selection: $selection, fillWidth: true, size: .large)
    }
}

/// Switch that is drawn statically in snapshot mode (the system switch is an NSView).
struct SnapshotSafeSwitchStyle: ToggleStyle {
    @Environment(\.isSnapshot) private var isSnapshot

    func makeBody(configuration: Configuration) -> some View {
        if isSnapshot {
            HStack(alignment: .top) {
                configuration.label
                Spacer()
                Capsule().fill(configuration.isOn ? Theme.Palette.brand : Theme.Palette.track)
                    .frame(width: 38, height: 22)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).shadow(radius: 0.5).padding(2)
                    }
            }
        } else {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

/// Decimal number with German comma.
func decimalText(_ v: Double, digits: Int = 2) -> String {
    String(format: "%.\(digits)f", locale: Locale(identifier: "en_GB"), v)
}

/// Small status label (green = ok, brass = note, red = problem, gray = open) - Case for `TwBadge`.
struct StatusBadge: View {
    enum Tone { case ok, info, problem, neutral }
    var text: String
    var tone: Tone

    var body: some View {
        TwBadge(text: text, symbol: symbol, tone: badgeTone)
    }

    private var symbol: String {
        switch tone {
        case .ok: return "checkmark.circle.fill"
        case .info: return "exclamationmark.circle.fill"
        case .problem: return "xmark.octagon.fill"
        case .neutral: return "circle.dashed"
        }
    }

    private var badgeTone: TwBadge.Tone {
        switch tone {
        case .ok: return .correct
        case .info: return .attention
        case .problem: return .wrong
        case .neutral: return .neutral
        }
    }
}

/// Measurement card: title, explanation, start button, progress and result.
struct MeasureCard<Result: View>: View {
    var title: String
    var symbol: String
    var explanation: String
    var buttonTitle: String
    var isRunning: Bool
    var isDisabled = false
    var progress: Double = 0
    var prompt: String = ""
    var error: String?
    var start: () -> Void
    var cancel: (() -> Void)?
    /// Head as `SectionTitle`, explanation behind ⓘ (Audio & Calibration); otherwise symbol tile and
    /// explanation as text (first launch, where the instructions should remain visible).
    var explanationInInfo = false
    @ViewBuilder var result: Result

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if explanationInInfo {
                HStack(alignment: .top, spacing: Theme.Space.m) {
                    SectionTitle(title: title, symbol: symbol, info: explanation)
                    Spacer(minLength: Theme.Space.m)
                    action
                }
            } else {
                HStack(alignment: .top, spacing: Theme.Space.m) {
                    Image(systemName: symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.Palette.brand)
                        .frame(width: 34, height: 34)
                        .background(Theme.Palette.brandSoft, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                        Text(explanation).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: Theme.Space.m)
                    action
                }
            }
            if isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    SoftProgressBar(value: progress)
                    if !prompt.isEmpty {
                        Label(prompt, systemImage: "hand.point.right").font(Theme.Typo.meta.weight(.medium))
                    }
                }
            }
            if let error { InfoBanner(kind: .warning, text: error) }
            result
        }
        .card()
    }

    @ViewBuilder private var action: some View {
        if isRunning {
            if let cancel { Button("Cancel", action: cancel).buttonStyle(.twQuiet) }
        } else {
            Button(buttonTitle, action: start).buttonStyle(.twSecondary).disabled(isDisabled)
        }
    }
}

/// Line below a fresh measurement result: saved (for which device) or why not. Earlier versions: You couldn't
/// see anywhere whether a measurement had been saved – only restarting the device showed that it hadn't.
struct SaveStateNote: View {
    var cal: CalibrationService
    var job: CalibrationService.Job
    /// What was saved, e.g. “tuning (+2 cents)”; nil = “Saved …”.
    var what: String?

    var body: some View {
        if cal.isSaved(job) {
            let device = cal.savedDeviceName ?? cal.currentInputName
            Label(what.map { "\($0) saved for “\(device)”." } ?? "Saved for “\(device)”.",
                  systemImage: "checkmark.circle.fill")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.correctInk)
        } else if let reason = cal.notSavedReason(job) {
            Label(reason, systemImage: "exclamationmark.circle")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
        }
    }
}

/// Value from the saved profile, as long as it has not been measured again in this session - after a restart
/// you can see that the measurement has been retained.
struct StoredValueNote: View {
    var text: String
    var profileDate: Date

    var body: some View {
        Label("\(text) · profile from \(profileDate.formatted(date: .numeric, time: .shortened))",
              systemImage: "externaldrive.badge.checkmark")
            .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
    }
}

/// Row "Value - Description" in results.
struct ResultFigure: View {
    var value: String
    var label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(Theme.Typo.number(size: 17)).foregroundStyle(Theme.Palette.ink)
            Text(label).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
        }
    }
}

/// Evaluation of a test item (listening test).
struct AdviceRow: View {
    var advice: HearingTestAdvice

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            Image(systemName: symbol).foregroundStyle(color).font(.body.weight(.semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text(advice.title).font(Theme.Typo.meta.weight(.semibold))
                Text(advice.detail).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var symbol: String {
        switch advice.kind {
        case .ok: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .problem: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch advice.kind {
        case .ok: return Theme.correct
        case .info: return Theme.warm
        case .problem: return Theme.wrong
        }
    }
}

/// Level indicator with start button and condition (for calibration, assistant, first start).
struct LiveLevelRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    /// Example levels for snapshots (RMS and peak in dBFS).
    var sample: (rms: Float, peak: Float)?

    var body: some View {
        let audio = model.audio
        let active = audio.isListening || sample != nil
        HStack(spacing: Theme.Space.m) {
            Image(systemName: active ? "waveform" : "waveform.slash")
                .foregroundStyle(active ? Theme.correct : Theme.Palette.inkSoft)
                .frame(width: 20)
            if let sample {
                StaticLevelBar(rmsDB: sample.rms, peakDB: sample.peak)
            } else {
                LevelMeter(level: audio.level)
            }
            Text(levelText)
                .font(Theme.Typo.small.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                .frame(width: 74, alignment: .trailing)
            if !isSnapshot, !audio.isListening {
                Button(audio.isPreparing ? "Starting …" : "Listening") {
                    Task { try? await model.onboarding.calibration.ensureListening() }
                }
                .disabled(audio.isPreparing)
            }
        }
    }

    private var levelText: String {
        if let sample { return String(format: "%.0f dBFS", sample.rms) }
        guard let l = model.audio.level else { return "—" }
        return l.clipping ? "clipped" : String(format: "%.0f dBFS", l.rmsDB)
    }
}

/// Static reproduction of `LevelMeter` (snapshots, example values).
struct StaticLevelBar: View {
    var rmsDB: Float
    var peakDB: Float
    var floorDB: Float = -70

    var body: some View {
        GeometryReader { geo in
            let rms = CGFloat(max(0, min(1, (rmsDB - floorDB) / -floorDB)))
            let peak = CGFloat(max(0, min(1, (peakDB - floorDB) / -floorDB)))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.subtleFill)
                Capsule().fill(LinearGradient(colors: [Theme.correct, Theme.correct, Theme.warm, Theme.wrong],
                                              startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) { Rectangle().frame(width: geo.size.width * rms) }
                Rectangle().fill(Color.primary.opacity(0.6)).frame(width: 2).offset(x: max(0, geo.size.width * peak - 1))
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Input level")
        .accessibilityValue(String(format: "%.0f dB", rmsDB))
    }
}

/// Verdict in words (for noise and level).
extension NoiseFloorResult.Verdict {
    var tone: StatusBadge.Tone {
        switch self {
        case .quiet, .ok: return .ok
        case .noisy: return .info
        case .tooNoisy, .silentInput: return .problem
        }
    }

    var titleText: String {
        switch self {
        case .silentInput: return "No signal"
        case .quiet: return "Very quiet"
        case .ok: return "Quiet enough"
        case .noisy: return "A little loud"
        case .tooNoisy: return "Too loud"
        }
    }
}

extension LevelCheckResult.Verdict {
    var tone: StatusBadge.Tone {
        switch self {
        case .ok: return .ok
        case .tooQuiet: return .info
        case .noSignal, .tooLoud: return .problem
        }
    }

    var titleText: String {
        switch self {
        case .noSignal: return "No note"
        case .tooQuiet: return "Too quiet"
        case .ok: return "Level is right"
        case .tooLoud: return "Clipped"
        }
    }

    /// Operating hint for the keyboard (manual p. 6).
    var volumeHint: String? {
        switch self {
        case .tooQuiet, .noSignal: return "Turn the keyboard up: MASTER VOLUME [+] (manual p. 6)."
        case .tooLoud: return "Turn the keyboard down: MASTER VOLUME [−] (manual p. 6)."
        case .ok: return nil
        }
    }
}
