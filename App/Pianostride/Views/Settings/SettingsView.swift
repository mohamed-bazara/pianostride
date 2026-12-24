import Learning
import MusicCore
import Persistence
import Recognition
import SoundEngine
import SwiftUI

/// Areas of the settings window (⌘,), FEATURE-SPEC §13 and §15.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, profiles, audio, appearance, health, data
    var id: String { rawValue }
    /// Most recently opened area (also for opening an area from the outside, e.g., "Manage profiles ...").
    static let storageKey = "settings.lastTab"

    var title: String {
        switch self {
        case .general: return "General"
        case .profiles: return "Profiles"
        case .audio: return "Audio"
        case .appearance: return "Appearance"
        case .health: return "Health"
        case .data: return "Data"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .profiles: return "person.2"
        case .audio: return "waveform"
        case .appearance: return "paintpalette"
        case .health: return "figure.mind.and.body"
        case .data: return "externaldrive"
        }
    }
}

/// Settings (⌘,). Note names are intentionally not toggleable: English (glossary) applies.
struct SettingsView: View {
    /// Snapshot: instead of TabView (NSView, not visible in the image) a custom window.
    var snapshotTab: SettingsTab?
    @AppStorage(SettingsTab.storageKey) private var tab: SettingsTab = .general

    var body: some View {
        if let snapshotTab {
            SettingsSnapshotWindow(tab: snapshotTab)
        } else {
            TabView(selection: $tab) {
                ForEach(SettingsTab.allCases) { t in
                    SettingsPane(tab: t)
                        .tabItem { Label(t.title, systemImage: t.symbol) }
                        .tag(t)
                }
            }
            .frame(width: 640)
        }
    }
}

/// Content of a settings area.
struct SettingsPane: View {
    var tab: SettingsTab

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            switch tab {
            case .general: GeneralSettings()
            case .profiles: ProfileSettings()
            case .audio: AudioSettings()
            case .appearance: AppearanceSettings()
            case .health: HealthSettings()
            case .data: DataSettings()
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 640, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.Palette.page)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKeys.defaultHelpLevel) private var helpLevel: String = HelpLevel.a.rawValue

    var body: some View {
        @Bindable var learning = model.learning
        SettingsGroup(title: "Note Names", footer: "This is how notes are written throughout the app – in lessons, games and the notation.") {
            SettingsRow(title: "Notation", detail: "English with ♯ and ♭. There is no H: the note is called B.") {
                Text("C D E F G A B").font(Theme.Typo.body.weight(.semibold)).foregroundStyle(Theme.Palette.ink).monospaced()
            }
            SettingsRow(title: "Octave", detail: "The Yamaha manual calls middle C “C3”.",
                        info: "Yamaha counts octaves one lower than sheet music and textbooks.") {
                Text("Middle C = \(PitchLabel.name(60))").font(Theme.Typo.body.weight(.semibold)).foregroundStyle(Theme.Palette.ink)
            }
        }
        SettingsGroup(title: "Practice") {
            SettingsRow(title: "Help for Your Own Pieces",
                        detail: "Level \(currentHelp.rawValue): \(currentHelp.descriptionText).",
                        info: "Applies to your own pieces from the Workshop; lessons and library choose suitable help themselves.") {
                ChoiceBar(options: HelpLevel.allCases.map { ($0.rawValue, $0.rawValue) }, selection: $helpLevel, compact: true)
                    .frame(width: 168)
                    .accessibilityLabel("Help Level")
            }
            SettingsRow(title: "Daily Plan", detail: "Length of the plan under “Today”.",
                        info: "Short and regular works better than rare and long.") {
                ChoiceBar(options: [(5, "5 min"), (30, "30 min")], selection: $learning.dailyMinutes, compact: true)
                    .frame(width: 168)
                    .accessibilityLabel("Length of the daily plan")
            }
        }
        SettingsGroup(title: "Setup") {
            SettingsRow(title: "Introduction", detail: "Everything once more, step by step.",
                        info: "Go through keyboard, posture, microphone and starting point again.") {
                // The first-start sheet hangs on the obscured main area: do not open during an exercise.
                Button("Repeat Introduction") { model.onboarding.present() }
                    .buttonStyle(.twSecondary)
                    .disabled(model.activity != nil)
                    .help(model.activity == nil ? "Starts the introduction in the main window"
                          : "An exercise is filling the window right now. Finish it first, then repeat the introduction.")
            }
        }
    }

    private var currentHelp: HelpLevel { HelpLevel(rawValue: helpLevel) ?? .a }
}

