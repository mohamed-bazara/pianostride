import AppKit
import Recognition
import SoundEngine
import SwiftUI

/// First start (Sheet ~900×640): Welcome → Entrance → Approval → Keyboard → Calibration → Sitting position →
/// Start. Each step can be skipped and repeated later under Settings.
struct OnboardingFlowView: View {
    enum Step: Int, CaseIterable, Identifiable {
        case welcome, input, permission, keyboard, calibration, posture, start

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .welcome: return "Welcome"
            case .input: return "Choose Input"
            case .permission: return "Microphone Access"
            case .keyboard: return "Set Up Keyboard"
            case .calibration: return "Calibration"
            case .posture: return "Seating & Posture"
            case .start: return "Let's Go"
            }
        }

        var symbol: String {
            switch self {
            case .welcome: return "hand.wave"
            case .input: return "cable.connector"
            case .permission: return "mic"
            case .keyboard: return "pianokeys"
            case .calibration: return "waveform"
            case .posture: return "figure.seated.side.right"
            case .start: return "flag.checkered"
            }
        }
    }

    /// For snapshots: solid step.
    var initialStep: Step?

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion
    @State private var step: Step = .welcome
    @State private var visited: Set<Step> = [.welcome]
    @State private var didAppear = false

    private var cal: CalibrationService { model.onboarding.calibration }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            TwDivider(axis: .vertical)
            VStack(spacing: 0) {
                Group {
                    if isSnapshot {
                        stepContent.frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        ScrollView { stepContent }
                    }
                }
                TwDivider()
                footer
            }
        }
        .frame(width: 900, height: 640)
        .twSheet(surface: Theme.Palette.page)
        .onAppear {
            guard !didAppear else { return }
            didAppear = true
            step = initialStep ?? Step(rawValue: model.onboarding.resumeStep) ?? .welcome
            visited.insert(step)
            if !isSnapshot { cal.refreshDevices() }
        }
        // First start on a different path than "finished" closed: Do not leave the microphone open (the level
        // and calibration here apply).
        .onDisappear { if !isSnapshot { cal.releaseListening() } }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: "pianokeys").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.brand)
                Text("Pianostride").font(Theme.Typo.titleSmall).foregroundStyle(Theme.Palette.ink)
            }
            .padding(.bottom, 2)
            Text("First launch · about 5–8 minutes").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                .padding(.bottom, Theme.Space.l)
            ForEach(Step.allCases) { s in
                Button { go(to: s) } label: {
                    HStack(spacing: Theme.Space.s) {
                        ZStack {
                            Circle().fill(s == step ? Theme.Palette.brand : (visited.contains(s) ? Theme.Palette.correctSoft : Theme.Palette.fill))
                            if visited.contains(s) && s != step && s.rawValue < step.rawValue {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.Palette.correctInk)
                            } else {
                                Text("\(s.rawValue + 1)").font(Theme.Typo.number(size: 12))
                                    .foregroundStyle(s == step ? Theme.Palette.onBrand : Theme.Palette.inkSoft)
                            }
                        }
                        .frame(width: 22, height: 22)
                        Text(s.title).font(Theme.Typo.meta.weight(s == step ? .semibold : .regular))
                            .foregroundStyle(s == step ? Theme.Palette.ink : Theme.Palette.inkSoft)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(s == step ? Theme.Palette.brandSoft : .clear,
                                in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Step \(s.rawValue + 1): \(s.title)")
            }
            Spacer()
        }
        .padding(Theme.Space.xl)
        .frame(width: 230)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.Palette.sidebar)
    }

    // MARK: Skirting board

    private var footer: some View {
        HStack(spacing: Theme.Space.m) {
            Button("Skip Introduction") { model.onboarding.finish(choice: nil) }
                .buttonStyle(.tw(.inlineLink))
                .help("Closes the introduction. Everything can be repeated later under Setup.")
            Spacer()
            if step != .welcome {
                Button("Back") { go(to: Step(rawValue: step.rawValue - 1) ?? .welcome) }
                    .buttonStyle(.twQuiet)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
            }
            if step != .start {
                if step != .welcome {
                    Button("Skip Step") { advance() }
                        .buttonStyle(.twSecondary)
                }
                Button(step == .welcome ? "Let's Go" : "Continue") { advance(saving: true) }
                    // A main button: as long as the release is missing, Petrol belongs to the release button.
                    .buttonStyle(.tw(step == .permission && model.audio.permission != .authorized ? .secondary : .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(cal.isBusy)
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.m)
    }

    private func go(to s: Step) {
        if s != .calibration, step == .calibration { cal.cancel() }
        if reduceMotion { step = s } else { withAnimation(.easeInOut(duration: 0.2)) { step = s } }
        visited.insert(s)
    }

    private func advance(saving: Bool = false) {
        if saving, step == .calibration, cal.hasUnsavedMeasurements { cal.saveProfileFromUI() }
        if let next = Step(rawValue: step.rawValue + 1) { go(to: next) }
    }

    // MARK: Content

    @ViewBuilder
    private var stepContent: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            switch step {
            case .welcome: WelcomeStep()
            case .input: InputStep()
            case .permission: PermissionStep()
            case .keyboard:
                header("Set Up Keyboard", "Twelve short steps on the PSR-F52. Tick off what is done.")
                KeyboardAssistantView(embedded: true)
            case .calibration: CalibrationStep()
            case .posture: PostureStep()
            case .start: StartStep()
            }
        }
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.vertical, Theme.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ title: String, _ text: String) -> some View {
        OnboardingHeader(title: title, text: text)
    }
}

