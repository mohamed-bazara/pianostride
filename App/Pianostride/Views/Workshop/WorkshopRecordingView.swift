import MusicCore
import SwiftUI

/// Running recording: time, live track of the recognized notes, heard keys, level.
struct WorkshopRecordingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    var recorder: WorkshopRecorder
    /// Why a desired opening is currently waiting (e.g., from "Progress → Recordings").
    var notice: String?
    var onStop: () -> Void
    var onCancel: () -> Void
    @State private var confirmCancel = false

    var body: some View {
        let audio = model.audio
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            header
            if let notice { InfoBanner(kind: .info, text: notice) }
            TimelineView(.animation(minimumInterval: 1 / 30, paused: isSnapshot || !recorder.isActive)) { tl in
                LiveNoteRoll(notes: recorder.liveNotes, now: tl.date, splitPoint: model.workshop.quantize.splitPoint)
            }
            .frame(minHeight: 220)
            .card(padding: Theme.Space.m)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                PianoKeyboardView(marks: Dictionary(uniqueKeysWithValues: heardKeys.map { ($0, KeyMark.heard) }),
                                  naming: .standard)
                    .frame(height: 96)
                HStack(spacing: Theme.Space.m) {
                    Text("Level").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                    LevelMeter(level: audio.level).frame(maxWidth: 260)
                    Spacer()
                    Text(heardKeys.isEmpty ? "—" : heardKeys.sorted().map { PitchLabel.name($0) }
                        .joined(separator: " "))
                        .font(Theme.Typo.meta.monospacedDigit()).foregroundStyle(Theme.Palette.ink)
                }
            }
            .card()
        }
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.vertical, Theme.Space.xl)
        .frame(maxWidth: 1100)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.Palette.page)
    }

    /// Only what the recorder's `ExpectationFilter` has accepted - no raw messages.
    private var heardKeys: Set<Int> { recorder.soundingKeys }

    private var header: some View {
        HStack(alignment: .center, spacing: Theme.Space.l) {
            RecordingDot(active: recorder.phase == .recording)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(title).font(Theme.Typo.display).foregroundStyle(Theme.Palette.ink)
                    InfoTip(text: "Live you see what the app recognizes right now. After you stop, it calmly analyzes the whole recording once more – the result is then more accurate. It can't judge volume and touch.")
                }
                TimelineView(.periodic(from: .now, by: 0.25)) { tl in
                    Text(subtitle(now: isSnapshot ? (recorder.startedAt ?? .now).addingTimeInterval(recorder.elapsed()) : tl.date))
                        .font(Theme.Typo.body.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            Spacer()
            Button("Cancel", role: .cancel) {
                // Esc may not reject a longer recording without inquiry.
                if recorder.elapsed() >= Self.confirmAfterSeconds { confirmCancel = true } else { onCancel() }
            }
            .buttonStyle(.twSecondary)
            .keyboardShortcut(.cancelAction)
            .controlSize(.large)
            Button(action: onStop) {
                Label("Stop and Analyze", systemImage: "stop.fill")
            }
            .buttonStyle(.tw(.record, size: .large))
            .keyboardShortcut(.defaultAction)
            .disabled(recorder.phase == .preparing)
        }
        .confirmationDialog("Discard Recording?", isPresented: $confirmCancel) {
            Button("Discard", role: .destructive, action: onCancel)
            Button("Stop and Analyze", action: onStop)
            Button("Keep Recording", role: .cancel) {}
        } message: {
            Text("The recording so far will be deleted and not analyzed.")
        }
    }

    /// After this recording duration, "Cancel" (also Esc) will be asked.
    static let confirmAfterSeconds: Double = 5

    private var title: String {
        switch recorder.phase {
        case .preparing: return "Starting microphone …"
        case .countIn: return "Count-in …"
        default: return "Recording"
        }
    }

    private func subtitle(now: Date) -> String {
        let s = recorder.elapsed(at: now)
        let time = String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
        let settings = recorder.settings
        let metro = settings.metronome ? "Metronome \(Int(settings.tempoBPM)) BPM · \(settings.time) time" : "without metronome"
        let count = recorder.recognizedCount == 1 ? "1 note recognized" : "\(recorder.recognizedCount) notes recognized"
        return "\(time) · \(metro) · \(count)"
    }
}

