# diag-eval

Developer tools that replay a diagnostic export of the app (not part of the app itself). Create an export in the app under
Setup → Diagnostic Tool → Export.

An export contains recordings (`<sequence>.caf`), `reference.json` (steps, reference onsets, live log), optionally
`result.json` and the folder `Klangvorlagen/` with one recording per key. That folder keeps its German name because existing
exports use it.

| Tool | Purpose |
|---|---|
| `diag-eval` | shows what the app heard and how it was evaluated |
| `diag-mistakes` | counts how often wrong keys are missed; computes the [benchmark](../../docs/BENCHMARK.md) |
| `diag-templates` | checks how well a key can be identified by its sound template |
| `diag-sample` | creates a synthetic export to try the tools |

## Quick start

```sh
cd tools/diag-eval
swift run -c release diag-sample /tmp/diag-sample        # about 1 minute
swift run -c release diag-eval /tmp/diag-sample --templates --check-listener
swift test                                               # logic without the model
```

## diag-eval

Every recording runs through the real live chain of the app: resampling as in `LiveListener`, `StreamingTranscriber`,
`OnlineNoteTracker`, `ExpectationFilter`. The Markdown report goes to stdout, progress to stderr.

- **Sequences at one's own pace:** expected notes, all reported events, their evaluation (played, wrong, discarded) and a
  comparison with the live log of the app.
- **Noises:** nobody plays, so every counted key is a false alarm.
- **Sequences with metronome:** precision and recall against the reference onsets and the result of the tempo mode.
- **`--templates`:** every one of the 61 keys on its own, with a profile of its partials.

Important options (all of them with `--help`):

- Selection and output: `--sequence <id>`, `--templates`, `--verbose`, `--json <file>`.
- Parameters of the chain: `--min-salience`, `--ghost-ratio`, `--min-sustain`, `--noise-floor`, `--gate`.
- Cross-check with the real `LiveListener`: `--check-listener`.
- Releasing keys (Rhythm): `--releases`, `--release-clicks <dB>`, `--release-trace`.

The noise floor is not part of an export. By default it is estimated from the quietest 20% of the recordings.

## diag-mistakes

```sh
swift run -c release diag-mistakes <export 1> <export 2> … [--only-app] [--variant "Name:unexpected=0.6,neighbor"]
```

1. **Every strike is wrong:** single notes are evaluated against a target that is never played. For every lost strike, the
   report names the stage where it was lost.
2. **Mixed sequences:** real strikes are combined to “All Cs” with five wrong keys per octave.
3. **Regression:** correct playing and noises must not get worse.

`tools/benchmark.sh` runs this for all exports in a folder.

## diag-templates

```sh
swift run -c release diag-templates <export 1> <export 2> … [--parts a,b,c,d] [--window 250]
```

The first export with the folder `Klangvorlagen` provides the patterns. Parts: a single strikes, b patterns from one day
against other days, c noises against strikes, d chords.
