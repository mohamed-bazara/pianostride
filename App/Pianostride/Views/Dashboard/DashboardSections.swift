import Learning
import MusicCore
import SwiftUI

// MARK: - Strengths and weaknesses in words

struct StrengthsCard: View {
    var data: DashboardData

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("In Words").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top, spacing: Theme.Space.m) {
                    Image(systemName: line.symbol)
                        .foregroundStyle(line.tint)
                        .frame(width: 22)
                    Text(LocalizedStringKey(line.text)).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private struct Line {
        var symbol: String
        var tint: Color
        var text: String
    }

    private var lines: [Line] {
        let rated = data.skills.filter { $0.value != nil && $0.attempts >= 3 }
        guard rated.count >= 2,
              let best = rated.max(by: { ($0.value ?? 0) < ($1.value ?? 0) }),
              let weakest = rated.min(by: { ($0.value ?? 0) < ($1.value ?? 0) }) else {
            return [Line(symbol: "sparkles", tint: Theme.warm,
                         text: "An assessment needs a few more exercises in several areas. The daily plan mixes them for you.")]
        }
        var out: [Line] = []
        out.append(Line(symbol: "hand.thumbsup", tint: Theme.correct,
                        text: "You are most confident in **\(best.area.title)** right now (\(percent(best.value))). That will carry you through new pieces."))
        if weakest.area != best.area {
            out.append(Line(symbol: "target", tint: Theme.upcoming,
                            text: "Most room to grow: **\(weakest.area.title)** (\(percent(weakest.value))). Good for that: \(weakest.area.practiceHint)."))
        }
        if let rising = rated.filter({ ($0.trend ?? 0) >= 0.04 }).max(by: { ($0.trend ?? 0) < ($1.trend ?? 0) }) {
            out.append(Line(symbol: "arrow.up.right", tint: Theme.correct,
                            text: "Much better than a month ago: **\(rising.area.title)** (+\(Int(((rising.trend ?? 0) * 100).rounded())) points)."))
        }
        if let falling = rated.filter({ ($0.trend ?? 0) <= -0.05 }).min(by: { ($0.trend ?? 0) < ($1.trend ?? 0) }) {
            out.append(Line(symbol: "arrow.down.right", tint: Theme.warm,
                            text: "**\(falling.area.title)** has been a little shakier lately – nothing to worry about, but a good candidate for the next session."))
        }
        if let key = data.weakKeys.first {
            let name = PitchLabel.name(key.midi)
            out.append(Line(symbol: "pianokeys", tint: Theme.wrong,
                            text: "You miss the key **\(name)** most often (\(percent(key.errorRate))). The heat map below shows a matching exercise."))
        }
        return out
    }

    private func percent(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "–" }
}

// MARK: - Personal bests

struct GameBestsCard: View {
    var data: DashboardData

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Personal Bests").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            if data.games.isEmpty {
                Text("No games played yet – you will find the games in Training.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(data.games.prefix(6).enumerated()), id: \.element.id) { i, g in
                        let info = Self.info(g.game)
                        if i > 0 { TwDivider() }
                        HStack(spacing: Theme.Space.m) {
                            Image(systemName: info.symbol)
                                .foregroundStyle(info.tint)
                                .frame(width: 28, height: 28)
                                .background(info.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(info.title).font(Theme.Typo.body.weight(.medium)).foregroundStyle(Theme.Palette.ink)
                                Text("\(g.playCount) rounds · " + (g.game == Self.readingCheckID ? "Reading Level" : "\(Int((g.accuracy * 100).rounded()))% correct"))
                                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                            }
                            Spacer()
                            Text("\(g.score)").font(Theme.Typo.number(size: 18)).foregroundStyle(Theme.Palette.ink)
                        }
                        .padding(.vertical, Theme.Space.s)
                        .help("Last on \(g.date.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB"))))")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    /// Game ID of the weekly check (Sight-Reading); the result is the reading level.
    static let readingCheckID = "readingCheck"

    /// Name, symbol, and color of a saved game – from `TrainingGame` (a source like in the training
    /// overview). The weekly check belongs to Sight Reading.
    static func info(_ game: String) -> (title: String, symbol: String, tint: Color) {
        if game == readingCheckID {
            return ("Weekly Check", TrainingGame.sightReading.symbol, TrainingGame.sightReading.tint)
        }
        if let g = TrainingGame(rawValue: game) { return (g.title, g.symbol, g.tint) }
        return (game, "gamecontroller", Theme.Palette.brand)
    }
}

