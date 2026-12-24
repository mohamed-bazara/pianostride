import Persistence
import SwiftUI
import UniformTypeIdentifiers

/// Library: included pieces, own imports, repertoire and popular songs.
///
/// Navigation: Grid → Piece Detail (NavigationStack, back via the toolbar). Import: Button (⌘I), Drag & Drop
/// onto the page, Paste (⌘V) – everything opens the same import dialog (`LibraryImportSheet`).
struct LibraryView: View {
    /// Only for snapshots: show a piece or a tab directly.
    var snapshotEntryID: String?
    var snapshotTab: LibraryCoordinator.Tab?

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        @Bindable var library = model.library
        Group {
            if isSnapshot {
                Group {
                    if let id = snapshotEntryID { PieceDetailView(entryID: id) } else { LibraryOverview(tabOverride: snapshotTab) }
                }
                .modifier(LibrarySnapshotTop())
            } else {
                NavigationStack(path: $library.path) {
                    LibraryOverview()
                        .navigationDestination(for: String.self) { id in PieceDetailView(entryID: id) }
                }
            }
        }
        .sheet(item: $library.importSession) { session in
            LibraryImportSheet(session: session).environment(model)
        }
        .task { if !library.isLoaded { await library.load() } }
        .onChange(of: model.data.database != nil) { _, open in
            if open { Task { await library.load() } }
        }
    }
}

/// Overview with filters, repertoire, grid and popular songs.
struct LibraryOverview: View {
    var tabOverride: LibraryCoordinator.Tab?
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var library = model.library
        let tab = tabOverride ?? library.tab
        Page(title: "Library", subtitle: "Practice pieces, import your own sheet music",
             info: tab == .popular ? Self.popularInfo : Self.importInfo) {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                actionBar(library)
                if let message = library.message {
                    MessageBanner(text: message) { library.message = nil }
                }
                if let error = library.loadError {
                    InfoBanner(kind: .warning, text: error)
                }
                switch tabOverride ?? library.tab {
                case .pieces: PiecesTab()
                case .popular: PopularSongsSection()
                }
            }
        }
        .overlay { if dropTargeted { dropOverlay } }
        .modifier(ImportDropTarget(isTargeted: $dropTargeted))
        .navigationTitle("Library")
    }

    private static let importInfo = "You can import photos, screenshots, PDFs, MusicXML and MIDI – via “Import Sheet Music …” (⌘I), by pasting (⌘V) or by dragging files onto the library. Everything stays on your Mac."
    private static let popularInfo = "For copyrighted songs there are fact sheets with key, tempo and chord progression – for accompanying the original recording. You practice the melody with sheet music you own legally: just import it, also as a photo or PDF."

    private func actionBar(_ library: LibraryCoordinator) -> some View {
        HStack(spacing: Theme.Space.s) {
            LibrarySegmented(options: LibraryCoordinator.Tab.allCases.map {
                ($0, $0.title, $0 == .pieces ? "music.note.list" : "heart")
            }, selection: Binding(get: { tabOverride ?? library.tab }, set: { library.tab = $0 }))
            Spacer(minLength: Theme.Space.m)
            Button { library.beginPasteImport() } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(LibraryButtonStyle())
            .help("Import sheet music from the clipboard (image, PDF or file) – ⌘V")
            Button { library.beginImport() } label: {
                Label("Import Sheet Music …", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(LibraryButtonStyle(kind: .prominent))
            .keyboardShortcut("i", modifiers: .command)
            .help("Import an image, PDF, MusicXML or MIDI (⌘I). You can also drag files onto the library.")
        }
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(Theme.Palette.brand, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(Theme.Palette.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay {
                Label("Release to import", systemImage: "square.and.arrow.down")
                    .font(Theme.Typo.title)
                    .foregroundStyle(Theme.Palette.brand)
                    .padding(Theme.Space.l)
                    .background(.regularMaterial, in: Capsule())
            }
            .padding(Theme.Space.m)
            .allowsHitTesting(false)
    }
}

/// Drag & Drop and paste (⌘V) on the Library. Excluded in Snapshot mode: ImageRenderer cannot draw the
/// necessary AppKit wrappers for this.
private struct ImportDropTarget: ViewModifier {
    @Binding var isTargeted: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot

    func body(content: Content) -> some View {
        if isSnapshot {
            content
        } else {
            content
                .dropDestination(for: URL.self) { urls, _ in
                    model.library.beginImport(urls: urls)
                    return true
                } isTargeted: { isTargeted = $0 }
                .focusable()
                .focusEffectDisabled()
                .onPasteCommand(of: [.fileURL, .pdf, .png, .tiff, .image]) { _ in
                    // Do not under a running exercise (the import sheet appears over the player).
                    if model.activity == nil { model.library.beginPasteImport() }
                }
        }
    }
}

/// In snapshot mode: Align content at the top and crop at the bottom (instead of running through the middle).
struct LibrarySnapshotTop: ViewModifier {
    @Environment(\.isSnapshot) private var isSnapshot

    func body(content: Content) -> some View {
        if isSnapshot {
            GeometryReader { geo in
                content.frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .clipped()
        } else {
            content
        }
    }
}

/// Feedback with close button.
struct MessageBanner: View {
    var text: String
    var onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            InfoBanner(kind: .info, text: text)
            Button(action: onClose) { Image(systemName: "xmark") }
                .buttonStyle(LibraryButtonStyle(kind: .quiet))
                .accessibilityLabel("Dismiss message")
        }
    }
}

// MARK: - Pieces

private struct PiecesTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.library
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            FilterBar()
            if !library.filter.isActive, !library.repertoire.isEmpty {
                RepertoireSection(entries: library.repertoire)
            }
            if library.filter.kind != .imported, !library.pieces.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    SectionTitle(title: "Included Pieces",
                                 info: "Public-domain songs in our own arrangements, with versions for each stage.")
                    LibraryGrid(items: library.pieces) { entry in
                        PieceCard(entry: entry, progress: library.progress(for: entry)) { library.open(entry) }
                    }
                }
            }
            if library.filter.kind != .piece {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    SectionTitle(title: "Own Imports",
                                 info: "Sheet music from images, PDFs or files – everything stays on your Mac.") {
                        if !library.imports.isEmpty {
                            TwBadge(text: "\(library.imports.count) piece\(library.imports.count == 1 ? "" : "s")")
                        }
                    }
                    LibraryGrid(items: library.imports.map(ImportCell.entry) + (library.filter.isActive ? [] : [ImportCell.add])) { cell in
                        switch cell {
                        case .entry(let entry):
                            PieceCard(entry: entry, progress: library.progress(for: entry)) { library.open(entry) }
                        case .add:
                            ImportPlaceholderCard { library.beginImport() }
                        }
                    }
                }
            }
            if library.filter.isActive, library.filteredEntries.isEmpty {
                EmptyFilterCard { library.filter = LibraryFilter() }
            }
        }
    }
}

