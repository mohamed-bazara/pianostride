# Decisions

Format: **decision** – reasoning – rejected alternatives. The numbers (E1, E2 …) are stable because code comments refer to
them. Measurements: [PROTOTYPE-RECOGNITION.md](PROTOTYPE-RECOGNITION.md), [PROTOTYPE-OMR.md](PROTOTYPE-OMR.md) and
[BENCHMARK.md](BENCHMARK.md).

## Product

**E1 · Name “Pianostride”, logo with ascending keys.** The app used to have a German working title. Internal identifiers
such as the bundle ID, the data folder and the database file keep it, so that existing data stays readable.

**E2 · No mascot.** Childlike design puts adult learners off. The app should feel calm.

**E3 · Learning system: a linear core path plus six strands.** A clear next step needs an order; learning research also
asks for mixed review and parallel skills (reading, rhythm, technique, ear, harmony, creativity). Rejected: a pure skill
tree (too many choices for beginners) and hard locks (dead ends).

**E4 · Reading notes from stage 1, falling notes only as an additional view.** Falling notes alone create dependency.
Reading combines landmark notes, intervals and patterns; the aids are removed step by step.

**E5 · Pitch, timing and duration are evaluated separately; stars use fixed thresholds.** The thresholds are starting
values and are adjusted with real recordings.

**E6 · No pedal lessons.** The PSR-F52 has no sustain jack. Legato is taught through fingering, panel sustain as a sound
concept.

**E7 · Dynamics only as a concept, never evaluated.** The keyboard has no touch response, so a rating would be dishonest.

**E8 · Weekly streak instead of a daily one; effort and skill are shown separately.** No punishment for a missed day, no
leaderboards.

## Songs and copyright

**E9 · Public-domain works are included as full arrangements; for protected songs, users import their own sheet music.**
The app contains no copyrighted melodies. Key, tempo and chord progressions may be described. Import from images and PDFs
is therefore a core feature. Rejected: MIDI collections of unclear origin.

**E10 · Different versions of a song are variants of one piece.** A slowed-down version is only a change of tempo.

## Technology

**E11 · Native app: Swift 6 / SwiftUI, macOS 26 or later.** Rejected: Electron or a web view, because WKWebView crashes in
a sandbox without network permission and needs more memory and energy.

**E12 · Logic in the local Swift package PianostrideKit, app target through XcodeGen.** The logic can be tested without the
interface, module boundaries stay clean, and there are no merge conflicts in the project file.

**E13 · Note recognition: Basic Pitch (Apache-2.0) on the GPU, matched against the expected notes.** The Neural Engine
rejects the model; the GPU runs all 113 operations in 5–6 ms per window. Sound templates of the 61 keys are the second
stage. Rejected: larger transcription models (not usable in real time) and pure signal processing (weak in the bass).

**E14 · Latency: a context of 6 frames, about 105–110 ms in total.** Timing is evaluated with time stamps and is not
affected by this delay.

**E15 · Two corrections to the Basic Pitch reference.** The window moves by exactly 141 frames (the reference drifts by
about 1 s in 3 minutes), and dither plus a noise gate prevent nonsense during digital silence.

**E16 · Asymmetric thresholds, overtone rules and an octave tolerance in the bass (microphone only).** Without these rules
there were 11–17 false alarms in 17 steps, with them none. Small speakers hardly radiate low fundamentals, so an octave
error below C3 is tolerated on purpose.

**E17 · Silent practice through an audio cable instead of MIDI.** Headphone output → USB interface → Mac. The app offers
monitoring, a choice of devices and a cable profile ([KEYBOARD.md](KEYBOARD.md) §4).

**E18 · Custom engraving (Core Graphics with the SMuFL font Bravura).** Live highlights, clicks in the editor, Note Flash,
falling notes and PDF use one code path. Rejected: OSMD/VexFlow (need a web view) and Verovio (static SVG).

**E19 · Custom MusicXML and MIDI reader and writer.** The existing Swift packages were outdated or incomplete, and the
required scope is manageable.

**E20 · Custom text format “TNT” for lesson content.** Compact, easy to compare in Git and quick to write by hand.

**E21 · Piano sound as an SF2 sound bank from freely licensed samples.** SF3 crashes Apple's sampler. The system sound is
only a fallback. Superseded in part by E36.

