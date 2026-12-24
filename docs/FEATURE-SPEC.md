# Feature specification

What the app does and by which rules. Reasons are in [DECISIONS.md](DECISIONS.md), the content of the lessons in
[LEARNING-PATH.md](LEARNING-PATH.md). 🧪 marks experimental features. The section numbers are stable because code comments
refer to them.

## 0. Principles

1. **Listening with prior knowledge:** the app almost always knows what should be played and compares against it. Free
   recognition is only used in the Workshop.
2. **Reading notes from the beginning**, with aids that are removed step by step. Falling notes are an additional view.
3. **Pitch, timing and duration are evaluated separately.**
4. **Feedback that teaches:** after each run at most two concrete hints with a remedy.
5. **Never lost:** there is always one recommended next step.
6. **Honest:** the app says what it cannot judge (dynamics, posture, tone) and when it was not sure what it heard.
7. **Calm:** no flood of popups, no leaderboards.

## 1. Areas

| Area | Content | Shortcut |
|---|---|---|
| **Today** | daily plan, next step, weekly goal | ⌘1 |
| **Path** | stages as a map, lessons, final pieces | ⌘2 |
| **Library** | included pieces, own imports, popular songs, repertoire | ⌘3 |
| **Training** | games and exercises | ⌘4 |
| **Workshop** | record, edit, import, export | ⌘5 |
| **Progress** | statistics, recordings, weekly performance | ⌘6 |
| **Setup** | keyboard assistant, audio and calibration, diagnostics | ⌘7 |

Settings have their own window (⌘,). Lessons, player and games use the whole app window.

## 2. Setup

- **First launch** (repeatable at any time): what the app can and cannot do → input (microphone or cable) → microphone
  permission → keyboard assistant ([KEYBOARD.md](KEYBOARD.md) §3) → short calibration → posture → start from the beginning
  or with a skip test.
- **Calibration:** noise floor, playing level, listening test (tuning, transposition, octave), latency, and optionally the
  sound of all 61 keys as templates.
- **Audio:** input and output independent of the system, monitoring only with headphones, warning for Bluetooth output.
- **Diagnostics:** guided test sequences are recorded, evaluated and can be exported as a ZIP.

## 3. Note recognition

| Topic | Rule |
|---|---|
| Pipeline | Basic Pitch (Core ML, GPU), sliding 2 s window → online tracker → comparison; about 105–110 ms |
| Second stage | comparison of every strike with the sound templates of the 61 keys |
| Thresholds | expected notes from 0.3, unexpected from 0.6–0.7; overtones and sub-octaves are not mistakes |
| Bass | below C3, “one octave higher” counts in microphone mode; not in cable mode |
| Chords | a set of notes within a time window; if unsure, the app asks to play again |
| Timing | time stamps, corrected by the measured latency; tolerances get narrower from stage to stage |
| Own sound | what the app plays itself is masked |
| Privacy | audio is processed locally; recordings only when the user starts one |

## 4. Learning path

- Nine stages (0–8), each with a final piece, and six strands: reading, rhythm, technique, ear, harmony, creativity.
- The next lesson opens with ★, the next stage with ★★ in the final piece. A skip test allows jumping ahead; nothing is
  locked for good.
- Building blocks of a lesson: explanation → listen and watch → find the keys (wait mode) → in time (tempo mode) → apply →
  result.
- **Stars, wait mode** (only the notes of the first attempt count): ★ 85%, ★★ 90%, ★★★ 96%.
- **Stars, tempo mode:** ★ 90% of the notes; ★★ also 80% in time at 80% of the target tempo or at the start tempo given by
  the lesson; ★★★ 96% of the notes and 90% in time at the target tempo.
- **Overnight check:** a lesson is consolidated when it reaches ★★ again on a later day without practicing first.
- **Review:** facts as cards with an FSRS-like schedule, pieces and lessons after 1, 3, 7, 14 and 30 days.

## 5. Player

| Feature | Rule |
|---|---|
| View | score, falling notes or both (⌘D) |
| Keyboard | 61 keys, next key marked, optional fingering, heard keys in gray |
| Ladder of aids | A key lights up + fingering + note name · B fingering + note name · C fingering at new places · D score only |
| Wait mode | waits for the right step; the first attempt counts |
| Tempo mode | running position, metronome, count-in of one measure (two in stages 0–1) |
| Run-through mode | tempo mode through the whole piece without stopping |
| Hands | right, left, both; the app can play the other hand quietly |
| Tempo | 25–125%; auto tempo +5% after a clean loop, −5% after a weak one |
| Loop, sections | by measures; pieces are divided into sections of 2–4 measures |
| Guided practice | per section: each hand alone → both slowly → target tempo → chain the sections |
| Easier | melody only, one hand, melody + bass, chords, fewer notes |
| Death Mode | a wrong key returns to the beginning; only in free practice |

