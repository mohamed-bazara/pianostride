import CoreAudio
import MusicCore
import Recognition
import SoundEngine
import SwiftUI

/// Audio & Calibration: Input source, devices, monitoring, level, noise, latency, test tones, save profile
/// and (optional) sound calibration of all 61 keys.
struct AudioCalibrationView: View {
    /// For snapshots: Service with example values.
    var calibration: CalibrationService?
    /// For snapshots: example level (RMS/peak in dBFS).
    var sampleLevel: (rms: Float, peak: Float)?

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var showVariants = false

    private var cal: CalibrationService { calibration ?? model.onboarding.calibration }

    var body: some View {
        Page(title: "Audio & Calibration", subtitle: "How Pianostride hears your keyboard") {
            HStack(alignment: .top, spacing: Theme.Space.l) {
                InputSourceCard(showVariants: $showVariants)
                DevicesCard(cal: cal)
            }
            .fixedSize(horizontal: false, vertical: true)
            if showVariants { VariantsGrid() }
            levelCard
            HStack(alignment: .top, spacing: Theme.Space.l) {
                noiseCard
                latencyCard
            }
            HearingTestPanel(calibration: calibration)
            SaveProfileCard(cal: cal)
            TemplateCalibrationCard(cal: cal)
        }
        .onAppear {
            guard !isSnapshot else { return }
            cal.refreshDevices()
            cal.loadTemplateState()
            Task { await cal.loadActiveProfile() }
        }
        .onDisappear { if !isSnapshot { cal.releaseListening() } }
    }

    // MARK: Level

    private var levelCard: some View {
        MeasureCard(title: "Level", symbol: "speaker.wave.2",
                    explanation: "Play a few notes at normal strength. The meter should be green while you play, never red.",
                    buttonTitle: "Check Level (6 s)", isRunning: cal.running == .level, isDisabled: cal.isBusy,
                    progress: cal.progress, prompt: cal.prompt, error: cal.error(for: .level),
                    start: { cal.checkLevel() }, cancel: { cal.cancel() }, explanationInInfo: true) {
            LiveLevelRow(sample: sampleLevel)
            if let r = cal.level {
                HStack(alignment: .center, spacing: Theme.Space.xl) {
                    StatusBadge(text: r.verdict.titleText, tone: r.verdict.tone)
                    ResultFigure(value: String(format: "%.0f dBFS", r.playingDB), label: "Playing level")
                    ResultFigure(value: String(format: "%.0f dB", r.signalToNoiseDB), label: "Distance to noise")
                    if r.clippedSamples > 0 { ResultFigure(value: "\(r.clippedSamples)", label: "clipped samples") }
                    Spacer()
                }
                Text(r.message).font(Theme.Typo.meta).fixedSize(horizontal: false, vertical: true)
                if let hint = r.verdict.volumeHint { InfoBanner(kind: .tip, text: hint) }
                SaveStateNote(cal: cal, job: .level)
            } else if let p = cal.activeProfile, let gain = p.gainDB {
                StoredValueNote(text: String(format: "Saved: playing level %.0f dBFS", gain), profileDate: p.createdAt)
            }
        }
    }

    // MARK: Noise floor

