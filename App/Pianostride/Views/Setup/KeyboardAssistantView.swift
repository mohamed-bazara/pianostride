import MusicCore
import Recognition
import SwiftUI

/// A step in the initial setup of the PSR-F52 (docs/KEYBOARD.md §3.1).
struct KeyboardSetupStep: Identifiable, Hashable {
    let id: Int
    let title: String
    let reason: String
    let operation: [OperationPart]
    /// Expected text on the display (nil = check without the display).
    var display: String?
    let control: String
    let source: String
    /// Keyboard key pressed with [SHIFT] (MIDI, scientific notation).
    var shiftKey: Int?
    var optional = false
    var microphoneOnly = false

    /// Keyboard key of a [SHIFT] function, with the same MIDI value as `shiftKey`: scientific name on the
    /// key, Yamaha numbering only as a marked addition (docs/GLOSSARY.md, Rule 5), e.g., [B5] (Yamaha: B4).
    private static func keyParts(_ midi: Int) -> [OperationPart] {
        let name = CalibrationService.scientificName(midi)
        return [.key(midi == KeyboardRange.middleC ? "Middle C (\(name))" : name),
                .text("(Yamaha: \(CalibrationService.yamahaName(midi)))")]
    }

    /// Follow the steps exactly according to KEYBOARD.md §3.1 (PSR-F52 manual, as of 02/2025).
    static let all: [KeyboardSetupStep] = [
        .init(id: 1, title: "Power Adapter Instead of Batteries",
              reason: "Weak batteries distort the sound – recognition then hears wrong notes.",
              operation: [.text("Plug the power adapter PA-130 into"), .button("DC IN")],
              control: "No check needed.", source: "Manual p. 5, 10"),
        .init(id: 2, title: "Unplug Headphones",
              reason: "A plug in the headphone jack mutes the speakers. Then the microphone hears nothing.",
              operation: [.text("Unplug the headphones from"), .button("PHONES/OUTPUT")],
              control: "The speakers sound again.", source: "Manual p. 6", microphoneOnly: true),
        .init(id: 3, title: "Voice 001 “Grand Piano”",
              reason: "Recognition is tuned to the grand piano sound.",
              operation: [.text("Press"), .button("VOICE"), .text(", then"), .button("−"), .text("/"), .button("+"), .text("until 001")],
              display: "001", control: "The display shows “001”.", source: "Manual p. 6–7, 11"),
        .init(id: 4, title: "No Style, No Song",
              reason: "Styles and songs would be heard too and counted as wrong notes.",
              operation: [.text("Don't select a"), .button("STYLE"), .text("; stop anything running with"), .button("START/STOP")],
              control: "No style is running.", source: "Manual p. 7–8"),
        .init(id: 5, title: "Duo Off",
              reason: "In duo mode the keyboard sounds in two halves – notes are then off by an octave.",
              operation: [.button("SHIFT"), .plus] + keyParts(60),
              display: "doF", control: "The display shows “doF”.", source: "Manual p. 9", shiftKey: 60),
        .init(id: 6, title: "Transpose to 0",
              reason: "A changed transpose setting shifts all notes by half steps – it stays saved even after switching off.",
              operation: [.button("SHIFT"), .plus] + keyParts(54),
              display: "00", control: "The display shows “00”.", source: "Manual p. 9", shiftKey: 54),
        .init(id: 7, title: "Tuning 440 Hz",
              reason: "The keyboard permanently stores a changed tuning.",
              operation: [.button("SHIFT"), .plus] + keyParts(58),
              display: "40.0", control: "The display shows “40.0”.", source: "Manual p. 7, 9", shiftKey: 58),
        .init(id: 8, title: "Sustain Off",
              reason: "With sustain, notes ring for a long time and cover the next ones.",
              operation: [.button("SHIFT"), .plus, .button("VOICE"), .text("(toggles)")],
              control: "Listening test: release a key – the note ends quickly. The manual doesn't mention a display for this.",
              source: "Manual p. 8"),
        .init(id: 9, title: "Sound Boost Off",
              reason: "Sound Boost changes the sound and the volume.",
              operation: [.button("SHIFT"), .plus] + keyParts(83),
              display: "boF", control: "The display shows “boF”.", source: "Manual p. 8–9", shiftKey: 83),
        .init(id: 10, title: "Keyboard Metronome Off",
              reason: "Pianostride has its own metronome; two would get in each other's way.",
              operation: [.button("SHIFT"), .plus, .button("TEMPO/TAP")],
              control: "It no longer clicks.", source: "Manual p. 7"),
        .init(id: 11, title: "Extend Auto Power Off",
              reason: "So that the keyboard doesn't switch off in the middle of practice.",
              operation: [.button("SHIFT"), .plus] + keyParts(76) + [.text("several times, until 60, 120 or oFF")],
              display: "oFF", control: "The display shows the chosen value.", source: "Manual p. 9",
              shiftKey: 76, optional: true),
        .init(id: 12, title: "Set the Volume",
              reason: "The keyboard doesn't have to be loud, just clearly louder than the room.",
              operation: [.button("MASTER VOLUME"), .button("+"), .text("/"), .button("−"), .text("until the level meter is green")],
              control: "The level meter below stays in the green range while you play.", source: "Manual p. 6"),
    ]
}

