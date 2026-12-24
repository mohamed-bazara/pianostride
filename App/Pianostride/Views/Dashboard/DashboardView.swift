import Learning
import MusicCore
import SwiftUI

/// Progress (FEATURE-SPEC §12): Practice time, skills, development, heatmap, best performances,
/// level/series, badges, recordings and weekly performance.
struct DashboardView: View {
    /// Sections (snapshots show the long side in parts).
    enum Part { case all, overview, insights, media }

    /// Fixed data instead of the database (snapshots); nil = real data.
    var preview: DashboardData?
    var part: Part = .all
    /// Preselected heatmap key (snapshots).
    var sampleSelectedKey: Int?

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var selectedKey: Int?
    @State private var recordingPerformance = false
    @State private var player = DashboardAudioPlayer()

    private var data: DashboardData { preview ?? model.workshop.dashboard.data }

    var body: some View {
        let store = model.workshop.dashboard
        Page(title: "Progress", subtitle: "What you can do and what comes next") {
            if let error = store.error, preview == nil { InfoBanner(kind: .warning, text: error) }
            if preview == nil && !store.loadedOnce && !isSnapshot {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Loading statistics …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            } else if data.isEmpty {
                emptyState
            } else {
                if part == .all || part == .overview { overview }
                if part == .all || part == .insights { insights }
                if part == .all || part == .media { media }
            }
        }
        .workshopSnapshotTop()
        .task {
            guard preview == nil, !isSnapshot else { return }
            await model.workshop.reloadDashboard()
        }
        .onDisappear { player.stop() }
        // "Something hurts" (here or in the settings window): also pause playback of a recording.
        .onReceive(NotificationCenter.default.publisher(for: HealthMonitor.painReported)) { _ in player.stop() }
        .sheet(isPresented: $recordingPerformance) {
            PerformanceRecordSheet().environment(model)
        }
    }

    // MARK: Overview

    @ViewBuilder
    private var overview: some View {
        HStack(spacing: Theme.Space.m) {
            StatTile(value: "\(Int(data.minutesThisWeek.rounded())) min",
                     label: "practiced this week", symbol: "clock", tint: Theme.rightHand)
            StatTile(value: data.streakCurrent == 1 ? "1 week" : "\(data.streakCurrent) weeks",
                     label: "Streak · \(data.thisWeekDays) of \(data.goalDays) days", symbol: "flame", tint: Theme.warm)
            LevelTileCompact(level: data.level, xp: data.xp)
            StatTile(value: "\(data.lessonsCompleted) lessons", label: "\(data.lessonStars) stars · \(data.repertoireCount) pieces",
                     symbol: "star", tint: Theme.gold)
        }
        PracticeTimeCard(data: data)
        HStack(alignment: .top, spacing: Theme.Space.l) {
            SkillRadarCard(data: data).frame(maxWidth: .infinity)
            SkillTrendCard(data: data).frame(maxWidth: .infinity)
        }
    }

    // MARK: Assessment

    @ViewBuilder
    private var insights: some View {
        StrengthsCard(data: data)
        KeyHeatmapCard(data: data, selectedKey: Binding(get: { selectedKey ?? sampleSelectedKey }, set: { selectedKey = $0 })) { midi in
            practice(around: midi)
        }
        HStack(alignment: .top, spacing: Theme.Space.l) {
            GameBestsCard(data: data).frame(maxWidth: .infinity)
            BadgesCard(data: data).frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Recordings and health

    @ViewBuilder
    private var media: some View {
        WeeklyPerformanceCard(data: data, player: player, urlFor: url(for:)) { recordingPerformance = true }
        RecordingsCard(data: data, player: player, urlFor: url(for:),
                       onDelete: { item in Task { await model.workshop.deleteRecording(item) } },
                       onTranscribe: { item in
                           guard let url = url(for: item) else { return }
                           model.workshop.openRecording(at: url, title: item.title)
                       })
        healthCard
    }

    private func url(for item: DashboardData.RecordingItem) -> URL? { model.workshop.recordingURL(item) }

    private func practice(around midi: Int) {
        let black = KeyboardRange.isBlackKey(midi)
        let lo = max(KeyboardRange.lowest, midi - 4), hi = min(KeyboardRange.highest, midi + 4)
        let config = NoteFlashConfig(clef: midi < 60 ? .bass : .treble, accidentals: black ? .sharps : .natural,
                                     customRange: lo...hi, mode: .zen, weakSpots: true)
        // The page remains under the game (no `onDisappear`): pause a running recording.
        player.stop()
        model.startGame(.noteFlash(config))
    }

    // MARK: Health

    private var healthCard: some View {
        let health = model.workshop.health
        return HStack(alignment: .center, spacing: Theme.Space.l) {
            Image(systemName: "figure.mind.and.body")
                .font(.system(size: 20))
                .foregroundStyle(Theme.Palette.brand)
                .frame(width: 40, height: 40)
                .background(Theme.Palette.brandSoft, in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Space.s) {
                    Text("Health").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    InfoTip(text: "After \(AppSettings.breakMinutes) minutes of active practice the app gently reminds you to take a break. If something hurts, stop immediately.")
                }
                Text(health.activeMinutes > 0
                     ? "\(health.activeMinutes) min of active practice since the last break."
                     : "Start relaxed, loosen up in between.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            PainButton(monitor: health).controlSize(.large)
        }
        .card()
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            VStack(spacing: Theme.Space.m) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(Theme.Palette.brand)
                    .frame(width: 76, height: 76)
                    .background(Theme.Palette.brandSoft, in: Circle())
                Text("Your progress will grow here soon").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                Text("After your first practice session you will see practice time, skills and keys that are still shaky here.")
                    .font(Theme.Typo.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.Palette.inkSoft)
                    .frame(maxWidth: 480)
                    .help("Areas: \(Self.areaList)")
                HStack(spacing: Theme.Space.m) {
                    Button("Go to Daily Plan") { model.selectedSection = .today }
                        .buttonStyle(.twPrimary)
                    Button("View Learning Path") { model.selectedSection = .path }
                        .buttonStyle(.twSecondary)
                }
                .controlSize(.large)
                .padding(.top, Theme.Space.s)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Space.xl)
            .card()
            // Each card at its own height, top-aligned (the empty weekly performance does not extend to the
            // height of the badges).
            HStack(alignment: .top, spacing: Theme.Space.l) {
                WeeklyPerformanceCard(data: data, player: player, urlFor: url(for:)) { recordingPerformance = true }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                BadgesCard(data: data)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            healthCard
        }
    }
}

extension DashboardView {
    /// "Note Reading, Rhythm, ..., Technique and repertoire" - names from `SkillArea` (Glossary: Beach
    /// names).
    static var areaList: String {
        let names = DashboardData.SkillArea.allCases.map(\.title)
        return names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    }
}

/// Level with XP progress (compact tile).
private struct LevelTileCompact: View {
    var level: LevelProgress
    var xp: Int

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            ZStack {
                Circle().stroke(Theme.Palette.track, lineWidth: 4)
                Circle().trim(from: 0, to: level.fraction)
                    .stroke(Theme.Palette.brass, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(level.level)").font(Theme.Typo.number(size: 13)).foregroundStyle(Theme.Palette.ink)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("Level \(level.level)").font(Theme.Typo.number(size: 20)).foregroundStyle(Theme.Palette.ink)
                Text("\(xp.formatted(.number.locale(Locale(identifier: "en_GB")))) XP · \(max(0, level.xpForNextLevel - level.xpIntoLevel)) to go")
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .card(padding: Theme.Space.m)
        .accessibilityElement(children: .combine)
    }
}
