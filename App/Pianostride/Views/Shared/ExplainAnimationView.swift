import SwiftUI

/// Explanation animation for an ID from `Content.ContentCatalog.animations` (e.g., "hand-shape"). The vector
/// animations follow in a separate step. Until then, callers do not display an empty placeholder frame: they
/// call `isAvailable(_:)` and otherwise omit the area entirely. Contract: fills the available space, respects
/// "reduce movement".
struct ExplainAnimationView: View {
    let id: String

    /// Is there already a drawn animation for this ID? Not yet – that's why it's `false` everywhere.
    static func isAvailable(_ id: String) -> Bool { false }

    var body: some View {
        // No animation yet: don't draw anything instead of a gray box.
        EmptyView()
    }
}
