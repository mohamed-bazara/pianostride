import Testing
import Foundation
@testable import MusicCore

private func kinds(_ r: ValidationReport) -> Set<ValidationIssue.Kind> { Set(r.issues.map(\.kind)) }

@Suite("Validation: clean pieces")
struct ValidationCleanTests {
    @Test func simpleTwoHandPieceIsVerified() {
        let score = TB.score("E4/4 E4/4 F4/4 G4/4 | G4/4 F4/4 E4/4 D4/4 | C4/4 C4/4 D4/4 E4/4 | E4/4. D4/8 D4/2",
                             lh: "C3/1 | G2/1 | C3/1 | G2/2 C3/2")
        let r = ScoreValidator.validate(score)
        #expect(r.issues.isEmpty, "\(r.issues)")
        #expect(r.isValid && r.isAutomaticallyVerified && r.fitsKeyboard)
        #expect(r.noteRange == 43...67)
        #expect(r.summary.hasPrefix("Checked automatically: nothing unusual."))
        #expect(r.summary.contains("fits the 61 keys"))
    }

    @Test func pickupAndShortLastMeasure() {
        // 3/4 with a quarter-time signature; the closing measure complements the pickup.
        let score = TB.score("G4/4 | C5/4 E5/4 G5/4 | E5/4 C5/4 G4/4 | C5/2",
                             lh: "r/4 | C3/2. | G2/2. | C3/2",
                             time: TimeSignature(3, 4), pickup: Fraction(1, 4), lastMeasure: Fraction(2, 4))
        let r = ScoreValidator.validate(score)
        #expect(r.issues.isEmpty, "\(r.issues)")
        #expect(r.isAutomaticallyVerified)
    }

    @Test func shortenedMiddleMeasureIsOnlyInfo() {
        var score = TB.score("C4/1 | D4/2 | E4/1", measures: 3)
        score.measures[1].actualDuration = Fraction(1, 2)
        score.measures[2].offset = Fraction(3, 2)
        score.staves[0].voices[0].events[2].offset = Fraction(3, 2)
        let r = ScoreValidator.validate(score)
        #expect(r.isAutomaticallyVerified)
        #expect(r.issues(of: .invalidMeasureLayout).map(\.severity) == [.info])
    }

    @Test func tripletsFillTheMeasure() {
        let score = TB.score("C4/8t D4/8t E4/8t F4/8t G4/8t A4/8t B4/4t C5/4t D5/4t")
        let r = ScoreValidator.validate(score)
        #expect(r.issues.isEmpty, "\(r.issues)")
    }

    @Test func tieAcrossBarlineIsFine() {
        let score = TB.score("C4/2 E4/2~ | E4/2 D4/2")
        let r = ScoreValidator.validate(score)
        #expect(r.issues.isEmpty, "\(r.issues)")
    }

    @Test func secondVoiceWithInvisibleRests() {
        let score = TB.score("E5/2 D5/2 | C5/1", rh2: "x/2 G4/2 | x/1")
        #expect(ScoreValidator.validate(score).isAutomaticallyVerified)
        // The second voice may omit entire measures.
        let partial = TB.score("E5/2 D5/2 | C5/1", rh2: "C4/1")
        #expect(ScoreValidator.validate(partial).isAutomaticallyVerified)
    }

    @Test func keysWithManyAccidentals() {
        // H-Major (5 flats) and D-Major (5 sharps), correctly notated: no key warning.
        let bMajor = TB.score("B3/4 C#4/4 D#4/4 E4/4 | F#4/4 G#4/4 A#4/4 B4/4 | F#4/4 D#4/4 B3/2",
                              key: KeySignature(fifths: 5))
        #expect(ScoreValidator.validate(bMajor).issues(of: .keyMismatch).isEmpty)
        let dbMajor = TB.score("Db4/4 Eb4/4 F4/4 Gb4/4 | Ab4/4 Bb4/4 C5/4 Db5/4 | Ab4/4 F4/4 Db4/2",
                               key: KeySignature(fifths: -5))
        let r = ScoreValidator.validate(dbMajor)
        #expect(r.issues(of: .keyMismatch).isEmpty)
        #expect(r.isAutomaticallyVerified, "\(r.issues)")
        // A minor with the leading tone G♯ belongs to the scale.
        let aMinor = TB.score("A4/4 B4/4 C5/4 D5/4 | E5/4 G#4/4 A4/2 | E4/4 G#4/4 B4/4 G#4/4 | A4/1",
                              key: KeySignature(fifths: 0, mode: .minor))
        #expect(ScoreValidator.validate(aMinor).issues(of: .keyMismatch).isEmpty)
    }
}

