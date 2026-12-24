import Learning
import MusicCore
import Notation
import Practice
import SwiftUI

/// The practice screen (player). Contract: shows `request`, calls `onFinish` exactly once (even on
/// cancellation).
///
/// Process: When the player appears, the microphone and recognition (`AudioService`) are started, and a
/// `PracticeSession` with playback is created through the engine. When the player disappears, everything is
/// cleanly terminated; the microphone started by the player is turned off again.
struct PracticePlayerView: View {
    let request: PracticeRequest
    let onFinish: (PracticeOutcome) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var controller: PlayerController?

    var body: some View {
        ZStack {
            if let controller {
                PlayerScreen(controller: controller, frame: controller.liveFrame())
            } else {
                Theme.Palette.page
            }
        }
        .healthNoticeInset()
        // "Something hurts" (also from the settings window): stop the running process.
        .onReceive(NotificationCenter.default.publisher(for: HealthMonitor.painReported)) { _ in controller?.pauseForPain() }
        .task {
            if controller == nil { controller = PlayerController(request: request, onFinish: onFinish) }
            guard let controller else { return }
            if isSnapshot {
                controller.prepareOffline()
            } else {
                await controller.prepare(model: model)
            }
        }
        .onDisappear { controller?.viewDisappeared() }
    }
}

// MARK: - Display state

/// Everything a player's picture needs - from the current session or (snapshot) static.
struct PlayerFrame {
    var phase: PracticePhase = .ready
    var highlights: [Int: HighlightKind] = [:]
    var expectedKeys: Set<Int> = []
    var wrongKeys: Set<Int> = []
    var heardKeys: Set<Int> = []
    var position: PracticePosition = .start
    var progress: PracticeProgress = .zero
    var stats = LiveStats()
    var tempoPercent: Double = 100
    var helpSuggested = false
    var isRunning = false
    var timeline: Timeline
    var otherNotes: [TimelineNote] = []
    var dimmedEvents: Set<Int> = []
    var notesByEvent: [Int: [TimelineNote]] = [:]
    var lastPass: (stars: Int, accuracy: Double)?
    /// Position for falling notes (live from playback).
    var time: @MainActor () -> Double

    /// Practiced timeline, pale notes of the other hand and blurred events.
    static func decorations(score: Score, hands: HandSelection, measures: ClosedRange<Int>?)
        -> (timeline: Timeline, otherNotes: [TimelineNote], dimmed: Set<Int>) {
        let practiced = Timeline(score: score, hands: hands, measureRange: measures)
        let all = Set(Timeline(score: score).notes.map(\.eventID))
        let dimmed = all.subtracting(practiced.notes.map(\.eventID))
        let other: [TimelineNote] = switch hands {
        case .both: []
        case .left: Timeline(score: score, hands: .right, measureRange: measures).notes
        case .right: Timeline(score: score, hands: .left, measureRange: measures).notes
        }
        return (practiced, other, dimmed)
    }
}

extension PlayerController {
    /// Reads the observable state of the session (the view is redrawn when changes are made).
    func liveFrame() -> PlayerFrame {
        var f = PlayerFrame(timeline: session?.timeline ?? fallbackTimeline,
                            otherNotes: otherNotes, dimmedEvents: dimmedEvents,
                            time: { [weak self] in self?.audiblePosition() ?? 0 })
        f.tempoPercent = tempoPercent
        guard let s = session else { return f }
        f.phase = s.phase
        f.highlights = s.highlights
        f.expectedKeys = s.expectedKeys
        f.wrongKeys = s.wrongKeys
        f.heardKeys = s.heardKeys
        f.position = s.currentPosition
        f.progress = s.progress
        f.stats = s.liveStats
        f.helpSuggested = s.helpSuggested
        f.isRunning = s.isRunning
        f.notesByEvent = notesByEvent
        if let last = s.lastSummary { f.lastPass = (last.stars, last.attempt.accuracy) }
        return f
    }
}

// MARK: - Screen

/// Structure: control bar · score and/or falling notes · keyboard · status line.
struct PlayerScreen: View {
    @Bindable var controller: PlayerController
    var frame: PlayerFrame

    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion

    private var help: HelpLevel { frame.helpSuggested ? controller.helpLevel.looser : controller.helpLevel }