private struct OnboardingHeader: View {
    var title: String
    var text: String
    /// Explanation behind an ⓘ next to the title (instead of permanent gray text).
    var info: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Text(title).font(Theme.Typo.display).foregroundStyle(Theme.Palette.ink)
                if let info { InfoTip(text: info) }
            }
            Text(text).font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 1 Welcome

private struct WelcomeStep: View {
    private let can = [
        "Hears which keys you play via microphone or cable – chords too.",
        "Takes you from the first note to pieces with both hands.",
        "Shows notes, keys and fingering – and gives instant feedback.",
        "Works completely offline: nothing leaves your Mac.",
    ]
    private let cannot = [
        "Judge dynamics – your PSR-F52 doesn't respond to how hard you strike the keys.",
        "See your hands – for posture there are explanations and self-checks.",
        "Teach the sustain pedal – your keyboard has no pedal jack.",
        "Replace a teacher. Recognition can be wrong with low octave grips.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            HStack(spacing: Theme.Space.l) {
                Image(systemName: "pianokeys")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Theme.Palette.brand)
                    .frame(width: 64, height: 64)
                    .background(Theme.Palette.brandSoft, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                OnboardingHeader(title: "Welcome to Pianostride",
                                 text: "Let's set up your keyboard and note recognition. You need your keyboard plugged in and about five quiet minutes.",
                                 info: "Every step can be skipped and repeated later under Setup.")
            }
            HStack(alignment: .top, spacing: Theme.Space.l) {
                column(title: "What Pianostride Can Do", symbol: "checkmark.circle.fill", tint: Theme.Palette.correct, items: can)
                column(title: "What Pianostride Can't Do", symbol: "minus.circle.fill", tint: Theme.Palette.inkFaint, items: cannot)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func column(title: String, symbol: String, tint: Color, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Image(systemName: symbol).foregroundStyle(tint)
                    Text(item).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }
}

// MARK: - 2 Input

private struct InputStep: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        @Bindable var audio = model.audio
        let cal = model.onboarding.calibration
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            OnboardingHeader(title: "How Should Pianostride Listen?",
                             text: "Your PSR-F52 has no USB and no MIDI. That is why the app listens to the sound – through a microphone or an audio cable.")
            HStack(spacing: Theme.Space.l) {
                choice(.microphone, symbol: "mic", title: "Microphone", badge: "Standard",
                       text: "The keyboard plays through its speakers, the Mac listens. Nothing to buy. Headphones are possible on the Mac, but not in the keyboard.")
                choice(.cable, symbol: "cable.connector", title: "Cable", badge: "for quiet practice",
                       text: "From the keyboard's headphone output into a line input (e.g. a USB audio interface). Cleanest signal, headphones possible.")
            }
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Inputs on this Mac").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                if isSnapshot {
                    deviceRow(name: "MacBook Air Microphone", detail: "built-in", selected: true)
                } else if cal.inputs.isEmpty {
                    Text("No inputs found.").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                } else {
                    ForEach(cal.inputs) { d in
                        Button { cal.selectInput(d.id) } label: {
                            deviceRow(name: d.name, detail: d.transport.displayName, selected: d.id == cal.selectedInputID)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if audio.permission == .authorized { LiveLevelRow().padding(.top, 4) }
            }
            .card()
            if audio.inputProfile == .microphone {
                // General note, no error state: a quiet line instead of a red warning.
                Label("No headphones in the keyboard – otherwise the microphone hears nothing.", systemImage: "headphones.slash")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink)
            }
        }
    }

    private func choice(_ profile: InputProfile, symbol: String, title: String, badge: String, text: String) -> some View {
        let selected = model.audio.inputProfile == profile
        return Button { model.audio.inputProfile = profile } label: {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack {
                    Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Theme.Palette.brand)
                    Spacer()
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .font(Theme.Typo.heading).foregroundStyle(selected ? Theme.Palette.brand : Theme.Palette.inkFaint)
                }
                HStack(alignment: .center, spacing: Theme.Space.s) {
                    Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    TwBadge(text: badge, tone: selected ? .brand : .neutral)
                }
                Text(text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .contentShape(Rectangle())
            .card()
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .strokeBorder(selected ? Theme.Palette.brand : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func deviceRow(name: String, detail: String, selected: Bool) -> some View {
        HStack {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Theme.Palette.brand : Theme.Palette.inkFaint)
            Text(name).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
            Text(detail).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            Spacer()
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

// MARK: - 3 Permission

private struct PermissionStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let permission = model.audio.permission
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            OnboardingHeader(title: "Allow Microphone Access",
                             text: "macOS asks once whether Pianostride may use the audio input – for the cable too.")
            HStack(alignment: .top, spacing: Theme.Space.l) {
                Image(systemName: "lock.shield").font(.system(size: 34)).foregroundStyle(Theme.Palette.brand)
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("“Pianostride only listens to recognize the notes you play. Nothing leaves your Mac.”")
                        .font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink).fixedSize(horizontal: false, vertical: true)
                    Text("Nothing is recorded unless you start a recording yourself.")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            .card(padding: Theme.Space.xl)
            HStack(spacing: Theme.Space.m) {
                switch permission {
                case .authorized:
                    StatusBadge(text: "Allowed", tone: .ok)
                    Text("All ready.").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                case .notDetermined:
                    Button("Allow Microphone Access") { Task { await model.audio.requestPermission() } }
                        .buttonStyle(.twPrimary).controlSize(.large)
                case .denied, .restricted:
                    StatusBadge(text: "Denied", tone: .problem)
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.twPrimary).controlSize(.large)
                }
            }
            if permission == .denied || permission == .restricted {
                InfoBanner(kind: .warning, text: "Without access Pianostride can't hear. Turn on “Pianostride” under Privacy & Security → Microphone, then relaunch the app.")
            }
        }
    }
}