@Suite("Validation: errors and warnings")
struct ValidationProblemTests {
    @Test func emptyScores() {
        let noMeasures = Score(title: "empty", measures: [], staves: [], tempos: [])
        let r = ScoreValidator.validate(noMeasures)
        #expect(!r.isValid)
        #expect(r.issues(of: .emptyScore).contains { $0.severity == .error })
        #expect(r.noteRange == nil && r.fitsKeyboard)
        #expect(r.summary.contains("No notes present"))

        let rests = ScoreValidator.validate(Score.empty(title: "Breaks", measures: 2))
        #expect(rests.isValid)  // structurally fine …
        #expect(!rests.isAutomaticallyVerified)  // // ... but not "tested" without notes
        #expect(rests.issues(of: .emptyStaff).count == 2)
        #expect(rests.issues(of: .emptyScore).first?.severity == .warning)
    }

    @Test func emptyStaffIsOnlyInfo() {
        let score = TB.score("C4/1", lh: "r/1")
        let r = ScoreValidator.validate(score)
        #expect(r.isAutomaticallyVerified)
        #expect(r.issues(of: .emptyStaff).count == 1)
        #expect(r.summary.contains("1 note"))
    }

    @Test func underfullMeasure() {
        let score = TB.score("C4/4 D4/4 E4/4 | C4/1", measures: 2)
        // The voice ends after 3/4, but the second measure begins at 1 – shift events.
        var s = score
        s.staves[0].voices[0].events[3].offset = Fraction(1)
        let r = ScoreValidator.validate(s)
        #expect(!r.isValid)
        let issue = r.issues(of: .measureUnderfull).first
        #expect(issue?.measureIndex == 0)
        #expect(issue?.message.contains("1/4 missing") == true)
        #expect(r.summary.hasPrefix("Not verified automatically: 1 error"))
    }

    @Test func gapInSecondVoiceIsWarning() {
        var score = TB.score("E5/2 D5/2", rh2: "G4/4")
        score.staves[0].voices[1].events.append(VoiceEvent(id: 600, offset: Fraction(3, 4), value: .quarter,
                                                          notes: [NoteHead(TB.p("F4"))]))
        let r = ScoreValidator.validate(score)
        #expect(r.isValid)
        #expect(r.issues(of: .measureUnderfull).map(\.severity) == [.warning])
        #expect(r.issues(of: .measureUnderfull).first?.voiceIndex == 1)
    }

    @Test func noteCrossingBarline() {
        let score = TB.score("C4/4 D4/4 E4/4 F4/2 | E4/2.", measures: 2)
        let r = ScoreValidator.validate(score)
        let issue = r.issues(of: .crossesBarline).first
        #expect(issue?.severity == .error)
        #expect(issue?.eventID == 4)
        #expect(issue?.message.contains("bar line") == true)
    }

    @Test func overlappingEvents() {
        var score = TB.score("C4/2 E4/2")
        score.staves[0].voices[0].events.append(VoiceEvent(id: 99, offset: Fraction(1, 4), value: .quarter,
                                                          notes: [NoteHead(TB.p("D4"))]))
        let r = ScoreValidator.validate(score)
        #expect(r.issues(of: .overlappingEvents).first?.eventID == 99)
        #expect(r.issues(of: .unsortedEvents).count == 1)
        #expect(!r.isValid)
    }

