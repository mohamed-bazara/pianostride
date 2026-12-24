# Learning path – from the first note to advanced

Features: [FEATURE-SPEC.md](FEATURE-SPEC.md) §4. A test compares the titles, guide times, help levels and strands in this
file with the lessons in the app.

## 1. Principles

- **One path, six strands.** Every stage has lessons in a fixed order. Every lesson contributes to one or more strands:
  - 📖 **Note Reading**
  - 🥁 **Rhythm**
  - ✋ **Technique**
  - 👂 **Ear Training**
  - 🎹 **Chords & Accompaniment**
  - ✨ **Creativity** (improvisation, composition)
- **New things in blocks, old things mixed:** new content comes one small thing at a time. Review runs mixed through the
  daily plan.
- **Reading model “landmark + distance + pattern”:**
  - Landmark notes: middle C first, then treble G and bass F, later treble C, bass C, high G, low F.
  - Distance: every new note is introduced as a step or skip from a landmark note.
  - Pattern: triads and five-note groups as units.
- **Help ladder:** A (key lights up + fingering + note name) → B → C → D (notation only). For the default per stage see
  the table. Checks are one level stricter.
- **Tolerances grow with you:** timing, chord spread and error thresholds get stricter from stage to stage
  (`JudgeParameters.forLevel`, `TimingWindows.forLevel`).
- **Finishing a lesson:** ★ / ★★ / ★★★ (FEATURE-SPEC §4). **Finishing a stage:** final piece ★★ + reading check +
  overnight check.
- **Range:** everything lies within C2–C7 (61 keys).
- **Middle C:** the app says “middle C (C4)” and adds that the keyboard calls it C3 (Yamaha numbering).
- **Times** are guide values for 4–6 practice days of 15–30 minutes a week. The criteria count, not the calendar.

| Stage | Title | Guide time | Default help level | Final piece |
|---|---|---|---|---|
| 0 | Getting Started | Weeks 1–2 | A | “Hot Cross Buns” on black keys (trad.) + “All Cs in Tempo” |
| 1 | Right Hand: C Position and First Notes | Month 1 | A → B | **Ode to Joy** (RH, Beethoven) |
| 2 | Expanding the Right Hand | Month 2 | B | **Happy Birthday** (RH, 3/4, pickup; Mildred Hill, public domain) |
| 3 | Left Hand & Grand Staff | Months 2–4 | B → C | **When the Saints Go Marching In** (both hands, trad.) |
| 4 | First Chords & Accompaniment | Months 4–7 | C | **Amazing Grace** (melody + chords, trad.) + accompaniment project I–V–vi–IV |
| 5 | Scales, Inversions, Syncopation | Months 7–12 | C → D | **Für Elise – opening theme with both hands** (Beethoven) |
| 6 | Two-Hand Patterns, Calm Piano Pieces | Months 12–18 | D | **Canon in D** (Pachelbel, simplified) |
| 7 | Intermediate | Months 18–24 | D | **The Entertainer** (Joplin, simplified) |
| 8 | Advanced | from year 2 | D | **Für Elise, complete** / **William Tell – Galop** / **The Entertainer** (close to the original) |

## 2. Stages and lessons

Lesson IDs: `s<stage>.<no.>`. Columns: goal (what you can do afterwards) · content and exercises · strands.

### Stage 0 – Getting Started

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s0.1 | Welcome to the Keyboard | Your keyboard is set up and the app can hear you | seat and key height (animation), keyboard assistant, “play any key” → “heard” display | ✋ |
| s0.2 | Black Keys in Groups | You can reliably find the groups of two and three | play all groups of two from left to right, then all groups of three (wait mode, on-screen keyboard) | 📖 ✋ |
| s0.3 | Finding C | You can find every C, and middle C | “C is to the left of the group of two”; all 6 Cs upward; find middle C (Yamaha C3); quiz “Where is middle C?” | 📖 |
| s0.4 | Finger Numbers & Hand Shape | You know fingers 1–5 on both hands and play with a natural hand shape | animation “let your arm hang”; RH 1-2-3-4-5 on C4–G4, LH 5-4-3-2-1 on C3–G3 (without rhythm) | ✋ |
| s0.5 | The Beat | You play evenly with the metronome | quarter notes on middle C at 60 bpm; “long–short” (ta–a / ta) by ear, still without notation | 🥁 |
| s0.6 | High and Low | You hear the direction and play up or down | hear high/low; step or skip; direction arrows → play upward/downward | 👂 📖 |
| s0.7 | Playing on Black Keys | You play your first own music | call and response on the black keys (pentatonic) over a calm accompaniment by the app | ✨ 👂 |
| s0.8 | **Stage 0 Finale** | You play all Cs in tempo and “Hot Cross Buns” on the black keys | “All Cs in Tempo” (tempo mode) + “Hot Cross Buns” on A♯–G♯–F♯ by ear and after a demo | all |

