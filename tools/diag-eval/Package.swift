// swift-tools-version: 6.2
// Evaluation of the diagnostic folders exported by the app. Not part of the app, see README.md.
import PackageDescription
let package = Package(
    name: "diag-eval",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../../Packages/PianostrideKit"),
    ],
    targets: [
        // Shared logic: export format, live chain, evaluations, report.
        .target(name: "DiagCore", dependencies: [
            .product(name: "Recognition", package: "PianostrideKit"),
            .product(name: "SoundEngine", package: "PianostrideKit"),
            .product(name: "MusicCore", package: "PianostrideKit"),
            .product(name: "Learning", package: "PianostrideKit"),
        ]),
        .executableTarget(name: "diag-eval", dependencies: ["DiagCore"]),
        // Analysis of wrong keys for “Find the keys”: real strikes as mistakes, mixed test sequences,
        // variants.
        .executableTarget(name: "diag-mistakes", dependencies: ["DiagCore"]),
        // Experiment in sound template matching: key of a strike from the spectrum and one pattern per key.
        .executableTarget(name: "diag-templates", dependencies: ["DiagCore"]),
        // Produces a synthetic export (OfflineRenderer + SignalDegrader.keyboardSpeaker).
        .executableTarget(name: "diag-sample", dependencies: [
            "DiagCore",
            .product(name: "Recognition", package: "PianostrideKit"),
            .product(name: "SoundEngine", package: "PianostrideKit"),
        ]),
        .testTarget(name: "DiagCoreTests", dependencies: [
            "DiagCore",
            .product(name: "Recognition", package: "PianostrideKit"),
        ]),
    ]
)
