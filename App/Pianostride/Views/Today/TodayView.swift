import Learning
import MusicCore
import MusicIO
import Practice
import SwiftUI

/// "Today": Greeting, daily plan (5/30 min.), weekly goal and series, next step.
struct TodayView: View {
    @Environment(AppModel.self) private var model
    @State private var exercise: TodayExercise?
    @State private var activeBlock: Int?
    @State private var startError: String?

    var body: some View {
        @Bindable var learning = model.learning
        Page(title: Self.greeting(for: Date()), subtitle: Self.dateLine(for: Date()), info: Self.warmUpInfo) {
            if learning.curriculum == nil && learning.loadError == nil {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Creating your plan …").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                }
            } else {
                HStack(alignment: .top, spacing: Theme.Space.l) {
                    PlanCard(onStart: start)
                        .frame(maxWidth: .infinity)
                    VStack(spacing: Theme.Space.m) {
                        WeekGoalTile()
                        LevelTile()
                        StatTile(value: learning.dueCardCount == 1 ? "1 card" : "\(learning.dueCardCount) cards",
                                 label: learning.dueCardCount == 0 ? "Review: nothing due" : "due for review",
                                 symbol: "rectangle.stack", tint: Theme.Palette.brand)
                    }
                    .frame(width: 260)
                }
                if let startError { InfoBanner(kind: .warning, text: startError) }
                // The "Today" button has one main button for the daily plan; "Next" is secondary here.
                NextStepCard(title: "Next step on the learning path", shortcut: false, prominent: false)
            }
        }
        .wegSnapshotTop()
        .task { if !SnapshotRunner.isActive { await learning.refreshForToday() } }
        .sheet(item: $exercise) { item in
            TodayExerciseSheet(exercise: item) { done in finishBlock(done: done); exercise = nil }
                .environment(model)
        }
    }

    // MARK: Start

    private func start(_ block: PlanBlock) {
        let learning = model.learning
        startError = nil
        activeBlock = block.id
        let stage = learning.currentStage?.number ?? 0
        switch block.target {
        case .lesson(let id)?:
            // If the planned lesson is still locked (e.g., the second lesson component, the previous one
            // hasn't been completed yet), the recommended ones should be played – for the same component.
            var lessonID = id
            if let planned = learning.lesson(id), !learning.isUnlocked(planned),
               let recommended = learning.recommendation?.lessonID {
                lessonID = recommended
            }
            learning.start(lessonID: lessonID, purpose: .daily(blockID: block.id))
        case .piece(let id)?:
            do {
                let score = try learning.score(pieceID: id)
                var r = PracticeRequest(title: learning.pieceTitle(id) ?? score.title, subtitle: block.title, score: score)
                r.level = stage
                r.context = .daily(blockID: "\(block.id)")
                startPractice(r)
            } catch {
                startError = "The piece could not be loaded: \(error.localizedDescription)"
            }
        case .pieceExcerpt(let id)?:
            startExcerpt(pieceID: id, block: block, stage: stage)
        case .exercise(let name)?:
            if name == "loosen" {
                exercise = TodayExercise(kind: .loosen, title: block.title)
            } else if let tnt = Self.fiveFingerTNT(name), let score = try? TNT.parse(tnt) {
                var r = PracticeRequest(title: score.title, subtitle: "Warm-Up", score: score)
                r.level = stage
                r.context = .daily(blockID: "\(block.id)")
                startPractice(r)
            } else {
                exercise = TodayExercise(kind: .loosen, title: block.title)
            }
        case .cards(let kind, let ids)?:
            switch kind {
            case .chord: startGame(.chordFlash(level: max(1, stage)))
            case .interval: startGame(.ear(kind: .interval, level: 1, count: 8))
            case .rhythm: startGame(.rhythm(level: max(1, stage), count: 6, patternTNT: nil))
            default:
                let midis = ids.compactMap { CardID($0)?.midi }
                startGame(.noteFlash(Self.noteFlashConfig(midis)))
            }
        case .noteFlash(let midis)?:
            startGame(.noteFlash(Self.noteFlashConfig(midis)))
        case .chordFlash(let level)?:
            startGame(.chordFlash(level: level))
        case .sightReading(let level)?:
            startGame(.sightReading(level: level))
        case .rhythm(let level)?:
            startGame(.rhythm(level: level, count: 6, patternTNT: nil))
        case .ear(let kind, let level)?:
            startGame(.ear(kind: kind, level: level, count: 6))
        case .improvise(let scale, let tonic, let backing)?:
            startGame(.improvise(ImproviseStep(scale: scale, tonic: tonic, backing: backing)))
        case .findKeys?:
            exercise = TodayExercise(kind: .findKeys, title: block.title)
        case nil:
            Task { await learning.markBlockDone(block.id) }
        }
    }