// MARK: - Badges

struct BadgesCard: View {
    var data: DashboardData

    var body: some View {
        let earned = data.badges.filter(\.earned).count
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Badges").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                InfoTip(text: "Badges are only given for real milestones – no pressure to collect them. Move the pointer over a badge for details.")
                Spacer()
                Text("\(earned) of \(data.badges.count)").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).monospacedDigit()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.s), count: 5), spacing: Theme.Space.s) {
                ForEach(sorted) { b in BadgeTile(state: b) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    /// Reached first, then by progress.
    private var sorted: [DashboardData.BadgeState] {
        data.badges.enumerated().sorted { a, b in
            if a.element.earned != b.element.earned { return a.element.earned }
            if !a.element.earned, (a.element.progress ?? 0) != (b.element.progress ?? 0) {
                return (a.element.progress ?? 0) > (b.element.progress ?? 0)
            }
            return a.offset < b.offset
        }.map(\.element)
    }
}

private struct BadgeTile: View {
    var state: DashboardData.BadgeState

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(state.earned ? Theme.Palette.brassSoft : Theme.Palette.fill)
                    .frame(width: 40, height: 40)
                Image(systemName: state.badge.symbolName)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(state.earned ? Theme.Palette.brass : Theme.Palette.inkFaint)
            }
            Text(state.badge.title)
                .font(Theme.Typo.small.weight(state.earned ? .semibold : .regular))
                .foregroundStyle(state.earned ? Theme.Palette.ink : Theme.Palette.inkSoft)
                // Rather shrink a long single word slightly than break it in the middle.
                .lineLimit(state.badge.title.contains(" ") ? 2 : 1)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
                .frame(height: 30, alignment: .top)
            if !state.earned, let p = state.progress, p > 0 {
                ProgressBarThin(value: p).frame(width: 40)
            } else {
                Color.clear.frame(height: 3)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .help(state.badge.description + (state.earned ? "" : " (not reached yet)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(state.badge.title): \(state.earned ? "earned" : "not earned yet"). \(state.badge.description)")
    }
}

struct ProgressBarThin: View {
    var value: Double
    var tint: Color = Theme.gold
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.track)
                Capsule().fill(tint).frame(width: geo.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 3)
    }
}

// MARK: - Recordings and weekly performance

struct RecordingsCard: View {
    var data: DashboardData
    var player: DashboardAudioPlayer
    var urlFor: (DashboardData.RecordingItem) -> URL?
    var onDelete: (DashboardData.RecordingItem) -> Void
    /// Record in the workshop to convert to notes (nil = hide button).
    var onTranscribe: ((DashboardData.RecordingItem) -> Void)?
    @State private var pendingDelete: DashboardData.RecordingItem?
    @State private var showAll = false

    /// The card initially shows so many recordings; the rest via "Show all".
    private static let initialCount = 8

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recordings").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Spacer()
                Text(data.recordings.count == 1 ? "1 recording" : "\(data.recordings.count) recordings")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                if data.recordings.count > Self.initialCount {
                    Button(showAll ? "Show Fewer" : "Show All \(data.recordings.count)") { showAll.toggle() }
                        .buttonStyle(.tw(.link, size: .small))
                }
            }
            if data.recordings.isEmpty {
                Text("No recordings yet – Workshop recordings and your weekly performance end up here.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    let shown = showAll ? data.recordings : Array(data.recordings.prefix(Self.initialCount))
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { TwDivider() }
                        RecordingRow(item: r, playing: player.playingID == r.id,
                                     onPlay: { player.toggle(id: r.id, url: urlFor(r)) },
                                     onTranscribe: onTranscribe.map { action in { player.stop(); action(r) } },
                                     onDelete: { pendingDelete = r })
                    }
                }
            }
            if let e = player.error { InfoBanner(kind: .warning, text: e) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .card()
        .confirmationDialog("Delete Recording?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { item in
            Button("Delete", role: .destructive) {
                if player.playingID == item.id { player.stop() }
                onDelete(item)
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("“\(item.title)” will be permanently removed from this Mac.")
        }
    }
}