    @Test func noteBeyondScoreEnd() {
        var score = TB.score("C4/1")
        score.staves[0].voices[0].events.append(VoiceEvent(id: 7, offset: Fraction(1), value: .quarter,
                                                          notes: [NoteHead(TB.p("D4"))]))
        #expect(ScoreValidator.validate(score).issues(of: .eventOutsideScore).count == 1)
    }

    @Test func danglingAndOrphanTies() {
        // Tie to a different pitch.
        var score = TB.score("C4/2~ D4/2")
        var r = ScoreValidator.validate(score)
        #expect(r.issues(of: .danglingTie).count == 1)
        #expect(!r.isAutomaticallyVerified)
        // Arch to the end.
        score = TB.score("C4/2 D4/2~")
        #expect(ScoreValidator.validate(score).issues(of: .danglingTie).count == 1)
        // Following note without the end of a tie.
        score = TB.score("C4/2~ C4/2")
        score.staves[0].voices[0].events[1].notes[0].tieStop = false
        r = ScoreValidator.validate(score)
        #expect(r.issues(of: .danglingTie).first?.message.contains("tie end") == true)
        // Arc end without beginning.
        score = TB.score("C4/2 C4/2")
        score.staves[0].voices[0].events[1].notes[0].tieStop = true
        #expect(ScoreValidator.validate(score).issues(of: .tieWithoutStart).count == 1)
    }

    @Test func tieAcrossVoicesIsInfo() {
        var score = TB.score("C5/2~ x/2", rh2: "x/2 C5/2")
        score.staves[0].voices[1].events[1].notes[0].tieStop = true
        let r = ScoreValidator.validate(score)
        #expect(r.issues(of: .tieAcrossVoices).map(\.severity) == [.info])
        #expect(r.issues(of: .danglingTie).isEmpty && r.issues(of: .tieWithoutStart).isEmpty)
    }

    @Test func outOfKeyboardRange() {
        let score = TB.score("C4/4 D4/4 E4/4 F4/4", lh: "A1/1")
        let r = ScoreValidator.validate(score)
        #expect(!r.fitsKeyboard)
        #expect(r.isValid)
        let issue = r.issues(of: .outOfRange).first
        #expect(issue?.severity == .warning)
        #expect(issue?.message.contains("A1") == true)
        #expect(r.summary.contains("doesn't fit the 61 keys"))
        // It fits with a larger keyboard.
        #expect(ScoreValidator.validate(score, keyboard: 21...108).fitsKeyboard)
    }

    @Test func keyMismatchSuggestsBetterKey() {
        // G major melody (many Fs) notated without prior indication.
        let score = TB.score("G4/4 A4/4 B4/4 F#4/4 | G4/4 F#4/4 E4/4 D4/4 | F#4/4 A4/4 F#4/4 D4/4 | G4/1",
                             lh: "G2/1 | D3/1 | D3/1 | G2/1")
        let r = ScoreValidator.validate(score)
        let issue = r.issues(of: .keyMismatch).first
        #expect(issue?.severity == .warning)
        #expect(issue?.message.hasPrefix("Check the key") == true)
        #expect(issue?.suggestedKey == KeySignature(fifths: 1))
        #expect(r.suggestedKey == KeySignature(fifths: 1))
        #expect(r.summary.contains("Check the key (suggestion: G major)"))
    }

    @Test func modeMismatchIsInfo() {
        // Piece in A minor whose score says C major, ends on A.
        let score = TB.score("A4/4 C5/4 E5/4 C5/4 | A4/4 B4/4 C5/4 B4/4 | A4/4 E4/4 A4/4 C5/4 | A4/1",
                             lh: "A2/1 | E3/1 | A2/1 | A2/1")
        let r = ScoreValidator.validate(score)
        #expect(r.issues(of: .keyMismatch).isEmpty)
        let mode = r.issues(of: .modeMismatch).first
        #expect(mode?.severity == .info)
        #expect(mode?.suggestedKey == KeySignature(fifths: 0, mode: .minor))
    }