    var body: some View {
        VStack(spacing: 0) {
            PlayerControlBar(controller: controller)
            TwDivider()
            stage
            VStack(spacing: 0) {
                // Fixed strip below the score: hints never cover notes or fingerings.
                if controller.viewMode == .notation { pillBand }
                PianoKeyboardView(marks: keyMarks, fingerings: keyFingerings,
                                  labels: help <= .b ? .allWhite : .cOnly)
                    .frame(height: 116)
                    .padding(.horizontal, Theme.Space.l)
            }
            // Before starting (ready, microphone missing), the card is positioned above the keyboard instead
            // of above the notes.
            .overlay(alignment: .bottom) {
                if controller.viewMode != .falling {
                    VStack(spacing: Theme.Space.s) {
                        setupErrorBanner
                        startCard
                    }
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.bottom, Theme.Space.s)
                }
            }
            PlayerStatusBar(controller: controller, frame: frame)
        }
        .background(Theme.Palette.page)
        .overlay { resultsOverlay }
        .background { if !isSnapshot { shortcuts } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: controller.results != nil)
    }

    // MARK: Range of notes

    private var stage: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                switch controller.viewMode {
                case .notation:
                    notation.frame(height: geo.size.height)
                case .falling:
                    falling.frame(height: geo.size.height)
                case .split:
                    notation.frame(height: geo.size.height * 0.5)
                    // The notes falling above (well before the hitting line), not on the border, are
                    // indicated above.
                    falling.frame(height: geo.size.height * 0.5)
                        .overlay(alignment: .top) { pills.padding(.top, Theme.Space.s) }
                }
            }
        }
        .overlay { countIn }
        // Only falling notes: Cards and clues far from the target line (above).
        .overlay(alignment: .top) {
            if controller.viewMode == .falling {
                VStack(spacing: Theme.Space.m) {
                    setupErrorBanner
                    pills
                    startCard
                }
                .padding(.vertical, Theme.Space.l + Theme.Space.s)
                .padding(.horizontal, Theme.Space.xl)
            }
        }
    }

    /// Strip below the score for hints (a little help, pause, listen …); it stays even when empty, so that
    /// the score does not jump when a hint appears.
    private var pillBand: some View {
        pills
            .frame(maxWidth: .infinity)
            .frame(height: 40)
    }

    private var notation: some View {
        NotationView(score: controller.score, options: layoutOptions, highlights: notationHighlights,
                     cursor: frame.position.wholeNotes, wholeSystems: controller.viewMode == .split,
                     onTapEvent: isSnapshot ? nil : { controller.jump(toEvent: $0) })
            .padding(.horizontal, Theme.Space.s)
            .padding(.vertical, Theme.Space.s)
            .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
            .padding(.horizontal, Theme.Space.l)
            .padding(.top, Theme.Space.m)
            .padding(.bottom, controller.viewMode == .split ? Theme.Space.s : 0)
    }

    private var falling: some View {
        FallingNotesView(timeline: frame.timeline, otherNotes: frame.otherNotes, highlights: frame.highlights,
                         tempoFactor: frame.tempoPercent / 100, showNames: help <= .b,
                         animating: frame.phase.isActive && !isSnapshot,
                         glide: frame.phase == .waitingForStep, time: frame.time)
            .padding(.horizontal, Theme.Space.l)
    }

    private var layoutOptions: LayoutOptions {
        var o = LayoutOptions.screen
        o.staffSpace = controller.viewMode == .split ? 8.5 : 10
        o.showTitle = false
        o.measureNumbers = .everyMeasure
        o.noteNames = help == .a ? .inNotehead : (help == .b ? .belowNote : .none)
        o.showFingerings = help <= .c
        // Hand colors like keyboard/falling notes (Theme and NotationStyle are matched) - only when
        // practicing with both hands and only with "color hands" (Settings → Display).
        o.colorByHand = controller.request.hands == .both && AppSettings.colorByHand
        return o
    }

    private var notationHighlights: [Int: HighlightRole] {
        var h: [Int: HighlightRole] = [:]
        for id in frame.dimmedEvents { h[id] = .dimmed }
        for (id, kind) in frame.highlights {
            switch kind {
            case .current: h[id] = .current
            case .correct: h[id] = .correct
            case .wrong: h[id] = .wrong
            case .upcoming: h[id] = .next
            case .missed: h[id] = .dimmed
            }
        }
        return h
    }

    // MARK: Keyboard

    private var currentNotes: [TimelineNote] {
        frame.highlights.compactMap { $0.value == .current ? $0.key : nil }.flatMap { frame.notesByEvent[$0] ?? [] }
    }

    private var keyMarks: [Int: KeyMark] {
        var marks: [Int: KeyMark] = [:]
        for k in frame.heardKeys { marks[k] = .heard }
        let hands = Dictionary(currentNotes.map { ($0.midi, $0.hand) }, uniquingKeysWith: { a, _ in a })
        for k in frame.expectedKeys {
            if frame.heardKeys.contains(k) {
                marks[k] = .correct
            } else if help.highlightsKeys {
                marks[k] = .next(hands[k])
            }
        }
        for k in frame.wrongKeys { marks[k] = .wrong }
        return marks
    }

    private var keyFingerings: [Int: Int] {
        guard help <= .c else { return [:] }
        var f: [Int: Int] = [:]
        for n in currentNotes { if let finger = n.finger { f[n.midi] = finger } }
        return f
    }

    // MARK: Overlaps

    @ViewBuilder private var setupErrorBanner: some View {
        if let error = controller.setupError {
            InfoBanner(kind: .warning, text: error)
                .background(Theme.Palette.raised, in: RoundedRectangle(cornerRadius: Theme.smallCorner))
                .frame(maxWidth: 560)
        }
    }

    /// Short hints while practicing (step completed, a little help, pause, listen …).
    private var pills: some View {
        HStack(spacing: Theme.Space.s) {
            if let banner = controller.banner {
                MessagePill(symbol: banner.symbol, text: banner.text, tint: banner.tint)
            } else if frame.helpSuggested {
                MessagePill(symbol: "lightbulb", text: helpHint, tint: Theme.warm)
            }
            statePill
        }
    }

    private var helpHint: String {
        controller.helpLevel.highlightsKeys
            ? "A little help: play the key that lights up. ⌘P plays the passage for you."
            : "A little help: the key you are looking for now lights up on the keyboard. ⌘P plays the passage for you."
    }

    @ViewBuilder private var countIn: some View {
        if case .countIn(let beats) = frame.phase {
            VStack(spacing: Theme.Space.xs) {
                Text("\(beats)")
                    .font(.system(size: 76, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.upcoming)
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                Text("Count-In").font(Theme.Typo.meta.weight(.medium)).foregroundStyle(Theme.Palette.inkSoft)
            }
            .frame(width: 150, height: 150)
            .background(Theme.Palette.card.opacity(0.94), in: Circle())
            .overlay(Circle().strokeBorder(Theme.Palette.line))
            .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: beats)
            .accessibilityLabel("Count-in: \(beats) to go")
        }
    }

    /// Condition as a small message (microphone starts, pause, preview).
    @ViewBuilder private var statePill: some View {
        switch controller.microphone {
        case .denied, .failed:
            EmptyView()
        case .preparing:
            MessagePill(symbol: "mic", text: "Starting microphone and note recognition …", tint: Theme.Palette.inkSoft)
        default:
            switch frame.phase {
            case .paused:
                MessagePill(symbol: "pause.fill", text: "Paused · Space: continue · R: from the start", tint: Theme.Palette.inkSoft)
            case .demonstrating:
                MessagePill(symbol: "speaker.wave.2.fill", text: "Listen …", tint: Theme.upcoming)
            default:
                EmptyView()
            }
        }
    }

    /// Card before start: "Ready" or "Microphone missing".
    @ViewBuilder private var startCard: some View {
        switch controller.microphone {
        case .denied, .failed:
            if frame.phase == .ready && controller.results == nil { MicrophoneCard(controller: controller) }
        case .preparing:
            EmptyView()
        default:
            if frame.phase == .ready && controller.results == nil && controller.setupError == nil {
                ReadyCard(controller: controller)
            }
        }
    }

    @ViewBuilder private var resultsOverlay: some View {
        if let results = controller.results {
            ZStack {
                Color.black.opacity(0.28)
                PlayerResultsView(results: results, measureNumbers: controller.score.measures.map(\.number),
                                  onAction: { controller.perform($0) }, onAgain: { controller.again() },
                                  onDone: { controller.done() }, onSetup: { controller.openSetup() })
            }
            .transition(.opacity)
        }
    }

    /// Keyboard shortcuts without visible buttons (spacebar, R, H, X, ⌘L, ⌥←/⌥→, ⌘D, ⌘P, Esc).
    private var shortcuts: some View {
        ZStack {
            Button("End") { controller.requestExit() }.keyboardShortcut(.cancelAction)
            if controller.results == nil {
                Button("Start/stop") { controller.toggleRun() }.keyboardShortcut(.space, modifiers: [])
                Button("Restart") { controller.restart() }.keyboardShortcut("r", modifiers: [])
                Button("Switch Hands") { controller.cycleHands() }.keyboardShortcut("h", modifiers: [])
                Button("Death Mode") { controller.toggleDeathMode() }.keyboardShortcut("x", modifiers: [])
                Button("Loop") { controller.toggleLoopCurrentSection() }.keyboardShortcut("l", modifiers: .command)
                Button("Slower") { controller.nudgeTempo(-5) }.keyboardShortcut(.leftArrow, modifiers: .option)
                Button("Faster") { controller.nudgeTempo(5) }.keyboardShortcut(.rightArrow, modifiers: .option)
                Button("View") { controller.cycleViewMode() }.keyboardShortcut("d", modifiers: .command)
                Button("Play for Me") { controller.demonstrate() }.keyboardShortcut("p", modifiers: .command)
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Status line

/// Measure, progress, hit, tempo, microphone - discreetly under the keyboard.
struct PlayerStatusBar: View {
    var controller: PlayerController
    var frame: PlayerFrame

    var body: some View {
        HStack(spacing: Theme.Space.l) {
            microphone
            Text(measureText).monospacedDigit()
            if let loop = controller.loop {
                Label(loopText(loop), systemImage: "repeat").foregroundStyle(Theme.Palette.brand)
            }
            progressBar
            Text(statsText).monospacedDigit()
            if let last = frame.lastPass {
                HStack(spacing: 4) {
                    Text("Latest")
                    StarRow(stars: last.stars, size: 10)
                    Text("\(Int((last.accuracy * 100).rounded()))%").monospacedDigit()
                }
            }
            Text("Tempo \(Int(frame.tempoPercent.rounded()))%").monospacedDigit()
        }
        .font(Theme.Typo.small)
        .foregroundStyle(Theme.Palette.inkSoft)
        .lineLimit(1)
        .padding(.horizontal, Theme.Space.l)
        .frame(height: 34)
    }

    @ViewBuilder private var microphone: some View {
        switch controller.microphone {
        case .ready:
            Label("Listening", systemImage: "mic.fill").foregroundStyle(Theme.correct)
                .help("On the keyboard: gray = what the app hears right now, green = correct, red = missed.")
        case .preparing:
            Label("Starting microphone …", systemImage: "mic")
        case .denied:
            Label("No Microphone", systemImage: "mic.slash").foregroundStyle(Theme.wrong)
        case .failed:
            Label("Recognition Off", systemImage: "mic.slash").foregroundStyle(Theme.wrong)
        case .offline:
            Label("Listening", systemImage: "mic.fill").foregroundStyle(Theme.correct)
        }
    }

    private var measureText: String {
        let measures = controller.score.measures
        guard !measures.isEmpty else { return "" }
        let i = min(max(0, frame.position.measureIndex), measures.count - 1)
        return "Measure \(measures[i].number) of \(measures.last?.number ?? measures.count)"
    }

    private func loopText(_ r: ClosedRange<Int>) -> String {
        let m = controller.score.measures
        guard m.indices.contains(r.lowerBound), m.indices.contains(r.upperBound) else { return "Loop" }
        return "Loop \(m[r.lowerBound].number)–\(m[r.upperBound].number)"
    }

    private var statsText: String {
        let s = frame.stats
        if controller.effectiveMode == .wait {
            return "Steps \(s.stepsCompleted)/\(frame.progress.total) · first try \(s.firstTryCorrect)"
        }
        var parts = ["Hits \(s.correct)"]
        if s.early > 0 { parts.append("early \(s.early)") }
        if s.late > 0 { parts.append("late \(s.late)") }
        parts.append("Mistakes \(s.errors)")
        return parts.joined(separator: " · ")
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.track)
                Capsule().fill(Theme.upcoming.opacity(0.7))
                    .frame(width: geo.size.width * frame.progress.fraction)
            }
        }
        .frame(height: 5)
        .frame(minWidth: 80)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((frame.progress.fraction * 100).rounded())) percent")
    }
}