private enum ImportCell: Identifiable {
    case entry(LibraryEntry)
    case add
    var id: String {
        switch self {
        case .entry(let e): return e.id
        case .add: return "__add"
        }
    }
}

/// Search and filter (stage, status, type).
private struct FilterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var library = model.library
        HStack(spacing: Theme.Space.s) {
            LibraryTextField(title: "Search", prompt: "Title, composer, version …", text: $library.filter.search,
                             symbol: "magnifyingglass")
                .frame(maxWidth: 300)
            LibraryMenu(title: library.filter.stage.map { "Stage \($0)" } ?? "All Stages", symbol: "stairs",
                        active: library.filter.stage != nil) {
                Button("All Stages") { library.filter.stage = nil }
                Divider()
                ForEach(library.availableStages, id: \.self) { s in
                    Button("Stage \(s)") { library.filter.stage = s }
                }
            }
            LibraryMenu(title: library.filter.status?.displayName ?? "Any Status", symbol: "chart.bar",
                        active: library.filter.status != nil) {
                Button("Any Status") { library.filter.status = nil }
                Divider()
                ForEach(LibraryStatus.allCases) { s in Button(s.displayName) { library.filter.status = s } }
            }
            LibraryMenu(title: library.filter.kind?.displayName ?? "All Types", symbol: "square.stack",
                        active: library.filter.kind != nil) {
                Button("All Types") { library.filter.kind = nil }
                Divider()
                ForEach(LibraryEntry.Kind.allCases) { k in Button(k.displayName) { library.filter.kind = k } }
            }
            Spacer(minLength: 0)
            if library.filter.isActive {
                Button("Reset") { library.filter = LibraryFilter() }
                    .buttonStyle(LibraryButtonStyle(kind: .quiet))
            }
        }
    }
}

// MARK: - Cards