/// Keyboard assistant: step cards with the operation according to the manual, on-screen keyboard and
/// listening test.
struct KeyboardAssistantView: View {
    /// Embedded in the initial start: without side frame and without its own listening test (which follows in
    /// calibration).
    var embedded = false
    var initialStep = 0

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var index: Int?

    private var steps: [KeyboardSetupStep] { KeyboardSetupStep.all }
    private var current: Int { index ?? initialStep }
    private var pageCount: Int { embedded ? steps.count : steps.count + 1 }

    var body: some View {
        if embedded {
            content
        } else {
            Page(title: "Keyboard Assistant", subtitle: "Set up the PSR-F52 in twelve steps",
                 info: "In an emergency, according to the manual (p. 7): factory reset – switch the keyboard off, hold down the highest white key and switch it on. The display shows “CLr”.") {
                content
            }
            .onDisappear { if !isSnapshot { model.onboarding.calibration.releaseListening() } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            stepStrip
            if current < steps.count {
                StepCard(step: steps[current], checked: checkedBinding(steps[current].id), compact: embedded)
            } else {
                HearingTestPanel()
            }
            navigation
        }
    }

    // MARK: Step bar

    private var stepStrip: some View {
        HStack(spacing: 6) {
            ForEach(0..<pageCount, id: \.self) { i in
                let isTest = i == steps.count
                let done = isTest ? false : model.onboarding.keyboardChecked.contains(steps[i].id)
                Button { index = i } label: {
                    ZStack {
                        Circle().fill(i == current ? Theme.Palette.brand : (done ? Theme.correct.opacity(0.18) : Theme.Palette.fill))
                        if isTest {
                            Image(systemName: "ear").font(Theme.Typo.small.weight(.semibold))
                                .foregroundStyle(i == current ? Theme.Palette.onBrand : Theme.Palette.inkSoft)
                        } else if done && i != current {
                            Image(systemName: "checkmark").font(Theme.Typo.small.weight(.bold)).foregroundStyle(Theme.correct)
                        } else {
                            Text("\(i + 1)").font(Theme.Typo.small.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(i == current ? Theme.Palette.onBrand : Theme.Palette.inkSoft)
                        }
                    }
                    .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(isTest ? "Listening Test" : steps[i].title)
                .accessibilityLabel(isTest ? "Listening Test" : "Step \(i + 1): \(steps[i].title)\(done ? ", done" : "")")
                if i < pageCount - 1 {
                    TwDivider().frame(maxWidth: 18)
                }
            }
            Spacer(minLength: 0)
            Text("\(model.onboarding.keyboardChecked.count) of \(steps.count) done")
                .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
        }
    }

    private var navigation: some View {
        HStack {
            Button { index = max(0, current - 1) } label: { Label("Back", systemImage: "chevron.left") }
                .buttonStyle(.twQuiet)
                .disabled(current == 0)
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Spacer()
            if current < pageCount - 1 {
                Button {
                    if current < steps.count { model.onboarding.keyboardChecked.insert(steps[current].id) }
                    index = current + 1
                } label: { Label("Done, Continue", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle()) }
                    .buttonStyle(.twPrimary)
                    .keyboardShortcut(.rightArrow, modifiers: .command)
            }
        }
    }

    private func checkedBinding(_ id: Int) -> Binding<Bool> {
        Binding(get: { model.onboarding.keyboardChecked.contains(id) },
                set: { on in
                    if on { model.onboarding.keyboardChecked.insert(id) } else { model.onboarding.keyboardChecked.remove(id) }
                })
    }
}

/// Symbol to the right of the text (for "Next").
struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon }
    }
}

/// Card of an assistant step.
private struct StepCard: View {
    var step: KeyboardSetupStep
    @Binding var checked: Bool
    var compact = false
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Text("Step \(step.id) of \(KeyboardSetupStep.all.count)")
                    .font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkSoft)
                if step.optional { StatusBadge(text: "optional", tone: .neutral) }
                if step.microphoneOnly {
                    StatusBadge(text: model.audio.inputProfile == .microphone ? "microphone mode only" : "not needed in cable mode",
                                tone: .neutral)
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                Text(step.reason).font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(spacing: Theme.Space.s) {
                    Text("Operation According to the Manual").font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkSoft)
                        .textCase(.uppercase)
                    Text("· \(step.source)").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    if step.shiftKey != nil {
                        InfoTip(text: "Hold down [SHIFT] and briefly press the piano key. The name of the function is printed above the key on the case.")
                    }
                }
                OperationLine(parts: step.operation)
            }
            if let midi = step.shiftKey {
                MarkedKeyboard(midi: midi, height: compact ? 80 : 96)
            }
            HStack(alignment: .center, spacing: Theme.Space.l) {
                if let d = step.display { LCDDisplay(text: d) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check").font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkSoft).textCase(.uppercase)
                    Text(step.control).font(Theme.Typo.meta).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Space.m)
                Toggle("Done", isOn: $checked).toggleStyle(.checkbox)
            }
            if step.id == 12 { LiveLevelRow() }
        }
        .card(padding: Theme.Space.xl)
    }
}