/// Pulsating recording point (static when "reduce movement").
private struct RecordingDot: View {
    var active: Bool
    @ReduceMotion private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(active ? Theme.wrong : Theme.Palette.inkFaint)
            .frame(width: 18, height: 18)
            .overlay(Circle().stroke(Theme.wrong.opacity(active ? 0.35 : 0), lineWidth: 6).scaleEffect(pulse ? 1.6 : 1).opacity(pulse ? 0 : 1))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
            }
            .accessibilityLabel(active ? "Recording" : "Recording prepared")
    }
}

/// Running note track: x = time (last 8 s), y = pitch. Hand colors by split point – like keyboard and falling
/// notes only with “Color hands” (Settings → Appearance).
struct LiveNoteRoll: View {
    var notes: [WorkshopLiveNote]
    var now: Date
    /// From here, right hand (the split point, with which the recording will be set later).
    var splitPoint = 60
    var window: TimeInterval = 8
    @Environment(\.colorScheme) private var scheme
    @AppStorage(SettingsKeys.colorByHand) private var colorByHand = true

    private func color(_ midi: Int) -> Color {
        guard colorByHand else { return Theme.upcoming }
        return midi >= splitPoint ? Theme.rightHand : Theme.leftHand
    }

    var body: some View {
        let naming = PitchNaming.standard
        Canvas { ctx, size in
            let gutter: CGFloat = 40
            let width = size.width - gutter
            let recent = notes.filter { ($0.end ?? now) > now.addingTimeInterval(-window) }
            let lo = min(48, recent.map(\.midi).min() ?? 48) - 2
            let hi = max(76, recent.map(\.midi).max() ?? 76) + 2
            let rows = CGFloat(hi - lo + 1)
            let rowH = size.height / rows
            func y(_ midi: Int) -> CGFloat { size.height - CGFloat(midi - lo + 1) * rowH }
            // ledger lines: all C, middle C emphasized; names in the left column.
            for m in lo...hi where m % 12 == 0 {
                let lineY = y(m) + rowH / 2
                ctx.stroke(Path { p in p.move(to: CGPoint(x: gutter, y: lineY)); p.addLine(to: CGPoint(x: size.width, y: lineY)) },
                           with: .color(Theme.Palette.ink.opacity(m == 60 ? 0.2 : 0.08)), lineWidth: m == 60 ? 1.2 : 0.8)
                ctx.draw(Text(naming.name(SpelledPitch.spelling(forMIDI: m))).font(Theme.Typo.small.weight(m == 60 ? .semibold : .regular))
                    .foregroundStyle(Theme.Palette.inkSoft),
                         at: CGPoint(x: gutter / 2 - 2, y: lineY))
            }
            for n in recent {
                let x0 = gutter + width * CGFloat(1 - now.timeIntervalSince(n.start) / window)
                let x1 = gutter + width * CGFloat(1 - now.timeIntervalSince(n.end ?? now) / window)
                let left = max(gutter, x0)
                let r = CGRect(x: left, y: y(n.midi) + 1, width: max(4, x1 - left), height: max(4, rowH - 2))
                ctx.fill(Path(roundedRect: r, cornerRadius: min(4, r.height / 2)), with: .color(color(n.midi).opacity(n.end == nil ? 1 : 0.75)))
                if r.width > 26 && rowH >= 9 {
                    ctx.draw(Text(naming.name(SpelledPitch.spelling(forMIDI: n.midi), withOctave: false))
                        .font(.system(size: min(11, rowH - 1), weight: .semibold)).foregroundStyle(Theme.Palette.onBrand),
                             at: CGPoint(x: r.minX + 12, y: r.midY))
                }
            }
            if recent.isEmpty {
                ctx.draw(Text("Start playing – recognized notes appear here.").font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft),
                         at: CGPoint(x: gutter + width / 2, y: size.height / 2))
            }
        }
        .accessibilityLabel("Notes recognized live")
        .accessibilityValue(notes.suffix(8).map { PitchLabel.name($0.midi) }.joined(separator: ", "))
    }
}