// MARK: - Cards and hints

/// Small floating message (pause, preview, help tip, stage completed).
struct MessagePill: View {
    var symbol: String
    var text: String
    var tint: Color

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(Theme.Typo.meta.weight(.medium))
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.vertical, Theme.Space.s + 1)
        .background(Theme.Palette.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.35)))
        .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
        .accessibilityElement(children: .combine)
    }
}

/// "Ready?" card before starting: what the mode does, start and preview.
private struct ReadyCard: View {
    var controller: PlayerController

    var body: some View {
        HStack(spacing: Theme.Space.l) {
            Image(systemName: "play.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.Palette.brand)
                .frame(width: 44, height: 44)
                .background(Theme.Palette.brand.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.Typo.heading)
                Text(explanation)
                    .font(Theme.Typo.meta)
                    .foregroundStyle(Theme.Palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Space.s)
            Button { controller.toggleRun() } label: { Text("Start").frame(minWidth: 70) }
                .buttonStyle(LargeActionStyle(prominent: true))
                .help("Start (space bar)")
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: 600)
        .background(Theme.Palette.raised, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.lineStrong))
        .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
    }

    private var title: String {
        if let stage = controller.guided?.currentStage { return stage.title }
        return "Ready When You Are"
    }

    private var explanation: String {
        if controller.isGuided {
            return "Guided practice: this stage is completed with 90% correct notes and 80% on time. After that it continues automatically."
        }
        switch controller.mode {
        case .wait:
            return "The app waits until you hit the right key. Wrong notes are only shown discreetly – without an error sound."
        case .tempo:
            return "After the count-in the music runs at the chosen tempo. Notes, timing and duration are scored."
        case .runThrough:
            return "Once through the whole piece without stopping. This run-through counts toward the medal."
        case .guided:
            return "Section by section: first each hand on its own, then together, slowly up to the target tempo."
        }
    }
}