    private var noiseCard: some View {
        MeasureCard(title: "Background Noise", symbol: "aqi.low",
                    explanation: "5 seconds of silence: don't play, don't speak. From this the app calculates from when on a note counts.",
                    buttonTitle: "Measure (5 s)", isRunning: cal.running == .noise, isDisabled: cal.isBusy,
                    progress: cal.progress, prompt: cal.prompt, error: cal.error(for: .noise),
                    start: { cal.measureNoise() }, cancel: { cal.cancel() }, explanationInInfo: true) {
            if let r = cal.noise {
                HStack(spacing: Theme.Space.xl) {
                    StatusBadge(text: r.verdict.titleText, tone: r.verdict.tone)
                    ResultFigure(value: String(format: "%.0f dBFS", r.floorDB), label: "Noise (median)")
                    // This value (median + 3 dB) is stored and applied, not the median itself.
                    if r.isUsable {
                        ResultFigure(value: String(format: "%.0f dBFS", r.recommendedTrackerFloorDB), label: "for recognition")
                    }
                    Spacer()
                }
                Text(r.message).font(Theme.Typo.meta).fixedSize(horizontal: false, vertical: true)
                if r.isFluctuating {
                    InfoBanner(kind: .tip, text: "The room is noisy (conversation, street, fan?). If possible, repeat it in a quieter minute.")
                }
                if r.verdict == .noisy || r.verdict == .tooNoisy {
                    Text("Is a style or song still running on the keyboard? Stop it with [START/STOP].")
                        .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
                SaveStateNote(cal: cal, job: .noise)
            } else if let p = cal.activeProfile {
                StoredValueNote(text: String(format: "Saved: %.0f dBFS for recognition", p.noiseFloorDB),
                                profileDate: p.createdAt)
            }
        }
    }

    // MARK: Latency

    private var latencyCard: some View {
        let cable = model.audio.inputProfile == .cable
        return MeasureCard(title: "Latency", symbol: "metronome",
                           explanation: cable
                               ? "Cable mode: the app's clicks don't reach the cable. So after four count-in clicks, play middle C with every click."
                               : "The app plays 5 clicks through the speakers and measures when the microphone hears them. Please stay quiet.",
                           buttonTitle: cable ? "Play-Along Test" : "Measure (5 clicks)",
                           isRunning: cal.running == .latency, isDisabled: cal.isBusy,
                           progress: cal.progress, prompt: cal.prompt, error: cal.error(for: .latency),
                           start: { cal.measureLatency() }, cancel: { cal.cancel() }, explanationInInfo: true) {
            if let r = cal.latency {
                HStack(spacing: Theme.Space.xl) {
                    StatusBadge(text: r.isReliable ? "Reliable" : "Uncertain", tone: r.isReliable ? .ok : .info)
                    if let m = r.medianMs { ResultFigure(value: String(format: "%.0f ms", m), label: "Median") }
                    if let s = r.spreadMs { ResultFigure(value: String(format: "± %.0f ms", s), label: "Spread") }
                    ResultFigure(value: "\(r.measurementsMs.count)/\(r.measurementsMs.count + r.failed)", label: "found")
                    Spacer()
                }
                Text(r.message).font(Theme.Typo.meta).fixedSize(horizontal: false, vertical: true)
                if cable {
                    Text("Approximate value: it also contains your own playing accuracy.")
                        .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
                SaveStateNote(cal: cal, job: .latency)
            } else if let p = cal.activeProfile, p.latencyMs > 0 {
                StoredValueNote(text: String(format: "Saved: %.0f ms", p.latencyMs), profileDate: p.createdAt)
            }
        }
    }
}

// MARK: - Input source

private struct InputSourceCard: View {
    @Binding var showVariants: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var audio = model.audio
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionTitle(title: "Input Source", symbol: "mic",
                         info: "Microphone: the keyboard plays through its speakers, the Mac listens with the microphone. Place the Mac close to the keyboard. Costs nothing. Headphones in the keyboard mute its speakers (manual p. 6) – in microphone mode the app then hears nothing.\n\nCable: from the keyboard's headphone output (PHONES/OUTPUT) into a line input, e.g. a USB audio interface. Cleanest recognition, ideal for quiet practice with headphones.")
            SegmentedChoice(selection: $audio.inputProfile,
                            options: [(InputProfile.microphone, "Microphone", "mic"), (.cable, "Cable", "cable.connector")])
            Label(audio.inputProfile == .microphone
                  ? "No headphones in the keyboard – otherwise the app hears nothing."
                  : "Cable from the headphone output into a line input.",
                  systemImage: audio.inputProfile == .microphone ? "headphones.slash" : "cable.connector")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            Button {
                withAnimation(.snappy) { showVariants.toggle() }
            } label: {
                Label(showVariants ? "Hide Variants" : "The Four Variants A–D Explained",
                      systemImage: showVariants ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.tw(.inlineLink, size: .small))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }
}

/// The four listening variants from KEYBOARD.md §4.
private struct VariantsGrid: View {
    private struct Variant: Identifiable {
        var id: String
        var title: String
        var symbol: String
        var text: String
        var note: String
    }

    private let variants: [Variant] = [
        .init(id: "A", title: "Microphone, Speakers On", symbol: "mic",
              text: "Standard, €0. The MacBook listens through its microphone. Headphones on the Mac are possible: you hear metronome and accompaniment there, and the keyboard directly in the room.",
              note: "“Microphone” profile"),
        .init(id: "B", title: "Cable via USB Audio Interface", symbol: "cable.connector",
              text: "PHONES/OUTPUT → 3.5 mm to RCA cable → line input of a USB interface → Mac. No room echo, no app sounds in the input. With monitoring you hear everything in the headphones (about 10–15 ms delay).",
              note: "“Cable” profile · recommended for quiet practice"),
        .init(id: "C", title: "Cable into the Mac's Headphone Jack", symbol: "headphones",
              text: "Experimental: the jack is a headset microphone input, not a line input. You would need a TRRS splitter and attenuation. Whether macOS detects it is uncertain – the device list and the level will show.",
              note: "“Cable” profile · uncertain"),
        .init(id: "D", title: "Y Splitter on the Keyboard", symbol: "arrow.triangle.branch",
              text: "One branch goes to your headphones (without delay), the other into the Mac (like B or C). App sounds then come from the Mac speakers and don't disturb recognition.",
              note: "“Cable” profile"),
    ]

    var body: some View {
        Grid(horizontalSpacing: Theme.Space.l, verticalSpacing: Theme.Space.l) {
            GridRow { cell(variants[0]); cell(variants[1]) }
            GridRow { cell(variants[2]); cell(variants[3]) }
        }
    }

    private func cell(_ v: Variant) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Text(v.id).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.onBrand)
                    .frame(width: 26, height: 26).background(Theme.Palette.brand, in: Circle())
                Text(v.title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Spacer()
                Image(systemName: v.symbol).foregroundStyle(Theme.Palette.inkSoft)
            }
            Text(v.text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink).fixedSize(horizontal: false, vertical: true)
            Text(v.note).font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.brand)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }
}

