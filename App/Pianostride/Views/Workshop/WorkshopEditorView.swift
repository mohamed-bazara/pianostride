import MusicCore
import Notation
import SwiftUI

/// Workshop note editor: sheet music, toolbar, inspector, on-screen keyboard.
struct WorkshopEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @Bindable var editor: WorkshopEditor
    @FocusState private var canvasFocused: Bool
    @FocusState private var titleFocused: Bool
    @State private var confirmClose = false
    /// Settings → Display → Note size (observed: changes take effect immediately).
    @AppStorage(SettingsKeys.notationScale) private var notationScale = 1.0

    static let timeChoices: [TimeSignature] = [TimeSignature(2, 4), TimeSignature(3, 4), .common, TimeSignature(6, 8)]

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, Theme.Space.m)
            TwDivider()
            if let notice = editor.notice {
                HStack(alignment: .top, spacing: Theme.Space.s) {
                    InfoBanner(kind: .info, text: notice)
                    Button { editor.notice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Dismiss notice")
                        .accessibilityLabel("Dismiss notice")
                        .padding(.top, Theme.Space.m)
                }
                .padding(.horizontal, Theme.Space.xl)
                .padding(.top, Theme.Space.m)
            }
            HStack(alignment: .top, spacing: Theme.Space.l) {
                scoreArea
                inspector.frame(width: 268)
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.l)
            keyboard
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, Theme.Space.l)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { if !isSnapshot { canvasFocused = true } }
        // After "Practice" (player in the entire window), the editor remains below, `onAppear` does not run
        // again: The focus is set to no one at startup (`AppModel.push`) and returns here so that keys work
        // immediately.
        .onChange(of: model.activity == nil) { _, idle in
            if idle && !isSnapshot && !titleFocused { canvasFocused = true }
        }
        .onDisappear { model.workshop.setMicStepInput(false) }
        .confirmationDialog("Discard Unsaved Changes?", isPresented: $confirmClose) {
            // Only close after successfully saving - otherwise the editor will remain open with the error
            // message.
            Button("Save in Library") {
                Task { if await model.workshop.saveToLibrary() { model.workshop.closeEditor() } }
            }
            Button("Discard", role: .destructive) { model.workshop.closeEditor() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The piece has been changed since it was last saved.")
        }
    }

    // MARK: Header bar

    private var topBar: some View {
        HStack(spacing: Theme.Space.m) {
            Button {
                if editor.isDirty && !editor.document.notes.isEmpty { confirmClose = true } else { model.workshop.closeEditor() }
            } label: {
                Image(systemName: "chevron.left")
            }
            .help("Back to the Workshop overview")
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if isSnapshot {
                        Text(editor.document.title).lineLimit(1)
                    } else {
                        TextField("Title", text: Binding(get: { editor.document.title }, set: { editor.setTitle($0) }))
                            .textFieldStyle(.plain)
                            .focused($titleFocused)
                    }
                }
                .font(Theme.Typo.title)
                .foregroundStyle(Theme.Palette.ink)
                .frame(maxWidth: 360, alignment: .leading)
                .accessibilityLabel("Title of the piece")
                Text(summary).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: Theme.Space.m)
            HStack(spacing: 4) {
                // When typing in the title, ⌘Z/⇧⌘Z belong to the text field (Edit menu), not the notes.
                Button { editor.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .keyboardShortcut(titleFocused ? nil : KeyboardShortcut("z", modifiers: .command))
                    .disabled(!editor.canUndo)
                    .help("Undo (⌘Z)")
                Button { editor.redo() } label: { Label("Repeat", systemImage: "arrow.uturn.forward") }
                    .keyboardShortcut(titleFocused ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
                    .disabled(!editor.canRedo)
                    .help("Redo (⇧⌘Z)")
            }
            playbackControls
            Button {
                // What is played in the practice window must not end up in the piece by step input.
                model.workshop.prepareForPractice()
                if let request = model.workshop.practiceRequest() { model.startPractice(request) }
            } label: { Label("Practice", systemImage: "play.rectangle") }
                .disabled(editor.document.notes.isEmpty)
                .help("Practice on the practice screen – with scoring of notes and timing")
            Button { Task { await model.workshop.saveToLibrary() } } label: {
                Label(editor.savedLibraryID == nil ? "Save to Library" : "Save", systemImage: "tray.and.arrow.down")
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(editor.document.notes.isEmpty)
            .help(editor.savedLibraryID == nil ? "Save as your own piece in the library (⌘S)"
                  : "Save changes to your own piece in the library (⌘S)")
            if editor.savedLibraryID != nil {
                Button { model.workshop.showInLibrary() } label: { Label("Show in Library", systemImage: "music.note.list") }
                    .help("Show the saved piece in the library")
            }
            Menu {
                ForEach(WorkshopFiles.ExportFormat.allCases) { f in
                    Button { Task { await model.workshop.export(f) } } label: { Label(f.title, systemImage: f.symbol) }
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .fixedSize()
            .disabled(editor.document.notes.isEmpty)
            .help("Export as MIDI, MusicXML or PDF")
        }
        .labelStyle(.iconOnly)
        .controlSize(.large)
    }

    private var summary: String {
        let d = editor.document
        let n = d.notes.count
        return "\(WorkshopText.notes(n)) · \(WorkshopText.measures(editor.score.measures.count)) · \(d.time) Time · \(d.key.displayName) · ♩ = \(Int(d.tempoBPM))"
            + (editor.isDirty && editor.savedLibraryID != nil ? " · edited" : "")
    }

    private var playbackControls: some View {
        HStack(spacing: Theme.Space.s) {
            Button { editor.togglePlayback(engine: model.audio.engine) } label: {
                Label(editor.isPlaying ? "Stop" : "Play", systemImage: editor.isPlaying ? "stop.fill" : "play.fill")
            }
            .help(editor.isPlaying ? "Stop playback (space bar)" : "Play from the selection or the beginning (space bar)")
            Slider(value: $editor.playbackTempoPercent, in: 50...150, step: 5)
                .frame(width: 90)
                .controlSize(.small)
                .help("Playback Tempo")
                .accessibilityLabel("Playback Tempo")
            Text("\(Int(editor.playbackTempoPercent))%").font(Theme.Typo.small.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                .frame(width: 40, alignment: .leading)
        }
    }

    // MARK: Score

    private var layoutOptions: LayoutOptions {
        var o = LayoutOptions.screen
        o.staffSpace = 10 * CGFloat(min(1.4, max(0.8, notationScale)))
        o.showTitle = false
        o.margins = LayoutInsets(top: 28, left: 22, bottom: 28, right: 22)
        o.noteNaming = .standard
        // Monochromatic: Selected notes are highlighted in color, which would be mistaken for hand-drawn
        // colors.
        o.colorByHand = false
        return o
    }

    private var scoreArea: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkshopScoreCanvas(editor: editor, options: layoutOptions, isStatic: isSnapshot)
                .focusable(!isSnapshot)
                .focused($canvasFocused)
                .focusEffectDisabled()
                .onKeyPress(phases: [.down, .repeat]) { press in handleKey(press) }
                .frame(minHeight: 300, maxHeight: .infinity)
            TwDivider()
            HStack(spacing: Theme.Space.s) {
                Image(systemName: editor.tool == .insert ? "plus.circle" : "cursorarrow").foregroundStyle(Theme.Palette.inkSoft)
                Text(hintLine).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.vertical, Theme.Space.s)
        }
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(canvasFocused ? Theme.Palette.brand.opacity(0.45) : Theme.Palette.line))
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(alignment: .top) { statusToast }
        .onTapGesture { canvasFocused = true }
    }

    /// Short feedback (save, export, error) above the score sheet; disappears after 4 s.
    @ViewBuilder
    private var statusToast: some View {
        if let message = editor.statusMessage {
            Label(message, systemImage: message.contains("failed") ? "exclamationmark.triangle" : "checkmark.circle")
                .font(Theme.Typo.meta)
                .lineLimit(2)
                .padding(.horizontal, Theme.Space.m).padding(.vertical, 6)
                .background(Theme.Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.Palette.line))
                .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
                .padding(.top, Theme.Space.s)
                .accessibilityAddTraits(.updatesFrequently)
                .task(id: message) {
                    guard !isSnapshot else { return }
                    try? await Task.sleep(for: .seconds(4))
                    if editor.statusMessage == message { editor.statusMessage = nil }
                }
        }
    }

    private var hintLine: String {
        if editor.stepInputActive {
            return "Step input: each key adds one \(editor.inputDotted ? "dotted " : "")\(editor.inputValue.title.lowercased()) · → rest · ← back · Esc stops"
        }
        if editor.tool == .insert {
            return "Clicking in the staff places a \(editor.inputDotted ? "dotted " : "")\(editor.inputValue.title) · grid \(editor.grid) · ⌥-click also inserts with the selection tool"
        }
        if editor.selection.isEmpty {
            return "Click a note or drag a frame · ⇧ extends the selection · ⌥-click inserts"
        }
        return "↑/↓ half step · ⇧↑/⇧↓ octave · ←/→ move by \(editor.grid) · 7–3 note value · . dotted · ⌫ delete"
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // If an exercise fills the window, the keys don't light up for the dimmed notes.
        guard model.activity == nil else { return .ignored }
        let shift = press.modifiers.contains(.shift)
        if press.modifiers.contains(.command) {
            if press.characters.lowercased() == "a" { return editor.handle(.selectAll, shift: false) ? .handled : .ignored }
            return .ignored
        }
        let key: WorkshopEditor.Key?
        switch press.key {
        case .upArrow: key = .up
        case .downArrow: key = .down
        case .leftArrow: key = .left
        case .rightArrow: key = .right
        case .delete, .deleteForward: key = .delete
        case .escape: key = .escape
        case .space:
            editor.togglePlayback(engine: model.audio.engine)
            return .handled
        default:
            switch press.characters {
            case "7", "6", "5", "4", "3": key = .digit(Int(press.characters) ?? 5)
            case ".": key = .dot
            case "e", "E": editor.tool = editor.tool == .insert ? .select : .insert; return .handled
            default: key = nil
            }
        }
        guard let key else { return .ignored }
        return editor.handle(key, shift: shift) ? .handled : .ignored
    }

    // MARK: Keyboard

    private var keyboard: some View {
        let selected = Set(editor.selectedNotes.map(\.midi))
        var marks: [Int: KeyMark] = [:]
        for m in selected where KeyboardRange.contains(m) { marks[m] = .next(m >= editor.document.splitPoint ? .right : .left) }
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: editor.stepInputActive ? "keyboard.badge.ellipsis" : "pianokeys")
                    .foregroundStyle(editor.stepInputActive ? Theme.upcoming : Theme.Palette.inkSoft)
                Text(editor.stepInputActive
                     ? "Step input active – click a key or play on your keyboard"
                     : "On-screen keyboard: clicking plays the note")
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                Spacer()
            }
            PianoKeyboardView(marks: marks, naming: .standard) { midi in
                if editor.stepInputActive { editor.stepInput(midi: midi) }
                // Over `playPreview`: temporarily disables microphone input so that the speaker tone is not
                // inserted a second time as a played note.
                if !isSnapshot { model.workshop.playPreview(midi, duration: 0.6) }
                model.workshop.health.markActivity()
            }
            .frame(height: 76)
        }
    }

    // MARK: Inspector

    @ViewBuilder
    private var inspector: some View {
        if isSnapshot {
            // Like the app's ScrollView: The inspector does not determine the page height (pushing additional
            // rows of step input pushes the header bar and keyboard out of the window), and overflow rows are
            // clipped instead of scrollable.
            inspectorContent
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView { inspectorContent }.scrollIndicators(.automatic)
        }
    }

    private var inspectorContent: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s + 2) {
            InspectorSection(title: "Input") {
                ChoiceBar(options: WorkshopEditor.Tool.allCases.map { ($0, $0.title) }, selection: $editor.tool, compact: true)
                    .help("E switches the tool · ⌥-click always inserts")
                HStack(spacing: 4) {
                    ForEach(WorkshopEditor.InputValue.allCases) { v in
                        // Short cut key (7–3) only in the tooltip - if the number below it were smaller than
                        // 12 pt, it would be smaller.
                        ValueButton(title: v.shortTitle, selected: editor.inputValue == v) {
                            editor.setDuration(v)
                        }
                        .help("\(v.title) (key \(v.rawValue))")
                    }
                    ValueButton(title: "·", selected: editor.inputDotted) { editor.toggleDot() }
                        .help("Dotted (key .) – makes the note half as long again")
                }
                Toggle("Step Input", isOn: $editor.stepInputActive)
                    .toggleStyle(.calmSwitch)
                    .help("Enter note by note: playing a key adds the note at the cursor")
                if editor.stepInputActive {
                    Toggle("Listen via the microphone", isOn: Binding(get: { model.workshop.micStepInput },
                                                                     set: { model.workshop.setMicStepInput($0) }))
                        .toggleStyle(.calmSwitch)
                    HStack {
                        Button("← Back") { editor.stepBack() }
                        Button("Rest →") { editor.stepRest() }
                    }
                    .controlSize(.small)
                }
            }
            InspectorSection(title: selectionTitle) {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        SmallButton(symbol: "arrow.up", label: "Half step up (↑)") { editor.transposeSelection(1) }
                        SmallButton(symbol: "arrow.down", label: "Half step down (↓)") { editor.transposeSelection(-1) }
                        SmallButton(symbol: "arrow.left", label: "Earlier (←)") { editor.moveSelection(steps: -1) }
                        SmallButton(symbol: "arrow.right", label: "Later (→)") { editor.moveSelection(steps: 1) }
                    }
                    GridRow {
                        SmallButton(symbol: "arrow.up.to.line", label: "Octave up (⇧↑)") { editor.transposeSelection(12) }
                        SmallButton(symbol: "arrow.down.to.line", label: "Octave down (⇧↓)") { editor.transposeSelection(-12) }
                        SmallButton(symbol: "checkmark.circle", label: "Select all (⌘A)") { editor.selectAll() }
                        SmallButton(symbol: "trash", label: "Delete (⌫)", role: .destructive) { editor.deleteSelection() }
                    }
                }
                .disabled(editor.document.notes.isEmpty)
                HStack {
                    Text("Grid").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    ChoiceBar(options: [(Fraction(1, 4), "1/4"), (Fraction(1, 8), "1/8"), (Fraction(1, 16), "1/16")],
                              selection: $editor.grid, compact: true)
                }
                .help("Grid for ←/→ and click-to-insert")
                HStack(spacing: 4) {
                    Text("Fingering").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    Spacer(minLength: 4)
                    ForEach(1...5, id: \.self) { f in
                        FingerButton(title: "\(f)", selected: editor.selectedFinger == f) { editor.setFinger(f) }
                            .help("Fingering \(f) for the selection")
                    }
                    FingerButton(title: "–", selected: false) { editor.setFinger(nil) }
                        .help("Remove Fingering")
                        .accessibilityLabel("Remove Fingering")
                }
                .disabled(editor.selection.isEmpty)
            }
            InspectorSection(title: "Piece") {
                InspectorRow("Time Signature") {
                    Picker("Time Signature", selection: Binding(get: { editor.document.time }, set: { editor.setTime($0) })) {
                        ForEach(Self.timeChoices, id: \.self) { Text($0.description).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                InspectorRow("Key") {
                    Picker("Key", selection: Binding(get: { editor.document.key }, set: { editor.setKey($0) })) {
                        ForEach(Self.keyChoices, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                InspectorRow("Tempo") {
                    PlusMinusStepper(label: "♩ = \(Int(editor.document.tempoBPM))",
                                     decrease: { editor.setTempo(editor.document.tempoBPM - 4) },
                                     increase: { editor.setTempo(editor.document.tempoBPM + 4) })
                }
                InspectorRow("Transpose") {
                    PlusMinusStepper(label: "Half Step", decrease: { editor.transposeAll(-1) }, increase: { editor.transposeAll(1) })
                        .help("Whole piece a half step lower or higher – the key moves along")
                }
                InspectorRow("Split Point") {
                    PlusMinusStepper(label: PitchLabel.name(editor.document.splitPoint),
                                     decrease: { setSplit(editor.document.splitPoint - 1) },
                                     increase: { setSplit(editor.document.splitPoint + 1) })
                        .help("From this key up, notes go on the upper staff (right hand), below it on the lower one (left hand)")
                }
                Button("Add 4 Measures") { editor.addMeasures(4) }.controlSize(.small)
            }
            if model.workshop.canRequantize {
                QuantizeSection()
            }
        }
        .padding(.bottom, Theme.Space.m)
    }

    private func setSplit(_ midi: Int) {
        editor.setSplitPoint(midi)
        model.workshop.quantize.splitPoint = editor.document.splitPoint
    }

    private var selectionTitle: String {
        switch editor.selection.count {
        case 0: return "Selection: none"
        case 1:
            let n = editor.selectedNotes.first
            return "Selection: " + (n.map { PitchLabel.name($0.midi) } ?? "1 note")
        default: return "Selection: \(editor.selection.count) notes"
        }
    }

    static let keyChoices: [KeySignature] = (-6...6).map { KeySignature(fifths: $0) } + (-5...5).map { KeySignature(fifths: $0, mode: .minor) }
}

/// Set new from the recognized raw notes (grid, triplets, strength).
private struct QuantizeSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let workshop = model.workshop
        InspectorSection(title: "From the Recording") {
            ChoiceBar(options: WorkshopQuantizeSettings.Grid.allCases.map { ($0, $0.title) },
                      selection: Binding(get: { workshop.quantize.gridChoice }, set: { workshop.quantize.gridChoice = $0 }),
                      compact: true)
            Toggle("Allow Triplets", isOn: Binding(get: { workshop.quantize.triplets }, set: { workshop.quantize.triplets = $0 }))
                .toggleStyle(.calmSwitch)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Strength")
                    InfoTip(text: "Less strength = finer grid, more rhythmic detail. Recognition hears pitch and time; it can't judge volume and touch – that is why it doesn't add dynamics.")
                    Spacer()
                    Text(strengthText(workshop.quantize.strength)).foregroundStyle(Theme.Palette.inkSoft)
                }
                .font(Theme.Typo.meta)
                Slider(value: Binding(get: { workshop.quantize.strength }, set: { workshop.quantize.strength = $0 }), in: 0.2...1)
                    .accessibilityLabel("Quantization strength")
            }
            Button("Rebuild Notes") { workshop.requantize() }
                .buttonStyle(.twSecondary)
                .help("Replaces the notes with a new version from the recording (can be undone)")
            if workshop.tempoWasEstimated {
                Text("Without a metronome the tempo is estimated. If all note values seem twice or half as long, set the right tempo under “Piece” and rebuild the notes.")
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func strengthText(_ s: Double) -> String {
        s >= 0.75 ? "exactly on the grid" : (s >= 0.4 ? "finer grid" : "very fine grid")
    }
}

private struct InspectorRow<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack {
            Text(title).font(Theme.Typo.meta)
            Spacer(minLength: Theme.Space.s)
            content
        }
    }
}

private struct InspectorSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(title).font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkSoft)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: Theme.Space.m)
    }
}

private struct ValueButton: View {
    var title: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.Typo.meta.weight(.semibold)).monospacedDigit()
                .frame(maxWidth: .infinity, minHeight: 30)
                .foregroundStyle(selected ? Theme.Palette.onBrand : Theme.Palette.ink)
                .background(selected ? Theme.Palette.brand : Theme.Palette.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FingerButton: View {
    var title: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Typo.meta.weight(.semibold)).monospacedDigit()
                .frame(width: 24, height: 24)
                .foregroundStyle(selected ? Theme.Palette.onBrand : Theme.Palette.ink)
                .background(selected ? Theme.Palette.brand : Theme.Palette.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SmallButton: View {
    var symbol: String
    var label: String
    var role: ButtonRole?
    var action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .frame(maxWidth: .infinity, minHeight: 28)
                .foregroundStyle(role == .destructive ? Theme.wrong : .primary)
                .background(Theme.Palette.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
