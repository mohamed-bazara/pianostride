# Prototype of the note recognition through the microphone

Measured on Apple silicon with **synthetic** recordings: the built-in macOS piano sound, processed with speaker, room and
noise simulations. The numbers show that the approach works, not how well it works in a real room. For results with a real
keyboard see [BENCHMARK.md](BENCHMARK.md).

Reproduce: `TW_AUDIO_TESTS=1 tools/kit-test.sh RecognitionTests release`

## 1. Structure

```
microphone (48 kHz) → resampling to 22.05 kHz → Basic Pitch (Core ML, GPU, sliding 2 s window)
  → posteriorgrams (86 frames/s, 88 keys) → online note tracker (onsets, ends of notes)
  → comparison with the expected notes (wait mode: StepJudge · tempo mode: TempoJudge)
```

Code: `Packages/PianostrideKit/Sources/Recognition/`.

## 2. Model: Spotify Basic Pitch

- Apache-2.0, 16,782 parameters, about 270 KB.
- The Neural Engine rejects the model; all 113 operations run on the GPU. `.cpuOnly` is blocked in the code.
- 4.7–6.3 ms per 2 s window. In real time, one inference runs every 46 ms, only while the app is listening.

Two corrections to the reference implementation:
1. **Drift of the time axis:** the reference moves the window by 36,164 samples but keeps 142 frames, which adds up to
   about 1 s after 3 minutes. Pianostride moves it by exactly 141 frames.
2. **Digital silence:** the model normalizes every window, so pure zeros produce nonsense. Dither at −86 dBFS and a noise
   gate prevent this.

## 3. Test profiles

| Profile | Speaker | Reverb | Noise |
|---|---|---|---|
| clean | – | – | microphone noise at −70 dBFS |
| living room | 150 Hz – 7 kHz, resonance +4 dB, slight saturation | 0.5 s, 25% | SNR 30 dB |
| difficult | 220 Hz – 5 kHz, resonance +6 dB, strong saturation | 0.9 s, 40% | SNR 18 dB + 50 Hz hum |

## 4. Free transcription (without knowing the piece)

Onset F1 with a tolerance of ±50 ms:

| Scenario | clean | living room | difficult |
|---|---|---|---|
| Single notes C2–C7 | 1.00 | 0.95 | 0.98 |
| Low range C2–E3 | 1.00 | 0.94 | 0.83 |
| Triads | 0.96 | 0.99 | 0.87 |
| Chords with octaves in the bass | 0.61 | 0.62 | 0.71 |
| Scale, 150 ms per note | 0.94 | 1.00 | 0.94 |
| Scale, 100 ms per note | 0.97 | 0.98 | 0.97 |
| Repeated notes, 220 ms | 0.97 | 1.00 | 0.97 |
| Melody and accompaniment | 0.86 | 0.90 | 0.86 |

The mean onset deviation is 3–6 ms. Weakness: real octaves in the left hand cannot be told apart from the second partial.
In the Workshop this is a known compromise, and the editor allows corrections.

## 5. Latency and accuracy

Less context to the right of a frame means less delay but poorer recognition (living room, onset F1):

| Context (frames) | Latency | Single notes | Triads | Scale 100 ms | Melody + acc. |
|---|---|---|---|---|---|
| 0 | 23 ms | 0.52 | 0.25 | 0.52 | 0.53 |
| 2 | 46 ms | 0.79 | 0.83 | 0.97 | 0.80 |
| 4 | 70 ms | 0.90 | 0.97 | 0.98 | 0.89 |
| **6** | **93 ms** | **0.95** | **1.00** | **0.98** | **0.90** |
| 9 | 128 ms | 0.98 | 0.99 | 0.98 | 0.87 |
| 15 | 197 ms | 0.98 | 0.97 | 0.98 | 0.90 |

The default is 6 frames, about 105–110 ms including audio buffer and inference. Timing is evaluated with time stamps and
does not depend on this delay.

## 6. Comparison with the expected notes

The app knows which notes are expected, so the thresholds are asymmetric: an expected note counts from an onset strength of
0.3, an unexpected one only from 0.6–0.7, and only if it is not an overtone or sub-octave of a played note.

**Wait mode**, 17 steps with melody, triads, bass and chords:

| Case | clean | living room | difficult |
|---|---|---|---|
| Played correctly → recognized | 17/17 | 17/17 | 17/17 |
| False alarms | 0 | 0 | 1 |
| Neighboring key instead → noticed | 3/3 | 3/3 | 3/3 |
| Octave or overtone mistake inside a chord → noticed | 0/3 | 0/3 | 1/3 |

**Tempo mode**, 24 melody and 6 bass notes with ±60 ms of jitter, 2 notes left out and 2 replaced: all four were noticed,
both wrong notes were reported, the mean deviation was −3 ms.

## 7. Known limits

1. An octave shift inside a chord (C5–E4–G4 instead of C4–E4–G4) is not noticed.
2. A missing chord tone that lies on an overtone of another one (G4 above C3) is not noticed.
3. Below C3, “one octave higher” counts as correct in microphone mode, because small speakers hardly radiate the
   fundamental. The cable mode is strict.
4. What the app plays itself is masked. If app and player play the same key at the same time, they cannot be told apart.

Sound templates of all 61 keys were added later as a second stage ([DECISIONS.md](DECISIONS.md), E32).