/// Recreate the keyboard display (for display control).
struct LCDDisplay: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 24, weight: .semibold, design: .monospaced))
            .foregroundStyle(Color(light: 0x1F3A2E, dark: 0xB8F0C8))
            .padding(.horizontal, 14).padding(.vertical, 6)
            .frame(minWidth: 84)
            .background(Color(light: 0xC9D8C4, dark: 0x1D2B22), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.black.opacity(0.25), lineWidth: 2))
            .accessibilityLabel("Display shows \(text)")
    }
}

/// Listening test: lowest key, middle C, highest key → tuning, transposition, octave.
struct HearingTestPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    /// For snapshots: fixed results instead of measurement.
    var calibration: CalibrationService?

    private var cal: CalibrationService { calibration ?? model.onboarding.calibration }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .top) {
                SectionTitle(title: "Listening Test", symbol: "ear",
                             subtitle: "Strike three keys one after another. The app checks pitch, tuning, transpose and octave.")
                Spacer()
                if cal.tones.count == CalibrationService.testTones.count {
                    summaryBadge
                }
            }
            ForEach(CalibrationService.testTones, id: \.self) { midi in
                toneRow(midi)
                if midi != CalibrationService.testTones.last { TwDivider() }
            }
            if !cal.tones.isEmpty {
                SaveStateNote(cal: cal, job: .tone(KeyboardRange.middleC),
                              what: cal.measuredTuningCents.map { String(format: "Tuning (%+.0f cents)", $0) })
            }
        }
        .card(padding: Theme.Space.xl)
    }

    private var summaryBadge: some View {
        let advices = cal.tones.values.map(CalibrationService.advice(for:))
        let problems = advices.filter { $0.kind == .problem }.count
        return StatusBadge(text: problems == 0 ? "Everything is fine" : "\(problems) issue\(problems == 1 ? "" : "s")",
                           tone: problems == 0 ? .ok : .problem)
    }

    @ViewBuilder
    private func toneRow(_ midi: Int) -> some View {
        let running = cal.running == .tone(midi)
        HStack(alignment: .top, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title(midi)).font(Theme.Typo.heading)
                Text(subtitle(midi)).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                if running {
                    ProgressView().controlSize(.small)
                    Text(cal.prompt).font(.callout.weight(.medium))
                } else if let r = cal.tones[midi] {
                    AdviceRow(advice: CalibrationService.advice(for: r)).padding(.top, 4)
                    if r.fundamentalMissing {
                        Text("The fundamental barely arrives (small speakers) – the app calculates it from the overtones.")
                            .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    }
                } else if let e = cal.error(for: .tone(midi)) {
                    Text(e).font(Theme.Typo.meta).foregroundStyle(Theme.wrong)
                }
            }
            Spacer(minLength: Theme.Space.m)
            PianoKeyboardView(range: 36...96, marks: [midi: mark(cal.tones[midi])], labels: .none)
                .frame(width: 220, height: 34)
                .accessibilityHidden(true)
            // tw style instead of a system button: when disabled, pale text on `track` instead of petrol on
            // dark.
            Group {
                if running {
                    Button("Cancel") { cal.cancel() }
                } else {
                    Button(cal.tones[midi] == nil ? "Check" : "Repeat") { cal.testTone(midi) }
                        .disabled(cal.isBusy || isSnapshot)
                }
            }
            .buttonStyle(.twSecondary)
        }
    }

    private func mark(_ result: TuningResult?) -> KeyMark {
        guard let result else { return .next(nil) }
        return CalibrationService.advice(for: result).kind == .problem ? .wrong : .correct
    }

    private func title(_ midi: Int) -> String {
        switch midi {
        case KeyboardRange.lowest: return "Lowest Key"
        case KeyboardRange.middleC: return "Middle C"
        default: return "Highest Key"
        }
    }

    private func subtitle(_ midi: Int) -> String {
        switch midi {
        case KeyboardRange.lowest: return "C2 · C1 in the Yamaha manual"
        case KeyboardRange.middleC: return "C4 · C3 in the Yamaha manual"
        default: return "C7 · C6 in the Yamaha manual"
        }
    }
}
