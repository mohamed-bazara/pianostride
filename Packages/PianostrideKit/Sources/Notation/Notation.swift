import Foundation

// Notation - own note for Pianostride.
//
// Structure (one direction, no feedback):
//
//   Score ──► NotationLayout ──► LayoutResult ──► NotationRenderer ──► CGContext (screen, PNG, PDF) (SMuFL
//   metrics)    │  Pages → Systems → Note elements └─ Hit boxes, x-positions, time ↔ x, y ↔ pitch
//
//   Timeline ──► FallingNotesGeometry ──► Bar right corner ┐ ▲                               ├─► Drawing in
//   the app target (SwiftUI Canvas) KeyboardGeometry ──► Key right corner ───┘
//
// The two geometry types only provide rectangles (no drawing): colors, animation and “heard” marks belong to
// the view, but the position of the keys must be identical everywhere (on-screen keyboard, falling notes,
// click → pitch), so it lives here and is tested.
//
// Why custom engraving instead of Verovio/OSMD in a web view? (see docs/DECISIONS.md, E18)
// - Live highlighting at 120 Hz is just a color change in a pre-defined color list; nothing is set anew and
//   no DOM is built.
// - Hit-testing for editor and note Flash works on our own model (`VoiceEvent.id`, note head), not on SVG
//   coordinates.
// - Screenshots, PNG snapshots, and PDFs run through the same character code.
// - No network entitlements, no external library; Bravura is under SIL OFL 1.1 (license text is in
//   Resources/Bravura-LICENSE.txt and must be mentioned in the app).
//
// Deliberately NOT included in the package: SwiftUI. The Views (Canvas + `withCGContext`) build the app
// target; here there is only Core Graphics, Core Text, and Foundation, so that everything remains testable
// with `swift test` without UI.

/// Notation module error.
public enum NotationError: LocalizedError, Equatable, Sendable {
    case resourceMissing(String)
    case fontLoadFailed(String)
    case metadataInvalid(String)
    case pdfContextFailed
    case pdfWriteFailed(path: String, reason: String)
    case emptyLayout

    public var errorDescription: String? {
        switch self {
        case .resourceMissing(let name):
            return "The engraving resource “\(name)” is missing from the app bundle."
        case .fontLoadFailed(let reason):
            return "The music font Bravura could not be loaded: \(reason)"
        case .metadataInvalid(let reason):
            return "The SMuFL metadata of the music font is invalid: \(reason)"
        case .pdfContextFailed:
            return "The PDF could not be created."
        case .pdfWriteFailed(let path, let reason):
            return "The PDF could not be written to “\(path)”: \(reason)"
        case .emptyLayout:
            return "There is nothing to draw: the notation has no pages."
        }
    }
}
