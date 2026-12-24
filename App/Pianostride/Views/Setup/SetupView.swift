import AppKit
import MusicCore
import Persistence
import SoundEngine
import SwiftUI

/// Goals within the institution.
enum SetupRoute: Hashable {
    case assistant, calibration, diagnosis
}

/// Setup: Overview with status and the three tools (Keyboard Assistant, Audio & Calibration, Diagnostics).
struct SetupView: View {
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var path: [SetupRoute] = []

    var body: some View {
        if isSnapshot {
            SetupOverview(status: .sample) { _ in }
        } else {
            NavigationStack(path: $path) {
                SetupOverview(status: nil) { path.append($0) }
                    .navigationDestination(for: SetupRoute.self) { route in
                        switch route {
                        case .assistant: KeyboardAssistantView().navigationTitle("Keyboard Assistant")
                        case .calibration: AudioCalibrationView().navigationTitle("Audio & Calibration")
                        case .diagnosis: DiagnoseView().navigationTitle("Diagnostics Tool")
                        }
                    }
            }
        }
    }
}

/// Setup status (live or example of snapshots).
struct SetupStatus {
    var permission: MicrophonePermission
    var inputName: String
    var inputDetail: String
    var profile: InputProfileName
    var lastCalibration: CalibrationProfileRecord?
    var assistantDone: Int
    var templatesDone: Int
    var diagnosticTakes: Int

    enum InputProfileName: String { case microphone = "Microphone", cable = "Cable" }

    static let sample = SetupStatus(
        permission: .authorized, inputName: "MacBook Air Microphone", inputDetail: "built-in",
        profile: .microphone,
        lastCalibration: CalibrationProfileRecord(inputDeviceUID: "BuiltInMicrophoneDevice", inputKind: .mic,
                                                  noiseFloorDB: -58, latencyMs: 38, tuningCents: 2,
                                                  createdAt: Date(timeIntervalSinceNow: -2 * 86_400), isActive: true),
        assistantDone: 12, templatesDone: 0, diagnosticTakes: 0)
}

private struct SetupOverview: View {
    var status: SetupStatus?
    var navigate: (SetupRoute) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    private var s: SetupStatus {
        if let status { return status }
        let engine = model.audio.engine
        let device = engine.currentInputDevice
        let cal = model.onboarding.calibration
        return SetupStatus(permission: model.audio.permission,
                           inputName: device?.name ?? "Default Input",
                           inputDetail: device?.transport.displayName ?? "",
                           profile: model.audio.inputProfile == .cable ? .cable : .microphone,
                           lastCalibration: cal.activeProfile,
                           assistantDone: model.onboarding.keyboardChecked.count,
                           templatesDone: cal.templateDone.count,
                           diagnosticTakes: model.onboarding.diagnostics.takes.count)
    }