// MARK: - Audio

private struct AudioSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @AppStorage(SettingsKeys.pianoVolume) private var pianoVolume = 0.9
    @AppStorage(SettingsKeys.metronomeVolume) private var metronomeVolume = 0.8
    @AppStorage(SettingsKeys.pianoBrightness) private var brightness = Double(AudioEngine.defaultBrightnessDB)
    @AppStorage(SettingsKeys.pianoRoom) private var pianoRoom = true

    var body: some View {
        @Bindable var audio = model.audio
        SettingsGroup(title: "Input", footer: "The microphone is only used for note recognition. The sound is analyzed on this Mac and not saved – unless you record on purpose.") {
            SettingsRow(title: "Note recognition via", detail: audio.inputProfile == .cable
                        ? "Cable from PHONES/OUTPUT to the Mac."
                        : "Mac close to the keyboard, speakers at medium volume.") {
                ChoiceBar(options: InputProfile.allCases.map { ($0, $0 == .cable ? "Cable" : "Microphone") },
                          selection: $audio.inputProfile, compact: true)
                    .frame(width: 190)
                    .accessibilityLabel("Input for note recognition")
            }
            SettingsRow(title: "Calibration and Diagnostics", detail: model.activity == nil
                        ? "Measure the level and test recognition."
                        : "Only possible after the current exercise.") {
                // During a lesson, the player or game fills the window, the area switch would be invisible;
                // the ongoing exercise would not be discarded.
                Button("Open Setup") { model.selectedSection = .setup }
                    .buttonStyle(.twSecondary)
                    .disabled(model.activity != nil)
                    .help(model.activity == nil ? "Opens the Setup area in the main window"
                          : "An exercise is filling the window right now. Finish it first, then open Setup.")
            }
        }
        SettingsGroup(title: "Volume in the App",
                      footer: "Piano sound: Salamander Grand Piano by Alexander Holm (CC BY 3.0).") {
            SettingsRow(title: "Piano Sound", detail: "Demo playback, playback, on-screen keyboard.") {
                volumeSlider($pianoVolume, title: "Piano sound volume")
            }
            SettingsRow(title: "Brilliance", detail: "How bright the piano sounds.",
                        info: "Soft on the left, clear on the right. You hear a test note when you let go.") {
                HStack(spacing: Theme.Space.s) {
                    Text("soft").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    CalmSlider(value: $brightness, range: 0...Double(AudioEngine.maxBrightnessDB), step: 1, accessibilityTitle: "Brilliance of the piano sound",
                               valueText: "\(Int(brightness.rounded())) decibels of treble boost", onEditingChanged: { editing in
                        if !editing, !isSnapshot { model.audio.playNote(67, duration: 0.9) }
                    })
                    .frame(width: 150)
                    Text("bright").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            SettingsRow(title: "Reverb", detail: "A little room around the piano.",
                        info: "Off: the piano sounds completely dry, as if you were right at the instrument.") {
                CalmSwitch(isOn: $pianoRoom, accessibilityTitle: "Piano reverb")
            }
            SettingsRow(title: "Metronome", detail: "Click and count-in.") {
                volumeSlider($metronomeVolume, title: "Metronome volume")
            }
        }
        .onChange(of: brightness) { _, v in if !isSnapshot { model.audio.engine.pianoBrightnessDB = Float(v) } }
        .onChange(of: pianoRoom) { _, on in
            guard !isSnapshot else { return }
            model.audio.applyPianoRoom(on)
            model.audio.playNote(67, duration: 0.9)
        }
        .onChange(of: pianoVolume) { _, v in if !isSnapshot { model.audio.engine.pianoVolume = Float(v) } }
        .onChange(of: metronomeVolume) { _, v in if !isSnapshot { model.audio.engine.metronomeVolume = Float(v) } }
    }

    private func volumeSlider(_ value: Binding<Double>, title: String) -> some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "speaker.fill").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            CalmSlider(value: value, range: 0...1, step: 0.05, accessibilityTitle: title,
                       valueText: "\(Int((value.wrappedValue * 100).rounded())) percent")
                .frame(width: 150)
            Image(systemName: "speaker.wave.3.fill").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    @AppStorage(SettingsKeys.appearance) private var appearance = SettingsAppearance.system.rawValue
    @AppStorage(SettingsKeys.colorByHand) private var colorByHand = true
    @AppStorage(SettingsKeys.notationScale) private var notationScale = 1.0
    @AppStorage(SettingsKeys.reduceAnimations) private var reduceAnimations = false
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        SettingsGroup(title: "Window") {
            SettingsRow(title: "Appearance", detail: "“Same as macOS” follows the light and dark appearance of the system.") {
                ChoiceBar(options: SettingsAppearance.allCases.map { ($0.rawValue, $0.title) }, selection: $appearance, compact: true)
                    .frame(width: 264)
                    .accessibilityLabel("Appearance")
            }
            SettingsRow(title: "Reduce Animations",
                        detail: "Still images instead of animated explanations.",
                        info: "Works like “Reduce motion” in macOS: animated explanations show still images with steps, transitions become calmer.") {
                CalmSwitch(isOn: $reduceAnimations, accessibilityTitle: "Reduce Animations")
            }
        }
        .onChange(of: appearance) { _, _ in if !isSnapshot { AppSettings.appearance.apply() } }
        SettingsGroup(title: "Sheet Music") {
            SettingsRow(title: "Color the Hands", detail: "Right hand teal, left hand ocher.",
                        info: "On the on-screen keyboard, for falling notes, in the notation when practicing with both hands and in the live track of Workshop recordings.") {
                CalmSwitch(isOn: $colorByHand, accessibilityTitle: "Color the Hands")
            }
            SettingsRow(title: "Note Size", detail: "\(Int((notationScale * 100).rounded()))% – for full sheets of music.",
                        info: "Applies to practicing, the library and the Workshop. Larger is more relaxed to read, smaller shows more measures.") {
                CalmSlider(value: $notationScale, range: 0.8...1.4, step: 0.05, accessibilityTitle: "Note Size",
                           valueText: "\(Int((notationScale * 100).rounded())) percent")
                    .frame(width: 190)
            }
            NotationScalePreview(scale: notationScale, colorByHand: colorByHand)
                .frame(height: 74)
                .frame(maxWidth: .infinity)
                .background(Theme.Palette.fill, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

/// Small preview: Staff with four notes in the selected size.
private struct NotationScalePreview: View {
    var scale: Double
    /// As in the player when practicing with both hands: notes in the upper staff in the color of the right
    /// hand.
    var colorByHand: Bool

    var body: some View {
        Canvas { ctx, size in
            let space = 8 * CGFloat(scale)
            let top = size.height / 2 - 2 * space
            let left: CGFloat = 24, right = size.width - 24
            var lines = Path()
            for i in 0..<5 {
                let y = top + CGFloat(i) * space
                lines.move(to: CGPoint(x: left, y: y))
                lines.addLine(to: CGPoint(x: right, y: y))
            }
            ctx.stroke(lines, with: .color(Theme.Palette.inkSoft.opacity(0.8)), lineWidth: 1)
            let color = colorByHand ? Theme.Palette.rightHand : Theme.Palette.ink
            // C5, E5, G4, B4 as positions (half spaces from the bottom line).
            for (i, step) in [5, 7, 2, 4].enumerated() {
                let x = left + 50 + CGFloat(i) * 70 * CGFloat(scale)
                let y = top + 4 * space - CGFloat(step) * space / 2
                let head = Path(ellipseIn: CGRect(x: x - space * 0.65, y: y - space * 0.45, width: space * 1.3, height: space * 0.9))
                ctx.fill(head.applying(CGAffineTransform(translationX: -x, y: -y).concatenating(.init(rotationAngle: -0.35))
                    .concatenating(.init(translationX: x, y: y))), with: .color(color))
                // From the center line (B4), the stem points downward, to the left at the note head.
                let down = step >= 4
                var stem = Path()
                let sx = down ? x - space * 0.58 : x + space * 0.58
                stem.move(to: CGPoint(x: sx, y: y + (down ? space * 0.1 : -space * 0.1)))
                stem.addLine(to: CGPoint(x: sx, y: y + (down ? space * 3.4 : -space * 3.4)))
                ctx.stroke(stem, with: .color(color), lineWidth: max(1, space * 0.12))
            }
        }
    }
}

// MARK: - Health

private struct HealthSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKeys.breakReminder) private var breakReminder = true
    @AppStorage(SettingsKeys.breakMinutes) private var breakMinutes = 25
    @AppStorage(SettingsKeys.weeklyLoadWarning) private var weeklyLoadWarning = true

    var body: some View {
        let health = model.workshop.health
        SettingsGroup(title: "Breaks", footer: "Only active practice time counts – minutes in which the app hears you play. The daily plan always starts with 1–2 minutes of warming up.") {
            SettingsRow(title: "Break Reminder", detail: "Gentle: loosen up for 30–60 seconds.",
                        info: "From 60 minutes on, a clear recommendation to take a break follows.") {
                CalmSwitch(isOn: $breakReminder, accessibilityTitle: "Break Reminder")
            }
            SettingsRow(title: "Reminder after", detail: "Recommended: 25 minutes.") {
                ChoiceBar(options: [20, 25, 30, 45].map { ($0, "\($0) min") }, selection: $breakMinutes, compact: true)
                    .frame(width: 250)
                    .disabled(!breakReminder)
                    .opacity(breakReminder ? 1 : 0.5)
                    .accessibilityLabel("Minutes until the break reminder")
            }
            SettingsRow(title: "Weekly Practice Time", detail: "Notice at more than twice as much as in the previous week.",
                        info: "Tendons need time to get used to more practice.") {
                CalmSwitch(isOn: $weeklyLoadWarning, accessibilityTitle: "Notice about weekly practice time")
            }
        }
        SettingsGroup(title: "If Something Hurts") {
            HStack(alignment: .center, spacing: Theme.Space.l) {
                Text("Pain is a stop signal. Hands off the keys, take a break, loosen up. If it stays, have it checked by a doctor – the app makes no diagnosis.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Space.s)
                PainButton(monitor: health).controlSize(.large)
            }
            if health.notice == .pain {
                let text = HealthMonitor.text(for: .pain)
                InfoBanner(kind: .warning, text: text.body)
            }
        }
    }
}

// MARK: - Data

private struct DataSettings: View {
    @Environment(AppModel.self) private var model
    @State private var actions = SettingsDataActions()

    var body: some View {
        // Another profile has its own data under Profiles/<ID>/; the calibration is with the first one.
        SettingsGroup(title: "Backup", footer: "A backup is a ZIP file with all profiles (database, own sheet music, recordings), the calibration and a manifest."
                      + (model.profiles.current.isMain ? ""
                         : "\n\nExport and data folder apply to the open profile “\(model.profiles.current.name)”; an older backup from before profiles existed is restored into this profile.")) {
            // Wait for backup and restore until another data work or restart is running (`DataWorkState`).
            SettingsRow(title: "Create Backup", detail: "Everything in one file, e.g. on a USB stick.") {
                Button("Back Up …") { Task { await actions.createBackup(app: model) } }
                    .buttonStyle(.twSecondary)
                    .disabled(!model.profiles.dataWork.isIdle)
            }
            SettingsRow(title: "Restore", detail: "Replaces the current data – after asking you.") {
                Button("Choose Backup …") { Task { await actions.chooseRestore(app: model) } }
                    .buttonStyle(.twSecondary)
                    .disabled(!model.profiles.dataWork.isIdle)
            }
            SettingsRow(title: "Practice History as CSV", detail: "For Numbers or Excel.",
                        info: "Every exercise with date, duration and result.") {
                Button("Export …") { Task { await actions.exportCSV(app: model) } }
                    .buttonStyle(.twSecondary)
            }
            SettingsRow(title: "Data Folder", detail: "Time Machine includes it.",
                        info: "All data is stored in the app's container.") {
                Button("Show in Finder") { actions.revealDataFolder(app: model) }
                    .buttonStyle(.twSecondary)
            }
            // Only the status (or an error) remains visible; folders and rules are shown in ⓘ.
            SettingsRow(title: "Daily Backup in Documents",
                        detail: model.dailyBackup.errorText ?? model.dailyBackup.lastBackup.map {
                            "Last on \($0.formatted(.dateTime.day().month().year().hour().minute().locale(Locale(identifier: "en_GB"))))."
                        } ?? "None yet – the first one is created shortly after launch.",
                        info: SettingsDataActions.dailyBackupText(model.dailyBackup)) {
                HStack(spacing: Theme.Space.s) {
                    Button("Back Up Now") { Task { await model.dailyBackup.backupNow() } }
                        .buttonStyle(.twSecondary)
                        .disabled(model.dailyBackup.isRunning || !model.profiles.dataWork.isIdle)
                    Button("Show in Finder") { Task { await actions.revealDailyBackup(app: model) } }
                        .buttonStyle(.twSecondary)
                }
            }
            let updateBackups = SettingsDataActions.updateBackupSummary(layout: model.data.rootLayout)
            SettingsRow(title: "Backups Before Updates", detail: updateBackups.text) {
                Button("Show Newest") { actions.revealNewestUpdateBackup(app: model) }
                    .buttonStyle(.twSecondary)
                    .disabled(updateBackups.newest == nil)
            }
            let safetyCopies = SettingsDataActions.safetyCopySummary(layout: model.data.rootLayout)
            SettingsRow(title: "Safety Copies", detail: safetyCopies.text) {
                Button("Show Newest") { actions.revealNewestSafetyCopy(app: model) }
                    .buttonStyle(.twSecondary)
                    .disabled(safetyCopies.newest == nil)
                    .accessibilityLabel("Show newest safety copy")
            }
        }
        .disabled(actions.busy)
        // Only after "Who is practicing today?" (the `refresh` waits for so long) - and then again, if the
        // window remained open.
        .task(id: model.awaitingProfileChoice || model.waitingForOtherInstance) { await model.dailyBackup.refresh() }
        if actions.busy || !model.profiles.dataWork.isIdle {
            HStack(spacing: Theme.Space.s) {
                ProgressView().controlSize(.small)
                Text(model.profiles.busyText ?? "One moment …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
        if let m = actions.message {
            InfoBanner(kind: m.isError ? .warning : .info, text: m.text)
        }
        SettingsGroup(title: "Privacy") {
            let network = SettingsDataActions.networkProof
            PrivacyRow(ok: network.ok, title: network.title, text: network.text, info: network.info)
            PrivacyRow(ok: true, title: "Microphone only for note recognition",
                       text: "Analyzed live on this Mac; only what you record is saved.")
            PrivacyRow(ok: true, title: "Everything stays on this Mac",
                       text: "No account, no ads, no statistics sent to third parties.")
        }
        .confirmationDialog(restoreTitle, isPresented: Binding(get: { actions.pendingRestore != nil },
                                                               set: { if !$0 { actions.pendingRestore = nil } }),
                            titleVisibility: .visible) {
            Button("Restore", role: .destructive) { Task { await actions.confirmRestore(app: model) } }
            Button("Cancel", role: .cancel) { actions.pendingRestore = nil }
        } message: {
            Text(restoreMessage)
        }
    }

    private var restoreTitle: String {
        guard let p = actions.pendingRestore else { return "Restore Backup?" }
        return "Restore backup from \(Self.dateText(p.summary.manifest.createdAt))?"
    }

    /// "November 29, 2026 at 12:10 p.m." – with time: Several backups from the same day should be
    /// distinguishable.
    private static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(Locale(identifier: "en_GB")))
    }

    /// For a backup of all profiles: how recent the selected one is compared with the latest daily one.
    private static func newestDailyText(_ p: SettingsDataActions.PendingRestore) -> String {
        guard let newest = p.newestDailyBackup else { return "" }
        // One minute of play room: The daily file contains the time of the backup, the manifest almost the
        // same.
        let older = p.summary.manifest.createdAt < newest.addingTimeInterval(-60)
        return " The newest daily backup is from \(dateText(newest))\(older ? " – the chosen one is older" : "")."
    }

    private var restoreMessage: String {
        guard let p = actions.pendingRestore else { return "" }
        let size = ByteCountFormatter.string(fromByteCount: p.summary.totalBytes, countStyle: .file)
        let files = p.summary.fileCount == 1 ? "1 file" : "\(p.summary.fileCount) files"
        if let others = p.summary.manifest.profiles {
            let profiles = others.isEmpty ? "1 profile" : "\(others.count + 1) profiles"
            return "The data of all profiles will be replaced by this backup from \(Self.dateText(p.summary.manifest.createdAt)) (\(profiles), \(files), \(size), created with version \(p.summary.manifest.appVersion)).\(Self.newestDailyText(p)) Pianostride creates a safety copy of all profiles first (Settings → Data → Safety Copies). Profiles that exist only on this Mac stay. Then Pianostride relaunches."
        }
        return "Your current data will be replaced by this backup (\(files), \(size), created with version \(p.summary.manifest.appVersion)). If you are unsure, create a new backup first."
    }
}

private struct PrivacyRow: View {
    var ok: Bool
    var title: String
    var text: String
    var info: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .foregroundStyle(ok ? Theme.correct : Theme.wrong)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Space.s) {
                    Text(title).font(Theme.Typo.body.weight(.medium)).foregroundStyle(Theme.Palette.ink)
                    if let info { InfoTip(text: info, title: title) }
                }
                Text(text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Building blocks

/// Group in the style of system settings: Title, row-based card, optional footer.
struct SettingsGroup<Content: View>: View {
    var title: String
    var footer: String?
    @ViewBuilder var content: Content

    init(title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            // The footer is an ⓘ next to the heading instead of permanent gray text below the card.
            SectionTitle(title: title, info: footer)
                .padding(.horizontal, Theme.Space.xs)
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: Theme.Space.l)
        }
    }
}

/// Row: Title (optional with ⓘ) and a short explanatory line on the left, control element on the right.
struct SettingsRow<Control: View>: View {
    var title: String
    var detail: String?
    /// A longer explanation is behind an ⓘ next to the title.
    var info: String?
    @ViewBuilder var control: Control

    init(title: String, detail: String? = nil, info: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.info = info
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Space.s) {
                    Text(title).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                    if let info { InfoTip(text: info, title: title) }
                }
                if let detail {
                    Text(detail).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Space.s)
            control
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Snapshot

/// Rebuilt adjustment window for visual inspection.
private struct SettingsSnapshotWindow: View {
    var tab: SettingsTab

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.xs) {
                ForEach(SettingsTab.allCases) { t in
                    VStack(spacing: 3) {
                        Image(systemName: t.symbol).font(.system(size: 17))
                        Text(t.title).font(Theme.Typo.small)
                    }
                    .foregroundStyle(t == tab ? Theme.Palette.brand : Theme.Palette.inkSoft)
                    .frame(width: 84, height: 50)
                    .background(t == tab ? Theme.Palette.brandSoft : .clear, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                }
            }
            .padding(.top, Theme.Space.m).padding(.bottom, Theme.Space.s)
            .frame(maxWidth: .infinity)
            TwDivider()
            SettingsPane(tab: tab)
        }
        .frame(width: 640)
        .background(Theme.Palette.page, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        .padding(.top, Theme.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.Palette.sidebar)
    }
}

// MARK: - App-wide effect

/// Reduce motion? True for “Reduce motion” in macOS *or* “Reduce animations” (Settings → Display). Views read
/// this instead of `\.accessibilityReduceMotion`: `@ReduceMotion private var reduceMotion`.
///
/// Why a custom property wrapper instead of overriding the environment value? Its setter is only available as
/// an undocumented underscore API and could disappear with an SDK update. This way the setting works the same
/// everywhere – also in sheets, windows and snapshots – and observes both sources (system setting and app
/// setting) live.
@propertyWrapper
struct ReduceMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @AppStorage(SettingsKeys.reduceAnimations) private var app = false

    init() {}

    var wrappedValue: Bool { system || app }
}