struct RecordingRow: View {
    var item: DashboardData.RecordingItem
    var playing: Bool
    var onPlay: () -> Void
    var onTranscribe: (() -> Void)?
    var onDelete: (() -> Void)?

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Button(action: onPlay) {
                Image(systemName: playing ? "stop.fill" : "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(playing ? Theme.Palette.onBrand : Theme.Palette.brand)
                    .frame(width: 28, height: 28)
                    .background(playing ? Theme.Palette.brand : Theme.Palette.brandSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Stop Playback" : "Play")
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                Text(item.createdAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
                    .locale(Locale(identifier: "en_GB"))))
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
            }
            Spacer()
            Text(Self.duration(item.duration)).font(Theme.Typo.meta.monospacedDigit()).foregroundStyle(Theme.Palette.ink)
            if let onTranscribe {
                Button(action: onTranscribe) { RowIcon(symbol: "music.note.list") }
                    .buttonStyle(.plain)
                    .help("Turn into notes in the Workshop")
                    .accessibilityLabel("Turn into notes in the Workshop")
            }
            if let onDelete {
                Button(action: onDelete) { RowIcon(symbol: "trash") }
                    .buttonStyle(.plain)
                    .help("Delete Recording")
                    .accessibilityLabel("Delete Recording")
            }
        }
        .padding(.vertical, Theme.Space.s)
    }

    static func duration(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

/// Small symbol field for line actions (drawn yourself, also visible in the snapshot).
private struct RowIcon: View {
    var symbol: String
    @State private var hovering = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13))
            .foregroundStyle(Theme.Palette.inkSoft)
            .frame(width: 28, height: 28)
            .background(hovering ? Theme.Palette.fill : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Weekly pre-play: record a piece of music each week and compare it with the previous week.
struct WeeklyPerformanceCard: View {
    var data: DashboardData
    var player: DashboardAudioPlayer
    var urlFor: (DashboardData.RecordingItem) -> URL?
    var onRecord: () -> Void

    private var calendar: Calendar { .pianostride() }

    var body: some View {
        let now = Date()
        let thisWeek = data.performances.first { calendar.isDate($0.createdAt, equalTo: now, toGranularity: .weekOfYear) }
        let lastWeekDate = calendar.date(byAdding: .weekOfYear, value: -1, to: now) ?? now
        let previous = data.performances.first { calendar.isDate($0.createdAt, equalTo: lastWeekDate, toGranularity: .weekOfYear) }
            ?? data.performances.first { $0.id != thisWeek?.id }
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Weekly Performance").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                InfoTip(text: thisWeek != nil && previous != nil
                        ? "Record one piece a week and compare it with the previous week. Listen to both in a row: what sounds more fluent, where do you no longer hesitate? The app deliberately doesn't judge expression and tone – you hear that best yourself."
                        : "Record the same piece or a new one once a week. After two weeks you can compare directly with the previous week here.")
                Spacer()
                // Framed button, red only in the sign: one main button on the side remains petrol.
                Button(action: onRecord) {
                    Label {
                        Text(thisWeek == nil ? "Record Performance" : "Record Again")
                    } icon: {
                        Image(systemName: "record.circle").foregroundStyle(Theme.Palette.record)
                    }
                }
                .buttonStyle(.twSecondary)
            }
            HStack(alignment: .top, spacing: Theme.Space.m) {
                PerformanceSlot(title: "This Week", item: thisWeek, player: player, urlFor: urlFor)
                PerformanceSlot(title: previous.map { slotTitle($0) } ?? "Previous Week", item: previous, player: player, urlFor: urlFor)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private func slotTitle(_ item: DashboardData.RecordingItem) -> String {
        calendar.isDate(item.createdAt, equalTo: calendar.date(byAdding: .weekOfYear, value: -1, to: Date()) ?? Date(),
                        toGranularity: .weekOfYear) ? "Previous Week" : "Latest"
    }
}

private struct PerformanceSlot: View {
    var title: String
    var item: DashboardData.RecordingItem?
    var player: DashboardAudioPlayer
    var urlFor: (DashboardData.RecordingItem) -> URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title.uppercased()).font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.inkSoft)
            if let item {
                RecordingRow(item: DashboardData.RecordingItem(id: item.id, title: pieceName(item), createdAt: item.createdAt,
                                                               duration: item.duration, relativePath: item.relativePath),
                             playing: player.playingID == item.id,
                             onPlay: { player.toggle(id: item.id, url: urlFor(item)) }, onDelete: nil)
            } else {
                Text("No recording yet").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkFaint).padding(.vertical, Theme.Space.m)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Palette.fill, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
    }

    /// "Weekly preview · Week 43 · Piece" → "Piece" (or week indication).
    private func pieceName(_ item: DashboardData.RecordingItem) -> String {
        let parts = item.title.components(separatedBy: " · ")
        return parts.count >= 3 ? parts[2...].joined(separator: " · ") : (parts.count == 2 ? parts[1] : item.title)
    }
}

