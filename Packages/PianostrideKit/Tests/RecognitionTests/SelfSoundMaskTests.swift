import Foundation
import MusicCore
import Testing
@testable import Recognition

/// own-sound mask (Earlier versions: Sounds from the MacBook speaker appear as played keys).
@Suite("Own-sound mask")
struct SelfSoundMaskTests {
    private func on(_ midi: Int, _ t: Double) -> NoteEvent {
        NoteEvent(kind: .on, midi: midi, time: t, confidence: 0.9, activation: 0.9)
    }

    private func off(_ midi: Int, _ t: Double) -> NoteEvent {
        NoteEvent(kind: .off, midi: midi, time: t, confidence: 0.2, activation: 0.2)
    }

    @Test func masksAppToneAndItsPartialsInsideTheWindow() {
        var mask = SelfSoundMask()
        mask.add(midi: 60, start: 10, duration: 0.85)
        // Same key, overtones (octave, twelfth), invented sub-octave - in the window.
        for m in [60, 72, 79, 84, 48] { #expect(mask.masks(midi: m, at: 10.2), "\(m)") }
        // Edges: shortly before the output and until the decay (release + room sound of the grand piano)
        // after the end.
        #expect(mask.tail == PianoSound.tailSeconds)
        #expect(mask.masks(midi: 60, at: 9.96))
        #expect(mask.masks(midi: 60, at: 10.85 + mask.tail - 0.01))
        #expect(!mask.masks(midi: 60, at: 10.85 + mask.tail + 0.05))
        #expect(!mask.masks(midi: 60, at: 9.9))
        // Other keys (not related) remain.
        #expect(!mask.masks(midi: 62, at: 10.2))
        #expect(!mask.masks(midi: 64, at: 10.2))
    }

    @Test func filtersEventsAndTheirNoteOff() {
        var mask = SelfSoundMask()
        mask.add(midi: 64, start: 5, duration: 0.8)
        let events = [on(64, 5.01), on(76, 5.02), on(62, 5.03), off(64, 5.9), off(62, 6.5), on(64, 7)]
        let kept = mask.filter(events)
        // App note and overtone are gone, including note-off (also outside the window); a real strike stays.
        #expect(kept.map(\.midi) == [62, 62, 64])
        #expect(kept.map(\.kind) == [.on, .off, .on])
    }

    @Test func heardKeysHideAppTonesSlightlyLonger() {
        var mask = SelfSoundMask()
        mask.add(midi: 67, start: 1, duration: 1)
        #expect(mask.filter(keys: [67, 79, 60], at: 1.5) == [60])
        // Display: faded shortly after the event window (recognition hysteresis).
        let end = 2.0 + mask.tail
        #expect(mask.filter(keys: [67], at: end + 0.1) == [])
        #expect(mask.filter(keys: [67], at: end + mask.heardExtraTail + 0.1) == [67])
    }

    @Test func emptyMaskPassesEverythingAndPruneForgets() {
        var mask = SelfSoundMask()
        let events = [on(60, 1), off(60, 2)]
        #expect(mask.filter(events) == events)
        mask.add(midi: 60, start: 1, duration: 0.5)
        mask.add(midi: 60, start: 1, duration: 0.5)
        #expect(mask.sounds.count == 1)
        mask.prune(before: 3)
        #expect(mask.isEmpty)
        #expect(mask.filter([on(60, 1.2)]).count == 1)
    }
}
