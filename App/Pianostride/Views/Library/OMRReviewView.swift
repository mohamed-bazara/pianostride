import MusicCore
import Notation
import SwiftUI

/// Preview & correction of an import - built for people who (still) don't read notes.
///
/// Step 1 “Check”: Original on the left, recognized notes in the middle (click on a note to select it), right
/// side the comparison measure by measure with playback and the plausibility findings. Step 2 “Information”:
/// Title, source, rights, check status – then into the Library.
struct OMRReviewView: View {
    @Bindable var session: LibraryImportSession
    var close: () -> Void
    @Environment(AppModel.self) private var model
    /// Right column in narrow space: Comparison or original (under `wideLayoutWidth`).
    @State private var sidePane: SidePane = .checks

    private enum SidePane: Hashable { case checks, original }
    /// From this width, Original, Recognized and Comparison are displayed side by side; below, Original and
    /// Comparison share the right column (minimum window 1100 × 760 with side border ≈ 880 pt).
    private static let wideLayoutWidth: CGFloat = 1000

    var body: some View {
        VStack(spacing: 0) {
            header
            TwDivider()
            switch session.reviewStep {
            case .check: checkStep
            case .details: ReviewDetailsStep(session: session)
            }
        }
        // No minimum width: The columns adjust to fit (see `checkStep`). The ideal size also fits into the
        // smallest window (1100 × 760) as a sheet.
        .frame(idealWidth: 1040, maxWidth: .infinity, idealHeight: 700, maxHeight: .infinity)
        .background(Theme.Palette.page)
        .onDisappear { session.playback.stop() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Theme.Space.s) {
                    Text(session.origin.isRecognized ? "Check Recognized Notes" : "Check Notes")
                        .font(Theme.Typo.title)
                    if session.origin.isRecognized {
                        TwBadge(text: "recognized from image · testing", symbol: "exclamationmark.triangle.fill", tone: .attention)
                    }
                }
                Text(subtitle).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).lineLimit(1)
            }
            Spacer(minLength: Theme.Space.m)
            StepIndicator(step: session.reviewStep)
            Button("Cancel", action: close)
                .buttonStyle(LibraryButtonStyle(kind: .quiet))
                .keyboardShortcut(.cancelAction)
            switch session.reviewStep {
            case .check:
                Button { session.playback.stop(); session.reviewStep = .details } label: {
                    Label("Continue", systemImage: "chevron.right")
                }
                .buttonStyle(LibraryButtonStyle(kind: .prominent))
                .keyboardShortcut(.defaultAction)
            case .details:
                Button("Back") { session.reviewStep = .check }
                    .buttonStyle(LibraryButtonStyle())
                Button { Task { await model.library.saveImport(session) } } label: {
                    Label("Add to Library", systemImage: "checkmark")
                }
                .buttonStyle(LibraryButtonStyle(kind: .prominent))
                .keyboardShortcut(.defaultAction)
                .disabled(!session.canSave)
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.m)
    }

    private var subtitle: String {
        var parts = [session.sourceName]
        if session.pages.count > 1 { parts.append("\(session.pages.count) pages") }
        if let t = session.recognitionSeconds {
            parts.append("recognized in \(t.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_GB")))) s")
        }
        if let draft = session.draft { parts.append("\(draft.notes.count) notes") }
        if session.measureCount > 0 { parts.append("\(session.measureCount) measures") }
        return parts.joined(separator: " · ")
    }

    // MARK: Step 1

    private var checkStep: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= Self.wideLayoutWidth
            let hasOriginal = !session.pages.isEmpty
            HStack(spacing: 0) {
                if hasOriginal && wide {
                    OriginalPane(pages: session.pages)
                        .frame(width: 290)
                    TwDivider(axis: .vertical)
                }
                RecognizedPane(session: session)
                    .frame(maxWidth: .infinity)
                TwDivider(axis: .vertical)
                Group {
                    if hasOriginal && !wide {
                        VStack(spacing: 0) {
                            TwSegmented([.init(SidePane.checks, "Comparison"), .init(SidePane.original, "Original")],
                                        selection: $sidePane, fillWidth: true, size: .small)
                                .padding([.horizontal, .top], Theme.Space.l)
                            switch sidePane {
                            case .checks: ChecksPane(session: session)
                            case .original: OriginalPane(pages: session.pages)
                            }
                        }
                    } else {
                        ChecksPane(session: session)
                    }
                }
                .frame(width: 280)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: - Step indicator

private struct StepIndicator: View {
    var step: LibraryImportSession.ReviewStep

    var body: some View {
        HStack(spacing: 6) {
            item(1, "Check", active: step == .check, done: step == .details)
            Image(systemName: "chevron.right").font(Theme.Typo.small.weight(.bold)).foregroundStyle(Theme.Palette.inkFaint)
            item(2, "Details", active: step == .details, done: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(step == .check ? "Step 1 of 2: Check" : "Step 2 of 2: Details")
    }

    private func item(_ n: Int, _ title: String, active: Bool, done: Bool) -> some View {
        HStack(spacing: 5) {
            ZStack {
                Circle().fill(active || done ? Theme.Palette.brand : Theme.Palette.fill)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(n)").font(.system(size: 10, weight: .bold)).foregroundStyle(active ? Color.white : Theme.Palette.inkSoft)
                }
            }
            .frame(width: 18, height: 18)
            Text(title).font(Theme.Typo.meta.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? Theme.Palette.ink : Theme.Palette.inkSoft)
        }
    }
}

// MARK: - Original

private struct OriginalPane: View {
    var pages: [OMRPageImage]
    @State private var page = 0
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                Text("Original").font(Theme.Typo.heading)
                InfoTip(text: "Compare measure by measure with the recognized notes. Listening makes it easiest.")
                Spacer()
                if pages.count > 1 {
                    Button { page = max(0, page - 1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(LibraryButtonStyle(kind: .quiet))
                        .disabled(page == 0)
                        .accessibilityLabel("Previous Page")
                    Text("Page \(page + 1) of \(pages.count)").font(Theme.Typo.meta.monospacedDigit())
                    Button { page = min(pages.count - 1, page + 1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(LibraryButtonStyle(kind: .quiet))
                        .disabled(page >= pages.count - 1)
                        .accessibilityLabel("Next Page")
                }
            }
            let image = pages[min(page, pages.count - 1)].image
            let paper = Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.Palette.line))
                .accessibilityLabel("Original page \(page + 1)")
            if isSnapshot {
                paper.frame(maxHeight: .infinity, alignment: .top).clipped()
            } else {
                ScrollView { paper }
            }
        }
        .padding(Theme.Space.l)
        .background(Theme.Palette.fill.opacity(0.6))
    }
}

// MARK: - Recognized notes + correction

private struct RecognizedPane: View {
    @Bindable var session: LibraryImportSession
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                Text(session.origin.isRecognized ? "Recognized" : "Sheet Music").font(Theme.Typo.heading)
                if let label = session.playback.label {
                    Label(label, systemImage: "speaker.wave.2.fill")
                        .font(Theme.Typo.small.weight(.medium))
                        .foregroundStyle(Theme.upcoming)
                }
                Spacer()
                playbackButtons
            }
            if let score = session.score {
                NotationView(score: score, options: Self.options, highlights: highlights, cursor: session.playback.position,
                             onTapEvent: session.draft == nil ? nil : { session.selectEvent($0) })
                    .padding(Theme.Space.s)
                    .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
            }
            if session.draft != nil {
                EditBar(session: session)
            } else {
                Text("Notation files are taken over unchanged. You can edit individual notes later in the Workshop.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Theme.Space.l)
    }

    static var options: LayoutOptions {
        var o = LayoutOptions.screen
        o.showTitle = false
        o.staffSpace = 8
        o.measureNumbers = .everyMeasure
        return o
    }

    private var highlights: [Int: HighlightRole] {
        var h: [Int: HighlightRole] = [:]
        for e in session.issueEventIDs { h[e] = .wrong }
        for e in session.selectedEventIDs { h[e] = .current }
        return h
    }

    private var playbackButtons: some View {
        HStack(spacing: 4) {
            if session.playback.isPlaying {
                Button { session.playback.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(LibraryButtonStyle())
                    .keyboardShortcut(.space, modifiers: [])
            } else {
                Button { play(.both, label: "Whole Piece") } label: { Label("Listen", systemImage: "play.fill") }
                    .buttonStyle(LibraryButtonStyle())
                    .keyboardShortcut(.space, modifiers: [])
                    .help("Listen to the whole piece (space bar)")
                if session.draft?.hasTwoHands ?? (session.score?.staves.count ?? 1 > 1) {
                    Button("Right") { play(.right, label: "Right Hand") }
                        .buttonStyle(LibraryButtonStyle(kind: .quiet))
                        .help("Listen to the right hand only")
                    Button("Left") { play(.left, label: "Left Hand") }
                        .buttonStyle(LibraryButtonStyle(kind: .quiet))
                        .help("Listen to the left hand only")
                }
            }
        }
    }

    private func play(_ hands: HandSelection, label: String) {
        guard let score = session.score else { return }
        session.playback.play(score, hands: hands, label: label, engine: model.audio.engine)
    }
}

/// Correction bar for the selected notes.
private struct EditBar: View {
    @Bindable var session: LibraryImportSession

    private static let durations: [Fraction] = [
        Fraction(1, 16), Fraction(1, 8), Fraction(3, 16), Fraction(1, 4), Fraction(3, 8), Fraction(1, 2), Fraction(3, 4), Fraction(1, 1),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: session.selection.isEmpty ? "hand.tap" : "music.note")
                    .foregroundStyle(session.selection.isEmpty ? Theme.Palette.inkSoft : Theme.upcoming)
                Text(session.selectionDescription ?? "Click a note to correct it.")
                    .font(Theme.Typo.meta.weight(session.selection.isEmpty ? .regular : .semibold))
                    .foregroundStyle(session.selection.isEmpty ? Theme.Palette.inkSoft : Theme.Palette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Space.s)
                if !session.selection.isEmpty {
                    Button { session.selection = [] } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(LibraryButtonStyle(kind: .quiet))
                        .help("Deselect")
                        .accessibilityLabel("Deselect")
                }
                Button { session.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(LibraryButtonStyle(kind: .quiet))
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!session.canUndo)
            }
            VStack(alignment: .leading, spacing: 6) {
                group("Note") {
                    Button { session.transposeSelection(-1) } label: { Label("Lower", systemImage: "arrow.down") }
                        .keyboardShortcut(.downArrow, modifiers: .command)
                        .help("A half step lower (⌘↓)")
                    Button { session.transposeSelection(1) } label: { Label("Higher", systemImage: "arrow.up") }
                        .keyboardShortcut(.upArrow, modifiers: .command)
                        .help("A half step higher (⌘↑)")
                    Button("Octave ↓") { session.transposeSelection(-12) }
                        .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                        .help("An octave lower (⇧⌘↓)")
                    Button("Octave ↑") { session.transposeSelection(12) }
                        .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                        .help("An octave higher (⇧⌘↑)")
                }
                group("Duration") {
                    LibraryMenu(title: session.selectedDuration.map { LibraryText.valueName($0) } ?? "choose", symbol: "timer") {
                        ForEach(Self.durations, id: \.self) { d in
                            Button(LibraryText.valueName(d)) { session.setDurationOfSelection(d) }
                        }
                        Divider()
                        Toggle("Move following notes too", isOn: $session.shiftFollowing)
                    }
                    .help(session.shiftFollowing ? "Later notes of the same hand move along" : "Later notes stay where they are")
                    Button { session.switchHandOfSelection() } label: { Label("Hand", systemImage: "arrow.left.arrow.right") }
                        .help("Assign the note to the other hand (the other staff)")
                    Button(role: .destructive) { session.deleteSelection() } label: { Label("Delete", systemImage: "trash") }
                        .keyboardShortcut(.delete, modifiers: [])
                        .help("Remove note (⌫)")
                }
            }
            .buttonStyle(LibraryButtonStyle())
            .disabled(session.selection.isEmpty)
        }
        .padding(Theme.Space.m)
        .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(Theme.Typo.small.weight(.medium))
                .foregroundStyle(Theme.Palette.inkSoft)
                .fixedSize()
                .frame(width: 40, alignment: .leading)
            content()
        }
    }
}