// MARK: - 5 Calibration (short)

private struct CalibrationStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cal = model.onboarding.calibration
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            OnboardingHeader(title: "Quick Calibration",
                             text: "Three measurements, about a minute in total: silence, volume and three test notes.",
                             info: "“Continue” saves the measurements. You will find latency and the sound calibration of all 61 keys later under Setup → Audio & Calibration.")
            MeasureCard(title: "1 · Silence (5 s)", symbol: "aqi.low",
                        explanation: "Don't play, don't speak. The app measures the background noise of the room.",
                        buttonTitle: cal.noise == nil ? "Measure" : "Repeat", isRunning: cal.running == .noise,
                        isDisabled: cal.isBusy, progress: cal.progress, prompt: cal.prompt, error: cal.error(for: .noise),
                        start: { cal.measureNoise() }, cancel: { cal.cancel() }) {
                if let n = cal.noise {
                    HStack {
                        StatusBadge(text: n.verdict.titleText, tone: n.verdict.tone)
                        Text(n.message).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).lineLimit(2)
                    }
                }
            }
            MeasureCard(title: "2 · Volume", symbol: "speaker.wave.2",
                        explanation: "Play a few notes. Set MASTER VOLUME so that the meter stays green.",
                        buttonTitle: cal.level == nil ? "Check (6 s)" : "Repeat", isRunning: cal.running == .level,
                        isDisabled: cal.isBusy, progress: cal.progress, prompt: cal.prompt, error: cal.error(for: .level),
                        start: { cal.checkLevel() }, cancel: { cal.cancel() }) {
                LiveLevelRow()
                if let l = cal.level {
                    HStack {
                        StatusBadge(text: l.verdict.titleText, tone: l.verdict.tone)
                        Text(l.verdict.volumeHint ?? l.message).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).lineLimit(2)
                    }
                }
            }
            HearingTestPanel()
        }
    }
}