    var body: some View {
        Page(title: "Setup", subtitle: "Keyboard, audio and calibration") {
            statusCard
            HStack(alignment: .top, spacing: Theme.Space.l) {
                ToolCard(symbol: "pianokeys", tint: Theme.rightHand, title: "Keyboard Assistant",
                         text: "Set up the PSR-F52 in twelve steps.",
                         meta: "\(s.assistantDone) of \(KeyboardSetupStep.all.count) steps done",
                         progress: Double(s.assistantDone) / Double(KeyboardSetupStep.all.count),
                         shortcut: "1") { navigate(.assistant) }
                ToolCard(symbol: "waveform.badge.mic", tint: Theme.upcoming, title: "Audio & Calibration",
                         text: "Input, level, noise, latency and tuning.",
                         meta: s.lastCalibration == nil ? "Not calibrated yet" : "Calibrated",
                         progress: nil, shortcut: "2") { navigate(.calibration) }
                ToolCard(symbol: "stethoscope", tint: Theme.Palette.brand, title: "Diagnostics Tool",
                         text: "Play and analyze test sequences.",
                         meta: s.diagnosticTakes == 0 ? "For advanced users" : "\(s.diagnosticTakes) recordings in this session",
                         progress: nil, shortcut: "3") { navigate(.diagnosis) }
            }
            .fixedSize(horizontal: false, vertical: true)
            namingCard
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "arrow.counterclockwise.circle").font(.system(size: 20)).foregroundStyle(Theme.Palette.inkSoft)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Repeat Introduction").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    Text("All steps from the first launch once more.")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        .help("Welcome, input, access, keyboard, calibration and posture")
                }
                Spacer()
                Button("Open Introduction") { model.onboarding.present() }
                    .buttonStyle(.twSecondary)
                    .disabled(isSnapshot)
            }
            .card()
        }
        .task {
            guard !isSnapshot else { return }
            model.audio.refreshPermission()
            await model.onboarding.calibration.loadActiveProfile()
            model.onboarding.calibration.loadTemplateState()
        }
    }

    // MARK: Status

    private var statusCard: some View {
        HStack(alignment: .top, spacing: 0) {
            statusItem(symbol: "mic.fill", title: "Microphone Access") {
                switch s.permission {
                case .authorized:
                    StatusBadge(text: "Allowed", tone: .ok)
                    Text("Nothing leaves your Mac.")
                        .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                        .help("Pianostride only listens to recognize your notes. Nothing leaves your Mac.")
                case .notDetermined:
                    StatusBadge(text: "Not asked yet", tone: .neutral)
                    Button("Allow Now") { Task { await model.audio.requestPermission() } }
                        .buttonStyle(.twPrimary)
                case .denied, .restricted:
                    StatusBadge(text: "Denied", tone: .problem)
                    Button("Open System Settings") { Self.openPrivacySettings() }
                        .buttonStyle(.twPrimary)
                }
            }
            TwDivider().padding(.horizontal, Theme.Space.l)
            statusItem(symbol: "cable.connector", title: "Input") {
                Text(s.inputName).font(Theme.Typo.body.weight(.medium)).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                Text("Profile \(s.profile.rawValue)" + (s.inputDetail.isEmpty ? "" : " · \(s.inputDetail)"))
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
            TwDivider().padding(.horizontal, Theme.Space.l)
            statusItem(symbol: "slider.horizontal.3", title: "Last Calibration") {
                if let p = s.lastCalibration {
                    Text(p.createdAt.formatted(date: .abbreviated, time: .shortened)).font(Theme.Typo.body.weight(.medium))
                        .foregroundStyle(Theme.Palette.ink)
                    Text(String(format: "Noise %.0f dBFS · latency %.0f ms · tuning %+.0f cents",
                                p.noiseFloorDB, p.latencyMs, p.tuningCents))
                        .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                } else {
                    StatusBadge(text: "Not calibrated yet", tone: .info)
                    Text("Takes about three minutes.").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .card()
    }

    private func statusItem<C: View>(symbol: String, title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkSoft)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var namingCard: some View {
        HStack(alignment: .center, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: Theme.Space.s) {
                    Text("Key Names: One Key, Two Notations").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    InfoTip(text: "Pianostride counts octaves scientifically, as in sheet music and textbooks: middle C is called C4. Yamaha calls the same key C3 in its manual. Wherever the app names a key for a setting, both are given.")
                }
                Text("Middle C is called C4 here, C3 in the Yamaha manual.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 380, alignment: .leading)
            MarkedKeyboard(midi: KeyboardRange.middleC, height: 64)
        }
        .card()
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Card of an installation tool (entire card clickable).
private struct ToolCard: View {
    var symbol: String
    var tint: Color
    var title: String
    var text: String
    var meta: String
    var progress: Double?
    var shortcut: KeyEquivalent
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Text(text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let progress { SoftProgressBar(value: progress, tint: tint) }
                HStack {
                    Text(meta).font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.ink)
                    Spacer()
                    Image(systemName: "chevron.right").font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkFaint)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .card()
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: [.command, .option])
        .accessibilityHint("Opens \(title)")
    }
}