### Stage 1 – Right Hand: C Position and First Notes

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s1.1 | Staff and Treble Clef | You know lines, spaces and the treble clef, and you can read middle C on its ledger line | explanation card; Note Flash with C4 only; “note → key” | 📖 |
| s1.2 | C – D – E | You can read C, D and E and play them with fingers 1, 2 and 3 | steps up and down; mini melodies (generated); “Hot Cross Buns” in C (E–D–C) | 📖 ✋ |
| s1.3 | Quarter Notes and Half Notes | You can count quarter notes and half notes in 4/4 time and play them in tempo | counting “1 2 3 4”, rhythm on one key (read → play), tempo mode 60 bpm | 🥁 📖 |
| s1.4 | F and G: C Position | You can play the whole C position; treble G is your second landmark note | Note Flash C4–G4; melodies in C position; “Mary Had a Little Lamb” (trad.) | 📖 ✋ |
| s1.5 | Whole Note and Quarter Rest | You count through rests and hold whole notes for their full length | rhythm training with rests; “rests are music” | 🥁 |
| s1.6 | Steps and Skips | You recognize 2nds and 3rds in the notation | line → line = 3rd; Note Flash interval mode (introduction); “Little Hans (Hänschen klein)” (trad., C position) | 📖 👂 |
| s1.7 | Legato and Staccato | You play legato (connected) and staccato (short) in C position | five-note patterns legato/staccato; the duration is shown (🧪) | ✋ |
| s1.8 | Do-Re-Mi | You hear short melodies in C position and play them back | echo melodies with 2–4 notes; solfège (optional) | 👂 |
| s1.9 | Ode to Joy | You play your first real piece | melody in 4 sections, guided practice, performance; “Jingle Bells” (chorus, trad.) as a bonus | all |
| s1.10 | **Stage 1 Finale** | You play “Ode to Joy” at the target tempo and read unfamiliar measures in C position | “Ode to Joy” (RH, target tempo 92 bpm) + reading check (4 unfamiliar measures, C position) | all |

### Stage 2 – Expanding the Right Hand

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s2.1 | 3/4 Time | You feel 3/4 time and count the dotted half note | waltz beat; rhythm training in 3/4 | 🥁 |
| s2.2 | Out of Position: A and Treble C | You leave the position and find your way back; treble C in the third space is your new landmark note | “All My Little Ducklings (Alle meine Entchen)” (trad., C–A); position shifts at rests | 📖 ✋ |
| s2.3 | G Position | You play from G to D in the new G position | Note Flash G4–D5; melodies in G (without F♯) | 📖 |
| s2.4 | The Pickup | You play pieces that start before the “1” | explanation; beginning of “Happy Birthday” | 🥁 📖 |
| s2.5 | Eighth Notes | You play eighth notes: two eighth notes last as long as one quarter note | rhythm training; eighth-note melodies RH | 🥁 |
| s2.6 | Dotted Quarter Note and Tie | You play “long–short” as a dotted quarter note and hold notes across the bar line | “Ode to Joy” in the original rhythm (E. D D) | 🥁 📖 |
| s2.7 | The First Sharp: F♯ | You can read the sharp sign and get to know G major | F♯ in G position; Note Flash with a sharp | 📖 👂 |
| s2.8 | Hearing Intervals | You can tell 2nds, 3rds and 5ths apart by ear | Ear Training level 4 (selection); echo melodies | 👂 |
| s2.9 | Starting to Sight-Read | Every day you read a little unfamiliar music and play it without stopping | sight-reading trainer RH, levels 1–2 | 📖 |
| s2.10 | **Stage 2 Finale** | You play “Happy Birthday” with a pickup in 3/4 time and read unfamiliar measures in G position | “Happy Birthday” (RH, C major, 3/4, pickup) + reading check in G position; bonus: theme of “Für Elise” RH (slow) | all |