    /// Outline: a section of the piece in waiting mode (the first one still without ★★, so it can proceed).
    /// Counts toward the piece (medal, best score), not as free practice.
    private func startExcerpt(pieceID id: String, block: PlanBlock, stage: Int) {
        let learning = model.learning
        Task {
            do {
                let excerpt = try await learning.dailyExcerpt(pieceID: id)
                let title = learning.pieceTitle(id) ?? excerpt.score.title
                var r = PracticeRequest(title: title, subtitle: "Excerpt", score: excerpt.score)
                if let section = excerpt.section, excerpt.score.measures.count > section.measures.count {
                    r.measures = section.measures
                    let from = section.measures.lowerBound + 1, to = section.measures.upperBound + 1
                    r.subtitle = from == to ? "Excerpt: measure \(from)" : "Excerpt: measures \(from)–\(to)"
                }
                r.mode = .wait
                r.level = stage
                // As with practicing from the Library (LibraryCoordinator.practice).
                r.targetTempoPercent = 100
                r.helpLevel = PracticeConfiguration.defaultHelpLevel(level: stage)
                r.countInBars = PracticeConfiguration.defaultCountInBars(level: stage)
                r.context = .piece(pieceID: id, variant: excerpt.variantID)
                guard activeBlock == block.id else { return }
                startPractice(r)
            } catch {
                startError = "The piece could not be loaded: \(error.localizedDescription)"
            }
        }
    }

    /// Player or game in the entire window; then check the component box (not when you cancel).
    private func startPractice(_ request: PracticeRequest) {
        model.startPractice(request) { outcome in finishBlock(done: !outcome.cancelled) }
    }

    private func startGame(_ game: GameLaunch) {
        model.startGame(game) { outcome in finishBlock(done: !outcome.cancelled) }
    }

    private func finishBlock(done: Bool) {
        guard done, let id = activeBlock else { return }
        activeBlock = nil
        Task { await model.learning.markBlockDone(id) }
    }

    private static func noteFlashConfig(_ midis: [Int]) -> NoteFlashConfig {
        guard let lo = midis.min(), let hi = midis.max() else { return NoteFlashConfig(mode: .zen) }
        return NoteFlashConfig(clef: hi < 60 ? .bass : .treble, customRange: lo...max(hi, lo + 4), mode: .zen, weakSpots: true)
    }

    /// Five-finger position as TNT (upward, downward, closing tone) – for “fiveFinger:C:right”, etc.; the
    /// position also matters for “scale:…“ (the daily plan calls both “D Position”, etc.). The title comes
    /// from `Pentascale.displayName` (glossary: “C Position”, note names via `PitchNaming`).
    static func fiveFingerTNT(_ exercise: String) -> String? {
        let parts = exercise.split(separator: ":").map(String.init)
        guard parts.count == 3, parts[0] == "fiveFinger" || parts[0] == "scale" else { return nil }
        // TNT notation of the tones (input format, not displayed).
        let table: [String: (rh: [String], lh: [String])] = [
            "C": (["C4", "D4", "E4", "F4", "G4"], ["C3", "D3", "E3", "F3", "G3"]),
            "G": (["G4", "A4", "B4", "C5", "D5"], ["G2", "A2", "B2", "C3", "D3"]),
            "F": (["F4", "G4", "A4", "Bb4", "C5"], ["F3", "G3", "A3", "Bb3", "C4"]),
            "D": (["D4", "E4", "F#4", "G4", "A4"], ["D3", "E3", "F#3", "G3", "A3"]),
            "A": (["A4", "B4", "C#5", "D5", "E5"], ["A2", "B2", "C#3", "D3", "E3"]),
            "Bb": (["Bb3", "C4", "D4", "Eb4", "F4"], ["Bb2", "C3", "D3", "Eb3", "F3"]),
        ]
        guard let entry = table[parts[1]], let tonic = TheoryNames.pitch(parts[1], octave: 4) else { return nil }
        let title = Pentascale(tonic: tonic, mode: .major).displayName
        func line(_ n: [String], _ f: [Int]) -> String {
            "\(n[0])q:\(f[0]) \(n[1])q:\(f[1]) \(n[2])q:\(f[2]) \(n[3])q:\(f[3]) | \(n[4])q:\(f[4]) \(n[3])q \(n[2])q \(n[1])q | \(n[0])w:\(f[0]) |."
        }
        var tnt = "title: \(title)\ntime: 4/4\ntempo: 72\nkey: \(parts[1])\n"
        if parts[2] != "left" { tnt += "RH: " + line(entry.rh, [1, 2, 3, 4, 5]) + "\n" }
        if parts[2] == "both" || parts[2] == "left" { tnt += "LH: " + line(entry.lh, [5, 4, 3, 2, 1]) + "\n" }
        return tnt
    }

