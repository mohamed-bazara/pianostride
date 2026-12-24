import CoreGraphics
import Foundation
import MusicCore
import Testing
@testable import Notation

@Suite("Keyboard geometry")
struct KeyboardGeometryTests {
    let kb = KeyboardGeometry(range: 36...96, width: 1440, height: 200)

    @Test func psrF52HasThirtySixWhiteAndTwentyFiveBlackKeys() {
        #expect(kb.whiteKeys.count == 36)
        #expect(kb.blackKeys.count == 25)
        #expect(kb.keys.count == 61)
        #expect(kb.whiteKeyWidth == 40)
        #expect(kb.whiteKeys.first?.midi == 36)
        #expect(kb.whiteKeys.last?.midi == 96)
        #expect(abs((kb.whiteKeys.last?.frame.maxX ?? 0) - 1440) < 0.001)
        // White keys seamlessly next to each other.
        for (a, b) in zip(kb.whiteKeys, kb.whiteKeys.dropFirst()) { #expect(abs(a.frame.maxX - b.frame.minX) < 0.001) }
        for k in kb.blackKeys {
            #expect(abs(k.frame.width - 40 * 0.58) < 0.001)
            #expect(abs(k.frame.height - 200 * 0.63) < 0.001)
            #expect(k.frame.minY == 0)
        }
    }

    @Test func blackKeysAreOffsetLikeARealKeyboard() throws {
        // Cis and Fis sit to the left of the joint, Dis and Ais to the right, Gis right on top of it.
        let c = try #require(kb.frame(midi: 60)), d = try #require(kb.frame(midi: 62))
        let f = try #require(kb.frame(midi: 65)), g = try #require(kb.frame(midi: 66 + 1))
        let a = try #require(kb.frame(midi: 69))
        #expect(try #require(kb.centerX(midi: 61)) < c.maxX)
        #expect(try #require(kb.centerX(midi: 63)) > d.maxX)
        #expect(try #require(kb.centerX(midi: 66)) < f.maxX)
        #expect(abs(try #require(kb.centerX(midi: 68)) - g.maxX) < 0.001)
        #expect(try #require(kb.centerX(midi: 70)) > a.maxX)
        // In the middle of all the keys, the pitch rises.
        let centers = (36...96).compactMap { kb.centerX(midi: $0) }
        #expect(centers.count == 61)
        #expect(zip(centers, centers.dropFirst()).allSatisfy { $0 < $1 })
        #expect(kb.centerX(midi: 35) == nil)
        #expect(kb.centerX(midi: 97) == nil)
    }

    @Test func keyAtPointPrefersBlackKeys() throws {
        let cis = try #require(kb.frame(midi: 61))
        #expect(kb.key(at: CGPoint(x: cis.midX, y: 10)) == 61)
        // Below the black key: the white one underneath.
        #expect(kb.key(at: CGPoint(x: cis.midX, y: 190)) == (cis.midX < (kb.frame(midi: 60)?.maxX ?? 0) ? 60 : 62))
        let c4 = try #require(kb.frame(midi: 60))
        #expect(kb.key(at: CGPoint(x: c4.minX + 2, y: 150)) == 60)
        #expect(kb.key(at: CGPoint(x: -1, y: 100)) == nil)
        #expect(kb.key(at: CGPoint(x: 100, y: 201)) == nil)
        #expect(kb.key(at: CGPoint(x: 1440, y: 100)) == 96)
        for m in 36...96 {
            let f = try #require(kb.frame(midi: m))
            let probe = CGPoint(x: f.midX, y: KeyboardRange.isBlackKey(m) ? f.midY : 195)
            #expect(kb.key(at: probe) == m)
        }
        let lower = try #require(kb.lowerWhiteFrame(midi: 60))
        #expect(abs(lower.minY - kb.blackKeyHeight) < 0.001)
        #expect(kb.lowerWhiteFrame(midi: 61) == nil)
    }

    @Test func rangeStartingOnBlackKeyIsExtendedAndDegenerateSizesAreSafe() {
        let odd = KeyboardGeometry(range: 61...70, width: 300, height: 100, origin: CGPoint(x: 10, y: 20))
        #expect(odd.range == 60...71)
        #expect(odd.whiteKeys.first?.frame.minX == 10)
        #expect(odd.blackKeys.allSatisfy { $0.frame.minY == 20 })
        #expect(odd.key(at: CGPoint(x: 11, y: 110)) == 60)
        let zero = KeyboardGeometry(width: 0, height: -5)
        #expect(zero.keys.count == 61)
        #expect(zero.key(at: .zero) == nil)
        let single = KeyboardGeometry(range: 60...60, width: 50, height: 100)
        #expect(single.keys.map(\.midi) == [60])
    }
}

@Suite("Falling notes geometry")
struct FallingNotesTests {
    // 60 bpm: a quarter = 1 s.
    static let score: Score = {
        var s = TestScore.make(staves: [.init(.treble, nil, "C4/4 E4/4 G4/2 | C5/1"), .init(.bass, nil, "C3/1 | C#3/1")])
        s.tempos = [TempoChange(offset: .zero, tempo: Tempo(bpm: 60))]
        return s
    }()

    let kb = KeyboardGeometry(width: 1440, height: 200, origin: CGPoint(x: 0, y: 400))

