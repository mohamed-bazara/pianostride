import MusicCore
import Recognition
import SwiftUI

/// Diagnosis tool: Record test sequences, save as CAF, evaluate offline (precision/recall/F1/timing), and
/// export as a folder or ZIP file.
///
/// Sessions stay on the Mac: When you open it, the page reloads the last session; earlier ones can be loaded,
/// exported, and deleted. A new session is available only upon request.
struct DiagnoseView: View {
    /// For snapshots: Service with sample data.
    var service: DiagnosticsService?

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var sessionsShown = false

    private var diag: DiagnosticsService { service ?? model.onboarding.diagnostics }

    var body: some View {
        Page(title: "Diagnostics Tool", subtitle: "Check recognition with real recordings",
             info: diag.guidedMode
                ? "You play at your own pace: the app shows a note or chord and waits until it hears it. If you can't find a key or the app doesn't recognize it, click “Continue”. All recordings stay saved on your Mac – even after quitting the app – until you delete them."
                : "The app guides every sequence with a display and metronome. With headphones on the Mac, the metronome clicks don't end up in the recording. All recordings stay saved on your Mac until you delete them.") {
            if let id = diag.recordingID {
                if DiagnosticSequence.all.first(where: { $0.id == id })?.isNoiseCheck == true {
                    NoiseRecordingPanel(diag: diag)
                } else if case .waiting = diag.phase {
                    GuidedRecordingPanel(diag: diag)
                } else {
                    RecordingPanel(diag: diag)
                }
            } else {
                SessionCard(diag: diag) { sessionsShown = true }
            }
            if let e = diag.errorText { InfoBanner(kind: .warning, text: e) }
            if !diag.results.isEmpty { ReportCard(diag: diag) }
            sequenceList
        }
        .task {
            guard !isSnapshot, service == nil else { return }
            await diag.prepare()
        }
        .sheet(isPresented: $sessionsShown) {
            SessionsSheet(diag: diag) { sessionsShown = false }
        }
        .onDisappear {
            guard !isSnapshot else { return }
            diag.cancelRecording()
            model.onboarding.calibration.releaseListening()
        }
    }

