import Foundation
import MusicCore

/// The SMuFL glyphs that the note uses, with their code points.
///
/// The raw value is the SMuFL name, so that the metadata (`glyphBBoxes`, `glyphsWithAnchors`) can be looked
/// up directly. The code points come from the SMuFL specification (`glyphnames.json`); they have been stable
/// since SMuFL 1.0. Why not load `glyphnames.json` at runtime? The file is about 500 KB in size, we don't
/// need 100 entries, and a test compares each row of this table with the glyph bounding boxes of the font—so
/// a typo in the code point is immediately noticeable.
public enum SMuFLGlyph: String, CaseIterable, Sendable, Hashable, Codable {
    // Note heads
    case noteheadDoubleWhole, noteheadWhole, noteheadHalf, noteheadBlack
    // Key (normal and reduced size for key replacement)
    case gClef, cClef, fClef, gClefChange, cClefChange, fClefChange
    // Time signature
    case timeSig0, timeSig1, timeSig2, timeSig3, timeSig4, timeSig5, timeSig6, timeSig7, timeSig8, timeSig9
    case timeSigCommon, timeSigCutCommon
    // Accolade / Bracket, repetition point, extension point
    case brace, bracket, repeatDot, augmentationDot
    // little flag
    case flag8thUp, flag8thDown, flag16thUp, flag16thDown, flag32ndUp, flag32ndDown, flag64thUp, flag64thDown
    // sign
    case accidentalFlat, accidentalNatural, accidentalSharp, accidentalDoubleSharp, accidentalDoubleFlat
    // Rests
    case restDoubleWhole, restWhole, restHalf, restQuarter, rest8th, rest16th, rest32nd, rest64th
    case restWholeLegerLine, restHalfLegerLine
    // Dynamics
    case dynamicPiano, dynamicMezzo, dynamicForte, dynamicPPP, dynamicPP, dynamicMP, dynamicMF, dynamicFF, dynamicFFF
    // Tuplet digits
    case tuplet0, tuplet1, tuplet2, tuplet3, tuplet4, tuplet5, tuplet6, tuplet7, tuplet8, tuplet9
    // Fingering digits
    case fingering0, fingering1, fingering2, fingering3, fingering4, fingering5

    /// Unicode code point in the SMuFL area (Private Use Area, U+E000 …).
    public var codepoint: UInt32 {
        switch self {
        case .noteheadDoubleWhole: return 0xE0A0
        case .noteheadWhole: return 0xE0A2
        case .noteheadHalf: return 0xE0A3
        case .noteheadBlack: return 0xE0A4
        case .gClef: return 0xE050
        case .cClef: return 0xE05C
        case .fClef: return 0xE062
        case .gClefChange: return 0xE07A
        case .cClefChange: return 0xE07B
        case .fClefChange: return 0xE07C
        case .timeSig0: return 0xE080
        case .timeSig1: return 0xE081
        case .timeSig2: return 0xE082
        case .timeSig3: return 0xE083
        case .timeSig4: return 0xE084
        case .timeSig5: return 0xE085
        case .timeSig6: return 0xE086
        case .timeSig7: return 0xE087
        case .timeSig8: return 0xE088
        case .timeSig9: return 0xE089
        case .timeSigCommon: return 0xE08A
        case .timeSigCutCommon: return 0xE08B
        case .brace: return 0xE000
        case .bracket: return 0xE002
        case .repeatDot: return 0xE044
        case .augmentationDot: return 0xE1E7
        case .flag8thUp: return 0xE240
        case .flag8thDown: return 0xE241
        case .flag16thUp: return 0xE242
        case .flag16thDown: return 0xE243
        case .flag32ndUp: return 0xE244
        case .flag32ndDown: return 0xE245
        case .flag64thUp: return 0xE246
        case .flag64thDown: return 0xE247
        case .accidentalFlat: return 0xE260
        case .accidentalNatural: return 0xE261
        case .accidentalSharp: return 0xE262
        case .accidentalDoubleSharp: return 0xE263
        case .accidentalDoubleFlat: return 0xE264
        case .restDoubleWhole: return 0xE4E2
        case .restWhole: return 0xE4E3
        case .restHalf: return 0xE4E4
        case .restQuarter: return 0xE4E5
        case .rest8th: return 0xE4E6
        case .rest16th: return 0xE4E7
        case .rest32nd: return 0xE4E8
        case .rest64th: return 0xE4E9
        case .restWholeLegerLine: return 0xE4F4
        case .restHalfLegerLine: return 0xE4F5
        case .dynamicPiano: return 0xE520
        case .dynamicMezzo: return 0xE521
        case .dynamicForte: return 0xE522
        case .dynamicPPP: return 0xE52A
        case .dynamicPP: return 0xE52B
        case .dynamicMP: return 0xE52C
        case .dynamicMF: return 0xE52D
        case .dynamicFF: return 0xE52F
        case .dynamicFFF: return 0xE530
        case .tuplet0: return 0xE880
        case .tuplet1: return 0xE881
        case .tuplet2: return 0xE882
        case .tuplet3: return 0xE883
        case .tuplet4: return 0xE884
        case .tuplet5: return 0xE885
        case .tuplet6: return 0xE886
        case .tuplet7: return 0xE887
        case .tuplet8: return 0xE888
        case .tuplet9: return 0xE889
        case .fingering0: return 0xED10
        case .fingering1: return 0xED11
        case .fingering2: return 0xED12
        case .fingering3: return 0xED13
        case .fingering4: return 0xED14
        case .fingering5: return 0xED15
        }
    }