    @Test func outliers() {
        let leap = TB.score("C3/4 E5/4 C4/2")
        #expect(ScoreValidator.validate(leap).issues(of: .largeLeap).first?.eventID == 2)
        // Changing chords with a common bass is not a leap.
        let chords = TB.score("C3+C6/2 C3/2")
        #expect(ScoreValidator.validate(chords).issues(of: .largeLeap).isEmpty)

        let span = TB.score("C4+F5/1")
        #expect(ScoreValidator.validate(span).issues(of: .wideSpan).count == 1)
        let tenth = TB.score("C4+E5/1")  // // Large decimals are still allowed
        #expect(ScoreValidator.validate(tenth).issues(of: .wideSpan).isEmpty)

        let tiny = TB.score("C4/64 D4/64 E4/32 F4/16 G4/8 A4/4 B4/2")
        let tinyIssues = ScoreValidator.validate(tiny).issues(of: .tinyValue)
        #expect(tinyIssues.map(\.eventID) == [1, 2])
    }

    @Test func implausibleTempos() {
        #expect(ScoreValidator.validate(TB.score("C4/1", bpm: 20)).issues(of: .implausibleTempo).first?.severity == .warning)
        #expect(ScoreValidator.validate(TB.score("C4/1", bpm: 300)).issues(of: .implausibleTempo).count == 1)
        #expect(ScoreValidator.validate(TB.score("C4/1", bpm: 240)).issues(of: .implausibleTempo).isEmpty)
        #expect(ScoreValidator.validate(TB.score("C4/1", bpm: 0)).issues(of: .implausibleTempo).first?.severity == .error)
        var noTempo = TB.score("C4/1")
        noTempo.tempos = []
        #expect(ScoreValidator.validate(noTempo).issues(of: .missingTempo).first?.severity == .info)
    }

    @Test func duplicateNotesAndIDs() {
        let dup = TB.score("C4+E4+C4/1")
        let issue = ScoreValidator.validate(dup).issues(of: .duplicateNote).first
        #expect(issue?.message.contains("twice") == true)
        var ids = TB.score("C4/2 D4/2")
        ids.staves[0].voices[0].events[1].id = 1
        #expect(ScoreValidator.validate(ids).issues(of: .duplicateEventID).first?.severity == .error)
    }

    @Test func brokenDataDoesNotCrash() {
        var score = TB.score("C4/2 D4/2")
        score.staves[0].voices[0].events[0].value.tuplet = Tuplet(actual: 0, normal: 0)
        score.staves[0].voices[0].events[1].notes[0].finger = 7
        let r = ScoreValidator.validate(score)
        #expect(r.issues(of: .invalidNoteValue).count == 1)
        #expect(r.issues(of: .invalidFinger).count == 1)
        #expect(!r.isValid)

        var badTime = TB.score("C4/1")
        badTime.measures[0].time = TimeSignature(4, 0)
        let t = ScoreValidator.validate(badTime)
        #expect(t.issues(of: .invalidTimeSignature).first?.severity == .error)
        #expect(t.issues(of: .measureUnderfull).isEmpty)  // // No subsequent errors

        var misplaced = TB.score("C4/1 | D4/1")
        misplaced.measures[1].offset = Fraction(3, 4)
        #expect(ScoreValidator.validate(misplaced).issues(of: .invalidMeasureLayout).first?.severity == .error)
    }

    @Test func issuesAreSortedBySeverity() {
        var score = TB.score("C4/4 D4/4 E4/4 F4/2 | C1/2.", measures: 2, bpm: 300)
        score.staves[0].voices[0].events[0].notes.append(NoteHead(TB.p("C4")))
        let r = ScoreValidator.validate(score)
        let severities = r.issues.map(\.severity)
        #expect(severities == severities.sorted(by: >))
        #expect(r.issues.map(\.id) == Array(0..<r.issues.count))
        #expect(kinds(r).isSuperset(of: [.crossesBarline, .outOfRange, .implausibleTempo, .duplicateNote]))
        #expect(r.issues(inMeasure: 0).contains { $0.kind == .duplicateNote })
    }
}
