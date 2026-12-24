import CoreGraphics
import CoreText
import Foundation

/// Text fonts for titles, chord symbols, note names, and so on (macOS system fonts).
public enum TextFont: String, Sendable, Hashable, CaseIterable, Codable {
    case title, subtitle, chordSymbol, noteName, noteNameInHead, measureNumber, label

    /// PostScript name. Georgia/Helvetica Neue are available on every Mac; if a font is missing, Core Text
    /// silently replaces it with a system font.
    var postScriptName: String {
        switch self {
        case .title: return "Georgia-Bold"
        case .subtitle: return "Georgia"
        case .measureNumber: return "Georgia-Italic"
        case .chordSymbol: return "HelveticaNeue-Bold"
        case .noteName: return "HelveticaNeue-Medium"
        case .noteNameInHead: return "HelveticaNeue-Bold"
        case .label: return "HelveticaNeue"
        }
    }
}

/// A text transformed into outlines (y upwards, baseline at y = 0, unit point).
struct ShapedText: @unchecked Sendable {
    let path: CGPath
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let capHeight: CGFloat
}

/// The loaded SMuFL musical notation with metadata and outline cache.
///
/// Decisions:
/// - The font is read directly from the bundle using `CTFontManagerCreateFontDescriptorsFromURL` and is NOT
///   registered system-wide (nor process-wide): no collision with a Bravura version installed by the user, no
///   global state in tests.
/// - Drawing is done using glyph outlines (`CTFontCreatePathForGlyph`) instead of `CTFontDrawGlyphs`. This
///   ensures there is only one drawing path for mirrored (SwiftUI/NSView) and non-mirrored (PDF/Bitmap)
///   contexts, avoiding text matrix pitfalls, and highlighting colors appear the same everywhere. The
///   trade-off—that text cannot be marked in PDF—is negligible for sheet music.
/// - Outlines are stored in Staff-Space units in the cache; the renderer only scales them now.
///
/// `@unchecked Sendable`: The mutable caches are protected by `NSLock`, `CTFont` and `CGPath` are immutable
/// and, according to Apple, thread-safe to read.
public final class MusicFont: @unchecked Sendable {
    public let metadata: SMuFLMetadata
    /// Set to the approximate dimensions if the font could not be loaded (then approximate dimensions will be
    /// set and no glyphs will be drawn). The app should display this.
    public let loadError: NotationError?

    private let ctFont: CTFont?
    private let lock = NSLock()
    private var glyphPaths: [SMuFLGlyph: CGPath] = [:]
    private var textCache: [TextKey: ShapedText] = [:]

    /// Reference size in which outlines are generated (a quarter = 4 staff spaces).
    static let referenceSize: CGFloat = 100
    static var unitsPerSpace: CGFloat { referenceSize / 4 }

    private struct TextKey: Hashable {
        let text: String
        let font: TextFont
        let size: CGFloat
    }

    /// Brilliance from the package bundle. If loading fails, the feature provides a fallback message with
    /// `loadError` instead of crashing.
    public static let bravura: MusicFont = {
        do { return try MusicFont.loadBravura() } catch {
            let e = (error as? NotationError) ?? .fontLoadFailed(error.localizedDescription)
            return MusicFont(failed: e)
        }
    }()

    /// Loads Bravura explicitly and reports errors (e.g., for a diagnostic view).
    public static func loadBravura() throws -> MusicFont {
        guard let fontURL = Bundle.module.url(forResource: "Bravura", withExtension: "otf") else {
            throw NotationError.resourceMissing("Bravura.otf")
        }
        guard let metaURL = Bundle.module.url(forResource: "bravura_metadata", withExtension: "json") else {
            throw NotationError.resourceMissing("bravura_metadata.json")
        }
        return try MusicFont(fontURL: fontURL, metadataURL: metaURL)
    }

    /// Loads any SMuFL font with its metadata.
    public init(fontURL: URL, metadataURL: URL) throws {
        let data: Data
        do { data = try Data(contentsOf: metadataURL) } catch {
            throw NotationError.resourceMissing(metadataURL.lastPathComponent)
        }
        metadata = try SMuFLMetadata(data: data)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first else {
            throw NotationError.fontLoadFailed("no font found in \(fontURL.lastPathComponent)")
        }
        ctFont = CTFontCreateWithFontDescriptor(descriptor, MusicFont.referenceSize, nil)
        loadError = nil
    }

    private init(failed error: NotationError) {
        metadata = .fallback
        ctFont = nil
        loadError = error
    }

    public var isAvailable: Bool { ctFont != nil }