/// Microphone missing or recognition does not start: explain politely, provide the way to set it up.
private struct MicrophoneCard: View {
    var controller: PlayerController

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.l) {
            Image(systemName: "mic.slash")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.Palette.wrongInk)
                .frame(width: 44, height: 44)
                .background(Theme.wrong.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(spacing: Theme.Space.xs) {
                    Text(title).font(Theme.Typo.heading)
                    InfoTip(text: text, title: title)
                }
                if case .failed(let message) = controller.microphone, !message.isEmpty {
                    Text(message)
                        .font(Theme.Typo.meta)
                        .foregroundStyle(Theme.Palette.inkSoft)
                        .lineLimit(2)
                }
                HStack(spacing: Theme.Space.s) {
                    // A main button: system settings without authorization, otherwise setup.
                    if controller.microphone == .denied {
                        Button("Open System Settings") { controller.openMicrophoneSettings() }
                            .buttonStyle(.twPrimary)
                        Button("Go to Setup") { controller.openSetup() }
                            .buttonStyle(.twSecondary)
                    } else {
                        Button("Go to Setup") { controller.openSetup() }
                            .buttonStyle(.twPrimary)
                    }
                    Button("View Only") { controller.toggleRun() }
                        .buttonStyle(.twQuiet)
                        .help("Notation and playback without scoring")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: 620)
        .background(Theme.Palette.raised, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.lineStrong))
        .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
    }

    private var title: String {
        controller.microphone == .denied ? "Without a microphone the app can't listen" : "Note recognition can't start right now"
    }

    private var text: String {
        if case .failed = controller.microphone {
            return "Viewing and playback still work. You can check input and calibration in Setup."
        }
        return "Viewing and playback still work. For scoring, Pianostride needs access to the microphone – the recording stays on this Mac."
    }
}
