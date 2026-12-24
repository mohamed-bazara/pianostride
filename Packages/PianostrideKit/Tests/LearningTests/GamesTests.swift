import Foundation
import Testing
@testable import Learning
import MusicCore

/// Check a score yourself (independent of MusicCore validation): complete voices, exact time signatures, no
/// events over the bar line, all notes in C2–C7.
func scoreProblems(_ score: Score) -> [String] {
    var problems: [String] = []
    guard !score.measures.isEmpty else { return ["no measures"] }
    var expectedOffset = Fraction.zero
    for m in score.measures {
        if m.offset != expectedOffset { problems.append("Measure \(m.number) starts at \(m.offset)") }
        expectedOffset = m.end
    }
    for (si, staff) in score.staves.enumerated() {
        for (vi, voice) in staff.voices.enumerated() {
            var pos = Fraction.zero
            for e in voice.events {
                if e.offset != pos { problems.append("Staff \(si) voice \(vi): gap/overlap at \(e.offset)") }
                guard let mi = score.measureIndex(at: e.offset) else { problems.append("no measure for \(e.offset)"); continue }
                if e.end > score.measures[mi].end { problems.append("Event \(e.id) extends past measure \(mi + 1)") }
                for n in e.notes where !KeyboardRange.contains(n.pitch.midi) {
                    problems.append("Note \(n.pitch.midi) outside C2–C7")
                }
                pos = e.end
            }
            if pos != score.duration { problems.append("Staff \(si) voice \(vi) ends at \(pos), piece at \(score.duration)") }
            for (mi, m) in score.measures.enumerated() {
                let sum = voice.events.filter { score.measureIndex(at: $0.offset) == mi }.reduce(Fraction.zero) { $0 + $1.duration }
                if sum != m.duration { problems.append("Measure \(m.number): sum \(sum) instead of \(m.duration)") }
            }
        }
    }
    let ids = score.staves.flatMap { $0.voices.flatMap { $0.events.map(\.id) } }
    if Set(ids).count != ids.count { problems.append("Event IDs are not unique") }
    return problems
}

@Suite("Note Flash")
struct NoteFlashTests {
    @Test func candidatesRespectSettings() {
        let natural = NoteFlashConfig(clef: .treble, accidentals: .natural, preset: .cPosition).candidates()
        #expect(natural.map(\.midi) == [60, 62, 64, 65, 67])
        let sharps = NoteFlashConfig(accidentals: .sharps, preset: .cPosition).candidates()
        #expect(sharps.count == 8 && sharps.contains { $0.pitch == SpelledPitch(.f, 1, octave: 4) })
        let flats = NoteFlashConfig(accidentals: .flats, preset: .cPosition).candidates()
        #expect(flats.contains { $0.pitch == SpelledPitch(.g, -1, octave: 4) } && !flats.contains { $0.pitch.alter > 0 })
        let mixed = NoteFlashConfig(accidentals: .mixed, preset: .cPosition).candidates()
        #expect(mixed.count == 11)
        let landmarks = NoteFlashConfig(clef: .both, preset: .landmarks).candidates()
        #expect(landmarks.filter { $0.clef == .treble }.map(\.midi) == [60, 67, 72, 79])
        #expect(landmarks.filter { $0.clef == .bass }.map(\.midi) == [41, 48, 53, 60])
        for preset in NoteRangePreset.allCases {
            for clef in NoteFlashClef.allCases {
                let items = NoteFlashConfig(clef: clef, accidentals: .mixed, preset: preset).candidates()
                #expect(!items.isEmpty && items.allSatisfy { KeyboardRange.contains($0.midi) }, "\(preset) \(clef)")
            }
        }
        // The free area is limited to C2–C7.
        let wide = NoteFlashConfig(clef: .both, customRange: 20...120)
        #expect(wide.customRange == 36...96)
        #expect(wide.candidates().allSatisfy { KeyboardRange.contains($0.midi) })
        #expect(wide.candidates().filter { $0.clef == .bass }.allSatisfy { $0.midi < 60 })
    }