**E22 · GRDB/SQLite plus files for scores and recordings.** Clean migrations, in-memory tests, a backup API. Rejected:
SwiftData and plain JSON.

**E23 · Sandbox without network permission.** The app cannot send anything. Allowed are the microphone and files chosen by
the user.

**E24 · Signing with a stable local identity.** With ad-hoc signing, macOS forgets the microphone permission after every
build. `tools/signing/setup-signing.sh` creates a local certificate in its own keychain.

**E25 · Sheet music recognition: swift-sheet-music (MIT), pinned to a reviewed commit.** Chosen by measurement: 85–100% of
the notes, about 0.5 s per page, vector PDFs without errors ([PROTOTYPE-OMR.md](PROTOTYPE-OMR.md)).

## Recognition with a real keyboard

**E26 · Check partials before reporting a note.** In a quiet room, Basic Pitch turns clicks and chairs into notes, because
it normalizes every window. A candidate is now only reported after about 70 ms, if at least two of its partials stand out
by 15.5 dB and the level is above the noise gate. Synthetic noises went from up to 1,012 false notes to none.

**E27 · One vocabulary.** [GLOSSARY.md](GLOSSARY.md) is binding for interface, lessons and code.

**E28 · Mark partials instead of reporting them as notes.** One key often appeared as several notes. A candidate at a
partial distance from a lower note of the same strike, with less than 60% of its activation, is marked as its ghost and
never counts as wrong. Low expected notes may be recognized through their partials 3–6. Result with 61 single keys: all
recognized, no false alarms.

**E29 · Estimate the noise floor continuously.** A single click during calibration had raised the threshold so far that
normal notes were lost. The calibration now uses the median, the tracker keeps estimating, and the lower value applies.

**E30 · One strike has at most one result.** The recognition often reports a strike several times (its octave, a partial,
a repetition). `FindKeysProgress` counts per key, waits until the strike has ended and ignores repetitions of the key just
found. `tools/diag-eval` replays every recording as a lesson to check this.

**E31 · Calibration belongs to the real device; wrong keys count; long notes must be held.**
- AVAudioEngine reports a private aggregate device per process. Calibration was stored under its ID and lost after a
  restart. `AudioDeviceIdentity` always returns the real device.
- Only strikes after a step has appeared count for it.
- `KeyReleaseDetector` finds the release of a key from the energy of its partials. In Rhythm, notes of two beats or more
  must be held until their last beat begins.

**E32 · Compare every strike with sound templates.** Every key of a digital keyboard always sounds the same. The spectrum
shortly after the strike, compared with the 61 templates, identified 251 of 253 single strikes.
`VerifiedExpectationFilter` lets a certain verdict decide and treats uncertain ones as before. Without templates, the app
works with the simple filter.

**E33 · Protect data before every update.** Before a new version opens the database for the first time, database,
calibration and library are copied; the last ten copies are kept ([RESTORE.md](RESTORE.md)). In addition, a verdict with
very low similarity to any key is treated as speech or coughing.

**E34 · Profiles, daily backup, microphone only when needed, “Are you still there?”.**
- The first profile is the original data folder; others live in `Profile/<UUID>/`. Calibration is shared. Switching
  restarts the app, so that no area writes old data into the new profile.
- The daily backup writes one ZIP with all profiles to a hidden folder in Documents and keeps the last seven.
- After listening, the engine is replaced by one without an input, so that macOS switches the microphone off.
- If no key is played in a lesson for 10 seconds, the app asks and then ends the lesson without a rating.

**E35 · A look of its own, “Ivory & Petrol”; lessons use the whole window.** On macOS the system accent color replaces the
accent color of an app, so the character comes from custom areas, text and buttons ([DESIGN.md](DESIGN.md)). Lessons,
player and games are a stack in the model (`AppModel.activities`) above an unchanged page.

**E36 · Grand piano sound, gliding position bar, daily plan of 5 or 30 minutes, Death Mode.**
- The sound “Pianostride Grand” is built from the Salamander Grand Piano (Alexander Holm, CC BY 3.0) with
  `tools/piano-soundbank/build_sf2.py` and stays below 100 MB.
- The position bar follows a monotone path instead of jumping from beat to beat.
- Stars in wait mode depend only on the notes: ★ 85%, ★★ 90%, ★★★ 96%.
- Death Mode returns to the beginning after a wrong key. It exists only in free practice.
