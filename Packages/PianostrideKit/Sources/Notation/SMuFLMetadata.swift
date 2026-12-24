import CoreGraphics
import Foundation

/// Stroke widths and spacing from the `engravingDefaults` of the SMuFL metadata, all in staff spaces (spacing
/// between two staves).
///
/// Why from the font instead of fixed values? The values match the stroke width of the glyphs (stem to
/// notehead, beam to flag). If a second SMuFL font (e.g. Leland) is added later, lines and glyphs fit
/// together automatically. The defaults are those of the SMuFL specification and only apply if a field is
/// missing.
public struct EngravingDefaults: Sendable, Equatable {
    public var staffLineThickness: CGFloat = 0.13
    public var stemThickness: CGFloat = 0.12
    public var beamThickness: CGFloat = 0.5
    public var beamSpacing: CGFloat = 0.25
    public var legerLineThickness: CGFloat = 0.16
    public var legerLineExtension: CGFloat = 0.4
    public var thinBarlineThickness: CGFloat = 0.16
    public var thickBarlineThickness: CGFloat = 0.5
    public var barlineSeparation: CGFloat = 0.4
    public var thinThickBarlineSeparation: CGFloat = 0.4
    public var repeatBarlineDotSeparation: CGFloat = 0.16
    public var tieEndpointThickness: CGFloat = 0.1
    public var tieMidpointThickness: CGFloat = 0.22
    public var tupletBracketThickness: CGFloat = 0.16
    public var bracketThickness: CGFloat = 0.5

    public init() {}

    init(json: [String: Any]) {
        func value(_ key: String, _ fallback: CGFloat) -> CGFloat {
            (json[key] as? NSNumber).map { CGFloat($0.doubleValue) } ?? fallback
        }
        let d = EngravingDefaults()
        staffLineThickness = value("staffLineThickness", d.staffLineThickness)
        stemThickness = value("stemThickness", d.stemThickness)
        beamThickness = value("beamThickness", d.beamThickness)
        beamSpacing = value("beamSpacing", d.beamSpacing)
        legerLineThickness = value("legerLineThickness", d.legerLineThickness)
        legerLineExtension = value("legerLineExtension", d.legerLineExtension)
        thinBarlineThickness = value("thinBarlineThickness", d.thinBarlineThickness)
        thickBarlineThickness = value("thickBarlineThickness", d.thickBarlineThickness)
        barlineSeparation = value("barlineSeparation", d.barlineSeparation)
        thinThickBarlineSeparation = value("thinThickBarlineSeparation", d.thinThickBarlineSeparation)
        repeatBarlineDotSeparation = value("repeatBarlineDotSeparation", d.repeatBarlineDotSeparation)
        tieEndpointThickness = value("tieEndpointThickness", d.tieEndpointThickness)
        tieMidpointThickness = value("tieMidpointThickness", d.tieMidpointThickness)
        tupletBracketThickness = value("tupletBracketThickness", d.tupletBracketThickness)
        bracketThickness = value("bracketThickness", d.bracketThickness)
    }
}

/// Dimensions of a glyph in staff spaces, SMuFL convention: Origin on the baseline to the left, y grows
/// upwards (as in the font). Only the layout rotates downwards along the y-axis.
public struct GlyphMetrics: Sendable, Equatable {
    /// Bottom left corner of the border frame.
    public var southWest: CGPoint
    /// Top right corner of the border frame.
    public var northEast: CGPoint
    public var advance: CGFloat
    /// Anchors such as `stemUpSE`, `stemDownNW`, `stemUpNW`, `stemDownSW`, `opticalCenter`.
    public var anchors: [String: CGPoint]

    public var width: CGFloat { northEast.x - southWest.x }
    public var height: CGFloat { northEast.y - southWest.y }

    public init(southWest: CGPoint, northEast: CGPoint, advance: CGFloat, anchors: [String: CGPoint] = [:]) {
        self.southWest = southWest
        self.northEast = northEast
        self.advance = advance
        self.anchors = anchors
    }
}

/// Font-specific SMuFL metadata (reduced to the glyphs in use).
public struct SMuFLMetadata: Sendable {
    public var fontName: String
    public var fontVersion: String
    public var engravingDefaults: EngravingDefaults
    public var glyphs: [SMuFLGlyph: GlyphMetrics]

