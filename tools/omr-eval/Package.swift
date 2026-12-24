// swift-tools-version: 6.2
// Measurement tool for sheet music recognition. Not part of the app.
// Usage: swift run -c release omrtest corpus/ (writes PDFs next to the MusicXML files)
import PackageDescription
let package = Package(
    name: "omr-eval",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Pinned to a tested commit (code reviewed before use: no network/process calls in the used parts).
        .package(url: "https://github.com/jiyimeta/swift-sheet-music.git", revision: "f3270789e001b1c8081906f2bbe6dcf900c06575"),
    ],
    targets: [
        .executableTarget(name: "omrtest", dependencies: [
            .product(name: "SheetMusicPDF", package: "swift-sheet-music"),
            .product(name: "SheetMusicOMRModel", package: "swift-sheet-music"),
            .product(name: "SheetMusicMIDI", package: "swift-sheet-music"),
            .product(name: "SheetMusicMusicXML", package: "swift-sheet-music"),
            .product(name: "SheetMusicCore", package: "swift-sheet-music"),
        ], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