// MARK: - Measure by measure and Plausibility

private struct ChecksPane: View {
    @Bindable var session: LibraryImportSession
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        let content = VStack(alignment: .leading, spacing: Theme.Space.l) {
            measureFocus
            TwDivider()
            plausibility
            TwDivider()
            keyboardRange
        }
        .padding(Theme.Space.l)
        if isSnapshot { content.frame(maxHeight: .infinity, alignment: .top) } else { ScrollView { content } }
    }

    // Measure by measure

    private var measureFocus: some View {
        let m = session.currentMeasure
        let count = session.measureCount
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                Text("Measure \(m + 1) of \(count)").font(Theme.Typo.heading).monospacedDigit()
                Spacer()
                Button { session.selectMeasure(m - 1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(LibraryButtonStyle(kind: .quiet))
                    .disabled(m <= 0)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                    .accessibilityLabel("Previous Measure")
                Button { session.selectMeasure(m + 1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(LibraryButtonStyle(kind: .quiet))
                    .disabled(m >= count - 1)
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                    .accessibilityLabel("Next Measure")
            }
            if let snippet {
                NotationView(score: snippet, options: Self.snippetOptions, scrolls: false)
                    .frame(height: 150)
                    .padding(6)
                    .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.Palette.line))
            }
            // In the 280 pt narrow column, "Listen to Measure" does not fit next to Right/Left - then briefly
            // "Listen" (otherwise the entire column will become wider and protrude over the window frame).
            ViewThatFits(in: .horizontal) {
                measurePlayButtons(title: "Listen to Measure")
                measurePlayButtons(title: "Listen")
            }
            let here = session.checks.filter { $0.measure == m }
            if !here.isEmpty {
                ForEach(here) { item in
                    Label(item.message, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.Typo.small)
                        .foregroundStyle(Theme.Palette.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func measurePlayButtons(title: String) -> some View {
        HStack(spacing: 4) {
            Button { play(.both) } label: { Label(title, systemImage: "play.fill") }
                .buttonStyle(LibraryButtonStyle())
                .help("Listen to this measure")
            if session.score?.staves.count ?? 1 > 1 {
                Button("Right") { play(.right) }.buttonStyle(LibraryButtonStyle(kind: .quiet))
                Button("Left") { play(.left) }.buttonStyle(LibraryButtonStyle(kind: .quiet))
            }
        }
        .fixedSize()
    }

    private var snippet: Score? {
        guard let s = session.score, s.measures.indices.contains(session.currentMeasure) else { return nil }
        return try? ScoreTransform.extractedMeasures(s, range: session.currentMeasure...session.currentMeasure)
    }

    static var snippetOptions: LayoutOptions {
        var o = LayoutOptions.snippet
        o.staffSpace = 9
        o.measureNumbers = .none
        return o
    }

    private func play(_ hands: HandSelection) {
        guard let score = session.score else { return }
        let m = session.currentMeasure
        let label = "Measure \(m + 1)" + (hands == .both ? "" : (hands == .right ? ", right hand" : ", left hand"))
        session.playback.play(score, hands: hands, measures: m...m, label: label, engine: model.audio.engine)
    }

    // Plausibility

    private var plausibility: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Text("Plausibility").font(Theme.Typo.heading)
                InfoTip(text: "Recognition takes over pitches and rhythm – not dynamics, slurs, ornaments or fingering. How reliable it is with photos and scans has not been measured yet; listen carefully.")
            }
            if session.checks.isEmpty {
                Label("Nothing unusual found. Listen all the way through once anyway.", systemImage: "checkmark.circle.fill")
                    .font(Theme.Typo.meta)
                    .foregroundStyle(Theme.correct)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(session.checks.count) spot\(session.checks.count == 1 ? "" : "s") to check – click to jump there.")
                    .font(Theme.Typo.meta)
                    .foregroundStyle(Theme.Palette.inkSoft)
                ForEach(session.checks.prefix(7)) { item in
                    Button { session.focus(item) } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: item.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.severity == .error ? Theme.wrong : Theme.Palette.attention)
                            Text(item.message)
                                .font(Theme.Typo.small)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(6)
                        .background(item.measure == session.currentMeasure ? Theme.Palette.attentionSoft : .clear,
                                    in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if session.checks.count > 7 {
                    Text("… and \(session.checks.count - 7) more").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
        }
    }

    // Range

    private var keyboardRange: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Your 61 Keys").font(Theme.Typo.heading)
            if let report = session.report, let r = report.noteRange {
                let span = "\(LibraryText.pitchName(r.lowerBound)) to \(LibraryText.pitchName(r.upperBound))"
                Label(report.fitsKeyboard ? "Notes from \(span) – fits." : "Notes from \(span) – more than C2–C7.",
                      systemImage: report.fitsKeyboard ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(Theme.Typo.meta)
                    .foregroundStyle(report.fitsKeyboard ? Theme.correct : Theme.wrong)
                    .fixedSize(horizontal: false, vertical: true)
                if !report.fitsKeyboard {
                    Button { session.fitToKeyboard() } label: {
                        Label("Adapt to 61 Keys", systemImage: "arrow.up.and.down")
                    }
                    .buttonStyle(LibraryButtonStyle())
                }
            }
            ForEach(session.fitHints, id: \.self) { hint in
                Text("• " + hint).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Step 2: details

private struct ReviewDetailsStep: View {
    @Bindable var session: LibraryImportSession

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.xl) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                Text("Details for the Library").font(Theme.Typo.heading)
                field("Title", prompt: "Required", text: $session.title)
                field("Composer or Performer", prompt: "optional", text: $session.composer)
                field("Source", prompt: "e.g. music book, publisher or link", text: $session.sourceText)
                field("Rights / Note", prompt: "e.g. bought, public domain, written by me", text: $session.rightsNote)
                if session.origin.isRecognized {
                    VStack(alignment: .leading, spacing: 6) {
                        LibraryCheckbox(title: "I have compared the notes with the original (listened and corrected).",
                                        isOn: $session.userChecked)
                        Text("Status in the library: “\(session.userChecked ? "checked by me" : "recognized from image – unchecked")”")
                            .font(Theme.Typo.small)
                            .foregroundStyle(Theme.Palette.inkSoft)
                            .padding(.leading, 26)
                    }
                }
                if let dup = session.duplicateTitle {
                    InfoBanner(kind: .warning, text: "You have already imported this file (“\(dup)”). You can still add it again.")
                }
                Label(LibraryText.legalHint, systemImage: "checkmark.shield")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 470)
            SummaryCard(session: session)
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func field(_ title: String, prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.Typo.meta.weight(.medium))
            LibraryTextField(title: title, prompt: prompt, text: text)
        }
    }
}

private struct SummaryCard: View {
    var session: LibraryImportSession

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Summary").font(Theme.Typo.heading)
            if let score = session.score {
                let opening = (try? ScoreTransform.extractedMeasures(score, range: 0...min(1, max(0, score.measures.count - 1))))
                NotationView(score: opening ?? score, options: Self.options, scrolls: false)
                    .frame(height: 220)
                    .clipped()
                Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: 6) {
                    row("Measures", "\(score.measures.count)")
                    row("Key", LibraryText.keyName(score.initialKey))
                    row("Time Signature", "\(score.initialTime.beats)/\(score.initialTime.beatType)")
                    row("Tempo", "♩ = \(Int(score.initialTempo.bpm.rounded()))")
                    row("Hands", score.staves.count > 1 ? "both (grand staff)" : (score.staves.first?.hand == .left ? "left hand" : "right hand"))
                    if let r = session.report?.noteRange {
                        row("Range", LibraryText.span(r))
                    }
                    row("Difficulty", "about \(LibraryStorage.estimatedDifficulty(score))/10 (estimated)")
                    row("Check", session.checks.isEmpty ? "nothing unusual"
                        : (session.checks.count == 1 ? "1 note" : "\(session.checks.count) notes"))
                }
                .font(Theme.Typo.meta)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(Theme.Palette.inkSoft)
            Text(value)
        }
    }

    static var options: LayoutOptions {
        var o = LayoutOptions.screen
        o.staffSpace = 7
        o.showTitle = true
        return o
    }
}