### Stage 3 – Left Hand & Grand Staff

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s3.1 | The Bass Clef | You can read the landmark notes bass F on the 4th line and bass C | explanation card; Note Flash bass F2–C4 | 📖 |
| s3.2 | Left Hand in C Position | You play C3–G3 with 5-4-3-2-1 | LH melodies (mirroring the RH exercises) | ✋ 📖 |
| s3.3 | Grand Staff | You understand both staves and the brace that connects them | the melody moves between the hands (alternating) | 📖 |
| s3.4 | Alternating Hands | You play call and response between right and left hand | short pieces with alternating hands | ✋ |
| s3.5 | Held Notes in the Left Hand | You play your first notes with both hands at once | LH half and whole notes below RH quarter notes | ✋ 🥁 |
| s3.6 | 5ths in the Left Hand | You accompany with the 5th C + G as a drone | “Ode to Joy” with a 5th in the left hand | 🎹 ✋ |
| s3.7 | Parallel and Contrary Motion | You move both hands at the same time | five-note patterns with both hands | ✋ |
| s3.8 | G Position in the Left Hand | You change position with the left hand | root accompaniment C–G | 🎹 |
| s3.9 | Eighth Notes in Both Hands | You coordinate both hands to the beat | rhythm training for two hands (RH eighth notes, LH quarter notes) | 🥁 |
| s3.10 | Hearing the Tonic | You can find the tonic of a melody | play back a melody + tonic in the left hand | 👂 🎹 |
| s3.11 | Sight-Reading with Both Hands | You read unfamiliar mini pieces for two hands | sight-reading trainer level 3 | 📖 |
| s3.12 | **Stage 3 Finale** | You play “When the Saints Go Marching In” with both hands and pass the reading check on the grand staff | “When the Saints Go Marching In” (melody RH + roots/5ths LH) + reading check on the grand staff | all |

### Stage 4 – First Chords & Accompaniment

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s4.1 | What Is a Chord? | You build and play the C major triad | stacking 3rds (animation); RH 1-3-5, LH 5-3-1 | 🎹 ✋ |
| s4.2 | C, F, G | You switch between the chords I–IV–V | slow changes, then in tempo | 🎹 |
| s4.3 | Chord Symbols | You read “C”, “F” and “G” above the notes | the lead-sheet strand begins; Chord Flash C/F/G | 🎹 📖 |
| s4.4 | Major and Minor | You play and hear A minor, D minor and E minor | Ear Training “major or minor?”; Chord Flash | 🎹 👂 |
| s4.5 | The Pop Progression | You play I–V–vi–IV (C–G–Am–F) | Accompaniment Builder; pointer to popular songs with this progression | 🎹 |
| s4.6 | Accompaniment Pattern 1 | You accompany with block chords and with root + chord | Accompaniment Builder patterns 1–2 | 🎹 🥁 |
| s4.7 | The First Flat: B♭ and F Major | You read the key signature of F major and play in F position | Note Flash with ♭; “Happy Birthday” in F | 📖 |
| s4.8 | Melody + Chords | You play a lead sheet: melody in the right hand, block chords in the left | “Jingle Bells” with C–F–G | 🎹 ✋ |
| s4.9 | Songs in Minor | You play melodies with minor chords | “Wellerman” (sea shanty, trad., A minor) | 🎹 |
| s4.10 | Broken Chords | Your left hand plays the notes of the chord one after another | simple arpeggio accompaniment | 🎹 ✋ |
| s4.11 | The Blues | You play the 12-bar blues in C and the blues scale | improvisation RH over your own LH accompaniment | ✨ 🎹 |
| s4.12 | Hearing Chord Changes | You can tell I–V and I–IV apart by ear | Ear Training | 👂 |
| s4.13 | Accompaniment Project | You accompany a song of your choice along with the original recording | choose a fact sheet → play its progression in the builder at the song's tempo | 🎹 ✨ |
| s4.14 | **Stage 4 Finale** | You play “Amazing Grace” with melody and chords and accompany I–V–vi–IV | “Amazing Grace” (3/4, melody + chords) + accompaniment project I–V–vi–IV ★★ | all |

