import SwiftUI
import UniformTypeIdentifiers

/// Import dialog: Select source → Quality check → Recognition → Verify & accept.
struct LibraryImportSheet: View {
    @Bindable var session: LibraryImportSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch session.phase {
            case .choose: ImportChooseView(session: session, close: close)
            case .loading(let text): ImportBusyView(title: text, detail: nil, cancel: { session.cancel() })
            case .quality: QualityCheckView(session: session, close: close)
            case .recognizing: RecognizingView(session: session)
            case .review: OMRReviewView(session: session, close: close)
            case .saving: ImportBusyView(title: "Adding to the library …", detail: nil, cancel: nil)
            case .failed(let message): ImportFailedView(message: message, retry: { session.restart() }, close: close)
            }
        }
        .twSheet()
        .onDisappear { session.cancel() }
    }

    private func close() {
        session.cancel()
        model.library.importSession = nil
    }
}

// MARK: - Choose source

private struct ImportChooseView: View {
    @Bindable var session: LibraryImportSession
    var close: () -> Void
    @State private var showPicker = false
    @State private var dropTargeted = false

    private static let types: [UTType] = {
        var t: [UTType] = [.pdf, .image, .png, .jpeg, .heic, .tiff, .midi, .xml]
        for ext in ["musicxml", "mxl", "tnt"] { if let u = UTType(filenameExtension: ext) { t.append(u) } }
        return t
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Import Sheet Music").font(Theme.Typo.title)
                Text(session.prefillTitle.map { "For “\($0)” – image, PDF or notation file" }
                     ?? "You check the notes before adding them.")
                    .foregroundStyle(Theme.Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }

            dropZone

            HStack(spacing: Theme.Space.m) {
                SourceTile(symbol: "photo.on.rectangle", title: "Image or PDF",
                           text: "Photo, screenshot, scan. Several images = pages of one piece.", badge: "Recognition in testing",
                           badgeSymbol: "flask")
                SourceTile(symbol: "doc.text", title: "MusicXML",
                           text: "The most reliable option – many sheet music sites offer it for download.", badge: "recommended",
                           badgeSymbol: "checkmark")
                SourceTile(symbol: "pianokeys", title: "MIDI · TNT",
                           text: "Converted into notation. Hands by track or pitch.", badge: nil, badgeSymbol: nil)
            }
            .fixedSize(horizontal: false, vertical: true)

            Label(LibraryText.legalHint, systemImage: "checkmark.shield")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel", action: close)
                    .buttonStyle(LibraryButtonStyle(kind: .quiet))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button { session.loadPasteboard() } label: {
                    Label("From Clipboard", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(LibraryButtonStyle())
                .keyboardShortcut("v", modifiers: .command)
                Button { showPicker = true } label: {
                    Label("Choose File …", systemImage: "folder")
                }
                .buttonStyle(LibraryButtonStyle(kind: .prominent))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 680)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: Self.types, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { session.load(urls: urls) }
        }
    }

    private var dropZone: some View {
        VStack(spacing: Theme.Space.s) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.Palette.brand)
            Text("Drag files here").font(Theme.Typo.heading)
            Text("PNG, JPEG, HEIC, TIFF, PDF, MusicXML, MXL, MIDI, TNT")
                .font(Theme.Typo.small)
                .foregroundStyle(Theme.Palette.inkSoft)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background(Theme.Palette.brand.opacity(dropTargeted ? 0.12 : 0.04),
                    in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(Theme.Palette.brand.opacity(dropTargeted ? 0.9 : 0.4),
                          style: StrokeStyle(lineWidth: dropTargeted ? 2.5 : 1.5, dash: [7, 5])))
        .contentShape(Rectangle())
        .onTapGesture { showPicker = true }
        .modifier(SheetDropTarget(session: session, isTargeted: $dropTargeted))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the file dialog")
    }
}

/// Drag & Drop in the import dialog (omitted in the snapshot, see `ImportDropTarget`).
private struct SheetDropTarget: ViewModifier {
    var session: LibraryImportSession
    @Binding var isTargeted: Bool
    @Environment(\.isSnapshot) private var isSnapshot

    func body(content: Content) -> some View {
        if isSnapshot {
            content
        } else {
            content.dropDestination(for: URL.self) { urls, _ in
                session.load(urls: urls)
                return true
            } isTargeted: { isTargeted = $0 }
        }
    }
}

