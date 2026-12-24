# Third-party parts

These parts are not covered by the license of Pianostride. They keep their own licenses.

| Part | Used for | Copyright | License |
|---|---|---|---|
| [Salamander Grand Piano V3](https://freepats.zenvoid.org/Piano/acoustic-grand-piano.html) | Piano sound (`PianostrideGrand.sf2`, shortened and converted) | Alexander Holm; tuning by Markus Fiedler | [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) |
| [Bravura](https://github.com/steinbergmedia/bravura) | Music font | Steinberg Media Technologies GmbH | SIL Open Font License 1.1 |
| [Basic Pitch](https://github.com/spotify/basic-pitch) | Note recognition (`BasicPitch.mlmodelc`) | Spotify AB | Apache License 2.0 |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | Database | Gwendal Roué | MIT |
| [swift-sheet-music](https://github.com/jiyimeta/swift-sheet-music) | Reading photos and PDFs of sheet music | Kiichi Ito | MIT; its NOTICE lists further parts, e.g. the Adobe Glyph List (Apache 2.0) |
| [swiftysynth](https://github.com/jiyimeta/swiftysynth) | Dependency of swift-sheet-music | sinshu, Kiichi Ito | MIT |
| [swift-wirelet](https://github.com/jiyimeta/swift-wirelet) | Dependency of swift-sheet-music | Kiichi Ito | Apache License 2.0 |

The full license texts of the bundled files are next to them:

- `Packages/PianostrideKit/Sources/SoundEngine/Resources/PianostrideGrand-LICENSE.txt`
- `Packages/PianostrideKit/Sources/Notation/Resources/Bravura-LICENSE.txt`

The Swift packages are downloaded by Xcode during the build and contain their license files.

## Music

All included pieces are in the public domain; the arrangements were made for Pianostride and are part of the app. For
songs under copyright the app contains only facts such as key, tempo and chord progression, no notes and no lyrics.
