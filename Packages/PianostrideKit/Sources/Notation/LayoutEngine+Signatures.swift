import CoreGraphics
import Foundation
import MusicCore

/// System head (key, key signature, time signature) in sp relative to the system start.
struct HeaderPlan {
    var clefX: CGFloat
    var key: KeySignature
    var keyX: CGFloat?
    /// Dissolving sign of the previous key (only when changing to C major/a minor at the beginning of the
    /// system).
    var cancelFrom: KeySignature?
    var time: TimeSignature
    var timeX: CGFloat?
    var end: CGFloat
}

/// Key and time signatures: Width, positions, symbol elements.
extension LayoutEngine {
    /// Distance between the accidentals of a key signature (sp).
    static let keyAccidentalGap: CGFloat = 0.1

    /// Signatures of the key with staff position in the key.
    ///
    /// Fixed tables instead of computing from letter name and octave: the position follows an engraving
    /// convention (sharps never below A4 or A2, flats never above E5 or E3) that does not follow from a
    /// simple octave rule. Bass clef = treble clef two steps lower.
    static func keyAccidentals(_ key: KeySignature, clef: Clef) -> [(glyph: SMuFLGlyph, position: Int)] {
        let sharps = [8, 5, 9, 6, 3, 7, 4]
        let flats = [4, 7, 3, 6, 2, 5, 1]
        let shift = clef == .bass ? -2 : 0
        if key.fifths > 0 { return sharps.prefix(key.fifths).map { (.accidentalSharp, $0 + shift) } }
        if key.fifths < 0 { return flats.prefix(-key.fifths).map { (.accidentalFlat, $0 + shift) } }
        return []
    }

    /// Positions of the resolution signs when changing key from `old` → `new`. Same sign type with fewer
    /// signs: only the ones that are omitted; change of type or to C major: all old ones (modern practice, no
    /// resolution when adding).
    static func keyCancellation(from old: KeySignature, to new: KeySignature, clef: Clef) -> [Int] {
        let oldPositions = keyAccidentals(old, clef: clef).map(\.position)
        guard old.fifths != 0 else { return [] }
        if new.fifths != 0 && (old.fifths > 0) == (new.fifths > 0) {
            let keep = abs(new.fifths)
            return abs(old.fifths) > keep ? Array(oldPositions.dropFirst(keep)) : []
        }
        return oldPositions
    }

    func keyGlyphsWidth(_ count: Int, glyph g: SMuFLGlyph) -> CGFloat {
        count <= 0 ? 0 : CGFloat(count) * font.metrics(g).width + CGFloat(count - 1) * Self.keyAccidentalGap
    }

    /// Width of a pitch notation including resolution marks (sp).
    func keySignatureWidth(_ key: KeySignature, cancelling old: KeySignature?) -> CGFloat {
        let cancel = old.map { Self.keyCancellation(from: $0, to: key, clef: .treble).count } ?? 0
        var w = keyGlyphsWidth(cancel, glyph: .accidentalNatural)
        let n = abs(key.fifths)
        if n > 0 {
            if cancel > 0 { w += 0.5 }
            w += keyGlyphsWidth(n, glyph: key.fifths > 0 ? .accidentalSharp : .accidentalFlat)
        }
        return w
    }

    func timeSignatureGlyphs(_ t: TimeSignature) -> (top: [SMuFLGlyph], bottom: [SMuFLGlyph]) {
        (SMuFLGlyph.digits(t.beats, table: SMuFLGlyph.timeSigDigits),
         SMuFLGlyph.digits(t.beatType, table: SMuFLGlyph.timeSigDigits))
    }

    func timeSignatureWidth(_ t: TimeSignature) -> CGFloat {
        let g = timeSignatureGlyphs(t)
        return max(digitsWidth(g.top), digitsWidth(g.bottom))
    }

    /// Width of the repetition start (thick line, thin line, dots), sp.
    func repeatSignWidth() -> CGFloat {
        eng.thickBarlineThickness + eng.thinThickBarlineSeparation + eng.thinBarlineThickness
            + eng.repeatBarlineDotSeparation + font.metrics(.repeatDot).width
    }

