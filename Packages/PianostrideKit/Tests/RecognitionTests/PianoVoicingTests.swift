import MusicCore
@testable import SoundEngine
import Testing

/// Musical strikes of the playback: reproducible, not mechanically constant, `mf` remains in the attack
/// stage 73–100 of the piano.
@Suite("PianoVoicing")
struct PianoVoicingTests {
    @Test func humanizeIsDeterministicAndBounded() {
        var seen = Set<Int>()
        for tag in 0..<500 {
            let h = PianoVoicing.humanize(tag: tag)
            #expect(h == PianoVoicing.humanize(tag: tag))
            #expect(abs(h) <= PianoVoicing.humanizeRange)
            seen.insert(h)
        }
        #expect(seen.count == 2 * PianoVoicing.humanizeRange + 1, "All deviations occur")
    }

    @Test func accentsAndClamping() {
        let plain = PianoVoicing.playbackVelocity(base: 80, tag: 7)
        #expect(PianoVoicing.playbackVelocity(base: 80, tag: 7, isDownbeat: true) == plain + 4)
        #expect(PianoVoicing.playbackVelocity(base: 80, tag: 7, isTopOfChord: true) == plain + 4)
        #expect(PianoVoicing.playbackVelocity(base: 127, tag: 7, isDownbeat: true, isTopOfChord: true) == 127)
        #expect(PianoVoicing.playbackVelocity(base: 1, tag: 7) >= 1)
    }

    /// 4/4, right hand quarter C5 D5 E5 F5 | G5, left hand C major chord on 1 in the first measure.
    @Test func timelinePlaybackIsVoiced() {
        var notes: [BuilderNote] = [72, 74, 76, 77, 79].enumerated().map {
            BuilderNote(midi: $0.element, onset: Fraction($0.offset, 4), duration: Fraction(1, 4))
        }
        notes += [48, 52, 55].map { BuilderNote(midi: $0, onset: .zero, duration: Fraction(1, 1)) }
        let score = ScoreBuilder.build(title: "Test", notes: notes)
        let timeline = Timeline(score: score)
        let events = SequencedEvent.events(from: timeline)
        var vel: [Int: Int] = [:]
        for e in events { if case .note(let m, let v, _) = e.kind { vel[m] = v } }
        #expect(vel.count == 8)
        // mf 80 lands in stage 73–100 (no color jump) and approximately at 80–90.
        for v in vel.values { #expect((73...100).contains(v)) }
        let mean = Double(vel.values.reduce(0, +)) / Double(vel.count)
        #expect(mean >= 79 && mean <= 90)
        // Not mechanically constant.
        #expect(Set(vel.values).count > 1)
        // First beat, the highest note of the chord: C5 receives both accents.
        let c5 = timeline.notes.first { $0.midi == 72 }!
        #expect(vel[72] == 80 + PianoVoicing.humanize(tag: c5.id) + 8)
        // Bass on the one: only beat emphasis.
        let c3 = timeline.notes.first { $0.midi == 48 }!
        #expect(vel[48] == 80 + PianoVoicing.humanize(tag: c3.id) + 4)
        // Second beat, single tone: only the deviation.
        let d5 = timeline.notes.first { $0.midi == 74 }!
        #expect(vel[74] == 80 + PianoVoicing.humanize(tag: d5.id))
        // Reproducible.
        #expect(SequencedEvent.events(from: timeline) == events)
    }
}