### Stage 5 – Scales, Inversions, Syncopation

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s5.1 | Thumb Under | Your hand glides, the thumb leads | animation; preparatory exercises 1-2-3-1 / 1-2-3-4-1 | ✋ |
| s5.2 | C Major Scale | You play one octave with the right hand, the left hand and then together | evenness is measured | ✋ 🥁 |
| s5.3 | G Major and F Major Scales | You play the keys with one sharp or flat | reading the key signature | ✋ 📖 |
| s5.4 | A Minor | You play natural minor and harmonic minor | scale + Ear Training | ✋ 👂 |
| s5.5 | Inversions | You play C – F/C – G/B in close position | voice leading; Chord Flash with inversions | 🎹 |
| s5.6 | Pop Beat with Inversions | You play C – G/B – Am – F fluently | Accompaniment Builder, pattern “Pop Beat” | 🎹 🥁 |
| s5.7 | The Seventh Chord G7 | You play the cadence I–IV–V7–I | Accompaniment Builder | 🎹 👂 |
| s5.8 | Syncopation | You read and play pop rhythms | rhythm training | 🥁 |
| s5.9 | Arpeggios | You play triads across one octave | technique | ✋ |
| s5.10 | Letting Notes Ring | You use panel sustain as a sound effect and play legato with the fingering alone | setup card “SHIFT + VOICE”; comparison with and without | ✋ 👂 |
| s5.11 | Minuet in G | You play your first piano piece with two real voices | Minuet in G major (BWV Anh. 114, Petzold, public domain) in sections | all |
| s5.12 | Forte and Piano | You read and hear dynamics | explanation card, listening examples; an honest note about the PSR-F52 | 📖 👂 |
| s5.13 | Finding Your Reading Level | You take the weekly sight-reading check | adaptive test | 📖 |
| s5.14 | **Stage 5 Finale** | You play the opening theme of “Für Elise” with both hands | opening theme of “Für Elise” with both hands (A section with LH arpeggios, reduced target tempo) | all |

### Stage 6 – Two-Hand Patterns, Calm Piano Pieces

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s6.1 | 6/8 Time | You count in two beats | rhythm training; preparation for “Greensleeves” | 🥁 |
| s6.2 | Triplets | You play three notes in the time of two | rhythm + technique | 🥁 |
| s6.3 | Arpeggio Accompaniment | You play broken chords across one to two octaves | Accompaniment Builder “Arpeggio” with I–V–vi–IV and vi–IV–I–V | 🎹 ✋ |
| s6.4 | Alberti Bass | You play the classic accompaniment figure | étude | 🎹 ✋ |
| s6.5 | Two Hands, Two Characters | You play the melody legato and accompany staccato | exercises | ✋ |
| s6.6 | Sixteenth Notes | You count and play “1 e and a” | rhythm training | 🥁 |
| s6.7 | D Major and B♭ Major | You know the keys with two sharps or flats and the circle of fifths | scales, Note Flash | 📖 🎹 |
| s6.8 | Scales Across Two Octaves | You play scales with both hands together | technique with evenness | ✋ |
| s6.9 | Greensleeves | You play 6/8 time, A minor, melody and broken chords | piece (trad.) | all |
| s6.10 | Transposing | You play a piece in a different key | in the app + optional transpose experiment on the keyboard (setup card, then back to 0) | 🎹 👂 |
| s6.11 | Your Own Chord Progression | You compose in the Workshop | record → notes → edit | ✨ |
| s6.12 | **Stage 6 Finale** | You play a simplified “Canon in D” with arpeggio accompaniment | “Canon in D” (Pachelbel, simplified: bass line + melody, arpeggio accompaniment) | all |

### Stage 7 – Intermediate

