import MusicCore
import Recognition
import SwiftUI

/// Level indicator of the entrance (RMS with peak marking, overcurrent red).
struct LevelMeter: View {
    var level: LevelReading?
    var floorDB: Float = -70

    var body: some View {
        GeometryReader { geo in
            let rms = CGFloat(normalized(level?.rmsDB))
            let peak = CGFloat(normalized(level?.peakDB))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.subtleFill)
                Capsule().fill(LinearGradient(colors: [Theme.correct, Theme.correct, Theme.warm, Theme.wrong],
                                              startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) { Rectangle().frame(width: geo.size.width * rms) }
                Rectangle().fill(level?.clipping == true ? Theme.wrong : Color.primary.opacity(0.6))
                    .frame(width: 2).offset(x: max(0, geo.size.width * peak - 1))
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Input level")
        .accessibilityValue(level.map { String(format: "%.0f dB", $0.rmsDB) } ?? "no signal")
    }

    private func normalized(_ db: Float?) -> Float {
        guard let db else { return 0 }
        return max(0, min(1, (db - floorDB) / -floorDB))
    }
}

/// "What the app hears": Live keyboard with audible keys and levels. Accessible at any time via ⌘⇧H.
struct HeardKeysPanel: View {
    @Environment(AppModel.self) private var model
    /// Started listening here in the panel? Then the panel keeps the microphone open as long as it is
    /// visible. If another area needs to listen (`AudioService.isListeningNeeded`) when it is closed, it
    /// remains on – even if you have ended and restarted its listening here (workshop recording, step input,
    /// ongoing calibration measurement, lesson, play).
    @State private var startedHere = false

    var body: some View {
        let audio = model.audio
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Label("What the App Hears", systemImage: "ear").font(.headline)
                Spacer()
                if audio.isListening {
                    Button("Stop Listening") {
                        audio.stopListening()
                        startedHere = false
                    }
                } else {
                    Button(audio.isPreparing ? "Starting …" : "Start Listening") {
                        startedHere = true
                        Task { await audio.startListening() }
                    }
                    .disabled(audio.isPreparing)
                    .buttonStyle(.twPrimary)
                }
            }
            PianoKeyboardView(marks: Dictionary(uniqueKeysWithValues: audio.heardKeys.map { ($0, KeyMark.heard) }))
                .frame(height: 92)
            HStack(spacing: Theme.Space.m) {
                Text("Level").font(.caption).foregroundStyle(.secondary)
                LevelMeter(level: audio.level)
                Text(audio.heardKeys.isEmpty ? "—" : audio.heardKeys.sorted().map { PitchLabel.name($0) }.joined(separator: " "))
                    .font(.caption.monospacedDigit()).frame(minWidth: 90, alignment: .trailing)
            }
            if let e = audio.lastError { InfoBanner(kind: .warning, text: e) }
        }
        .padding(Theme.Space.l)
        .frame(width: 640)
        .onDisappear {
            // Started here and no one else needs it: Turn off the microphone again when closing.
            let audio = model.audio
            if startedHere, !audio.isListeningNeeded { audio.stopListening() }
            startedHere = false
        }
    }
}

/// Note names according to docs/GLOSSARY.md: English (C D E F G A B, ♯/♭) with scientific octave (C4 = Middle
/// C). The only part of the app that translates MIDI numbers into note names.
enum PitchLabel {
    static func name(_ midi: Int, withOctave: Bool = true) -> String {
        PitchNaming.standard.name(SpelledPitch.spelling(forMIDI: midi), withOctave: withOctave)
    }
}
