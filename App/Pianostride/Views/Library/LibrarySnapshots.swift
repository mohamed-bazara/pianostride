import Content
import CoreGraphics
import MusicCore
import Notation
import SwiftUI

/// Snapshot scenes of this section for tools/snapshot-ui.sh (light/dark mode visibility check). Note:
/// ImageRenderer does not render ScrollView/NSView content – in snapshot mode (`@Environment(\.isSnapshot)`)
/// static variants are shown. The example file (medals, repertoire, three custom imports) comes from
/// `LibraryCoordinator` in snapshot mode.
extension SnapshotRunner {
    static var libraryScenes: [Scene] {
        var scenes: [Scene] = [
            Scene(name: "library-grid", section: .library, view: AnyView(LibraryView())),
            Scene(name: "library-detail", section: .library, view: AnyView(LibraryView(snapshotEntryID: "ode-an-die-freude"))),
            Scene(name: "library-detail-import", section: .library,
                  view: AnyView(LibraryView(snapshotEntryID: "sample-comptine"))),
            Scene(name: "library-popular", section: .library, view: AnyView(LibraryView(snapshotTab: .popular))),
            Scene(name: "library-import", section: .library,
                  view: AnyView(SheetMock { LibraryImportSheet(session: LibraryImportSession()) })),
        ]
        if let s = LibrarySamples.qualitySession() {
            scenes.append(Scene(name: "library-quality", section: .library, view: AnyView(SheetMock { LibraryImportSheet(session: s) })))
        }
        if let s = LibrarySamples.reviewSession(phase: .recognizing) {
            scenes.append(Scene(name: "library-recognition", section: .library, view: AnyView(SheetMock { LibraryImportSheet(session: s) })))
        }
        if let s = LibrarySamples.reviewSession(phase: .review) {
            scenes.append(Scene(name: "library-omr-review", section: .library, view: AnyView(LibraryImportSheet(session: s))))
        }
        // Window minimum size with side trim: The original and comparison share the right column.
        if let s = LibrarySamples.reviewSession(phase: .review) {
            scenes.append(Scene(name: "library-omr-review-small", section: .library, view: AnyView(LibraryImportSheet(session: s)),
                                size: CGSize(width: 1100, height: 760)))
        }
        if let s = LibrarySamples.reviewSession(phase: .review) {
            s.reviewStep = .details
            s.composer = "Ludwig van Beethoven"
            s.sourceText = "Photo from “Piano Method, Volume 1”"
            s.rightsNote = "own music book (bought)"
            scenes.append(Scene(name: "library-omr-details", section: .library, view: AnyView(LibraryImportSheet(session: s))))
        }
        return scenes
    }
}

/// Static example data for the visual inspection of imports (without recognition, without engine).
@MainActor
enum LibrarySamples {
    static var ode: Score? { try? ContentLibrary.bundled.score(pieceID: "ode-an-die-freude", variantID: "beidhaendig") }

    /// "Photo" of a sheet of music: our own musical note on white paper.
    static func paper(_ score: Score, width: CGFloat = 760, staffSpace: CGFloat = 7, scale: CGFloat = 1.6) -> CGImage? {
        var o = LayoutOptions.screen
        o.width = width
        o.staffSpace = staffSpace
        o.margins = LayoutInsets(all: 36)
        o.showTitle = true
        let layout = NotationLayout.layout(score: score, options: o)
        guard let ink = NotationRenderer.image(layout, scale: scale, style: .print) else { return nil }
        let w = ink.width, h = Int(CGFloat(ink.height) * 1.25)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(red: 0.985, green: 0.98, blue: 0.965, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(ink, in: CGRect(x: 0, y: h - ink.height, width: w, height: ink.height))
        return ctx.makeImage()
    }

    /// Draft with two typical recognition errors: a tone, a half note “wrong”, and a note value that is read
    /// too long, after which the entries slide off.
    static func flawedDraft(_ score: Score) -> (OMRDraft, Set<Int>) {
        var d = OMRDraft(score: score)
        let rh = d.notes.filter { $0.staff == 0 }.sorted { $0.onset < $1.onset }
        var selected: Set<Int> = []
        if rh.count > 6 {
            d.transpose([rh[6].id], by: 1)
            selected = [rh[6].id]
        }
        if rh.count > 13 {
            d.setDuration([rh[13].id], to: rh[13].duration + Fraction(1, 8), shiftFollowing: true)
        }
        return (d, selected)
    }

    static func reviewSession(phase: LibraryImportSession.Phase) -> LibraryImportSession? {
        guard let score = ode, let image = paper(score) else { return nil }
        let (draft, selection) = flawedDraft(score)
        let s = LibraryImportSession()
        s.loadSample(origin: .images, name: "IMG_2041.heic", pages: [image], qualities: [OMRPipeline.assess(image)],
                     draft: draft, fileScore: nil, phase: phase)
        s.selection = selection
        if let first = draft.note(selection.first ?? -1), let m = s.score?.measureIndex(at: first.onset) {
            s.currentMeasure = m
        }
        return s
    }

    static func qualitySession() -> LibraryImportSession? {
        guard let score = ode, let small = paper(score, scale: 0.42) else { return nil }
        let s = LibraryImportSession()
        s.loadSample(origin: .images, name: "Screenshot 2026-10-24.png", pages: [small],
                     qualities: [OMRPipeline.assess(small)], draft: nil, fileScore: nil, phase: .quality)
        return s
    }
}

/// Displays a sheet over the dimmed library (as in the app).
private struct SheetMock<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack(alignment: .top) {
            LibraryView().opacity(0.35)
            Color.black.opacity(0.12)
            content
                .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
                .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
                .padding(.top, 24)
        }
    }
}
