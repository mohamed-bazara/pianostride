<img src="docs/screenshots/app-icon.png" width="96" alt="Pianostride app icon">

# Pianostride

**Learn the piano on your Mac. The app listens to your real keyboard.**

Pianostride is a macOS app that teaches complete beginners to play the piano on any acoustic or digital instrument with
speakers. No MIDI cable is needed: the Mac's microphone hears what you play, and the app tells you which notes were
right, early, late or missing. Everything runs on your Mac. No account, no cloud, no networking permission.

Requires macOS 26 and Apple Silicon. Built for the Yamaha PSR-F52 (61 keys), so range, key names and setup help match
that keyboard.

## Preview (sample data)

| Today | Practicing |
|---|---|
| <img src="docs/screenshots/today.png" width="420" alt="Today"> | <img src="docs/screenshots/player.png" width="420" alt="Player with sheet music and keyboard"> |

| Learning path | Training |
|---|---|
| <img src="docs/screenshots/path.png" width="420" alt="Learning path"> | <img src="docs/screenshots/training.png" width="420" alt="Training games"> |

## What it does

- **Learning path** with nine stages, from the first key to “Für Elise”. Stages 0–2 are complete; the lessons of the
  later stages are outlined and still being written.
- **Practice player** with real sheet music: wait mode, tempo mode, loops, slower tempo, help levels, falling notes.
- **Games:** Note Flash, Chord Flash, Rhythm, Ear Training, Sight-Reading, Improvisation, Accompaniment Builder.
- **Library:** public-domain pieces, import of MusicXML, MIDI, and photos or PDFs of sheet music (experimental).
- **Workshop:** play freely, the app writes it down as notes that you can edit.
- **Progress:** daily plan, spaced repetition, heat map of missed keys, daily local backup.

Honest limits: recognizing chords through a microphone is harder than single notes, and low keys are the hardest.
[docs/BENCHMARK.md](docs/BENCHMARK.md) has the measurements.

## Build and run

You need Xcode 26 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
tools/build-app.sh Release --install --open
```

This builds the app, signs it for this Mac and copies it to `~/Applications`. If you build more often, run
`tools/signing/setup-signing.sh` once: with a stable signature macOS keeps the microphone permission between builds.

Tests:

```bash
tools/kit-test.sh
```

## Structure

| Folder | Content |
|---|---|
| `App/` | The app (SwiftUI); the Xcode project is generated from `project.yml` |
| `Packages/PianostrideKit/` | All logic as a Swift package: music theory, notation, recognition, learning, storage |
| `tools/` | Build, signing, screenshots, piano sound, evaluation of the note recognition |
| `docs/` | Documentation |

## Documentation

| File | Content |
|---|---|
| [docs/FEATURE-SPEC.md](docs/FEATURE-SPEC.md) | What the app does, in detail |
| [docs/LEARNING-PATH.md](docs/LEARNING-PATH.md) | Stages, lessons, criteria |
| [docs/DECISIONS.md](docs/DECISIONS.md) | Why things are the way they are |
| [docs/DESIGN.md](docs/DESIGN.md) | Look and layout |
| [docs/BENCHMARK.md](docs/BENCHMARK.md) | How well the note recognition works |
| [docs/RESTORE.md](docs/RESTORE.md) | Backups and restoring |
| [docs/GLOSSARY.md](docs/GLOSSARY.md) | One word per thing |

Parts of the documentation and the code comments were translated from German by machine.

## License

Pianostride is **source-available** under the [PolyForm Shield License 1.0.0](LICENSE.md): you may download, use, change
and share it for free, but not offer a product that competes with it, whether paid or free. That is not an “open source”
license in the sense of the Open Source Initiative. The name, the logo and the app icon are excluded, see
[TRADEMARKS.md](TRADEMARKS.md). All other rights, including selling Pianostride, stay with Mohamed Bazara.

Third-party parts keep their own licenses, see [THIRD-PARTY.md](THIRD-PARTY.md).

Yamaha and PSR are trademarks of Yamaha Corporation. Pianostride is not connected with Yamaha.