/// Card of a piece in the grid.
struct PieceCard: View {
    var entry: LibraryEntry
    var progress: LibraryProgress
    var onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(alignment: .top, spacing: Theme.Space.m) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 36, height: 36)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(Theme.Typo.heading)
                            .foregroundStyle(Theme.Palette.ink)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(entry.composer ?? "Unknown composer")
                            .font(Theme.Typo.meta)
                            .foregroundStyle(Theme.Palette.inkSoft)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    MedalBadge(medal: progress.bestMedal, size: 28)
                }
                // If the line does not fit into the (equally wide) column, the number of versions is dropped.
                ViewThatFits(in: .horizontal) {
                    chips(withVariants: true)
                    chips(withVariants: false)
                }
                Spacer(minLength: 0)
                TwDivider()
                // Displayed in text color; the test status is shown only as a symbol (exact wording in the
                // tooltip and for VoiceOver).
                HStack(spacing: 6) {
                    if progress.isDue(at: Date()) {
                        // Due: Ocher sticker with symbols (not just color).
                        TwBadge(text: statusText, symbol: "exclamationmark.circle", tone: .attention)
                    } else {
                        Image(systemName: statusSymbol).foregroundStyle(statusTint)
                        Text(statusText).lineLimit(1).foregroundStyle(Theme.Palette.ink)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: entry.verification.symbol)
                        .foregroundStyle(entry.verification == .unverified ? Theme.Palette.inkFaint : entry.verification.tint)
                        .help("Check status: \(entry.verification.label)")
                }
                .font(Theme.Typo.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .card()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title), \(entry.composer ?? ""), \(statusText), \(entry.verification.label)")
        .accessibilityHint("Opens the piece")
    }

    private func chips(withVariants: Bool) -> some View {
        HStack(spacing: 6) {
            if let stage = entry.stageText { LibraryBadge(text: stage, symbol: "stairs") }
            if let d = entry.difficultyRange {
                LibraryBadge(text: d.count > 1 ? "\(d.lowerBound)–\(d.upperBound)/10" : "\(d.lowerBound)/10",
                             symbol: "dial.medium")
            }
            if withVariants, entry.variants.count > 1 { LibraryBadge(text: "\(entry.variants.count) versions") }
        }
    }

    private var icon: String {
        if entry.kind == .piece { return "music.note" }
        return entry.verification == .recognized || entry.verification == .userChecked ? "doc.viewfinder" : "doc.text"
    }

    private var tint: Color { Theme.Palette.brand }

    private var statusText: String {
        let now = Date()
        if progress.isDue(at: now) { return "Due for review" }
        switch progress.status {
        case .new: return "Not practiced yet"
        case .repertoire:
            if let next = progress.nextReview { return "Repertoire · from \(LibraryText.shortDate(next))" }
            return "Repertoire"
        case .practicing:
            let best = progress.records.map(\.bestAccuracy).max() ?? 0
            return best > 0 ? "Best \(LibraryText.percent(best))" : "Started"
        }
    }

    private var statusSymbol: String {
        if progress.isDue(at: Date()) { return "arrow.clockwise.circle.fill" }
        switch progress.status {
        case .new: return "circle"
        case .practicing: return "circle.lefthalf.filled"
        case .repertoire: return "checkmark.circle.fill"
        }
    }

    private var statusTint: Color {
        if progress.isDue(at: Date()) { return Theme.Palette.attention }
        switch progress.status {
        case .new: return Theme.Palette.inkSoft
        case .practicing: return Theme.upcoming
        case .repertoire: return Theme.correct
        }
    }
}

/// Invitation to import within the grid of one's own notes.
private struct ImportPlaceholderCard: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: Theme.Space.s) {
                Image(systemName: "plus.viewfinder")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Theme.Palette.brand)
                Text("Import Sheet Music").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Text("Photo, PDF, MusicXML or MIDI")
                    .font(Theme.Typo.meta)
                    .foregroundStyle(Theme.Palette.inkSoft)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .frame(minHeight: 170)
            .background(Theme.Palette.brandSoft.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .strokeBorder(Theme.Palette.brand.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct EmptyFilterCard: View {
    var reset: () -> Void

    var body: some View {
        EmptyState(symbol: "magnifyingglass", text: "No piece matches the search and filters.",
                   actionTitle: "Reset Filters", action: reset)
            .card()
    }
}

// MARK: - Repertoire

/// Gold pieces and due refreshes.
private struct RepertoireSection: View {
    var entries: [LibraryEntry]
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.library
        let now = Date()
        let due = entries.filter { library.progress(for: $0).isDue(at: now) }
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionTitle(title: "Repertoire",
                         subtitle: due.isEmpty ? nil : "\(due.count) piece\(due.count == 1 ? "" : "s") due for review",
                         info: "Gold pieces join your repertoire and come back for a refresher from time to time.")
            LibraryGrid(items: Array(entries.prefix(3))) { entry in
                RepertoireCard(entry: entry, progress: library.progress(for: entry))
            }
        }
    }
}

private struct RepertoireCard: View {
    var entry: LibraryEntry
    var progress: LibraryProgress
    @Environment(AppModel.self) private var model

    var body: some View {
        let due = progress.isDue(at: Date())
        let record = progress.records.first(where: \.inRepertoire) ?? progress.records.max { $0.medal < $1.medal }
        let variant = entry.variants.first { $0.id == record?.variant } ?? entry.defaultVariant
        HStack(spacing: Theme.Space.m) {
            MedalBadge(medal: progress.bestMedal, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                if due {
                    TwBadge(text: "Due for review", symbol: "exclamationmark.circle", tone: .attention)
                } else {
                    Text(progress.nextReview.map { "Again on \(LibraryText.date($0))" } ?? "In Repertoire")
                        .font(Theme.Typo.small)
                        .foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            Spacer(minLength: 0)
            if let variant {
                Button {
                    model.library.practice(entry, variant: variant, mode: .runThrough, note: "Refresh")
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(LibraryButtonStyle(kind: .normal))
                .help("Play through once (run-through)")
                .accessibilityLabel("Refresh \(entry.title)")
            }
        }
        .card(padding: Theme.Space.m)
        .contentShape(Rectangle())
        .onTapGesture { model.library.open(entry, variant: variant?.id) }
    }
}
