# Feasibility of importing sheet music from images (OMR)

Tool: `tools/omr-eval` (`swift run -c release omrtest corpus/`).

## Result

**Go.** The open-source library **swift-sheet-music** (MIT, native Swift) reads images of sheet music locally in about 0.5 s
per page. Its Core ML model runs entirely on the Neural Engine (38 of 38 operations). On the test corpus it recognizes
85–100% of the notes, even in small, compressed images. Real photos, scans and screenshots from other notation programs
have **not been measured yet**.

## Method

1. **Corpus** (`tools/omr-eval/corpus`, generated with `make_gt.py`): three single-voice public-domain melodies and four
   short piano pieces in the grand staff.
2. **Procedure:** MusicXML → vector PDF → images with 300/150/110/85 dpi, some as JPEG → OMR → list of notes → comparison.
   85 dpi corresponds to a page about 700 px wide, i.e. a small screenshot.
3. **Comparison:** alignment of the pitches in order of time. Recall = share of the original notes that were found;
   precision = share of the found notes that are right.

## Recall of the pitches

| Piece | Vector PDF | 300 dpi | 150 dpi | 110 dpi | 85 dpi | 150 dpi JPEG 60 | 110 dpi JPEG 40 |
|---|---|---|---|---|---|---|---|
| All My Little Ducklings | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 |
| Little Hans | 1.00 | 0.96 | 0.96 | 0.96 | 0.96 | 0.96 | 0.96 |
| Ode to Joy | 1.00 | 0.95 | 0.95 | 0.95 | 0.95 | 0.95 | 0.95 |
| Ode to Joy (grand staff) | 1.00 | 0.85 | 0.85 | 0.85 | 0.85 | 0.85 | 0.85 |
| Waltz in F major | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 |
| Random piece in G major 1 | 0.99 | 0.97 | 0.99 | 0.93 | 0.94 | 0.97 | 0.93 |
| Random piece in G major 2 | 0.98 | 0.94 | 0.94 | 0.94 | 0.91 | 0.94 | 0.91 |

Precision is 0.96–1.00, so almost no notes are invented. Durations are right for 93–100% of the matched notes. One wrong
note value shifts all following onsets; the correction view therefore checks the totals of the measures first. In the grand
staff, chord tones of the left hand are lost most often.

## Decision

- swift-sheet-music is pinned to a commit whose relevant code was reviewed (no network or process calls). Vector PDFs are
  read directly, only images go through the model (about 1.1 MB).
- The test images come from the same library, which favors it. Until real photos and scans are measured, the import is
  marked as experimental, and checking the result (overlay, comparison of measures, listening) is part of the flow.
- homr (AGPL) remains the alternative if real images turn out clearly worse.

## Next steps

Extend the corpus with public-domain scans, photos of printed pages and renderings of our own engraving.