// MARK: - Devices and monitoring

private struct DevicesCard: View {
    var cal: CalibrationService
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionTitle(title: "Devices", symbol: "hifispeaker.and.homepod")
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.m, verticalSpacing: Theme.Space.s) {
                GridRow {
                    Text("Input").font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft)
                    devicePicker(label: "Input", devices: cal.inputs, selection: cal.selectedInputID) { cal.selectInput($0) }
                }
                GridRow {
                    Text("Output").font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft)
                    devicePicker(label: "Output", devices: cal.outputs, selection: cal.selectedOutputID) { cal.selectOutput($0) }
                }
            }
            if let out = cal.selectedOutput, out.transport.isHighLatencyWireless {
                InfoBanner(kind: .warning, text: "“\(out.name)” is wireless (\(out.transport.displayName)): 150–250 ms delay – monitoring and playing along suffer.")
            }
            if let e = cal.errors["devices"] { InfoBanner(kind: .warning, text: e) }
            TwDivider()
            Toggle(isOn: Binding(get: { cal.monitoring.isOn }, set: { cal.setMonitoring($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Monitoring").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    Text(isSnapshot || cal.selectedOutput?.isBuiltInSpeaker == true
                         ? "Locked: it would cause feedback through the built-in speakers. Connect headphones for monitoring."
                         : "Send the input to the headphones.")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(SnapshotSafeSwitchStyle())
            .disabled(isSnapshot)
            if cal.monitoring.isOn {
                HStack {
                    Image(systemName: "speaker.fill").foregroundStyle(Theme.Palette.inkSoft)
                    Slider(value: Binding(get: { Double(cal.monitoringVolume) }, set: { cal.monitoringVolume = Float($0) }),
                           in: 0...1)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(Theme.Palette.inkSoft)
                }
                .accessibilityLabel("Monitoring volume")
            }
            switch cal.monitoring {
            case .refused(let why): InfoBanner(kind: .warning, text: why)
            case .onWithWarning(let why): InfoBanner(kind: .warning, text: why)
            case .on, .off: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    @ViewBuilder
    private func devicePicker(label: String, devices: [AudioDevice], selection: AudioDeviceID?,
                              select: @escaping (AudioDeviceID) -> Void) -> some View {
        if isSnapshot || devices.isEmpty {
            Text(isSnapshot ? (label == "Input" ? "MacBook Air Microphone · built-in" : "MacBook Air Speakers · built-in")
                 : "No devices found")
                .lineLimit(1)
        } else {
            Picker(label, selection: Binding(get: { selection ?? 0 }, set: { select($0) })) {
                ForEach(devices) { d in
                    Text("\(d.name) · \(d.transport.displayName)").tag(d.id)
                }
            }
            .labelsHidden()
        }
    }
}

// MARK: - Saved profile

/// Status of the saved profile. Each measurement on this page is saved automatically; the button is only
/// available for measurements that are (not yet) in the profile—for example, from a skipped first start step
/// or after an error when saving.
private struct SaveProfileCard: View {
    var cal: CalibrationService
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                SectionTitle(title: "Saved Profile", symbol: "externaldrive.badge.checkmark", info: Self.rule)
                Text(summary).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                if let m = cal.savedMessage { Text(m).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.correctInk) }
                if let e = cal.errors["save"] { Text(e).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.wrongInk) }
            }
            Spacer()
            if cal.hasUnsavedMeasurements {
                Button("Save Now") { cal.saveProfileFromUI() }
                    .buttonStyle(.twPrimary)
                    .disabled(cal.isBusy || isSnapshot)
                    .help("Save the measurements of this session that are not in the profile yet")
            }
        }
        .card()
    }

    private static let rule = "Every measurement is saved immediately, separately for each input device. Anything not measured is taken from the last profile."

    private var summary: String {
        let device = cal.savedDeviceName ?? cal.currentInputName
        guard let p = cal.activeProfile else { return "Nothing has been saved for “\(device)” yet." }
        var parts = [String(format: "Noise %.0f dBFS (for recognition)", p.noiseFloorDB)]
        if p.latencyMs > 0 { parts.append(String(format: "Latency %.0f ms", p.latencyMs)) }
        parts.append(String(format: "Tuning %+.0f cents", p.tuningCents))
        return "Active for “\(device)”: profile from \(p.createdAt.formatted(date: .numeric, time: .shortened)) – "
            + parts.joined(separator: " · ") + "."
    }
}

