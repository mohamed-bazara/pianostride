# Glossary: one word per thing

The whole app is in English: interface, lesson texts, feedback, games, code and documentation. This file fixes which
term is used for what, so that a learner never meets two words for the same thing.

## Rules

1. **American terms:** quarter note (not crotchet), measure (not bar), staff (not stave).
2. **Spelling in running text:** technical terms are lowercase like any other noun, e.g. “play the chord C major with
   your right hand”. Titles, buttons and labels use title case, e.g. “Quarter Rest”.
3. **Note names:**
   - Letters C D E F G A B.
   - Accidentals with ♯ and ♭, e.g. C♯, E♭, B♭.
   - Octaves in scientific numbering: C4 = middle C (MIDI 60).
4. **Yamaha numbering** (one octave lower, middle C = “C3”) appears only as a labeled addition where the keyboard
   itself is meant, e.g. “middle C (C4) – C3 in the Yamaha manual” or “B5 (Yamaha: B4)”. Never name a key in Yamaha
   numbering alone.
5. **Button labels of the PSR-F52** exactly as they are printed on the device: VOICE, STYLE, TEMPO, METRONOME, DUO,
   TRANSPOSE and so on.
6. **“Bar”** is allowed only in fixed terms: bar line, 12-bar blues.

## Names inside the app

| Thing | Name |
|---|---|
| Areas | Today, Path, Library, Training, Workshop, Progress, Setup |
| Games | Note Flash, Ear Training, Rhythm, Chord Flash, Sight-Reading, Scales & Technique, Improvisation, Accompaniment Builder |
| Section of the learning path | stage (0–8) |
| Difficulty inside a game, and XP | level |
| Way to skip a stage | skip test |
| Check on a later day | overnight check |
| Weekly sight-reading test | weekly check |
| Weekly recording | weekly performance |
| Copy made before an update | backup before an update |
| Copy made before resetting or deleting | safety copy |

## Decisions

- **Five-note positions:** “C position”, “G position” and so on. Not: pentascale, five-finger pattern.
- **Orientation notes:** “landmark notes” (not anchor notes): treble G, bass F, middle C.
- **Intervals:** full names come from `Interval.displayName`, e.g. “Major Third”, “Perfect Fifth”. For the bare size in
  lesson texts the short forms are used: 2nd, 3rd, 5th.
- **Chord progression**, not chord sequence.
- **Strands** have the same names everywhere (Path, Training, Progress); `Strand.displayName` is authoritative.
- **Simplification levels** have the same names everywhere (player, library); the name from MusicCore is authoritative.

## Terms

| Term | Not | Note |
|---|---|---|
| half step / whole step | semitone, tone | |
| octave, interval, scale, key | | |
| major / minor | | “C major”, “A minor” |
| root (of a chord), tonic (of a key) | | |
| chord, triad | | |
| root position, 1st / 2nd inversion | | |
| broken chord, arpeggio | | |
| chord symbol | | “Am”, “G7” |
| tonic / subdominant / dominant | | I / IV / V |
| cadence | | |
| staff, grand staff | stave | |
| line, space, ledger line | leger line | |
| treble clef, bass clef | | |
| measure, bar line, final bar line | bar | |
| time signature, 4/4 time | meter | |
| beat | pulse | |
| pickup | upbeat, anacrusis | |
| repeat sign | | |
| note value | | |
| whole / half / quarter / eighth / sixteenth note | semibreve, minim, crotchet, quaver | |
| rest, quarter rest | | “break” for a pause from practicing |
| dotted | | “dotted half note” |
| tie / slur | | |
| key signature | | |
| accidental, sharp, flat, natural | | |
| tempo, metronome, count-in | | |
| dynamics, forte / piano | | |
| legato / staccato | | |
| fingering, thumb under | | |
| melody, accompaniment, rhythm | | |
| note reading, sight-reading | prima vista | |
| ear training | | |
| sustain pedal | | |
| Voice, Style | | sound and automatic accompaniment of the keyboard |
| transpose | | |

## In the code

- **Note names:** `PitchNaming.international` is the default. The app shows note names only through
  `PitchLabel.name(_:)` or `PitchNaming`, never through tables of its own.
- **Keys:** `KeySignature.displayName` returns e.g. “C major”, “A minor”.
- **Lesson texts** live in `Sources/Content/Resources/Curriculum/*.json` and follow this glossary; a test checks that.