    /// Metrics of a glyph (staff spaces, y upward). If it is missing in the metadata, there is a
    /// notehead-sized replacement frame.
    public func metrics(_ glyph: SMuFLGlyph) -> GlyphMetrics {
        metadata.glyphs[glyph] ?? SMuFLMetadata.fallback.glyphs[glyph]
            ?? GlyphMetrics(southWest: CGPoint(x: 0, y: -0.5), northEast: CGPoint(x: 1, y: 0.5), advance: 1)
    }

    public func anchor(_ name: String, of glyph: SMuFLGlyph) -> CGPoint? {
        metrics(glyph).anchors[name]
    }

    public var engraving: EngravingDefaults { metadata.engravingDefaults }

    private func cgGlyph(_ glyph: SMuFLGlyph) -> CGGlyph? {
        guard let font = ctFont, let scalar = Unicode.Scalar(glyph.codepoint) else { return nil }
        var units = Array(String(Character(scalar)).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count), let g = glyphs.first, g != 0 else {
            return nil
        }
        return g
    }

    /// Outline of a glyph in staff spaces (y upwards, origin = SMuFL origin).
    func path(for glyph: SMuFLGlyph) -> CGPath? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = glyphPaths[glyph] { return cached }
        guard let font = ctFont, let g = cgGlyph(glyph) else { return nil }
        var t = CGAffineTransform(scaleX: 1 / MusicFont.unitsPerSpace, y: 1 / MusicFont.unitsPerSpace)
        guard let path = CTFontCreatePathForGlyph(font, g, &t) else { return nil }
        glyphPaths[glyph] = path
        return path
    }

    /// Actual glyph frame according to the font (Staff-Spaces, y upwards) — for comparing the code point
    /// table with the metadata.
    public func fontBoundingBox(_ glyph: SMuFLGlyph) -> CGRect? {
        guard let font = ctFont, var g = cgGlyph(glyph) else { return nil }
        var rect = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &g, &rect, 1)
        let s = 1 / MusicFont.unitsPerSpace
        return CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s)
    }

    /// Sets text with Core Text and converts it into outlines (cached).
    func shape(_ text: String, font: TextFont, size: CGFloat) -> ShapedText {
        let key = TextKey(text: text, font: font, size: size)
        lock.lock()
        if let cached = textCache[key] { lock.unlock(); return cached }
        lock.unlock()
        let shaped = TextShaper.shared.shape(text, font: font, size: size)
        lock.lock()
        textCache[key] = shaped
        lock.unlock()
        return shaped
    }
}

/// Text block with Core Text, serialized across the process.
///
/// Why serialized? `CTFontCreateWithName` (and the replacement font search when setting a line) ask the
/// system's font service via synchronous XPC. In many cases, with simultaneous requests from parallel
/// threads, this service hung in tests (all threads in `XTCopyFontWithName`). Therefore, each text font is
/// resolved ONLY ONCE by name; additional sizes are created locally via `CTFontCreateCopyWithAttributes`. The
/// text set itself is rarely accessed through the cache in `MusicFont` (few different texts per score), so
/// the lock practically costs nothing. Note glyphs (bravo from file) are not affected by this.
final class TextShaper: @unchecked Sendable {
    static let shared = TextShaper()

    private let lock = NSLock()
    /// Resolve the text font once (reference size 12 pt); use only under `lock`.
    private var baseFonts: [TextFont: CTFont] = [:]

    private func ctFont(_ font: TextFont, size: CGFloat) -> CTFont {
        let base: CTFont
        if let cached = baseFonts[font] {
            base = cached
        } else {
            base = CTFontCreateWithName(font.postScriptName as CFString, 12, nil)
            baseFonts[font] = base
        }
        return CTFontCreateCopyWithAttributes(base, max(0.1, size), nil, nil)
    }

    func shape(_ text: String, font: TextFont, size: CGFloat) -> ShapedText {
        lock.lock()
        defer { lock.unlock() }
        let ctf = ctFont(font, size: size)
        let attributed = NSAttributedString(
            string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): ctf])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let path = CGMutablePath()
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var runFont = ctf
            let attrs = CTRunGetAttributes(run) as NSDictionary
            if let value = attrs[kCTFontAttributeName as String],
               CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() {
                // The type is tested; the Core Text replaces missing characters with another font if
                // necessary.
                runFont = value as! CTFont
            }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for i in 0..<count {
                var t = CGAffineTransform(translationX: positions[i].x, y: positions[i].y)
                if let gp = CTFontCreatePathForGlyph(runFont, glyphs[i], &t) { path.addPath(gp) }
            }
        }
        return ShapedText(path: path.copy() ?? path, width: width, ascent: ascent, descent: descent,
                          capHeight: CTFontGetCapHeight(ctf))
    }
}
