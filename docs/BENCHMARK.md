# Benchmark of the key recognition

One number shows whether a change makes the recognition better or worse. It is computed from recordings that the diagnostic
tool of the app exports. The recordings are private and not part of this repository; the tool works with your own exports.

## What is measured

`diag-mistakes` (in `tools/diag-eval`) sends every recording through the real live chain of the app and evaluates it as a
“Find the keys” lesson. The score is the weighted mean of five shares:

| | Metric | Weight | How it is measured |
|---|---|---|---|
| a | played correctly → found | 0.30 | every single-note recording as a lesson with the played keys as targets |
| b | played correctly → no “wrong” | 0.25 | the same runs |
| c | wrong key → not counted as “found” | 0.20 | every strike against a target that is never played, plus mixed sequences |
| d | wrong key → counted as “wrong” | 0.15 | the same wrong strikes |
| e | noise → nothing | 0.10 | noise recordings as a lesson for each of the 61 keys and 12 pitch classes |

Mistakes that mislead the learner weigh more than a missed wrong key. The weights are constants in
`tools/diag-eval/Sources/DiagCore/Benchmark.swift`.

A second score, the **beginner rating**, uses the weights a 0.30 · b 0.30 · c 0.25 · d 0.10 · e 0.05. It counts wrong keys only
if they are at least 0.4 s apart and leaves out recordings with speech.

Two variants run side by side: the simple `ExpectationFilter` and the `VerifiedExpectationFilter` with sound templates. The
tool also checks that its own reconstruction matches the filter and the counting of the app event by event.

## Running it

```sh
tools/benchmark.sh
tools/benchmark.sh --variant "Test:templates,sure=0.88/0.06"
PIANOSTRIDE_TEST_RESULTS=/path/to/exports tools/benchmark.sh
```

The script looks for all folders with a `reference.json` and writes a full report to `build/benchmark/`.

## Results

Yamaha PSR-F52, built-in microphone of a Mac, six exports, sound templates from one of them:

| Metric | Simple filter | Sound templates | + rule for speech |
|---|---|---|---|
| a) played correctly → found | 0.9977 | 0.9862 | 0.9862 |
| b) played correctly → no “wrong” | 0.9943 | 0.9897 | 0.9897 |
| c) wrong key → not “found” | 0.9553 | 0.9982 | 0.9982 |
| d) wrong key → counted | 0.8257 | 0.9291 | 0.9282 |
| e) noise → nothing | 0.4269 | 0.8219 | 0.9863 |
| **Weighted mean** | **0.9055** | **0.9645** | **0.9808** |

With recordings and templates from the same session, which is closest to everyday use, the current rules reach **0.9926**, and
a beginner rating of **0.9996**. The goal of 0.999 for the overall score has not been reached: what remains are wrong keys in
fast sequences that are not counted, mostly in the lowest octave.

## Limits

- Thresholds were tuned with some of the recordings they are measured with.
- The noise score rests on very few recordings.
- Chords and several keys pressed at once are not part of the benchmark.
- Proving 99.9% would take several thousand cases per metric.