| ID | Lesson | Goal | Content / exercises | Strands |
|---|---|---|---|---|
| s7.1 | Keys with up to 4 Sharps or Flats | You move confidently around the circle of fifths | Note Flash, scales | 📖 |
| s7.2 | Minor Forms and Chromatic Scale | You play harmonic minor, melodic minor and the chromatic scale | technique | ✋ 👂 |
| s7.3 | Seventh Chords | You play maj7, m7 and 7 in suitable voicings | Chord Flash, Accompaniment Builder | 🎹 |
| s7.4 | Ornaments | You play grace notes and trills | technique | ✋ |
| s7.5 | Phrasing and Rubato | You shape music through timing | comparison of recording and score | ✨ 👂 |
| s7.6 | Burgmüller: “La Candeur” | You play the étude op. 100 no. 1 | piece (public domain) | ✋ |
| s7.7 | Ragtime Bass | You play the “oom-pah” bass | preparation for “The Entertainer” | 🎹 ✋ |
| s7.8 | William Tell – Galop Theme | You play Rossini's galop in a simplified version | piece | all |
| s7.9 | Sight-Reading in Two Parts | You sight-read duets with the app | sight-reading trainer level 7 | 📖 |
| s7.10 | **Stage 7 Finale** | You play a simplified “The Entertainer” (A section) | “The Entertainer” (Joplin, simplified: A section) | all |

### Stage 8 – Advanced (open repertoire)

- **Pieces:** “Für Elise” complete (WoO 59), “The Entertainer” close to the original, “William Tell – Galop”
  (arrangement), more public-domain literature (e.g. Burgmüller op. 100, Clementi's sonatinas op. 36, easy Bach
  preludes). Everything is moved by octaves to fit 61 keys, and the app says so.
- **Your own projects:** imported, legally obtained sheet music (image, PDF, MusicXML) with every practice feature.
- **Continuous strands:** weekly sight-reading check, ii–V–I and jazz voicings, improvisation over your own
  progressions, compositions in the Workshop.

## 3. Songs

**Public domain, complete in the app** (our own arrangements, “checked” after comparison with public-domain sources):

| Song | Versions | Stage |
|---|---|---|
| Happy Birthday | RH melody (2) · melody + chords in F (4) | 2 / 4 |
| Für Elise | opening theme RH (bonus in 2) · theme with both hands (5) · complete (8) | 2 / 5 / 8 |
| The Entertainer | simplified A section (7) · close to the original (8) | 7 / 8 |
| William Tell Overture | simplified galop theme (7) · arrangement (8) | 7 / 8 |
| Wellerman (folk song part) | melody + minor chords (4) | 4 |
| Ode to Joy, Hot Cross Buns, Mary Had a Little Lamb, Little Hans, All My Little Ducklings, Jingle Bells, When the Saints, Amazing Grace, Minuet in G, Greensleeves, Canon in D, La Candeur | depending on the stage | 0–7 |

**Under copyright → fact sheet + accompaniment project** (key, tempo, chord progression, pattern; accompany the original
recording). The app contains no notes and no lyrics of these songs. Full practice with the melody is possible by
**importing** legally obtained sheet music (image, PDF, MusicXML, MIDI). The songs are sorted by the complexity of their
chords: from stage 4 (pop progressions, basic minor chords), from stages 5–6 (arpeggio accompaniment, calm piano pieces)
and from stage 7 (odd meters, medleys). The list itself lives in `Sources/Content/Resources`.

## 4. When a stage is finished

A stage counts as **finished** when
1. every lesson has at least ★,
2. the final piece reaches ★★ (tempo mode, ≥ 90% correct notes, ≥ 80% in time, ≥ 80% of the target tempo),
3. the **reading check** (unfamiliar material of the stage, help one level stricter) gives ≥ 80%, and
4. the **overnight check** of the final piece reaches ≥ ★★ on a later day.

The skip test (“I Know This Already”) checks 1 reading task, 1 rhythm task and the final piece. Passed ⇒ all lessons of
the stage get ★.

## 5. Review and daily plan (short version)

- **Fact cards** (spaced repetition): note names by clef and range, key signatures and keys, chords, intervals. They are
  created automatically as soon as a lesson introduces the concept.
- **Pieces and lessons:** refreshed after 1, 3, 7, 14, 30 days (adaptive). Repertoire (gold) is suggested every 2–6 weeks.
- **Daily plan** (FEATURE-SPEC §11): warm-up → review (mixed) → new lesson → sight-reading/rhythm/ear training →
  piece/improvisation.
