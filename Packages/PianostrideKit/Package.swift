// swift-tools-version: 6.2
//
// The PianostrideKit bundles all the testable logic of the app into a local Swift package.
//
// Why a own package instead of everything in the app-Target?
// - `swift test` runs without Xcode UI and without signing, i.e., detection, evaluation, parser and
//   repetition planning can be quickly and automatically checked.
// - The module boundaries enforce clean dependencies: the MusicCore model knows neither audio nor UI; sheet
//   music and recognition depend only on the model.
// - No external dependencies: everything is based on Apple frameworks, so there are no licensing or
//   maintenance risks and the app remains completely offline.
import PackageDescription

let package = Package(
    name: "PianostrideKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "MusicCore", targets: ["MusicCore"]),
        .library(name: "MusicIO", targets: ["MusicIO"]),
        .library(name: "Notation", targets: ["Notation"]),
        .library(name: "SoundEngine", targets: ["SoundEngine"]),
        .library(name: "Recognition", targets: ["Recognition"]),
        .library(name: "Learning", targets: ["Learning"]),
        .library(name: "Persistence", targets: ["Persistence"]),
        .library(name: "Content", targets: ["Content"]),
        .library(name: "Practice", targets: ["Practice"]),
    ],
    dependencies: [
        // The only third-party library: SQLite access with clean migrations and backup API (MIT).
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        // Pure music model: pitch, note values, score, theory, validation.
        .target(name: "MusicCore"),
        // MusicXML (.musicxml/.mxl), MIDI (SMF), and the compact text format for lessons.
        .target(name: "MusicIO", dependencies: ["MusicCore"]),
        // Notate layout (SMuFL/Bravura) and drawing using Core Graphics.
        .target(name: "Notation", dependencies: ["MusicCore"], resources: [.process("Resources")]),
        // Playback (sampler, metronome, sequencer) on AVAudioEngine.
        .target(
            name: "SoundEngine", dependencies: ["MusicCore"],
            resources: [.copy("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]),
        // Microphone note recognition: DSP front-end, Basic Pitch (Core ML/GPU), alignment with template.
        .target(
            name: "Recognition", dependencies: ["MusicCore"],
            resources: [.copy("Resources/BasicPitch.mlmodelc")],
            swiftSettings: [.swiftLanguageMode(.v5)]),
        // Learning path, scoring, stars, spaced repetition, daily plan, gamification.
        .target(name: "Learning", dependencies: ["MusicCore"]),
        // Local storage (SQLite over GRDB, files for scores/recordings), backup and recovery.
        .target(name: "Persistence", dependencies: [
            "Learning", "MusicCore", .product(name: "GRDB", package: "GRDB.swift"),
        ]),

        // Included content: learning path (JSON), pieces (TNT/MusicXML), song sheets.
        .target(
            name: "Content", dependencies: ["Learning", "MusicIO", "MusicCore"],
            resources: [.copy("Resources")]),
        // Practice sessions: combine timeline, playback, recognition and evaluation.
        .target(
            name: "Practice", dependencies: ["MusicCore", "Learning", "Recognition", "SoundEngine"],
            swiftSettings: [.swiftLanguageMode(.v5)]),

        .testTarget(name: "MusicCoreTests", dependencies: ["MusicCore"]),
        .testTarget(name: "ContentTests", dependencies: ["Content", "Learning", "MusicIO", "MusicCore"]),
        .testTarget(
            name: "PracticeTests", dependencies: ["Practice", "Recognition", "SoundEngine", "Learning", "MusicCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MusicIOTests", dependencies: ["MusicIO", "MusicCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "NotationTests", dependencies: ["Notation", "MusicCore", "MusicIO"]),
        .testTarget(
            name: "RecognitionTests", dependencies: ["Recognition", "SoundEngine", "MusicCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "LearningTests", dependencies: ["Learning", "MusicCore"]),
        .testTarget(name: "PersistenceTests", dependencies: ["Persistence"]),
    ]
)