// MARK: - Sound calibration (61 keys)

private struct TemplateCalibrationCard: View {
    var cal: CalibrationService
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var confirmDiscard = false

    var body: some View {
        let running = cal.running == .templates
        let done = cal.templateDone.count
        // With all 61 recordings, the recognition matches every strike with the sound of this keyboard.
        let active = cal.app?.audio.hasKeyTemplates ?? false
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .top) {
                SectionTitle(title: "Sound Calibration of All 61 Keys", symbol: "pianokeys",
                             info: "Strike every key once (about 2 minutes). With all 61 recordings, recognition compares every note with the sound of your keyboard – that makes it much more accurate, especially in the low octaves. The recordings stay on your Mac.")
                Spacer(minLength: Theme.Space.m)
                StatusBadge(text: active ? "active" : "recommended", tone: active ? .ok : .info)
            }
            Text(active ? "Sound templates active: every note is compared with your 61 recordings."
                        : "Record all 61 keys for the most accurate recognition.")
                .font(Theme.Typo.meta).foregroundStyle(active ? Theme.Palette.correctInk : Theme.Palette.inkSoft)
            PianoKeyboardView(marks: marks, labels: .cOnly, onPress: running || isSnapshot ? nil : { midi in
                cal.recordTemplates(only: midi)
            })
            .frame(height: 70)
            HStack(spacing: Theme.Space.m) {
                SoftProgressBar(value: Double(done) / Double(KeyboardRange.keyCount), tint: Theme.correct)
                    .frame(maxWidth: 260)
                Text("\(done) of \(KeyboardRange.keyCount) keys").font(Theme.Typo.meta.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                Spacer()
                if running {
                    Button("Back") { cal.previousKey() }
                        .buttonStyle(.twQuiet)
                        .help("Go back one key and record it again")
                    Button("Skip") { cal.skipCurrentKey() }.buttonStyle(.twSecondary)
                    Button("Pause") { cal.cancel() }.buttonStyle(.twSecondary)
                } else {
                    if done > 0 {
                        Button("Discard All", role: .destructive) { confirmDiscard = true }
                            .buttonStyle(.tw(.destructive))
                            .disabled(cal.isBusy || isSnapshot)
                    }
                    if done == KeyboardRange.keyCount {
                        // Everything recorded: no dead “Done” button; click a key to record it again.
                        Label("All 61 keys recorded", systemImage: "checkmark.circle.fill")
                            .font(Theme.Typo.meta.weight(.medium)).foregroundStyle(Theme.Palette.correctInk)
                    } else {
                        Button(done == 0 ? "Start" : "Resume") { cal.recordTemplates() }
                            // Only one main button on each side: As long as insecure measurement values are
                            // waiting, "Save now" is the main button.
                            .buttonStyle(.tw(cal.hasUnsavedMeasurements ? .secondary : .primary))
                            .disabled(cal.isBusy || isSnapshot)
                    }
                }
            }
            if running, !cal.prompt.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    if let ok = cal.templateJustRecorded {
                        Label("\(PitchLabel.name(ok)) recorded.", systemImage: "checkmark.circle.fill")
                            .font(Theme.Typo.meta.weight(.medium)).foregroundStyle(Theme.Palette.correctInk)
                    } else {
                        Label(cal.prompt, systemImage: "hand.point.right").font(Theme.Typo.meta.weight(.medium))
                        Text(cal.templateHeardOther.map { "Heard: \(PitchLabel.name($0)) – that is not the key we are looking for. The app keeps waiting." }
                             ?? (cal.templateHeardOvertone
                                 ? "Right key, but only its overtone arrived. Please strike it a little harder and hold it briefly."
                                 : "The app waits until it hears exactly this key. Take all the time you need."))
                            .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
            } else if done > 0 && done < KeyboardRange.keyCount {
                Text("Record a single key again: click the key in the picture.")
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
            if let e = cal.error(for: .templates) { InfoBanner(kind: .warning, text: e) }
        }
        .card()
        .confirmationDialog("Discard All Sound Recordings?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) { cal.discardTemplates() }
        } message: {
            Text("The recordings of the \(done) keys will be deleted. After that you can start over.")
        }
    }

    private var marks: [Int: KeyMark] {
        var m: [Int: KeyMark] = [:]
        for k in cal.templateDone { m[k] = .correct }
        if let c = cal.templateCurrent { m[c] = .next(nil) }
        if let w = cal.templateHeardOther, m[w] == nil { m[w] = .wrong }
        return m
    }
}