    /// Width of a bar line at the beat end (sp); the right edge lies on `MeasureSlot.endX`.
    func barlineWidth(_ m: Int, lastInSystem: Bool) -> CGFloat {
        guard config.showBarlines else { return 0 }
        switch measures[m].barline {
        case .regular: return eng.thinBarlineThickness
        case .double: return 2 * eng.thinBarlineThickness + eng.barlineSeparation
        case .final: return eng.thinBarlineThickness + eng.thinThickBarlineSeparation + eng.thickBarlineThickness
        case .repeatEnd:
            return font.metrics(.repeatDot).width + eng.repeatBarlineDotSeparation + eng.thinBarlineThickness
                + eng.thinThickBarlineSeparation + eng.thickBarlineThickness
        case .repeatStart:
            // In the middle of the system, the following measure draws the symbol in its lead-in.
            return lastInSystem || m == measures.count - 1 ? eng.thinBarlineThickness : 0
        }
    }

    /// Key/time signature change at the beginning of a measure, which is NOT at the beginning of the system
    /// (sp).
    func prefixWidth(_ m: Int) -> CGFloat {
        guard m > 0, m < measures.count else { return 0 }
        let pm = measures[m]
        var w: CGFloat = 0
        if pm.keyChange && config.showKeySignature {
            let kw = keySignatureWidth(pm.info.key, cancelling: pm.previousKey)
            if kw > 0 { w += 0.7 + kw }
        }
        if pm.timeChange && config.showTimeSignature { w += 0.8 + timeSignatureWidth(pm.info.time) }
        return w > 0 ? w + 0.2 : 0
    }

    /// Warning at the end of a system that ends with measure `m`: Key/time signature of the following measure
    /// after the last bar line (sp); 0 if the following measure does not change anything or is missing. Why
    /// at all? Without it, a beginner only notices the change in the middle of reading the new line; the
    /// position is determined by the block size width, not by the last measure.
    func courtesyWidth(afterMeasure m: Int) -> CGFloat {
        guard config.showBarlines, m >= 0, m + 1 < measures.count else { return 0 }
        return prefixWidth(m + 1)
    }

    /// System head for a system that starts with measure `m`.
    func header(startingAt m: Int) -> HeaderPlan {
        let pm = measures[m]
        var x: CGFloat = 0.7
        let clefX = x
        // Single-line system (rhythm): no key, so no space for it either.
        let clefWidth = options.singleLineStaff ? 0 : staves.indices.map {
            font.metrics(SMuFLGlyph.clef(staves[$0].clef(at: pm.offset), change: false)).width
        }.max() ?? 0
        x += clefWidth
        var plan = HeaderPlan(clefX: clefX, key: pm.info.key, time: pm.info.time, end: 0)
        if config.showKeySignature {
            let cancel = pm.keyChange && pm.info.key.fifths == 0 ? pm.previousKey : nil
            let kw = keySignatureWidth(pm.info.key, cancelling: cancel)
            if kw > 0 {
                x += 0.9
                plan.keyX = x
                plan.cancelFrom = cancel
                x += kw
            }
        }
        if config.showTimeSignature && pm.timeChange {
            x += 1.0
            plan.timeX = x
            x += timeSignatureWidth(pm.info.time)
        }
        plan.end = x + 0.3
        return plan
    }

    // MARK: Drawing (staff-local: y = 0 on the top line)

    /// Key from `x` (period); provides the elements and the right edge.
    func keySignatureElements(_ key: KeySignature, cancelling old: KeySignature?, clef: Clef, x startX: CGFloat,
                              staff: Int) -> [LayoutElement] {
        var out: [LayoutElement] = []
        var x = startX
        if let old {
            let cancel = Self.keyCancellation(from: old, to: key, clef: clef)
            for p in cancel {
                out.append(glyph(.accidentalNatural, x: x, y: staffY(p), role: .keySignature, staff: staff))
                x += (font.metrics(.accidentalNatural).width + Self.keyAccidentalGap) * sp
            }
            if !cancel.isEmpty && key.fifths != 0 { x += (0.5 - Self.keyAccidentalGap) * sp }
        }
        for (g, p) in Self.keyAccidentals(key, clef: clef) {
            let m = font.metrics(g)
            out.append(glyph(g, x: x - m.southWest.x * sp, y: staffY(p), role: .keySignature, staff: staff))
            x += (m.width + Self.keyAccidentalGap) * sp
        }
        return out
    }

    /// Time signature, aligned to the left from `x` (period), numbers centered on top of each other.
    func timeSignatureElements(_ t: TimeSignature, x: CGFloat, staff: Int) -> [LayoutElement] {
        let g = timeSignatureGlyphs(t)
        let center = x + timeSignatureWidth(t) * sp / 2
        return digitElements(g.top, centerX: center, y: staffY(6), role: .timeSignature, staff: staff)
            + digitElements(g.bottom, centerX: center, y: staffY(2), role: .timeSignature, staff: staff)
    }
}
