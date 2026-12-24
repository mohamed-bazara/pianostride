# Yamaha PSR-F52: what the app needs to know

Source: the official Yamaha manual ([English PDF](https://de.yamaha.com/download/files/2091353), as of 02/2025) and the
Yamaha FAQ. Page numbers refer to the manual. Rule for the keyboard assistant: only what is documented; the app checks
everything else with a listening test instead of guessing.

## 1. Key facts

| Feature | PSR-F52 | Consequence for the app |
|---|---|---|
| Keys | 61, full size, C1–C6 in Yamaha numbering (p. 8, 17) | range MIDI 36–96 (scientific C2–C7) |
| Middle C | Yamaha calls it “C3” (p. 17) | the app says “C4, C3 in the Yamaha manual” |
| Touch response | none (FAQ) | dynamics are explained, never evaluated |
| Sustain pedal jack | none (p. 6, 10) | no pedal lessons; panel sustain and legato fingering instead |
| Connections | power and `PHONES/OUTPUT` only (p. 6, 10) | no USB, no MIDI: microphone or audio cable |
| Speakers | 2 × 8 cm, 2 × 2.5 W (p. 10) | low fundamentals are hardly audible |
| Headphones | plugging them in mutes the speakers (p. 6) | the microphone then hears nothing, see §4 |
| Reverb | not adjustable (FAQ) | the recognition has to cope with it |
| Tuning | 427.0–453.0 Hz, **stored when switched off** (p. 7, 9) | checked with every calibration |

## 2. Key names

| Key | Yamaha | Pianostride | MIDI | Frequency |
|---|---|---|---|---|
| Lowest key | C1 | C2 | 36 | 65.4 Hz |
| | C2 | C3 | 48 | 130.8 Hz |
| **Middle C** | **C3** | **C4** | **60** | **261.6 Hz** |
| Concert pitch A | A3 | A4 | 69 | 440 Hz |
| Highest key | C6 | C7 | 96 | 2093 Hz |

Pianostride uses scientific numbering, like sheet music and textbooks. Wherever a key on the device is meant, the Yamaha
name is added and the key is shown on the on-screen keyboard.

## 3. The keyboard assistant

Functions of the PSR-F52 are reached by holding **[SHIFT]** and pressing a key (p. 9).

### 3.1 First setup

| # | Step | How | Check | Page |
|---|---|---|---|---|
| 1 | Use the power adapter; weak batteries distort | PA-130 at `DC IN` | – | 5, 10 |
| 2 | Unplug headphones (microphone mode only) | `PHONES/OUTPUT` | speakers are audible | 6 |
| 3 | Voice 001 “Grand Piano” | `[VOICE]`, then `[−]/[+]` | display “001” | 6–7, 11 |
| 4 | No style, no song | stop with `[START/STOP]` | no rhythm | 7–8 |
| 5 | Duo off | `[SHIFT]` + middle C (Yamaha C3) | “doF” | 9 |
| 6 | Transpose 0 | `[SHIFT]` + F♯3 (Yamaha F♯2) | “00” | 9 |
| 7 | Tuning 440 Hz | `[SHIFT]` + A♯3 (Yamaha A♯2) | “40.0” | 7, 9 |
| 8 | Sustain off | `[SHIFT]` + `[VOICE]` | listening test: the note ends quickly | 8 |
| 9 | Sound Boost off | `[SHIFT]` + B5 (Yamaha B4) | “boF” | 8–9 |
| 10 | Metronome of the keyboard off | `[SHIFT]` + `[TEMPO/TAP]` | no click | 7 |
| 11 | Longer auto power-off (optional) | `[SHIFT]` + E5 (Yamaha E4), several times | 60/120/oFF | 9 |
| 12 | Volume | `MASTER VOLUME [+]/[−]` | level display in the green range | 6 |

**Listening test:** lowest key, middle C, highest key. The app checks whether it hears exactly one note, the right pitch
and no rhythm. Off by half steps → transpose; off by cents → tuning; off by an octave → Duo or a wrong voice.

**Factory reset:** switch off, hold the highest white key, switch on, display “CLr” (p. 7).

### 3.2 Setup cards before lessons

A short card appears if a lesson needs a setting such as panel sustain, or if the listening test finds something unusual.
If a piece leaves the range C2–C7, the app shifts it by octaves and says so. The transpose function of the keyboard is not
used, because it only shifts by half steps and is easily forgotten.

## 4. Listening, headphones and silent practice

The keyboard has no USB, but its headphone output is enough for an audio cable to the Mac.

**A: microphone and speakers (standard).** The Mac listens with its microphone. The calibration measures the room, so the
keyboard only has to be clearly louder than its surroundings. Wired headphones on the Mac keep the sounds of the app out of
the microphone.

**B: USB audio interface with a line input (recommended for silent practice).** `PHONES/OUTPUT` → cable 3.5 mm to 2 × RCA →
interface → Mac. No room sound, and with monitoring the headphones on the Mac carry both keyboard and metronome.

**C: headset jack of the Mac (experimental).** The jack accepts a headset microphone (TRRS, mono, microphone level). Apple
does not document a line input there, so an adapter and an attenuator are needed.

**D: splitter at the keyboard.** One end to the headphones, the other to the Mac (B or C). There is no delay in the
headphones.

In the app: input profile “microphone” or “cable”, devices independent of the system settings, monitoring (only with
headphones), a warning for Bluetooth headphones (150–250 ms delay), a level display and a latency measurement.

## 5. Open questions

1. Is the display different while panel sustain is on? The manual does not say; the listening test decides.
2. Does the keyboard always start with transpose 0 and Duo off? The listening test finds deviations.
3. Which headset adapters work with variant C? The app shows level and input for a test.