    /// Digit glyphs of the time indication (0–9).
    static let timeSigDigits: [SMuFLGlyph] = [.timeSig0, .timeSig1, .timeSig2, .timeSig3, .timeSig4,
                                              .timeSig5, .timeSig6, .timeSig7, .timeSig8, .timeSig9]
    static let tupletDigits: [SMuFLGlyph] = [.tuplet0, .tuplet1, .tuplet2, .tuplet3, .tuplet4,
                                             .tuplet5, .tuplet6, .tuplet7, .tuplet8, .tuplet9]
    static let fingeringDigits: [SMuFLGlyph] = [.fingering0, .fingering1, .fingering2, .fingering3,
                                                .fingering4, .fingering5]

    /// Glyphs for a number from single digits (time signature, Tuplets).
    static func digits(_ value: Int, table: [SMuFLGlyph]) -> [SMuFLGlyph] {
        String(max(0, value)).compactMap { $0.wholeNumberValue }.map { table[$0] }
    }

    static func notehead(for base: BaseValue) -> SMuFLGlyph {
        switch base {
        case .whole: return .noteheadWhole
        case .half: return .noteheadHalf
        default: return .noteheadBlack
        }
    }

    static func rest(for base: BaseValue) -> SMuFLGlyph {
        switch base {
        case .whole: return .restWhole
        case .half: return .restHalf
        case .quarter: return .restQuarter
        case .eighth: return .rest8th
        case .sixteenth: return .rest16th
        case .thirtySecond: return .rest32nd
        case .sixtyFourth: return .rest64th
        }
    }

    static func flag(for base: BaseValue, stemUp: Bool) -> SMuFLGlyph? {
        switch base {
        case .eighth: return stemUp ? .flag8thUp : .flag8thDown
        case .sixteenth: return stemUp ? .flag16thUp : .flag16thDown
        case .thirtySecond: return stemUp ? .flag32ndUp : .flag32ndDown
        case .sixtyFourth: return stemUp ? .flag64thUp : .flag64thDown
        default: return nil
        }
    }

    static func accidental(for alter: Int) -> SMuFLGlyph {
        switch alter {
        case 2...: return .accidentalDoubleSharp
        case 1: return .accidentalSharp
        case -1: return .accidentalFlat
        case ...(-2): return .accidentalDoubleFlat
        default: return .accidentalNatural
        }
    }

    static func clef(_ clef: Clef, change: Bool) -> SMuFLGlyph {
        switch clef {
        case .treble: return change ? .gClefChange : .gClef
        case .bass: return change ? .fClefChange : .fClef
        }
    }

    static func dynamic(_ d: Dynamic) -> SMuFLGlyph {
        switch d {
        case .ppp: return .dynamicPPP
        case .pp: return .dynamicPP
        case .p: return .dynamicPiano
        case .mp: return .dynamicMP
        case .mf: return .dynamicMF
        case .f: return .dynamicForte
        case .ff: return .dynamicFF
        case .fff: return .dynamicFFF
        }
    }
}

extension Clef {
    /// Staff position (0 = bottom line), on which the baseline of the key symbol is set: G-key on the G-line
    /// (2nd line), F-key on the F-line (4th line).
    var glyphBaselinePosition: Int {
        switch self {
        case .treble: return 2
        case .bass: return 6
        }
    }
}