    private var sequenceList: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: "Test Sequences", symbol: "list.number",
                             subtitle: "Record each sequence on its own; the order is up to you.")
                Spacer()
                actions
            }
            if let lockReason {
                // Otherwise the page looks frozen: All buttons are locked, without seeing why.
                Label(lockReason, systemImage: "lock")
                    .font(Theme.Typo.meta)
                    .foregroundStyle(Theme.Palette.ink)
            }
            Toggle("Record with metronome (also checks timing – only once you find the keys confidently)", isOn: Binding(
                get: { !diag.guidedMode }, set: { diag.guidedMode = !$0 }))
                .toggleStyle(.checkbox)
                .font(Theme.Typo.meta)
                .disabled(diag.recordingID != nil)
            VStack(spacing: 0) {
                ForEach(DiagnosticSequence.all) { seq in
                    row(seq)
                    if seq.id != DiagnosticSequence.all.last?.id { TwDivider() }
                }
            }
        }
        .card()
    }

    /// Why the buttons are locked (loading, processing, or a recording is in progress).
    private var lockReason: String? {
        if diag.isLoadingSession { return "Locked until the session is loaded." }
        if diag.isEvaluating { return "Locked until the analysis is done." }
        if diag.recordingID != nil { return "Locked while the recording is running." }
        return nil
    }

    private var actions: some View {
        HStack(spacing: Theme.Space.s) {
            if diag.isEvaluating {
                SoftProgressBar(value: diag.evaluationProgress).frame(width: 120)
                Text("Analyzing …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            } else if diag.recordingID == nil {
                // During recording, one main button belongs to the recording field ("Done"); a locked second
                // petrol button would only have disturbed it there.
                Button("Evaluate") { diag.evaluate() }
                    .buttonStyle(.twPrimary)
                    .disabled(diag.takes.isEmpty || diag.isLoadingSession)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            Menu("Export") {
                Button("As ZIP …") { diag.export(asZip: true) }
                Button("As Folder …") { diag.export(asZip: false) }
                Divider()
                Button("Show in Finder") { diag.revealInFinder() }
                    .disabled(diag.sessionDirectory == nil)
            }
            .fixedSize()
            .disabled(!diag.hasExportableData || diag.recordingID != nil)
        }
    }

    @ViewBuilder
    private func row(_ seq: DiagnosticSequence) -> some View {
        let take = diag.takes[seq.id]
        HStack(spacing: Theme.Space.m) {
            Image(systemName: take == nil ? (seq.isNoiseCheck ? "waveform.slash" : "circle") : "checkmark.circle.fill")
                .foregroundStyle(take == nil ? Theme.Palette.inkSoft : Theme.correct)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(seq.name).font(.body.weight(.medium))
                Text(detail(seq)).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
            Spacer()
            if seq.isNoiseCheck, let t = take {
                let n = diag.results[seq.id]?.liveFalseAlarms ?? t.liveFalseAlarms.count
                Text(Self.falseAlarmText(n)).font(.callout.monospacedDigit())
                    .foregroundStyle(Self.falseAlarmTint(n))
            } else if let r = diag.results[seq.id] {
                DiagnoseView.F1Value(f1: r.f1, prefix: "F1 ").font(.callout.monospacedDigit())
            } else if let t = take {
                Text(String(format: "%.0f s recorded", t.duration)).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
            Button(take == nil ? "Record" : "Record Again") { diag.record(seq) }
                .buttonStyle(.twSecondary)
                .disabled(diag.recordingID != nil || diag.isEvaluating || diag.isLoadingSession)
        }
        .padding(.vertical, Theme.Space.s)
    }

    private func detail(_ seq: DiagnosticSequence) -> String {
        if seq.isNoiseCheck { return "\(seq.detail) · no note expected · counts what is mistaken for a key" }
        return diag.guidedMode ? "\(seq.detail) · \(seq.steps.count) steps · \(seq.noteCount) notes"
                               : "\(seq.detail) · ♩ = \(Int(seq.bpm)) · \(seq.noteCount) notes"
    }

    static func tint(_ f1: Double) -> Color {
        f1 >= 0.9 ? Theme.correct : (f1 >= 0.75 ? Theme.warm : Theme.wrong)
    }

    /// F1 value with symbols (✓ good, ! medium, ✕ poor) – Quality is never only about the color.
    struct F1Value: View {
        var f1: Double
        var prefix: String = ""

        var body: some View {
            HStack(spacing: 4) {
                Image(systemName: f1 >= 0.9 ? "checkmark" : (f1 >= 0.75 ? "exclamationmark" : "xmark"))
                    .imageScale(.small)
                    .fontWeight(.bold)
                    .accessibilityHidden(true)
                Text(prefix + decimalText(f1))
            }
            .foregroundStyle(DiagnoseView.tint(f1))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(prefix + decimalText(f1) + (f1 >= 0.9 ? ", good" : (f1 >= 0.75 ? ", medium" : ", weak")))
        }
    }

    static func falseAlarmText(_ n: Int) -> String {
        n == 0 ? "no note recognized by mistake" : (n == 1 ? "1 note recognized by mistake" : "\(n) notes recognized by mistake")
    }

    static func falseAlarmTint(_ n: Int) -> Color {
        n == 0 ? Theme.correct : (n <= 2 ? Theme.warm : Theme.wrong)
    }

    static func dateText(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(Locale(identifier: "en_GB")))
    }
}

// MARK: - Session

/// Opened session: where it comes from, notes about missing files, “Earlier Sessions” and “New Session”.
private struct SessionCard: View {
    var diag: DiagnosticsService
    var showSessions: () -> Void

    var body: some View {
        let others = diag.sessions.filter { !diag.isCurrent($0) }.count
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: diag.sessionDirectory == nil ? "folder.badge.plus" : "folder")
                    .font(.title2)
                    .foregroundStyle(Theme.strandTechnique)
                    .frame(width: 36, height: 36)
                    .background(Theme.strandTechnique.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.Typo.heading)
                    Text(subtitle).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Space.m)
                Button(others == 0 ? "Earlier Sessions …" : "Earlier Sessions (\(others)) …") { showSessions() }
                    .buttonStyle(.twSecondary)
                    .disabled(diag.sessions.isEmpty || diag.isLoadingSession)
                Button("New Session") { diag.newSession() }
                    .buttonStyle(.twSecondary)
                    .help("New recordings go into their own folder; this session stays saved.")
                    .disabled((diag.sessionDirectory == nil && diag.takes.isEmpty) || diag.isEvaluating || diag.isLoadingSession)
            }
            ForEach(diag.sessionNotes, id: \.self) { InfoBanner(kind: .warning, text: $0) }
            if let m = diag.exportMessage {
                Label(m, systemImage: "checkmark.circle").font(Theme.Typo.meta).foregroundStyle(Theme.correct)
            }
        }
        .card()
    }

    private var title: String {
        if diag.isLoadingSession { return "Loading session …" }
        if diag.sessionDirectory == nil { return "New Session" }
        return "Session from \(DiagnoseView.dateText(diag.sessionDate))"
    }

    private var subtitle: String {
        let n = diag.takes.count
        let takes = n == 0 ? "no recordings yet" : (n == 1 ? "1 recording" : "\(n) recordings")
        let evaluated = diag.results.isEmpty ? (n == 0 ? "" : " · not analyzed yet") : " · analyzed"
        switch diag.sessionOrigin {
        case .restored:
            return "Reloaded on opening · \(takes)\(evaluated). New recordings go into this session."
        case .opened:
            return "Loaded from the list · \(takes)\(evaluated). New recordings go into this session."
        case .fresh:
            return diag.sessionDirectory == nil
                ? "The folder is created with the first recording. Earlier sessions stay saved."
                : "New session · \(takes)\(evaluated)"
        }
    }
}