    /// Entry and health notice (formerly permanent tip banner), now behind the ⓘ at the title.
    static let warmUpInfo = "Start relaxed: drop your shoulders, shake out your hands, play very lightly for the first few minutes. If something hurts, stop and take a break – if in doubt, have it checked by a doctor."

    static func greeting(for date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<11: return "Good Morning"
        case 11..<17: return "Good Afternoon"
        case 17..<23: return "Good Evening"
        default: return "Hello"
        }
    }

    static func dateLine(for date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "en_GB")))
            + " · Your plan for today"
    }
}

struct TodayExercise: Identifiable {
    enum Kind { case loosen, findKeys }
    let id = UUID()
    var kind: Kind
    var title: String
}

// MARK: - Daily plan

private struct PlanCard: View {
    @Environment(AppModel.self) private var model
    var onStart: (PlanBlock) -> Void

    var body: some View {
        @Bindable var learning = model.learning
        let blocks = learning.plan?.blocks ?? []
        let done = blocks.filter { learning.completedBlocks.contains($0.id) }.count
        let next = blocks.first { !learning.completedBlocks.contains($0.id) }
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Daily Plan").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                    Text(blocks.isEmpty ? "Creating …"
                                        : "\(done) of \(blocks.count) done · \(learning.plan?.totalMinutes ?? 0) minutes")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).monospacedDigit()
                }
                Spacer()
                WegSegmented(options: [(5, "5 min"), (30, "30 min")], selection: $learning.dailyMinutes)
                    .accessibilityLabel("Length of the daily plan")
            }
            WegProgressBar(fraction: learning.planFraction, tint: done == blocks.count && !blocks.isEmpty ? Theme.correct : Theme.Palette.brand)
            VStack(spacing: 0) {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { i, block in
                    if i > 0 { TwDivider().padding(.leading, 44) }
                    PlanBlockRow(block: block, number: i + 1, done: learning.completedBlocks.contains(block.id),
                                 isNext: next?.id == block.id, onStart: { onStart(block) })
                }
            }
            HStack(spacing: Theme.Space.m) {
                if let next {
                    Button { onStart(next) } label: {
                        Label(done == 0 ? "Start Plan" : "Continue with Block \((blocks.firstIndex(of: next) ?? 0) + 1)",
                              systemImage: "play.fill").padding(.horizontal, Theme.Space.s)
                    }
                    .buttonStyle(.twPrimary).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Start the next block (⌘↩) – blocks can also be started individually")
                } else if !blocks.isEmpty {
                    Label("Plan completed. Anything more today is a bonus.", systemImage: "checkmark.seal.fill")
                        .font(Theme.Typo.heading).foregroundStyle(Theme.Palette.correctInk)
                }
                Spacer(minLength: 0)
            }
        }
        .card(padding: Theme.Space.xl)
    }
}

private struct PlanBlockRow: View {
    var block: PlanBlock
    var number: Int
    var done: Bool
    var isNext: Bool
    var onStart: () -> Void

    /// Titles without double type ("Insert: ..." is already in the line above).
    private var displayTitle: String {
        let prefix = block.kind.displayName + ": "
        guard block.title.hasPrefix(prefix) else { return block.title }
        let rest = block.title.dropFirst(prefix.count)
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    var body: some View {
        let tint = Theme.Palette.brand
        HStack(spacing: Theme.Space.m) {
            ZStack {
                if done {
                    Circle().fill(Theme.Palette.correctSoft)
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.Palette.correctInk)
                } else if isNext {
                    Circle().fill(Theme.Palette.brand)
                    Text("\(number)").font(Theme.Typo.number(size: 12)).foregroundStyle(Theme.Palette.onBrand)
                } else {
                    Circle().strokeBorder(Theme.Palette.lineStrong, lineWidth: 1.5)
                    Text("\(number)").font(Theme.Typo.number(size: 12)).foregroundStyle(Theme.Palette.ink)
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: WegStyle.symbol(block.kind)).imageScale(.small)
                    Text(block.kind.displayName)
                    if block.isNewMaterial { WegChip(text: "New", tint: Theme.Palette.brand) }
                }
                .font(Theme.Typo.small.weight(.medium))
                .foregroundStyle(tint)
                Text(displayTitle).font(Theme.Typo.body.weight(.medium))
                    .foregroundStyle(done ? Theme.Palette.inkSoft : Theme.Palette.ink)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Space.m)
            Text(WegStyle.minutes(block.minutes)).font(Theme.Typo.meta).monospacedDigit().foregroundStyle(Theme.Palette.inkSoft)
                .frame(width: 52, alignment: .trailing)
            Button(action: onStart) {
                Text(done ? "Again" : "Start").frame(minWidth: 44)
            }
            .buttonStyle(.tw(done ? .quiet : .secondary, size: .small))
        }
        .padding(.vertical, Theme.Space.s + 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(number). \(block.kind.displayName): \(block.title), \(block.minutes) minutes\(done ? ", done" : "")")
    }
}