    @Test func configJSON() throws {
        let json = #"{"clef": "bass", "accidentals": "flats", "range": ["C3", "G3"], "mode": "endless", "submode": "interval"}"#
        let c = try JSONDecoder().decode(NoteFlashConfig.self, from: Data(json.utf8))
        #expect(c.clef == .bass && c.customRange == 48...55 && c.mode == .endless && c.submode == .interval)
        let back = try JSONDecoder().decode(NoteFlashConfig.self, from: JSONEncoder().encode(c))
        #expect(back == c)
        #expect(throws: CurriculumError.self) {
            try JSONDecoder().decode(NoteFlashConfig.self, from: Data(#"{"range": ["G3", "C3"]}"#.utf8))
        }
        #expect(throws: CurriculumError.self) {
            try JSONDecoder().decode(NoteFlashConfig.self, from: Data(#"{"klef": "bass"}"#.utf8))
        }
        let keys = Set([NoteFlashConfig(mode: .seconds20), NoteFlashConfig(mode: .seconds60),
                        NoteFlashConfig(accidentals: .sharps), NoteFlashConfig(clef: .bass)].map(\.bestScoreKey))
        #expect(keys.count == 4)
        #expect(NoteFlashConfig(weakSpots: true).bestScoreKey == NoteFlashConfig().bestScoreKey)
    }

    @Test func generatorNeverRepeatsDirectly() {
        for submode in NoteFlashSubmode.allCases {
            var gen = NoteFlashGenerator(config: NoteFlashConfig(clef: .both, accidentals: .mixed, preset: .ledgerLines,
                                                                 submode: submode), seed: 99)
            var last: Int?
            for _ in 0..<300 {
                guard let t = gen.next() else { Issue.record("no task"); break }
                #expect(t.midis.first != last)
                #expect(t.notes.allSatisfy { $0.clef == t.clef && KeyboardRange.contains($0.midi) })
                switch submode {
                case .single: #expect(t.notes.count == 1)
                case .interval: #expect(t.notes.count == 2 && t.midis[0] != t.midis[1])
                case .pattern: #expect((3...4).contains(t.notes.count))
                }
                last = t.midis.last
            }
        }
        // Same seed → same sequence.
        var a = NoteFlashGenerator(config: NoteFlashConfig(), seed: 5), b = NoteFlashGenerator(config: NoteFlashConfig(), seed: 5)
        #expect((0..<20).map { _ in a.next() } == (0..<20).map { _ in b.next() })
        // One tone: repetition inevitable, but no crash.
        var single = NoteFlashGenerator(config: NoteFlashConfig(customRange: 60...60), seed: 1)
        #expect(single.next()?.midis == [60] && single.next()?.midis == [60])
        var none = NoteFlashGenerator(config: NoteFlashConfig(accidentals: .natural, customRange: 61...61), seed: 1)
        #expect(none.next() == nil)
    }

    @Test func scoringFormula() {
        #expect(NoteFlashScoring.speedBonus(reactionTime: 0.5) == 100)
        #expect(NoteFlashScoring.speedBonus(reactionTime: 0.8) == 100)
        #expect(NoteFlashScoring.speedBonus(reactionTime: 1.9) == 50)
        #expect(NoteFlashScoring.speedBonus(reactionTime: 3.5) == 0)
        var s = NoteFlashScoring(mode: .seconds60, latency: 0.15)
        // Latency is deducted: 0.95 s → 0.8 s → full bonus.
        #expect(s.register(correct: true, reactionTime: 0.95) == 200)
        for _ in 0..<4 { s.register(correct: true, reactionTime: 0.5) }
        #expect(s.streak == 5 && s.multiplier == 1.1)
        #expect(s.register(correct: true, reactionTime: 0.5) == 220)
        #expect(s.register(correct: false, reactionTime: 1) == -25)
        #expect(s.streak == 0 && s.multiplier == 1.0 && s.longestStreak == 6)
        // Combo at most ×3.
        var long = NoteFlashScoring(mode: .zen)
        for _ in 0..<150 { long.register(correct: true, reactionTime: 3) }
        #expect(long.multiplier == 3.0 && long.score == 0)  // // Zen without points
        // Never below 0.
        var low = NoteFlashScoring(mode: .seconds20)
        #expect(low.register(correct: false, reactionTime: 1) == 0 && low.score == 0)
        // Endless: 3 lives.
        var endless = NoteFlashScoring(mode: .endless)
        for _ in 0..<3 { endless.register(correct: false, reactionTime: 1) }
        #expect(endless.isGameOver && endless.register(correct: true, reactionTime: 0.5) == 0)
    }

    @Test func roundSummary() {
        let answers = [
            NoteFlashAnswer(targets: [60], played: [60], reactionTime: 0.6),
            NoteFlashAnswer(targets: [65], played: [64], reactionTime: 2.0),
            NoteFlashAnswer(targets: [65], played: [65], reactionTime: 2.5),
            NoteFlashAnswer(targets: [67], played: [67], reactionTime: 1.0),
            NoteFlashAnswer(targets: [62, 64], played: [62, 65], reactionTime: 1.5),
        ]
        let s = NoteFlashRound.summarize(answers, mode: .seconds60)
        #expect(s.answered == 5 && s.correct == 3)
        #expect(abs(s.accuracy - 0.6) < 1e-9)
        #expect(s.hardestNotes.first == 64 || s.hardestNotes.first == 65)
        #expect(s.hardestNotes.count == 5 && s.hardestNotes.last == 60)
        #expect(s.meanReactionTime.map { abs($0 - (0.6 + 2.5 + 1.0) / 3) < 1e-9 } == true)
        let empty = NoteFlashRound.summarize([], mode: .zen)
        #expect(empty.accuracy == 0 && empty.meanReactionTime == nil && empty.hardestNotes.isEmpty)
    }
}

@Suite("Ear Training")
struct EarTrainingTests {
    @Test func tasksStayInRangeAndVary() {
        for kind in EarTaskKind.allCases {
            for level in 1...kind.maxLevel {
                var gen = EarTrainingGenerator(kind: kind, level: level, seed: UInt64(level * 31))
                var previous: [Int]?
                for _ in 0..<60 {
                    let t = gen.next()
                    #expect(t.playback.flatMap { $0 }.allSatisfy(KeyboardRange.contains), "\(kind) \(level)")
                    #expect(t.expected.allSatisfy(KeyboardRange.contains))
                    #expect(!t.expected.isEmpty && !t.prompt.isEmpty)
                    #expect(t.expected != previous)
                    if let c = t.correctChoice { #expect(t.choices.indices.contains(c)) }
                    previous = t.expected
                }
            }
        }
    }

    @Test func kindSpecifics() {
        var hl = EarTrainingGenerator(kind: .higherLower, level: 3, seed: 1)
        let t = hl.next()
        #expect(t.expected == [t.playback.flatMap { $0 }.max() ?? 0])
        #expect(abs(t.playback[0][0] - t.playback[1][0]) <= 4)
        var melody = EarTrainingGenerator(kind: .echoMelody, level: 5, seed: 2)
        #expect(melody.next().expected.count == 6)
        var ref = EarTrainingGenerator(kind: .echoNoteWithReference, level: 1, seed: 3)
        let r = ref.next()
        #expect(r.reference == 60 && r.playback.first == [60] && (60...67).contains(r.expected[0]))
        var none = EarTrainingGenerator(kind: .noteWithoutReference, level: 1, seed: 4)
        #expect(none.next().rangeHint == 60...67)
        #expect(EarTrainingGenerator(kind: .interval, level: 99, seed: 0).level == 3)
        #expect(EarTrainingGenerator.intervalPool(level: 1) == [.majorSecond, .majorThird, .perfectFifth, .octave])
    }

    @Test func evaluation() {
        let strict = EarTrainingEvaluator()
        let tolerant = EarTrainingEvaluator(octaveTolerant: true)
        let note = EarTask(kind: .echoNoteWithReference, level: 1, playback: [[60], [64]], reference: 60, expected: [64],
                           choices: [], correctChoice: nil, rangeHint: nil, prompt: "")
        #expect(strict.evaluate(note, played: [64]).isCorrect)
        #expect(!strict.evaluate(note, played: [76]).isCorrect && tolerant.evaluate(note, played: [76]).isCorrect)
        #expect(!strict.evaluate(note, played: [62, 64]).isCorrect)  // // The first attempt counts
        #expect(!strict.evaluate(note, played: []).isCorrect)
        let melody = EarTask(kind: .echoMelody, level: 2, playback: [[60], [62], [64]], reference: nil, expected: [60, 62, 64],
                             choices: [], correctChoice: nil, rangeHint: nil, prompt: "")
        let partial = strict.evaluate(melody, played: [60, 62, 65])
        #expect(!partial.isCorrect && partial.correctCount == 2 && partial.total == 3)
        #expect(strict.evaluate(melody, played: [60, 62, 64]).isCorrect)
        #expect(!strict.evaluate(melody, played: [60, 62, 64, 65]).isCorrect)
        let chord = EarTask(kind: .majorMinor, level: 1, playback: [[57, 60, 64]], reference: nil, expected: [57, 60, 64],
                            choices: ["major", "minor"], correctChoice: 1, rangeHint: nil, prompt: "")
        #expect(strict.evaluate(chord, played: [45, 52, 60, 72]).isCorrect)  // Pitch classes, any octave
        #expect(!strict.evaluate(chord, played: [57, 61, 64]).isCorrect)
        #expect(strict.evaluate(chord, choice: 1).isCorrect && !strict.evaluate(chord, choice: 0).isCorrect)
    }
}

@Suite("Rhythmus")
struct RhythmTrainerTests {
    @Test func patternsAreValidForAllLevels() {
        for level in RhythmPatternGenerator.levels {
            for seed in 0..<25 {
                var gen = RhythmPatternGenerator(level: level, seed: UInt64(seed))
                for bars in [1, 2, 4] {
                    let p = gen.pattern(bars: bars, endWithLongNote: seed % 2 == 0)
                    #expect(p.isValid, "Level \(level) seed \(seed): \(p.events.map(\.value))")
                    #expect(p.barSums.allSatisfy { $0 == p.time.measureDuration })
                    #expect(p.events.contains { !$0.isRest })
                    #expect(scoreProblems(p.score()).isEmpty)
                }
            }
        }
        #expect(RhythmPatternGenerator.defaultTime(level: 6) == TimeSignature(6, 8))
    }

    @Test func levelElementsAppear() {
        func values(_ level: Int) -> Set<NoteValue> {
            var gen = RhythmPatternGenerator(level: level, seed: 3)
            return Set((0..<10).flatMap { _ in gen.pattern(bars: 2).events.map(\.value) })
        }
        let l1 = values(1)
        #expect(l1.isSubset(of: [.quarter, .half, .whole]))
        #expect(values(2).contains(.eighth))
        #expect(values(3).contains(NoteValue(.quarter, dots: 1)) || values(3).contains(NoteValue(.half, dots: 1)))
        #expect(values(5).contains(NoteValue(.eighth, tuplet: .triplet)))
        #expect(values(7).contains(.sixteenth))
        // Trios always come as a whole group (exact beat count).
        var gen = RhythmPatternGenerator(level: 5, seed: 11)
        let p = gen.pattern(bars: 4)
        #expect(p.events.filter { $0.value.tuplet != nil }.count % 3 == 0)
        // Other time signatures.
        var waltz = RhythmPatternGenerator(level: 3, seed: 1)
        #expect(waltz.pattern(bars: 3, time: TimeSignature(3, 4)).isValid)
        var odd = RhythmPatternGenerator(level: 2, seed: 1)
        #expect(odd.pattern(bars: 2, time: TimeSignature(5, 4)).isValid)
        #expect(odd.pattern(bars: 0).bars == 1)
    }

    @Test func tiedRhythmFromScore() throws {
        // "C4q C4q~ | C4q ...": The continuation of the tie is not struck and is drawn as a tie.
        let c4 = SpelledPitch(.c, octave: 4)
        let events = [
            VoiceEvent(id: 1, offset: .zero, value: .quarter, notes: [NoteHead(c4)]),
            VoiceEvent(id: 2, offset: Fraction(1, 4), value: .quarter, notes: [NoteHead(c4, tieStart: true)]),
            VoiceEvent(id: 3, offset: Fraction(1, 2), value: .quarter, notes: [NoteHead(c4, tieStop: true)]),
            VoiceEvent(id: 4, offset: Fraction(3, 4), value: .quarter),
        ]
        let score = Score(title: "T", measures: [MeasureInfo(number: 1, offset: .zero, time: .common, key: .cMajor)],
                          staves: [Staff(clef: .treble, hand: .right, voices: [Voice(events: events)])], tempos: [])
        let pattern = try #require(RhythmPattern(score: score, level: 1))
        #expect(pattern.isValid)
        #expect(pattern.events.map(\.tied) == [false, false, true, false])
        #expect(pattern.events.map(\.isRest) == [false, false, false, true])
        #expect(pattern.onsetTimes(tempo: Tempo(bpm: 60)) == [0, 1])
        let drawn = pattern.score().staves[0].voices[0].events
        #expect(drawn[1].notes.first?.tieStart == true && drawn[2].notes.first?.tieStop == true)
        #expect(drawn[0].notes.first?.tieStart == false)
        // Old Codable format without `tied` remains readable.
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(pattern.events[0])) as? [String: Any])
        legacy["tied"] = nil
        let decoded = try JSONDecoder().decode(RhythmEvent.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(!decoded.tied && decoded.offset == .zero)
        let roundTrip = try JSONDecoder().decode(RhythmEvent.self, from: JSONEncoder().encode(pattern.events[2]))
        #expect(roundTrip.tied)
    }

    @Test func evaluationOfTaps() {
        let tempo = Tempo(bpm: 60)
        let pattern = RhythmPattern(level: 1, time: .common, bars: 1, events: [
            RhythmEvent(offset: .zero, value: .quarter), RhythmEvent(offset: Fraction(1, 4), value: .quarter),
            RhythmEvent(offset: Fraction(1, 2), value: .half),
        ])
        #expect(pattern.onsetTimes(tempo: tempo) == [0, 1, 2])
        let evaluator = RhythmEvaluator()
        let perfect = evaluator.evaluate(pattern, tempo: tempo, taps: [0, 1, 2])
        #expect(perfect.hitRatio == 1 && perfect.score == 1 && perfect.passed && perfect.evenness == 1)
        // Constant delay: consistent, but timing is worse.
        let late = evaluator.evaluate(pattern, tempo: tempo, taps: [0.06, 1.06, 2.06])
        #expect(late.evenness > 0.99 && late.meanDeviation.map { abs($0 - 0.06) < 1e-9 } == true && late.score < 1)
        // Latency compensation.
        #expect(RhythmEvaluator(latency: 0.06).evaluate(pattern, tempo: tempo, taps: [0.06, 1.06, 2.06]).score == 1)
        // Missing and additional strike do not change anything.
        let messy = evaluator.evaluate(pattern, tempo: tempo, taps: [0.01, 0.5, 2.02])
        #expect(messy.beats.map { $0.played != nil } == [true, false, true])
        #expect(messy.extraTaps == 1 && !messy.passed)
        let none = evaluator.evaluate(pattern, tempo: tempo, taps: [])
        #expect(none.score == 0 && none.hitRatio == 0 && none.meanAbsoluteDeviation == nil)
        let empty = evaluator.evaluate(expected: [], taps: [1, 2])
        #expect(!empty.passed && empty.score == 0)
    }
}

@Suite("Chord Flash")
struct ChordFlashTests {
    @Test func vocabulary() {
        #expect(ChordFlashVocabulary.chords(level: 1).map(\.symbol) == ["C", "F", "G"])
        #expect(ChordFlashVocabulary.chords(level: 2).count == 6)
        #expect(ChordFlashVocabulary.chords(level: 3).map(\.symbol).contains("Bb"))
        #expect(ChordFlashVocabulary.chords(level: 4).contains { $0.quality == .dominant7 })
        #expect(ChordFlashVocabulary.chords(level: 5) == ChordFlashVocabulary.chords(level: 4))
        #expect(ChordFlashConfig(level: 5).inversionRequired)
        #expect(ChordFlashConfig(chords: ["Am", "F", "C", "G"]).vocabulary().map(\.symbol) == ["Am", "F", "C", "G"])
    }

    @Test func checkPitchClasses() {
        let c = Chord(root: .c, quality: .major)
        #expect(ChordFlashChecker.check(c, played: [48, 52, 55]).isCorrect)
        #expect(ChordFlashChecker.check(c, played: [64, 67, 72, 76]).isCorrect)  // inversion, doubling
        let missing = ChordFlashChecker.check(c, played: [60, 64])
        #expect(!missing.isCorrect && missing.missing == [7])
        let extra = ChordFlashChecker.check(c, played: [60, 64, 67, 70])
        #expect(!extra.isCorrect && extra.extra == [10])
        #expect(!ChordFlashChecker.check(c, played: []).isCorrect)
        var first = c
        first.inversion = 1
        #expect(ChordFlashChecker.check(first, played: [64, 67, 72], requireInversion: true).isCorrect)
        let wrongBass = ChordFlashChecker.check(first, played: [60, 64, 67], requireInversion: true)
        #expect(!wrongBass.isCorrect && wrongBass.bassCorrect == false)
        let slash = Chord(symbol: "C/G")
        #expect(slash.map { ChordFlashChecker.expectedBass($0) } == 7)
        #expect(ChordFlashTask(chord: first, requireInversion: true).displaySymbol == "C/E")
        #expect(ChordFlashTask(chord: Chord(root: .b, alter: -1, quality: .major), requireInversion: false).displaySymbol == "B♭")
        #expect(ChordFlashTask(chord: Chord(root: .b, quality: .minor), requireInversion: false).displaySymbol == "Bm")
        #expect(ChordFlashTask(chord: Chord(root: .f, alter: 1, quality: .minor), requireInversion: false).displaySymbol == "F♯m")
    }

    @Test func generator() {
        var gen = ChordFlashGenerator(config: ChordFlashConfig(level: 2), seed: 9)
        var last: Chord?
        for _ in 0..<100 {
            guard let t = gen.next() else { Issue.record("empty"); return }
            #expect(t.chord != last)
            last = t.chord
        }
        var inv = ChordFlashGenerator(config: ChordFlashConfig(level: 5), seed: 1)
        let inversions = (0..<50).compactMap { _ in inv.next()?.chord.inversion }
        #expect(inversions.contains { $0 > 0 })
        #expect(throws: CurriculumError.self) {
            try JSONDecoder().decode(ChordFlashConfig.self, from: Data(#"{"level": 9}"#.utf8))
        }
        #expect(throws: CurriculumError.self) {
            try JSONDecoder().decode(ChordFlashConfig.self, from: Data(#"{"chords": ["vi"]}"#.utf8))
        }
    }
}

@Suite("Blattspiel")
struct SightReadingTests {
    @Test func generatedScoresAreValid() {
        for level in SightReadingLevel.levels {
            for seed in 0..<15 {
                var gen = SightReadingGenerator(level: .preset(level), seed: UInt64(seed * 7 + level))
                let score = gen.makeScore()
                let problems = scoreProblems(score)
                #expect(problems.isEmpty, "Level \(level) seed \(seed): \(problems)")
                let l = SightReadingLevel.preset(level)
                #expect(score.measures.count == l.bars)
                #expect(score.staves.count == (l.hands == .both ? 2 : 1))
                // Melody in the hand's tone library and lead-own.
                let melodyStaff = score.staves[0]
                let range = l.hands == .left ? l.leftRange : l.rightRange
                let pitches = melodyStaff.voices[0].events.flatMap(\.notes).map(\.pitch)
                #expect(pitches.allSatisfy { range.contains($0.midi) })
                let scale = Set(SightReadingGenerator.scaleTones(in: range, key: l.key))
                #expect(pitches.allSatisfy { scale.contains($0) })
                // End on the root note.
                #expect(pitches.last?.step == l.key.tonic.step && pitches.last?.alter == l.key.tonic.alter)
            }
        }
    }

    @Test func stepsArePreferred() {
        var gen = SightReadingGenerator(level: .preset(8), seed: 1)
        var steps = 0, total = 0
        for _ in 0..<20 {
            let notes = gen.makeScore().staves[0].voices[0].events.flatMap(\.notes).map(\.pitch.diatonicIndex)
            for (a, b) in zip(notes, notes.dropFirst()) {
                total += 1
                if abs(a - b) <= 1 { steps += 1 }
            }
        }
        #expect(Double(steps) / Double(total) > 0.5)
    }

    @Test func deterministicAndFingered() {
        var a = SightReadingGenerator(level: .preset(1), seed: 77), b = SightReadingGenerator(level: .preset(1), seed: 77)
        #expect(a.makeScore() == b.makeScore())
        var c = SightReadingGenerator(level: .preset(1), seed: 78)
        #expect(a.makeScore() != c.makeScore())
        let s = c.makeScore()
        for n in s.staves[0].voices[0].events.flatMap(\.notes) {
            #expect(n.finger == n.pitch.diatonicIndex - SpelledPitch(.c, octave: 4).diatonicIndex + 1)
        }
        // Key with accidentals: Spelling appropriate (F major → B, not Ais).
        var f = SightReadingGenerator(level: .preset(7), seed: 2)
        let names = f.makeScore().staves[0].voices[0].events.flatMap(\.notes).map(\.pitch)
        #expect(names.allSatisfy { $0.step != .a || $0.alter == 0 })
        #expect(!names.contains { $0.alter > 0 })
    }

    @Test func parameters() throws {
        let p = try JSONDecoder().decode(SightReadingParameters.self, from: Data(#"{"level": 3, "bars": 8, "key": "G"}"#.utf8))
        let l = p.resolved()
        #expect(l.level == 3 && l.bars == 8 && l.key.fifths == 1)
        #expect(throws: CurriculumError.self) {
            try JSONDecoder().decode(SightReadingParameters.self, from: Data(#"{"level": 11}"#.utf8))
        }
        #expect(SightReadingLevel.preset(0).level == 1 && SightReadingLevel.preset(99).level == 10)
    }

    @Test func weeklyCheckSASR() {
        var check = SightReadingCheck(startLevel: 3)
        #expect(check.readingLevel == 2 && check.currentLevel == 3)
        check.record(score: 0.85)  // 3 passed
        check.record(score: 0.9)   // 4 passed
        check.record(score: 0.6)   // 5 failed attempt 1
        check.record(score: 0.8)   // 5 passed (exactly 80%)
        check.record(score: 0.5)   // 6 failed attempt 2
        #expect(!check.isFinished)
        check.record(score: 0.1)   // // 6 failed attempts 3 → End
        #expect(check.isFinished && check.readingLevel == 5 && check.failures == 3)
        check.record(score: 1)     // // After the end, without effect
        #expect(check.history.count == 6)
        var fresh = SightReadingCheck()
        for _ in 0..<3 { fresh.record(score: .nan) }
        #expect(fresh.isFinished && fresh.readingLevel == 0)
        var top = SightReadingCheck(startLevel: 10)
        top.record(score: 1)
        #expect(top.isFinished && top.readingLevel == 10)
    }
}

@Suite("Scales, improvisation, accompaniment")
struct TechniqueAndCreativeTests {
    @Test func scaleEvenness() {
        let even = (0..<8).map { Double($0) * 0.5 }
        let e = ScaleEvaluator.evaluate(onsets: even, notesPerBeat: 1)
        #expect(e.evenness == 1 && e.outliers.isEmpty && e.tempoBPM == 120)
        #expect(e.message.contains("Very even"))
        // C major RH: 1 2 3 1 2 3 4 5 – Stagger each note before the thumb.
        let fingering: [Int?] = [1, 2, 3, 1, 2, 3, 4, 5, 4, 3, 2, 1, 3, 2, 1]
        var onsets: [Double] = [0]
        for i in 0..<(fingering.count - 1) {
            let transition = ScaleEvaluator.thumbTransitions(fingering: fingering).contains(i)
            onsets.append((onsets.last ?? 0) + (transition ? 0.8 : 0.5))
        }
        let t = ScaleEvaluator.evaluate(onsets: onsets, fingering: fingering)
        #expect(ScaleEvaluator.thumbTransitions(fingering: fingering) == [2, 11])
        #expect(t.thumbTransitionProblem && t.outliers.allSatisfy(\.atThumbTransition))
        #expect(t.message.contains("thumb under"))
        let few = ScaleEvaluator.evaluate(onsets: [1, 2])
        #expect(few.evenness == 0 && few.tempoBPM == nil)
        #expect(ScaleEvaluator.evaluate(onsets: []).noteCount == 0)
    }

    @Test func improvisationFeedbackIsFriendly() {
        let none = ImprovisationFeedback.evaluate([], scale: .majorPentatonic, tonicPitchClass: 6)
        #expect(none.noteCount == 0 && none.message.contains("Just start playing"))
        // Only black keys = Fis-Dur pentatonic scale.
        let black = [66, 68, 70, 73, 75, 78, 75, 73, 70, 68, 66, 70]
        let rhythm = [0.0, 0.5, 0.75, 1.5, 2.0, 2.25, 3.5, 4.0, 4.25, 5.0, 6.5, 7.0]
        let notes = zip(black, rhythm).map { PlayedNote(midi: $0, onset: $1) }
        let r = ImprovisationFeedback.evaluate(notes, scale: .majorPentatonic, tonicPitchClass: 6, tempo: 120)
        #expect(r.inScaleShare == 1 && r.rangeSemitones == 12 && r.rhythmicVariety > 0.35)
        #expect(!r.message.contains("wrong") || r.message.contains("“foreign”"))
        // Many notes outside the scale → Invitation, no evaluation.
        let white = (0..<10).map { PlayedNote(midi: 60 + [0, 2, 4, 5, 7][$0 % 5], onset: Double($0) * 0.5) }
        let w = ImprovisationFeedback.evaluate(white, scale: .majorPentatonic, tonicPitchClass: 6, tempo: 120)
        #expect(w.inScaleShare < 0.7 && w.message.contains("try to stick"))
        // Same note lengths.
        let flat = (0..<10).map { PlayedNote(midi: [60, 62, 64, 67, 69, 72][$0 % 6], onset: Double($0) * 0.5) }
        let f = ImprovisationFeedback.evaluate(flat, scale: .majorPentatonic, tonicPitchClass: 0, tempo: 120)
        #expect(f.rhythmicVariety == 0 && f.message.contains("long and short"))
        // Glossary: English technical terms, scale with root note, a text source for the app
        // and package.
        #expect(f.message.contains("note values"))
        #expect(w.message.contains("F♯ major pentatonic Scale"), "\(w.message)")
        #expect(ImprovisationFeedback.message(for: w, scaleName: "G♭ major pentatonic Scale") == w.message
            .replacingOccurrences(of: "F♯ major pentatonic Scale", with: "G♭ major pentatonic Scale"))
    }

    @Test func accompanimentScores() throws {
        for pattern in AccompanimentPattern.allCases {
            let score = try AccompanimentGenerator.score(progression: ["I V vi IV"], key: "C", pattern: pattern, bars: 8)
            #expect(scoreProblems(score).isEmpty, "\(pattern): \(scoreProblems(score))")
            #expect(score.measures.count == 8)
            #expect(score.initialTime == pattern.defaultTime)
            let notes = score.staves[0].voices[0].events.flatMap(\.notes)
            #expect(notes.allSatisfy { AccompanimentGenerator.range.contains($0.pitch.midi) && $0.hand == .left })
            let symbols = score.staves[0].voices[0].events.compactMap(\.chordSymbol)
            #expect(symbols == ["C", "G", "Am", "F", "C", "G", "Am", "F"])
        }
        #expect(throws: AccompanimentError.self) { try AccompanimentGenerator.score(progression: [], key: "C", pattern: .halfBlock, bars: 4) }
        #expect(throws: AccompanimentError.self) { try AccompanimentGenerator.score(progression: ["C", "Q"], key: "C", pattern: .halfBlock, bars: 4) }
        #expect(throws: AccompanimentError.self) { try AccompanimentGenerator.score(progression: ["C"], key: "X", pattern: .halfBlock, bars: 4) }
        #expect(throws: AccompanimentError.self) { try AccompanimentGenerator.score(progression: ["C"], key: "C", pattern: .halfBlock, bars: 0) }
        let msg = AccompanimentError.unknownChord("Q").errorDescription ?? ""
        #expect(msg.contains("“Q”"))
    }

    @Test func voiceLeadingIsSmooth() throws {
        let score = try AccompanimentGenerator.score(progression: ["C F G C"], key: "C", pattern: .wholeBlock, bars: 4)
        let chords = score.staves[0].voices[0].events.map { $0.notes.map(\.pitch.midi).sorted() }
        #expect(chords[0] == [48, 52, 55])  // // Basic position around C3
        #expect(chords[1] == [48, 53, 57])  // F in 2nd inversion: C stays in place
        for (a, b) in zip(chords, chords.dropFirst()) {
            #expect((b.last ?? 0) - (b.first ?? 0) <= 12)  // close position
            let movement = zip(a, b).map { abs($0 - $1) }.reduce(0, +)
            #expect(movement <= 6, "\(a) → \(b)")  // // F → G: each close position moves by 6 half steps
        }
        // The waltz is always in 3/4 time, in D minor with stages.
        let waltz = try AccompanimentGenerator.score(progression: ["i", "iv", "V7", "i"], key: "Am", pattern: .waltz, bars: 4)
        #expect(waltz.initialTime == TimeSignature(3, 4) && scoreProblems(waltz).isEmpty)
        #expect(waltz.staves[0].voices[0].events.compactMap(\.chordSymbol) == ["Am", "Dm", "E7", "Am"])
        // The bass note is below the chord.
        let root = try AccompanimentGenerator.score(progression: ["C/E", "F", "G7"], key: "C", pattern: .rootPlusChord, bars: 3)
        let events = root.staves[0].voices[0].events
        #expect(events[0].notes.map(\.pitch.midi) == [40])  // // E2 as the base tone
        #expect((events[1].notes.map(\.pitch.midi).min() ?? 0) > 40)
        #expect(scoreProblems(try AccompanimentGenerator.score(progression: ["C G"], key: "C", pattern: .arpeggio, bars: 2, time: TimeSignature(6, 8))).isEmpty)
    }
}
