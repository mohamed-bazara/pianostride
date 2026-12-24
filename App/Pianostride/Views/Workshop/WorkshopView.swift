import MusicCore
import SwiftUI

/// Workshop (Free mode): record → notes, editor, export (FEATURE-SPEC §9).
struct WorkshopView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let workshop = model.workshop
        Group {
            switch workshop.stage {
            case .start:
                WorkshopStartPage()
            case .recording:
                WorkshopRecordingView(recorder: workshop.recorder, notice: workshop.busyNotice,
                                      onStop: { workshop.finishRecording() },
                                      onCancel: { workshop.cancelRecording() })
                    .onDisappear {
                        // Area changed or window closed while recording: do not let it continue invisibly
                        // (microphone, metronome), but end and analyze it – the recording is preserved, the
                        // editor is waiting in the workshop.
                        if workshop.recorder.isActive { workshop.finishRecording() }
                    }
            case .analyzing:
                WorkshopAnalyzingView(notice: workshop.busyNotice)
            case .editor:
                if let editor = workshop.editor {
                    WorkshopEditorView(editor: editor)
                } else {
                    WorkshopStartPage()
                }
            }
        }
        .onDisappear { workshop.editor?.stopPlayback() }
        .confirmationDialog("Unsaved Changes", isPresented: Binding(get: { workshop.pendingOpen != nil },
                                                               set: { if !$0 { workshop.dismissPendingOpen() } }),
                            titleVisibility: .visible, presenting: workshop.pendingOpen) { source in
            // The pending piece is included: When closing the dialog, `pendingOpen` is already empty.
            Button("Save and Open “\(source.document.title)”") {
                Task { await workshop.resolvePendingOpen(source, saveFirst: true) }
            }
            Button("Discard and Open", role: .destructive) {
                Task { await workshop.resolvePendingOpen(source, saveFirst: false) }
            }
            Button("Cancel", role: .cancel) { workshop.dismissPendingOpen() }
        } message: { source in
            Text("“\(workshop.editor?.document.title ?? "The open piece")” has been changed since it was last saved. You can save it in the library before opening “\(source.document.title)”. “Cancel” leaves the open piece unchanged.")
        }
    }
}

// MARK: - Start page

private struct WorkshopStartPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let workshop = model.workshop
        @Bindable var recorder = workshop.recorder
        Page(title: "Workshop", subtitle: "Play freely, record, edit as notes") {
            if let error = workshop.analysisError {
                InfoBanner(kind: .warning, text: error)
            }
            if case .failed(let message) = recorder.phase {
                InfoBanner(kind: .warning, text: message)
            }
            RecordCard(settings: $recorder.settings, quantize: Binding(get: { workshop.quantize }, set: { workshop.quantize = $0 })) {
                workshop.startRecording()
            }
            HStack(alignment: .top, spacing: Theme.Space.l) {
                StartTile(symbol: "square.and.pencil", tint: Theme.strandReading, title: "Blank Sheet",
                          text: "Enter notes by clicking or note by note on the keyboard.",
                          button: "Start New", shortcut: "n") { workshop.newSheet() }
                StartTile(symbol: "music.note", tint: Theme.strandHarmony, title: "View Example",
                          text: "“Ode to Joy” for both hands to try out.",
                          button: "Open Example", shortcut: nil) { workshop.openSample() }
                StartTile(symbol: "square.and.arrow.down", tint: Theme.strandTechnique, title: "Import Sheet Music",
                          text: "MusicXML, MIDI, photo or PDF – via the library.",
                          button: "Go to Library", shortcut: nil) { model.selectedSection = .library }
            }
            .fixedSize(horizontal: false, vertical: true)
            if let editor = workshop.editor {
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: "doc.text").foregroundStyle(Theme.Palette.inkSoft)
                    Text("Last edited: “\(editor.score.title)”").font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                    Spacer()
                    Button("Continue Editing") { workshop.stage = .editor }
                        .buttonStyle(.twSecondary)
                }
                .card(padding: Theme.Space.m)
            }
            OwnPiecesCard(entries: ownPieces)
        }
        .workshopSnapshotTop()
        .task {
            guard !SnapshotRunner.isActive, !model.library.isLoaded else { return }
            await model.library.load()
        }
    }

    /// Own pieces from the Library (workshops and imports), latest first.
    private var ownPieces: [LibraryEntry] {
        if SnapshotRunner.isActive { return OwnPiecesCard.sample }
        return model.library.entries.filter { $0.kind == .imported }
            .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
    }
}