private struct SourceTile: View {
    var symbol: String
    var title: String
    var text: String
    var badge: String?
    var badgeSymbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.Palette.brand)
                Spacer()
                if let badge { LibraryBadge(text: badge, symbol: badgeSymbol) }
            }
            .frame(height: 24)
            Text(title).font(Theme.Typo.heading)
            Text(text).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: Theme.Space.m)
    }
}

// MARK: - Quality check

private struct QualityCheckView: View {
    @Bindable var session: LibraryImportSession
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Check Image Quality").font(Theme.Typo.title)
                Text("Before recognition starts: this is how good the conditions are.").foregroundStyle(Theme.Palette.inkSoft)
            }
            VStack(spacing: Theme.Space.m) {
                ForEach(Array(zip(session.pages.prefix(4), session.qualities.prefix(4)).enumerated()), id: \.offset) { i, pair in
                    HStack(alignment: .top, spacing: Theme.Space.l) {
                        PageThumbnail(image: pair.0.image, height: 120)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: symbol(pair.1.level)).foregroundStyle(tint(pair.1.level))
                                Text(session.pages.count > 1 ? "Page \(i + 1): \(pair.1.title)" : pair.1.title).font(Theme.Typo.heading)
                            }
                            Text(pair.1.message).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .card(padding: Theme.Space.m)
                }
                if session.pages.count > 4 {
                    Text("… and \(session.pages.count - 4) more pages").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            Text("It works best with straight, sharp pictures in good light – or directly with a PDF.")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: close).buttonStyle(LibraryButtonStyle(kind: .quiet))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose Another File") { session.restart() }.buttonStyle(LibraryButtonStyle())
                Button { session.startRecognition() } label: {
                    Label(session.worstQuality == .good ? "Recognize" : "Recognize Anyway", systemImage: "text.viewfinder")
                }
                .buttonStyle(LibraryButtonStyle(kind: .prominent))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 680)
    }

    private func symbol(_ level: OMRPipeline.Quality.Level) -> String {
        level == .good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private func tint(_ level: OMRPipeline.Quality.Level) -> Color {
        switch level {
        case .good: return Theme.correct
        case .small, .noStaffFound: return Theme.warm
        case .tooSmall: return Theme.wrong
        }
    }
}

// MARK: - Recognition is running

private struct RecognizingView: View {
    @Bindable var session: LibraryImportSession

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.xl) {
            ZStack {
                if let first = session.pages.first {
                    PageThumbnail(image: first.image, height: 260)
                }
                if session.pages.count > 1 {
                    LibraryBadge(text: "\(session.pages.count) pages", symbol: "doc.on.doc", tint: Theme.Palette.brand)
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(width: 200)
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text("Recognizing Notes").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                    InfoTip(text: "Recognition runs locally on your Mac (Neural Engine), in the background and at low priority. Afterwards you check every spot – image recognition is still in testing.",
                            title: "Recognition")
                }
                Text(session.sourceName).foregroundStyle(Theme.Palette.inkSoft).lineLimit(1)
                LibraryProgressBar(value: session.progress, height: 8)
                    .animation(.easeOut(duration: 0.2), value: session.progress)
                Text(session.progressText).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Cancel") { session.cancel() }
                        .buttonStyle(LibraryButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(Theme.Space.xl)
        // As high as the preview (maximum 260 pt), not fixed at 330 pt – otherwise there will be a large
        // empty area below the progress.
        .frame(width: 680)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Other conditions

private struct ImportBusyView: View {
    var title: String
    var detail: String?
    var cancel: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            ProgressView().controlSize(.large)
            Text(title).font(Theme.Typo.heading)
            if let detail { Text(detail).foregroundStyle(Theme.Palette.inkSoft) }
            if let cancel {
                Button("Cancel", action: cancel).buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.Space.xxl)
        .frame(width: 420, height: 220)
    }
}

private struct ImportFailedView: View {
    var message: String
    var retry: () -> Void
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.Palette.wrongInk)
                VStack(alignment: .leading, spacing: 6) {
                    Text("That didn't work").font(Theme.Typo.heading)
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Close", action: close).buttonStyle(LibraryButtonStyle(kind: .quiet))
                    .keyboardShortcut(.cancelAction)
                Button("Choose Another File", action: retry).buttonStyle(LibraryButtonStyle(kind: .prominent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 520)
    }
}

/// Preview of a note page (paper remains bright even in dark mode).
struct PageThumbnail: View {
    var image: CGImage
    var height: CGFloat

    var body: some View {
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .aspectRatio(aspect, contentMode: .fit)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).strokeBorder(Theme.Palette.line))
            .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
            .frame(maxHeight: height)
            .accessibilityLabel("Preview of the sheet music page")
    }
}