// MARK: - Tiles

private struct WeekGoalTile: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let learning = model.learning
        let goal = learning.weeklyGoalDays
        let streak = learning.streak
        let days = streak?.thisWeekDays ?? 0
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                Label("Weekly Goal", systemImage: "calendar").font(Theme.Typo.meta.weight(.semibold))
                    .foregroundStyle(Theme.Palette.correctInk)
                Spacer()
                if streak?.thisWeekGoalReached == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.Palette.correct) }
            }
            Text("\(min(days, 7)) of \(goal) practice days").font(Theme.Typo.heading).monospacedDigit()
                .foregroundStyle(Theme.Palette.ink)
            HStack(spacing: 5) {
                ForEach(0..<max(goal, min(days, 7)), id: \.self) { i in
                    Capsule().fill(i < days ? Theme.Palette.correct : Theme.Palette.track).frame(height: 6)
                }
            }
            Text(caption(streak)).font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: Theme.Space.m)
        .accessibilityElement(children: .combine)
    }

    private func caption(_ s: StreakStatus?) -> String {
        guard let s else { return "No practice days this week yet." }
        let streakText = s.current == 1 ? "Streak: 1 week" : "Streak: \(s.current) weeks"
        if s.thisWeekGoalReached { return "Goal reached · \(streakText)" }
        let missing = s.daysMissingThisWeek == 1 ? "1 day to go" : "\(s.daysMissingThisWeek) days to go"
        return "\(missing) · \(streakText)" + (s.jokerAvailable ? " · joker ready" : "")
    }
}

private struct LevelTile: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let progress = model.learning.levelProgress
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Label("Level \(progress.level)", systemImage: "bolt.fill").font(Theme.Typo.meta.weight(.semibold))
                .foregroundStyle(Theme.Palette.brass)
            Text("\(model.learning.totalXP.formatted(.number.locale(Locale(identifier: "en_GB")))) XP")
                .font(Theme.Typo.heading).monospacedDigit().foregroundStyle(Theme.Palette.ink)
            WegProgressBar(fraction: progress.fraction, tint: Theme.Palette.brass)
            Text("\(progress.xpForNextLevel - progress.xpIntoLevel) XP to level \(progress.level + 1)")
                .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: Theme.Space.m)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Record and find keys

private struct TodayExerciseSheet: View {
    var exercise: TodayExercise
    var onFinish: (Bool) -> Void
    @State private var flow = LessonFlowModel(
        lesson: Lesson(id: "heute.tasten", title: "Find Keys", strands: [.reading],
                       steps: [.findKeys(FindKeysStep(title: "All Cs from Left to Right",
                                                      instruction: "C is to the left of every group of two black keys. Play all six Cs, from the lowest to the highest.",
                                                      targets: [36, 48, 60, 72, 84, 96]))]),
        stage: nil, launch: LessonLaunch(lessonID: "heute.tasten"))
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            switch exercise.kind {
            case .loosen: loosen
            case .findKeys:
                if case .findKeys(let step)? = flow.lesson.steps.first {
                    LessonFindKeysView(flow: flow, step: step, index: 0)
                }
            }
            HStack {
                Button("Cancel") { onFinish(false) }.keyboardShortcut(.cancelAction).buttonStyle(.twSecondary)
                Spacer()
                Button { onFinish(true) } label: { Label("Done", systemImage: "checkmark").padding(.horizontal, Theme.Space.s) }
                    .buttonStyle(.twPrimary).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(exercise.kind == .findKeys && !flow.evaluation(at: 0).completed)
            }
        }
        .padding(Theme.Space.xxl)
        .frame(width: exercise.kind == .findKeys ? 980 : 620)
        .twSheet()
        .onDisappear { if flow.startedListening { model.audio.stopListening() } }
    }

    private var loosen: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            StepHeader(type: .setup, title: "Loosening Up Before Playing", caption: "Warm-Up", symbol: "figure.flexibility")
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { i, text in
                HStack(alignment: .top, spacing: Theme.Space.m) {
                    Text("\(i + 1)").font(Theme.Typo.number(size: 13))
                        .frame(width: 26, height: 26)
                        .background(Theme.Palette.brandSoft, in: Circle())
                        .foregroundStyle(Theme.Palette.brand)
                    Text(text).font(Theme.Typo.body).foregroundStyle(Theme.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("About two minutes. It is about relaxed arms, not speed.")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
        }
    }

    private static let steps = [
        "Raise your shoulders, hold briefly, let them drop – three times.",
        "Let your arms hang and shake out your hands loosely.",
        "Put your hands on your thighs: the curve that forms by itself is your hand shape.",
        "Right hand on C–D–E–F–G, strike each note very lightly, then the left hand.",
    ]
}