    @Test func notesTouchTheHitLineAtTheirOnset() throws {
        let timeline = Timeline(score: Self.score)
        let geo = FallingNotesGeometry(timeline: timeline, keyboard: kb, height: 400, pixelsPerSecond: 100)
        #expect(geo.hitLineY == 400)
        #expect(geo.area == CGRect(x: 0, y: 0, width: 1440, height: 400))
        #expect(geo.visibleWindow(at: 0) == 0...4)
        let visible = geo.visibleNotes(at: 0)
        // In the window 0...4 s: C4, E4, G4, C3; C5 and Cis3 only start at 4 s.
        #expect(Set(visible.map(\.midi)).isSuperset(of: [60, 64, 67, 48]))
        let c4 = try #require(visible.first { $0.midi == 60 })
        #expect(abs(c4.frame.maxY - 400) < 0.001)
        #expect(abs(c4.frame.height - 100) < 0.001)
        #expect(c4.isSounding)
        #expect(abs(c4.frame.midX - (kb.centerX(midi: 60) ?? 0)) < 0.001)
        let e4 = try #require(visible.first { $0.midi == 64 })
        #expect(abs(e4.frame.maxY - 300) < 0.001)
        #expect(!e4.isSounding)
        // Left hand and hand assignment.
        #expect(visible.first { $0.midi == 48 }?.hand == .left)
        #expect(visible.first { $0.midi == 60 }?.hand == .right)
    }

    @Test func notesMoveDownOverTimeAndLeaveTheArea() throws {
        let timeline = Timeline(score: Self.score)
        let geo = FallingNotesGeometry(timeline: timeline, keyboard: kb, height: 400, pixelsPerSecond: 100)
        let later = geo.visibleNotes(at: 1.5)
        // C4 (0...1 s) is over; E4 (1...2 s) sounds and is cut off at the target line.
        #expect(!later.contains { $0.midi == 60 })
        let e4 = try #require(later.first { $0.midi == 64 })
        #expect(e4.isSounding)
        #expect(abs(e4.frame.maxY - 400) < 0.001)
        #expect(abs(e4.frame.height - 50) < 0.001)
        #expect(abs(e4.fullFrame.maxY - 450) < 0.001)
        #expect(later.contains { $0.midi == 72 })
        // Guidelines: measure 2 begins at 4 s.
        let lines = geo.measureLines(at: 1.5)
        #expect(lines.map(\.measureIndex) == [1])
        #expect(abs((lines.first?.y ?? 0) - 150) < 0.001)
        #expect(abs(geo.seconds(forY: 150, at: 1.5) - 4) < 1e-9)
    }

    @Test func slowerTempoStretchesNotes() throws {
        let timeline = Timeline(score: Self.score)
        let half = FallingNotesGeometry(timeline: timeline, keyboard: kb, height: 400, pixelsPerSecond: 100, tempoFactor: 0.5)
        #expect(half.visibleWindow(at: 0) == 0...2)
        let e4 = try #require(half.visibleNotes(at: 0).first { $0.midi == 64 })
        #expect(abs(e4.frame.maxY - 200) < 0.001)
        #expect(abs(e4.frame.height - 200) < 0.001)
        // Invalid factor is set to 1.
        let bad = FallingNotesGeometry(timeline: timeline, keyboard: kb, tempoFactor: .nan)
        #expect(bad.tempoFactor == 1)
    }

    @Test func blackKeyLanesAreNarrowAndOutOfRangeNotesAreSkipped() throws {
        var score = Self.score
        score.staves[1].voices[0].events.append(VoiceEvent(id: 500, offset: .zero, value: .whole,
                                                           notes: [NoteHead(SpelledPitch(.c, octave: 1))]))
        let timeline = Timeline(score: score)
        let geo = FallingNotesGeometry(timeline: timeline, keyboard: kb, height: 400, pixelsPerSecond: 100)
        #expect(!geo.visibleNotes(at: 0).contains { $0.midi == 24 })
        let cis = try #require(geo.visibleNotes(at: 3).first { $0.midi == 49 })
        #expect(cis.isBlackKey)
        let white = try #require(geo.lane(midi: 48))
        let black = try #require(geo.lane(midi: 49))
        #expect(black.width < kb.whiteKeyWidth)
        #expect(white.width <= kb.whiteKeyWidth)
        #expect(geo.lane(midi: 20) == nil)
        // Empty timeline.
        let empty = FallingNotesGeometry(notes: [], keyboard: kb)
        #expect(empty.visibleNotes(at: 0).isEmpty)
        #expect(empty.measureLines(at: 0).isEmpty)
    }

    @Test func veryShortNotesKeepMinimumHeight() throws {
        var score = TestScore.treble("C5/64 D5/64 r/32 r/16 r/8 r/4 r/2")
        score.tempos = [TempoChange(offset: .zero, tempo: Tempo(bpm: 200))]
        let geo = FallingNotesGeometry(timeline: Timeline(score: score), keyboard: kb, height: 400, pixelsPerSecond: 50)
        let notes = geo.visibleNotes(at: 0)
        #expect(notes.count == 2)
        #expect(notes.allSatisfy { $0.fullFrame.height >= geo.minimumNoteHeight })
    }
}