/// List of all saved sessions: load, export, show in Finder, delete (with confirmation).
struct SessionsSheet: View {
    var diag: DiagnosticsService
    var close: () -> Void
    @State private var pendingDelete: DiagnosticSessionSummary?
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text("Saved Sessions").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                Text("Every session is a folder of its own on your Mac, newest first. You can load, export or delete them.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if diag.sessions.isEmpty {
                Text("No saved sessions yet.").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if isSnapshot {
                list
            } else {
                ScrollView { list }.frame(minHeight: 160, maxHeight: 440)
            }
            HStack {
                Text(footer).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                Spacer()
                Button("Done") { close() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 680)
        .twSheet()
        .alert("Delete Session?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { s in
            Button("Delete", role: .destructive) { Task { await diag.delete(s) } }
            Button("Cancel", role: .cancel) {}
        } message: { s in
            Text("The session from \(DiagnoseView.dateText(s.date)) with \(Self.takeCount(s)) will be deleted from your Mac. "
                + "Export it first if you still need it.")
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(diag.sessions) { s in
                row(s)
                if s.id != diag.sessions.last?.id { TwDivider() }
            }
        }
    }

    private var footer: String {
        let n = diag.sessions.count
        let bytes = diag.sessions.reduce(Int64(0)) { $0 + $1.byteCount }
        return (n == 1 ? "1 session" : "\(n) sessions") + " · total " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func takeCount(_ s: DiagnosticSessionSummary) -> String {
        let n = s.reference == .ok ? s.sequenceIDs.count : s.audioFileCount
        return n == 1 ? "1 recording" : "\(n) recordings"
    }

    @ViewBuilder
    private func row(_ s: DiagnosticSessionSummary) -> some View {
        let current = diag.isCurrent(s)
        let busy = diag.recordingID != nil || diag.isEvaluating || diag.isLoadingSession
        HStack(alignment: .center, spacing: Theme.Space.m) {
            Image(systemName: current ? "folder.fill" : "folder")
                .font(.title3)
                .foregroundStyle(current ? Theme.Palette.brand : Theme.Palette.inkSoft)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Space.s) {
                    Text(DiagnoseView.dateText(s.date)).font(.body.weight(.medium))
                    if current {
                        Text("open").font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.brand)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.Palette.brand.opacity(0.12), in: Capsule())
                    }
                }
                Text(meta(s)).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                if !s.sequenceIDs.isEmpty {
                    Text(names(s)).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).lineLimit(1).truncationMode(.tail)
                }
                if let p = problem(s) {
                    Text(p).font(Theme.Typo.small).foregroundStyle(Theme.Palette.wrongInk).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Space.m)
            Button("Load") { Task { await diag.open(s) }; close() }
                .buttonStyle(.twSecondary)
                .disabled(current || busy)
            Menu("Export") {
                Button("As ZIP …") { diag.export(s, asZip: true) }
                Button("As Folder …") { diag.export(s, asZip: false) }
                Divider()
                Button("Show in Finder") { diag.revealInFinder(s) }
            }
            .fixedSize()
            .disabled(busy)
            Button { pendingDelete = s } label: { Image(systemName: "trash") }
                .help("Delete Session …")
                .accessibilityLabel("Delete session from \(DiagnoseView.dateText(s.date))")
                .disabled(busy)
        }
        .padding(.vertical, Theme.Space.s)
    }

    private func meta(_ s: DiagnosticSessionSummary) -> String {
        var parts = [Self.takeCount(s)]
        if s.hasResult { parts.append("analyzed") }
        parts.append(ByteCountFormatter.string(fromByteCount: s.byteCount, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    private func names(_ s: DiagnosticSessionSummary) -> String {
        s.sequenceIDs.map { id in DiagnosticSequence.all.first { $0.id == id }?.name ?? id }.joined(separator: ", ")
    }

    private func problem(_ s: DiagnosticSessionSummary) -> String? {
        switch s.reference {
        case .unreadable: return "reference.json is damaged – the recordings can only be exported."
        case .missing: return "reference.json is missing – the recordings can only be exported."
        case .ok:
            guard !s.missingAudio.isEmpty else { return nil }
            return s.missingAudio.count == 1 ? "One recording is missing from the folder." : "\(s.missingAudio.count) recordings are missing from the folder."
        }
    }
}

/// Snapshot: Session list as a sheet above the diagnostics page (ImageRenderer does not show real sheets).
struct DiagnoseSessionsSnapshot: View {
    var service: DiagnosticsService

    var body: some View {
        GeometryReader { geo in
            ZStack {
                DiagnoseView(service: service)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    .clipped()
                Color.black.opacity(0.18)
                SessionsSheet(diag: service) {}
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
            }
        }
    }
}

// MARK: - Recording

/// "Sounds": Instructions with examples, time, previously incorrectly recognized tones, "Done".
private struct NoiseRecordingPanel: View {
    var diag: DiagnosticsService

    private static let examples: [(String, String)] = [
        ("chair", "Make the chair creak, lean back"),
        ("waterbottle", "Open a bottle and screw it shut"),
        ("hand.tap", "Tap or knock on the table"),
        ("rectangle.and.hand.point.up.left", "Swipe and click on the trackpad"),
        ("tshirt", "Rustle your clothes"),
        ("hands.clap", "Rub your hands, clap quietly"),
    ]

    var body: some View {
        let (seconds, alarms): (Int, [Int]) = {
            if case .noise(let s, let a) = diag.phase { return (s, a) }
            return (0, [])
        }()
        let finishing = diag.phase == .finishing
        let target = Int(DiagnosticSequence.noiseTargetSeconds)
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack {
                Label("Recording", systemImage: "record.circle").foregroundStyle(Theme.wrong).font(Theme.Typo.heading)
                Text("Noises").font(Theme.Typo.heading)
                Spacer()
                Button("Cancel", role: .cancel) { diag.cancelRecording() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            HStack(alignment: .top, spacing: Theme.Space.xl) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text(finishing ? "Almost done …" : "Please don't play any key")
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text(finishing ? "Please stay quiet for another moment."
                         : (seconds < target
                            ? "Make noises for about \(target) seconds, as you would while practicing. The app counts what it mistakes for a key."
                            : "That's enough. Click “Done” whenever you are ready."))
                        .font(.system(size: 16)).foregroundStyle(Theme.Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: Theme.Space.s) {
                    Text("\(seconds) s").font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    SoftProgressBar(value: Double(seconds) / Double(target), tint: seconds >= target ? Theme.correct : Theme.Palette.brand)
                        .frame(width: 140)
                    Button("Done") { diag.finishGuided() }
                        .buttonStyle(.twPrimary)
                        .help("Stop and save the recording")
                        .disabled(finishing)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading),
                                GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: Theme.Space.s) {
                ForEach(Self.examples, id: \.0) { symbol, text in
                    Label(text, systemImage: symbol).font(Theme.Typo.meta)
                }
            }
            .padding(Theme.Space.m)
            .background(Theme.Palette.fill, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            HStack(spacing: Theme.Space.s) {
                Image(systemName: alarms.isEmpty ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(DiagnoseView.falseAlarmTint(alarms.count))
                Text(alarms.isEmpty ? "So far the app hasn't recognized any note."
                     : "So far \(alarms.count == 1 ? "1 note" : "\(alarms.count) notes") recognized by mistake: "
                        + alarms.map { PitchLabel.name($0) }.joined(separator: ", "))
                    .font(Theme.Typo.meta)
            }
            PianoKeyboardView(marks: Dictionary(uniqueKeysWithValues: Set(alarms).map { ($0, KeyMark.wrong) }), labels: .cOnly)
                .frame(height: 96)
        }
        .card(padding: Theme.Space.xl)
    }
}

/// Display during recording at your own pace: current step, hearing, continue/finish.
private struct GuidedRecordingPanel: View {
    var diag: DiagnosticsService

    var body: some View {
        let seq = DiagnosticSequence.all.first { $0.id == diag.recordingID }
        let (step, heard): (Int, Set<Int>) = {
            if case .waiting(let s, let h) = diag.phase { return (s, h) }
            return (0, [])
        }()
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack {
                Label("Recording", systemImage: "record.circle").foregroundStyle(Theme.wrong).font(Theme.Typo.heading)
                Text(seq?.name ?? "").font(Theme.Typo.heading)
                Spacer()
                Button("Cancel", role: .cancel) { diag.cancelRecording() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            if let seq, step < seq.steps.count {
                let notes = seq.steps[step].notes
                let done = Set(notes).isSubset(of: heard)
                HStack(alignment: .center, spacing: Theme.Space.xl) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Step \(step + 1) of \(seq.steps.count)").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        Text(notes.map { PitchLabel.name($0) }.joined(separator: " "))
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                        Text(done ? "Heard – let's go on." : (notes.count > 1
                             ? "Play these notes together. Take all the time you need."
                             : "Play this note. Take all the time you need."))
                            .font(.system(size: 16)).foregroundStyle(done ? Theme.correct : Theme.Palette.inkSoft)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: Theme.Space.s) {
                        Button("Continue") { diag.nextGuidedStep() }
                            .keyboardShortcut(.space, modifiers: [])
                            .help("Skip this step (space bar)")
                        Button("Done") { diag.finishGuided() }
                            .help("Stop the recording here and save it")
                    }
                }
                PianoKeyboardView(marks: Dictionary(uniqueKeysWithValues: Set(notes).map { ($0, heard.contains($0) ? KeyMark.correct : KeyMark.next(nil)) }),
                                  labels: .cOnly)
                    .frame(height: 96)
            }
        }
        .card(padding: Theme.Space.xl)
    }
}

/// Display during recording: count-in, current step, next step, metronome beat.
private struct RecordingPanel: View {
    var diag: DiagnosticsService
    @ReduceMotion private var reduceMotion

    var body: some View {
        let seq = DiagnosticSequence.all.first { $0.id == diag.recordingID }
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack {
                Label("Recording", systemImage: "record.circle").foregroundStyle(Theme.wrong).font(Theme.Typo.heading)
                Text(seq?.name ?? "").font(Theme.Typo.heading)
                Spacer()
                Button("Cancel", role: .cancel) { diag.cancelRecording() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            if let seq {
                HStack(alignment: .center, spacing: Theme.Space.xl) {
                    beatIndicator
                    VStack(alignment: .leading, spacing: 4) {
                        Text(headline(seq)).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text(subline(seq)).font(.system(size: 16)).foregroundStyle(Theme.Palette.inkSoft)
                    }
                    Spacer()
                }
                PianoKeyboardView(marks: marks(seq), labels: .cOnly).frame(height: 96)
            }
        }
        .card(padding: Theme.Space.xl)
    }

    private var beatIndicator: some View {
        let n: Int
        switch diag.phase {
        case .countIn(let c): n = c
        case .playing(let s): n = s
        default: n = 0
        }
        return Circle()
            .fill(Theme.upcoming.opacity(0.2))
            .overlay(Circle().fill(Theme.upcoming).scaleEffect(reduceMotion ? 0.6 : (n % 2 == 0 ? 0.55 : 0.7)))
            .frame(width: 56, height: 56)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: n)
            .accessibilityHidden(true)
    }

    private func headline(_ seq: DiagnosticSequence) -> String {
        switch diag.phase {
        case .countIn(let c): return "\(c)"
        case .playing(let s), .waiting(let s, _): return names(seq.steps[min(s, seq.steps.count - 1)].notes)
        case .finishing: return "Let it ring …"
        case .idle, .noise: return "Ready"
        }
    }

    private func subline(_ seq: DiagnosticSequence) -> String {
        switch diag.phase {
        case .countIn: return "Count-in – then it starts: \(names(seq.steps[0].notes))"
        case .playing(let s):
            return s + 1 < seq.steps.count ? "Next: \(names(seq.steps[s + 1].notes))" : "Last step"
        case .waiting, .noise: return ""
        case .finishing: return "Almost done, please stay quiet."
        case .idle: return ""
        }
    }

    private func names(_ notes: [Int]) -> String { notes.map { PitchLabel.name($0) }.joined(separator: " ") }

    private func marks(_ seq: DiagnosticSequence) -> [Int: KeyMark] {
        let step: Int
        switch diag.phase {
        case .countIn: step = 0
        case .playing(let s): step = s
        default: return [:]
        }
        return Dictionary(uniqueKeysWithValues: Set(seq.steps[step].notes).map { ($0, KeyMark.next(nil)) })
    }
}

// MARK: - Report

/// Report of the evaluation. "Sounds" is not included in the means (no expected tones), but is listed in a
/// separate row with the number of incorrectly recognized tones.
private struct ReportCard: View {
    var diag: DiagnosticsService

    /// How to read the values (in ⓘ next to "Report" instead of as a gray paragraph under the table).
    static let honestReading = "To be honest about it: the values also contain your own playing accuracy. With metronome, a note counts as recognized if it is at most 50–150 ms (depending on the tempo) away from the beat; at your own pace, every expected note recognized before the next step counts (without timing). For “Noises”, every recognized note is a false alarm. The app can't judge dynamics – the PSR-F52 doesn't respond to how hard you strike the keys."

    var body: some View {
        let all = diag.orderedResults
        let results = all.filter { !$0.isNoiseCheck }
        let noise = all.filter(\.isNoiseCheck)
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .top) {
                SectionTitle(title: "Report", symbol: "doc.text.magnifyingglass",
                             subtitle: "Recording from \(DiagnoseView.dateText(diag.sessionDate)) · latency compensation \(Int(all.first?.latencyMs ?? 0)) ms",
                             info: Self.honestReading)
                Spacer()
            }
            if !results.isEmpty {
                StatTileRow {
                    StatTile(value: pct(avg(results.map(\.precision))), label: "Precision (avg.)", symbol: "scope", tint: Theme.upcoming)
                    StatTile(value: pct(avg(results.map(\.recall))), label: "Recall (avg.)", symbol: "checklist", tint: Theme.correct)
                    StatTile(value: decimalText(avg(results.map(\.f1))), label: "F1 (avg.)", symbol: "target", tint: Theme.strandTechnique)
                    StatTile(value: String(format: "%.0f ms", avg(results.map(\.meanOnsetErrorMs))), label: "Timing deviation (avg.)",
                             symbol: "timer", tint: Theme.warm)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: 7) {
                GridRow {
                    header("Sequence").frame(maxWidth: .infinity, alignment: .leading)
                    header("Precision").gridColumnAlignment(.trailing)
                    header("Recall").gridColumnAlignment(.trailing)
                    header("F1").gridColumnAlignment(.trailing)
                    header("Avg. timing").gridColumnAlignment(.trailing)
                    header("Octave errors").gridColumnAlignment(.trailing)
                    header("Notes recognized / expected").gridColumnAlignment(.trailing)
                }
                TwDivider().gridCellUnsizedAxes(.horizontal)
                ForEach(results) { r in
                    GridRow {
                        Text(r.name)
                        Text(pct(r.precision)).monospacedDigit()
                        Text(pct(r.recall)).monospacedDigit()
                        DiagnoseView.F1Value(f1: r.f1).monospacedDigit().fontWeight(.semibold)
                        Text(String(format: "%.0f ms", r.meanOnsetErrorMs)).monospacedDigit()
                        Text("\(r.octaveErrors)").monospacedDigit().foregroundStyle(r.octaveErrors > 0 ? Theme.warm : Theme.Palette.inkSoft)
                        Text("\(r.matched) / \(r.reference)").monospacedDigit().foregroundStyle(Theme.Palette.inkSoft)
                    }
                    .font(Theme.Typo.meta)
                }
                ForEach(noise) { r in
                    let live = r.liveFalseAlarms ?? 0
                    GridRow {
                        Text(r.name)
                        HStack(spacing: Theme.Space.s) {
                            Text(DiagnoseView.falseAlarmText(live)).fontWeight(.semibold)
                                .foregroundStyle(DiagnoseView.falseAlarmTint(live))
                            Text("(live recognition, as in a lesson) · offline with Basic Pitch: \(r.falseAlarms ?? r.detected)")
                                .foregroundStyle(Theme.Palette.inkSoft)
                            Spacer(minLength: 0)
                        }
                        .gridCellColumns(6)
                    }
                    .font(Theme.Typo.meta)
                }
            }
        }
        .card(padding: Theme.Space.xl)
    }

    private func header(_ s: String) -> some View {
        Text(s).font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkSoft)
    }

    private func avg(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
    private func pct(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }
}