    public init(fontName: String, fontVersion: String, engravingDefaults: EngravingDefaults,
                glyphs: [SMuFLGlyph: GlyphMetrics]) {
        self.fontName = fontName
        self.fontVersion = fontVersion
        self.engravingDefaults = engravingDefaults
        self.glyphs = glyphs
    }

    /// Reads the SMuFL metadata format (`fontName`, `engravingDefaults`, `glyphBBoxes`, `glyphsWithAnchors`,
    /// `glyphAdvanceWidths`).
    ///
    /// Explicitly use `JSONSerialization` instead of `Codable`: The file contains dictionaries with glyph
    /// names as keys and integer pairs as arrays — with `Codable` these would be many helper types with no
    /// added value, and unknown fields (e.g., `textFontFamily` as a string array) should simply be ignored.
    public init(data: Data) throws {
        let root: [String: Any]
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NotationError.metadataInvalid("Root is not a JSON object")
            }
            root = obj
        } catch let e as NotationError {
            throw e
        } catch {
            throw NotationError.metadataInvalid(error.localizedDescription)
        }
        guard let name = root["fontName"] as? String else {
            throw NotationError.metadataInvalid("Required field “fontName” is missing")
        }
        fontName = name
        if let v = root["fontVersion"] as? NSNumber {
            fontVersion = v.stringValue
        } else {
            fontVersion = root["fontVersion"] as? String ?? "?"
        }
        engravingDefaults = EngravingDefaults(json: root["engravingDefaults"] as? [String: Any] ?? [:])

        let boxes = root["glyphBBoxes"] as? [String: Any] ?? [:]
        let anchorsJSON = root["glyphsWithAnchors"] as? [String: Any] ?? [:]
        let advances = root["glyphAdvanceWidths"] as? [String: Any] ?? [:]

        func point(_ any: Any?) -> CGPoint? {
            guard let arr = any as? [NSNumber], arr.count == 2 else { return nil }
            return CGPoint(x: arr[0].doubleValue, y: arr[1].doubleValue)
        }

        var glyphs: [SMuFLGlyph: GlyphMetrics] = [:]
        for glyph in SMuFLGlyph.allCases {
            guard let box = boxes[glyph.rawValue] as? [String: Any],
                  let sw = point(box["bBoxSW"]), let ne = point(box["bBoxNE"]) else { continue }
            var anchors: [String: CGPoint] = [:]
            if let a = anchorsJSON[glyph.rawValue] as? [String: Any] {
                for (k, v) in a { if let p = point(v) { anchors[k] = p } }
            }
            let adv = (advances[glyph.rawValue] as? NSNumber).map { CGFloat($0.doubleValue) } ?? (ne.x - sw.x)
            glyphs[glyph] = GlyphMetrics(southWest: sw, northEast: ne, advance: adv, anchors: anchors)
        }
        self.glyphs = glyphs
    }

    /// Emergency metrics if the metadata file is missing: rough frames so the layout doesn't crash (the
    /// display will then be approximate).
    static let fallback: SMuFLMetadata = {
        var glyphs: [SMuFLGlyph: GlyphMetrics] = [:]
        for g in SMuFLGlyph.allCases {
            glyphs[g] = GlyphMetrics(southWest: CGPoint(x: 0, y: -0.5), northEast: CGPoint(x: 1.18, y: 0.5), advance: 1.18)
        }
        let stemAnchors = ["stemUpSE": CGPoint(x: 1.18, y: 0.168), "stemDownNW": CGPoint(x: 0, y: -0.168)]
        glyphs[.noteheadBlack]?.anchors = stemAnchors
        glyphs[.noteheadHalf]?.anchors = stemAnchors
        glyphs[.noteheadWhole] = GlyphMetrics(southWest: CGPoint(x: 0, y: -0.5), northEast: CGPoint(x: 1.688, y: 0.5), advance: 1.688)
        glyphs[.gClef] = GlyphMetrics(southWest: CGPoint(x: 0, y: -2.632), northEast: CGPoint(x: 2.684, y: 4.392), advance: 2.684)
        glyphs[.fClef] = GlyphMetrics(southWest: CGPoint(x: 0, y: -2.54), northEast: CGPoint(x: 2.736, y: 1.048), advance: 2.736)
        glyphs[.restQuarter] = GlyphMetrics(southWest: CGPoint(x: 0, y: -1.5), northEast: CGPoint(x: 1.08, y: 1.5), advance: 1.08)
        return SMuFLMetadata(fontName: "Fallback", fontVersion: "0", engravingDefaults: EngravingDefaults(), glyphs: glyphs)
    }()
}