## 6. Feedback

- **While playing:** quiet colors, no error sound; ‹ early, › late.
- **Afterwards:** stars or medal, three bars (pitch, timing, duration), mistakes per measure and one or two hints, e.g. “In
  measure 3 the E came too early twice. Practice measures 3–4 in a loop at 70%.”
- The rules look for causes: change of position, always the same note, timing at the thumb crossing, fatigue.

## 7. Library and medals

- Included pieces are in the public domain. Every entry names source, license, stage, difficulty and variants. The page
  “Popular Songs” suggests from which stage a song is realistic; protected songs contain no notes and lead to the import.
- **Bronze:** all sections with ★★. **Silver:** run-through with at least 90% at full tempo. **Gold:** Silver plus overnight
  check and at least 96%. Gold pieces join the repertoire and are suggested for a refresh.
- Imports are checked for measure totals, key and the range of 61 keys, and are shifted by octaves if necessary.

## 8. Training

### 8.1 Note Flash
Play the shown note as fast as possible. Modes: 20 s, 60 s, 5 min, endless with three lives, Zen without points. Clef,
accidentals and range can be chosen. Intervals and patterns are additional modes. Difficult notes come up more often.

### 8.2 Ear Training
High or low → play a note with a reference → without a reference → intervals → major or minor → echo melodies.

### 8.3 Rhythm
Listen and play back, or read a rhythm on one key. The patterns grow from quarter notes to sixteenth notes. Long notes must
be held.

### 8.4 Chord Flash
Play the shown chord. The octave does not matter; inversions are optional. The vocabulary grows from C, F, G to seventh
chords.

### 8.5 Sight-Reading
Exercises are generated locally without limit: look ahead, then play once without stopping. The weekly check adapts its
difficulty and gives a reading level.

### 8.6 Scales & Technique
Five-note patterns, scales, arpeggios, thumb under, legato and staccato. The app measures evenness and marks outliers at
the thumb crossings.

### 8.7 Improvisation
Black keys → C pentatonic → blues scale → over a chord progression, also as call and response. There is no right or wrong,
only hints about notes and rhythm.

### 8.8 Accompaniment Builder
Choose chord progression, key, pattern and tempo, then play along. Chord changes and notes are evaluated.

## 9. Workshop

- **Record:** optional metronome, live display; after stopping, the whole recording is recognized again offline, quantized
  and shown as a score.
- **Edit:** select, move, lengthen, delete, insert notes; step input with the keyboard; key, time signature, tempo, chord
  symbols, fingering; undo and redo.
- **Export:** MIDI, MusicXML, PDF. **Import:** MusicXML, MXL, MIDI, TNT, PDF, images. Finished pieces can be saved to the
  library.

## 10. Import from images and PDF 🧪

1. Drop files, choose them or paste them (several pages are possible).
2. Quality check: the app says if the image is too small or blurry.
3. Recognition runs locally in the background and can be canceled.
4. Review: overlay on the original, comparison per measure, automatic checks, listening, simple corrections.
5. Saved as an own piece with all practice functions, marked as “recognized, not checked” or “checked”.

Import only sheet music you are allowed to use. Quality and limits: [PROTOTYPE-OMR.md](PROTOTYPE-OMR.md).

## 11. Daily plan

- **5 minutes:** one lesson and a short section of a piece.
- **30 minutes:** warm-up (2), learning path with up to three lessons (15), short training (5), piece (8).
- Due reviews and weak keys are considered. Single blocks can be swapped. The goal is a number of practice days per week.

## 12. Progress

Practice time, skills per strand, development over weeks, error rate per key, results of the games, repertoire, recordings
and a weekly performance to compare with the previous week.

## 13. Body and health

Explanations are drawn as animations in code and respect “Reduce motion”. A quiet break reminder appears after 25 minutes, a
clear one after 60. The app warns about a sharp rise in weekly practice time. The button “Something hurts” ends the session.

## 14. Motivation

XP and levels for active practice time, stars and medals for skill, a weekly streak with one joker every four weeks, badges
for real milestones. No daily streak, no punishment, no leaderboards.

## 15. Data and privacy

- The app runs in a sandbox **without network permission**. All data stays on the Mac.
- **Backup:** one ZIP with all profiles, scores, recordings and calibration; also automatically once a day to a hidden folder
  in Documents (the last seven are kept) and before every update. Restore: [RESTORE.md](RESTORE.md).
- **Profiles:** up to five, each with its own progress, scores and recordings. Calibration and audio settings are shared.
  Before resetting or deleting a profile, the app makes a safety copy.

## 16. Not included

| Topic | Reason |
|---|---|
| Pedal lessons | the PSR-F52 has no jack for a pedal |
| Rating of dynamics | the keyboard has no touch response |
| Notes of protected songs | copyright; import your own legally obtained sheet music |
| Checking posture with the camera | possible later |