/// Edit your own pieces: Reopens a secured piece in the editor.
private struct OwnPiecesCard: View {
    @Environment(AppModel.self) private var model
    var entries: [LibraryEntry]
    @State private var showAll = false
    @State private var error: String?

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Edit Your Own Pieces").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    Spacer()
                    if entries.count > 5 {
                        Button(showAll ? "Show Fewer" : "Show All \(entries.count)") { showAll.toggle() }
                            .buttonStyle(.tw(.link, size: .small))
                    }
                }
                ForEach(Array((showAll ? entries : Array(entries.prefix(5))).enumerated()), id: \.element.id) { i, entry in
                    if i > 0 { TwDivider() }
                    HStack(spacing: Theme.Space.m) {
                        Image(systemName: entry.tags.contains(WorkshopFiles.libraryTag) ? "pencil.and.scribble" : "square.and.arrow.down")
                            .foregroundStyle(Theme.Palette.inkSoft)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.title).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                            Text(subtitle(entry)).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                        }
                        Spacer()
                        Button("Edit") { open(entry) }
                            .buttonStyle(.tw(.secondary, size: .small))
                            .help("Open “\(entry.title)” in the editor – saving overwrites your own piece")
                    }
                    .padding(.vertical, 2)
                }
                if let error { InfoBanner(kind: .warning, text: error) }
            }
            .card()
        }
    }

    private func subtitle(_ e: LibraryEntry) -> String {
        let origin = e.tags.contains(WorkshopFiles.libraryTag) ? "From the Workshop" : "Import"
        guard let d = e.addedAt else { return origin }
        return origin + " · " + d.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "en_GB")))
    }

    private func open(_ entry: LibraryEntry) {
        guard let variant = entry.defaultVariant else { return }
        do {
            let score = try model.library.score(for: entry, variant: variant)
            model.workshop.openEditor(with: score, libraryID: entry.id)
        } catch {
            self.error = "The piece could not be opened: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    static var sample: [LibraryEntry] {
        let now = Date()
        func e(_ id: String, _ title: String, days: Double, inWorkshop: Bool) -> LibraryEntry {
            LibraryEntry(id: id, title: title, kind: .imported, variants: [], verification: .automatic,
                         addedAt: now.addingTimeInterval(-86_400 * days), tags: inWorkshop ? [WorkshopFiles.libraryTag] : [])
        }
        return [e("a", "Melody in G", days: 1, inWorkshop: true), e("b", "Evening Song (own version)", days: 6, inWorkshop: true),
                e("c", "Ode to Joy – Import", days: 12, inWorkshop: false)]
    }
}

/// Large "Record → Notes" card with metronome and quantization settings.
private struct RecordCard: View {
    @Binding var settings: WorkshopRecordingSettings
    @Binding var quantize: WorkshopQuantizeSettings
    var onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .top, spacing: Theme.Space.l) {
                Image(systemName: "waveform.badge.mic")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Theme.wrong)
                    .frame(width: 52, height: 52)
                    .background(Theme.Palette.wrongSoft, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        Text("Record and Turn into Notes").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                        InfoTip(text: "Play freely on your keyboard. After you stop, the app writes down what it heard – on the grand staff, ready to edit. You can still change grid and split point after recording.")
                    }
                    Text("After you stop, your notes are written out.")
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            TwDivider()
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.xl, verticalSpacing: Theme.Space.m) {
                GridRow {
                    SettingLabel(title: "Metronome", symbol: "metronome")
                    HStack(spacing: Theme.Space.m) {
                        CalmSwitch(isOn: $settings.metronome, accessibilityTitle: "Metronome")
                        Text(settings.metronome ? "on – one measure of count-in" : "off – the tempo is estimated")
                            .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
                GridRow {
                    SettingLabel(title: "Tempo", symbol: "speedometer")
                    HStack(spacing: Theme.Space.m) {
                        Slider(value: $settings.tempoBPM, in: 40...160, step: 2).frame(width: 220)
                        Text("\(Int(settings.tempoBPM)) BPM").font(Theme.Typo.body.monospacedDigit()).foregroundStyle(Theme.Palette.ink)
                            .frame(width: 72, alignment: .leading)
                    }
                }
                GridRow {
                    SettingLabel(title: "Time Signature", symbol: "music.quarternote.3")
                    ChoiceBar(options: WorkshopEditorView.timeChoices.map { ($0, $0.description) }, selection: $settings.time)
                        .frame(width: 260)
                }
                GridRow {
                    SettingLabel(title: "Grid", symbol: "squareshape.split.3x3")
                    HStack(spacing: Theme.Space.m) {
                        ChoiceBar(options: WorkshopQuantizeSettings.Grid.allCases.map { ($0, $0.title) },
                                  selection: $quantize.gridChoice)
                            .frame(width: 200)
                        Toggle("Allow Triplets", isOn: $quantize.triplets).toggleStyle(.checkbox)
                    }
                }
            }
            HStack {
                Spacer()
                Button(action: onStart) {
                    Label("Start Recording", systemImage: "record.circle")
                }
                .buttonStyle(.tw(.record, size: .large))
                .keyboardShortcut("r", modifiers: .command)
                .help("Start recording (⌘R)")
            }
        }
        .card(padding: Theme.Space.xl)
    }
}

private struct SettingLabel: View {
    var title: String
    var symbol: String
    var body: some View {
        Label(title, systemImage: symbol).font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft).frame(width: 140, alignment: .leading)
    }
}

private struct StartTile: View {
    var symbol: String
    var tint: Color
    var title: String
    var text: String
    var button: String
    var shortcut: KeyEquivalent?
    var action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            Text(text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let shortcut {
                Button(button, action: action).buttonStyle(.twSecondary).keyboardShortcut(shortcut, modifiers: .command)
            } else {
                Button(button, action: action).buttonStyle(.twSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }
}

// MARK: - Evaluation

private struct WorkshopAnalyzingView: View {
    /// Why a desired opening is currently waiting (e.g., from "Progress → Recordings").
    var notice: String?

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            ProgressView().controlSize(.large)
            Text("Analyzing the recording …").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
            Text("The app assigns the notes to the beats and turns them into notation. This usually takes only seconds.")
                .font(Theme.Typo.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.Palette.inkSoft)
                .frame(maxWidth: 460)
            if let notice {
                InfoBanner(kind: .info, text: notice).frame(maxWidth: 460)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Palette.page)
    }
}