// MARK: - 6 Posture

private struct PostureStep: View {
    @Environment(AppModel.self) private var model

    static let items = [
        "Keys at about elbow height, forearms roughly horizontal",
        "Sitting on the front half of the chair, back upright",
        "Feet flat on the floor",
        "Elbows slightly in front of the body, arms not fully stretched",
        "Middle C roughly in front of the center of your body",
        "Hands naturally curved, shoulders relaxed",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            OnboardingHeader(title: "Seating & Posture",
                             text: "Good posture saves effort and protects your hands and back. Pianostride can't see you – check it yourself.")
            HStack(alignment: .top, spacing: Theme.Space.xl) {
                // Without a finished animation, there is no empty frame - the list then takes up the entire
                // width.
                if ExplainAnimationView.isAvailable("sitting-posture") {
                    ExplainAnimationView(id: "sitting-posture")
                        .frame(width: 260, height: 300)
                }
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    ForEach(Array(Self.items.enumerated()), id: \.offset) { i, item in
                        Toggle(isOn: binding(i)) {
                            Text(item).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .toggleStyle(OnboardingCheckStyle())
                    }
                    Text("\(model.onboarding.postureChecked.count) of \(Self.items.count) checked")
                        .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func binding(_ i: Int) -> Binding<Bool> {
        Binding(get: { model.onboarding.postureChecked.contains(i) },
                set: { on in
                    if on { model.onboarding.postureChecked.insert(i) } else { model.onboarding.postureChecked.remove(i) }
                })
    }
}

/// Check in pure SwiftUI (Petrol if set) - instead of the AppKit checkbox.
private struct OnboardingCheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(configuration.isOn ? Theme.Palette.brand : Theme.Palette.inkFaint)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? [.isSelected] : [])
        .accessibilityValue(configuration.isOn ? "checked" : "open")
    }
}

// MARK: - 7 Start

private struct StartStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            OnboardingHeader(title: "Where Do You Start?",
                             text: "You can change this at any time. The path adapts to what you already know.")
            HStack(alignment: .top, spacing: Theme.Space.l) {
                card(symbol: "leaf", tint: Theme.Palette.brand, title: "I'm starting from scratch",
                     text: "First notes, finding your way around the keys, rhythm – step by step. Recommended for everyone who has never played the piano.",
                     button: "Start from the Beginning", prominent: true) {
                    model.onboarding.finish(choice: .beginner)
                }
                card(symbol: "forward", tint: Theme.Palette.inkSoft, title: "I already know a bit",
                     text: "On the path you can complete any stage with a short skip test. We will open the path for you.",
                     button: "Go to Path", prominent: false) {
                    model.onboarding.finish(choice: .experienced)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            summary
        }
    }

    /// Short status of the setup - honestly, what's still missing.
    private var summary: some View {
        let o = model.onboarding
        let calibrated = o.calibration.activeProfile != nil || o.calibration.hasUnsavedMeasurements
        return HStack(spacing: Theme.Space.s) {
            Text("Your status:").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            StatusBadge(text: "Input \(model.audio.inputProfile.displayName)", tone: .ok)
            StatusBadge(text: "Keyboard \(o.keyboardChecked.count)/\(KeyboardSetupStep.all.count)",
                        tone: o.keyboardChecked.count == KeyboardSetupStep.all.count ? .ok : .neutral)
            StatusBadge(text: calibrated ? "Calibrated" : "Not Calibrated", tone: calibrated ? .ok : .info)
            Spacer(minLength: 0)
        }
    }

    private func card(symbol: String, tint: Color, title: String, text: String, button: String, prominent: Bool,
                      action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Image(systemName: symbol).font(.system(size: 24, weight: .medium)).foregroundStyle(tint)
                .frame(width: 52, height: 52)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            Text(text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.s)
            if prominent {
                Button(button, action: action).buttonStyle(.twPrimary).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(button, action: action).buttonStyle(.twSecondary).controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
        .card(padding: Theme.Space.xl)
    }
}