/// Recording of the weekly performance (sheet).
struct PerformanceRecordSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var piece = ""
    @State private var confirmCancel = false
    @State private var saving = false

    var body: some View {
        let workshop = model.workshop
        let recorder = workshop.performance
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Text("Record Weekly Performance").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
            Text("Play it all the way through once. Mistakes are part of it – just keep going.")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            TextField("Piece (e.g. “Ode to Joy”)", text: $piece)
                .textFieldStyle(.roundedBorder)
                .disabled(recorder.isActive)
            HStack(spacing: Theme.Space.m) {
                Circle().fill(recorder.phase == .recording ? Theme.wrong : Theme.Palette.inkFaint.opacity(0.5)).frame(width: 12, height: 12)
                TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                    Text(RecordingRow.duration(recorder.elapsed(at: tl.date))).font(Theme.Typo.number(size: 22))
                }
                LevelMeter(level: model.audio.level)
            }
            if case .failed(let message) = recorder.phase { InfoBanner(kind: .warning, text: message) }
            if let error = workshop.performanceError { InfoBanner(kind: .warning, text: error) }
            HStack {
                Button("Cancel", role: .cancel) {
                    // Esc may not reject a longer recording without asking first.
                    if recorder.isActive && recorder.elapsed() >= WorkshopRecordingView.confirmAfterSeconds {
                        confirmCancel = true
                    } else {
                        close()
                    }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(saving)
                Spacer()
                if recorder.isActive {
                    Button {
                        saving = true
                        Task {
                            // Close only on success - otherwise the reason (too short, memory error) remains
                            // visible.
                            if await workshop.finishPerformance() { dismiss() }
                            saving = false
                        }
                    } label: { Label("Done – Save", systemImage: "stop.fill") }
                        .buttonStyle(.twPrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(saving || recorder.phase == .preparing)
                } else {
                    Button { workshop.startPerformance(pieceTitle: piece) } label: { Label("Start Recording", systemImage: "record.circle") }
                        .buttonStyle(.tw(.record))
                        .keyboardShortcut(.defaultAction)
                        .disabled(saving)
                }
            }
        }
        .padding(Theme.Space.xl)
        .frame(width: 480)
        .twSheet()
        .onDisappear {
            // Sheet disappeared without "Cancel" / "Done" (e.g., switched to a section above the menu): do
            // not continue recording in an invisible state, but save it as you would with "Done - Save".
            guard model.workshop.performance.isActive else { return }
            Task {
                if !(await model.workshop.finishPerformance()) { model.workshop.performance.reset() }
            }
        }
        .confirmationDialog("Discard Performance?", isPresented: $confirmCancel) {
            Button("Discard", role: .destructive) { close() }
            Button("Keep Recording", role: .cancel) {}
        } message: {
            Text("The recording so far will be deleted. “Done – Save” keeps it.")
        }
    }

    private func close() {
        model.workshop.cancelPerformance()
        model.workshop.performance.reset()
        dismiss()
    }
}
