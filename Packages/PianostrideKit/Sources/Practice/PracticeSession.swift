import Foundation
import Learning
import MusicCore
import Observation
import Recognition
import SoundEngine

/// A practice session in the Player: combines timeline, playback, recognition and evaluation.
///
/// Structure: The session only maintains the UI state (MainActor, observable) and control. It is evaluated in
/// `WaitPass`/`TempoPass` using the matchers from Recognition. Recognition events arrive on any thread and
/// are placed in a thread-safe inbox; `tick()` (≈ 30 Hz) first retrieves the app's played events per frame
/// (self-sound mask, exact time axis), then the recognition, and then allows time windows to elapse.
///
/// Time axis: everything in host time seconds. Decisions that depend on the *absence* of a tone (missed,
/// chord incomplete) are delayed by `recognitionDelay` because a tone with an older timestamp may still be in
/// the recognition process.
///
/// Rejected alternatives:
/// - An actor for the evaluation: the results are needed immediately in the UI state; every hit would be an
///   extra hop between isolation domains. The evaluation is cheap (set and list comparisons), the main actor
///   is enough.
/// - Sequencer playback loop: A loop pass must be completed, evaluated, and, if necessary, tempo-adjusted
///   before the next begins—with a count-in at the new tempo. The session itself controls this; the sequencer
///   plays each pass individually.
@MainActor
@Observable
public final class PracticeSession {
    // MARK: Observable state

    public private(set) var phase: PracticePhase = .ready
    /// `TimelineStep.id` of the current step (waiting mode) or the last reached (tempo).
    public private(set) var currentStepIndex: Int?
    public private(set) var currentPosition: PracticePosition = .start
    /// Highlights per `VoiceEvent.id` (only the practiced hands).
    public private(set) var highlights: [Int: HighlightKind] = [:]
    /// Early/late marker per `VoiceEvent.id`.
    public private(set) var noteFeedback: [Int: TimingMark] = [:]
    /// Earphone keys (gray indicator on the on-screen keyboard).
    public private(set) var heardKeys: Set<Int> = []
    /// Keys currently being played.
    public private(set) var expectedKeys: Set<Int> = []
    /// Last incorrectly pressed keys (briefly visible, faint red).
    public private(set) var wrongKeys: Set<Int> = []
    /// Wait mode: missing notes of an incomplete chord.
    public private(set) var missingKeys: Set<Int> = []
    public private(set) var progress: PracticeProgress = .zero
    public private(set) var liveStats = LiveStats()
    public private(set) var tempoPercent: Double
    /// All completed passes of this session.
    public private(set) var passSummaries: [PassSummary] = []
    /// Wait mode: The user is hesitating - the UI should briefly show the help in a generous stage.
    public private(set) var helpSuggested = false
    public private(set) var effectiveHelpLevel: HelpLevel
    /// Death Mode: How many times this session has started because of a wrong key at the front.
    public private(set) var mistakeRestarts = 0

    public let configuration: PracticeConfiguration
    /// Timeline of the practiced hands in the practiced section.
    public let timeline: Timeline
    public let sectionMeasures: ClosedRange<Int>

    /// After each pass (e.g., to save the experiment).
    @ObservationIgnored public var onPassCompleted: ((PassSummary) -> Void)?
    /// Signal "Show help" when hesitating (once per step).
    @ObservationIgnored public var onHelpSuggested: ((TimelineStep) -> Void)?
    /// Death Mode: after every restart due to a wrong key (number in this session).
    @ObservationIgnored public var onMistakeRestart: ((Int) -> Void)?
    @ObservationIgnored public var wrongKeyDisplaySeconds: Double = 0.6
    @ObservationIgnored public var tickInterval: TimeInterval = 1.0 / 30

    public var attempts: [AttemptResult] { passSummaries.map(\.attempt) }
    public var lastSummary: PassSummary? { passSummaries.last }
    public var isRunning: Bool { running }

    // MARK: Dependencies

    private let output: PracticeAudioOutput
    private let input: PracticeInput
    private let clock: PracticeClock
    private let ticker: PracticeTicker
    private let inbox = OutputInbox()
    private let fullTimeline: Timeline
    private let otherHandTimeline: Timeline?
    private let tempoMap: TempoMap
    private let eventNoteCount: [Int: Int]
    /// Pre-roll before the count-in so that playback starts safely (s, real-time).
    private let preRoll = 0.2

    // MARK: Flow

    @ObservationIgnored private var running = false
    @ObservationIgnored private var waitPass: WaitPass?
    @ObservationIgnored private var tempoPass: TempoPass?
    /// Tempo mode: results before a point of continuation (pause/resume within the pass).
    @ObservationIgnored private var carried: [NoteOutcome] = []
    @ObservationIgnored private var passStartMeasure: Int
    @ObservationIgnored private var segmentStartMeasure: Int
    @ObservationIgnored private var segmentCountInBeats = 0
    @ObservationIgnored private var passStartHost: Double = 0
    @ObservationIgnored private var passMinTempo: Double
    @ObservationIgnored private var seriesCompleted = 0
    @ObservationIgnored private var sessionStartHost: Double = 0
    @ObservationIgnored private var sessionStartDate = Date()
    @ObservationIgnored private var pausedMeasure: Int?
    @ObservationIgnored private var pendingStartMeasure: Int?
    @ObservationIgnored private var countInBeatSeconds = 0.5
    @ObservationIgnored private var ignoreInputUntil = -Double.infinity
    @ObservationIgnored private var demo: (startHost: Double, endHost: Double, startPiece: Double, factor: Double)?
    @ObservationIgnored private var phaseAfterDemo: PracticePhase = .ready
    @ObservationIgnored private var demoMidis: Set<Int> = []
    @ObservationIgnored private var demoStartedTicker = false
    @ObservationIgnored private var hesitation = HesitationMonitor(now: 0)
    @ObservationIgnored private var wrongKeysUntil = 0.0
    @ObservationIgnored private var waitAttemptWrong = false
    @ObservationIgnored private var resolvedHighlights: [Int: HighlightKind] = [:]
    @ObservationIgnored private var eventCorrect: [Int: Int] = [:]
    /// Death Mode: wrong key reported; the restart follows in `tick()` after evaluation, not in the middle of
    /// the loop over the results of a run.
    @ObservationIgnored private var pendingMistakeRestart = false
    /// Death Mode: inputs are discarded for a certain amount of time after a restart (late or duplicate
    /// messages of the same incorrect strike).
    private let mistakeRestartQuiet = 0.3

    private var score: Score { configuration.score }

    // MARK: Setup

    public init(configuration: PracticeConfiguration, output: PracticeAudioOutput, input: PracticeInput,
                clock: PracticeClock = HostPracticeClock(), ticker: PracticeTicker = TimerTicker()) throws {
        try configuration.validate()
        self.configuration = configuration
        self.output = output
        self.input = input
        self.clock = clock
        self.ticker = ticker
        let score = configuration.score
        let range = configuration.effectiveMeasures ?? 0...(score.measures.count - 1)
        sectionMeasures = range
        timeline = Timeline(score: score, hands: configuration.hands, measureRange: configuration.effectiveMeasures)
        fullTimeline = Timeline(score: score)
        let other: HandSelection? = switch configuration.hands {
        case .right: .left
        case .left: .right
        case .both: nil
        }
        otherHandTimeline = other.map { Timeline(score: score, hands: $0, measureRange: configuration.effectiveMeasures) }
        tempoMap = TempoMap(fullTimeline.tempos)
        eventNoteCount = Dictionary(grouping: timeline.notes, by: \.eventID).mapValues(\.count)
        tempoPercent = configuration.clampedTempoPercent
        passMinTempo = configuration.clampedTempoPercent
        effectiveHelpLevel = configuration.helpLevel
        passStartMeasure = range.lowerBound
        segmentStartMeasure = range.lowerBound
        currentPosition = position(atPiece: measureStartSeconds(range.lowerBound))
        progress = PracticeProgress(done: 0, total: configuration.mode == .wait ? timeline.steps.count : timeline.notes.count)
    }

    // MARK: Control

    /// Starts the session (first pass). After `.finished`, a new series begins.
    public func start() {
        guard !running else { return }
        if demo != nil { endDemonstration(now: clock.now()) }
        running = true
        sessionStartHost = clock.now()
        sessionStartDate = Date()
        seriesCompleted = 0
        mistakeRestarts = 0
        pendingMistakeRestart = false
        input.start { [inbox] output in inbox.append(output) }
        ticker.start(interval: tickInterval) { [weak self] in self?.tick() }
        demoStartedTicker = false
        let first = pendingStartMeasure ?? sectionMeasures.lowerBound
        pendingStartMeasure = nil
        beginPass(fromMeasure: first)
    }

    /// Pauses. In the tempo mode, it continues with `resume()` from the measure at which it was paused.
    public func pause() {
        guard running else { return }
        switch phase {
        case .waitingForStep:
            phase = .paused
        case .countIn, .playing:
            guard let pass = tempoPass else { return }
            output.stop()
            let piece = pass.clock.piece(clock.now())
            let measure = piece < pass.startPiece
                ? segmentStartMeasure
                : min(sectionMeasures.upperBound, max(segmentStartMeasure, position(atPiece: piece).measureIndex))
            // Results before the measure remain; from there, they will be re-evaluated after continuation.
            carried += (Array(pass.outcomes.values) + pass.wrongOutcomes).filter { ($0.measureIndex ?? 0) < measure }
            passMinTempo = min(passMinTempo, pass.minFactor * 100)
            pausedMeasure = measure
            tempoPass = nil
            phase = .paused
        case .demonstrating:
            output.stop()
            endDemonstration(now: clock.now())
            if case .waitingForStep = phase { phase = .paused }
        case .ready, .paused, .finished:
            return
        }
        expectedKeys = []
    }

    public func resume() {
        guard running, case .paused = phase else { return }
        let now = clock.now()
        if configuration.mode == .wait {
            waitPass?.restartStep(at: now, sounding: heardKeys)
            hesitation.reset(at: now)
            phase = .waitingForStep
            updateWaitDisplay()
        } else {
            beginTempoSegment(fromMeasure: pausedMeasure ?? segmentStartMeasure)
        }
        pausedMeasure = nil
    }

    /// Restart of the current loop at the beginning of the section ("R"); without a running session =
    /// `start()`.
    public func restart() {
        guard running else { start(); return }
        output.stop()
        if demo != nil { endDemonstration(now: clock.now()) }
        beginPass(fromMeasure: sectionMeasures.lowerBound)
    }

    /// Ends the session; a pass that was started is discarded.
    public func stop() {
        output.stop()
        input.stop()
        ticker.stop()
        running = false
        pendingMistakeRestart = false
        demo = nil
        waitPass = nil
        tempoPass = nil
        carried = []
        pausedMeasure = nil
        phase = .ready
        expectedKeys = []
        wrongKeys = []
        missingKeys = []
        helpSuggested = false
    }

    /// Jumps to a measure (0-based, in the section) and starts a new pass there. Before starting, the session
    /// only records the measure as the starting point.
    public func jumpToMeasure(_ measure: Int) {
        let target = min(max(measure, sectionMeasures.lowerBound), sectionMeasures.upperBound)
        guard running else {
            pendingStartMeasure = target
            currentPosition = position(atPiece: measureStartSeconds(target))
            return
        }
        output.stop()
        if demo != nil { endDemonstration(now: clock.now()) }
        beginPass(fromMeasure: target)
    }

    /// Change the tempo (25–125%). If the music is playing, apply it immediately without skipping; in the
    /// count-in, the count-in starts from the beginning at the new tempo. For the stars, the lowest tempo of
    /// a passage counts.
    public func setTempoPercent(_ percent: Double) {
        let value = PracticeConfiguration.clampTempo(percent)
        guard value != tempoPercent else { return }
        tempoPercent = value
        guard running, let pass = tempoPass else { return }
        switch phase {
        case .countIn:
            output.stop()
            tempoPass = nil
            if carried.isEmpty && segmentStartMeasure == passStartMeasure { passMinTempo = value }
            beginTempoSegment(fromMeasure: segmentStartMeasure)
        case .playing:
            output.setTempoFactor(value / 100)
            pass.changeTempo(at: clock.now(), factor: value / 100)
            passMinTempo = min(passMinTempo, value)
        default:
            break
        }
    }

    /// The app plays ahead; inputs are ignored during this time (plus release tail). A running tempo loop is
    /// paused for this purpose.
    public func demonstrate(_ target: DemonstrationTarget = .current) {
        if case .demonstrating = phase { return }
        let plan: DemonstrationPlan
        switch target {
        case .current:
            if configuration.mode == .wait, let step = waitPass?.currentStep {
                plan = StepDemonstrator.plan(step: step)
            } else {
                let m = currentPosition.measureIndex
                plan = StepDemonstrator.plan(timeline: timeline, measures: m...m)
            }
        case .step(let id):
            guard let step = timeline.steps.first(where: { $0.id == id }) else { return }
            plan = StepDemonstrator.plan(step: step)
        case .measures(let r):
            plan = StepDemonstrator.plan(timeline: timeline, measures: r)
        }
        guard !plan.isEmpty else { return }
        switch phase {
        case .countIn, .playing: pause()
        default: break
        }
        let now = clock.now()
        let factor = tempoPercent / 100
        let startHost = now + 0.1
        output.play(plan.events, tempoFactor: factor, from: plan.start, at: startHost)
        let endHost = startHost + (plan.end - plan.start) / factor
        demo = (startHost, endHost, plan.start, factor)
        // Decay of the grand piano (release + room sound) + recognition delay: for this long, everything
        // heard is the app itself.
        ignoreInputUntil = endHost + PianoSound.tailSeconds + max(0, configuration.latencyCompensation)
        phaseAfterDemo = phase
        demoMidis = plan.midis
        phase = .demonstrating
        if !running {
            ticker.start(interval: tickInterval) { [weak self] in self?.tick() }
            demoStartedTicker = true
        }
    }

    // MARK: Measure

    /// A processing step (from the ticker ≈ 30 times per second; directly accessible in tests).
    public func tick() {
        let now = clock.now()
        collectPlayedEvents()
        for o in inbox.drain() { receive(o, now: now) }
        if demo != nil { updateDemonstration(now: now) }
        if !wrongKeys.isEmpty && now >= wrongKeysUntil { wrongKeys = [] }
        guard running else { return }
        switch phase {
        case .waitingForStep:
            if let pass = waitPass { waitTick(pass, now: now) }
        case .countIn, .playing:
            if let pass = tempoPass { tempoTick(pass, now: now) }
        default:
            break
        }
        if pendingMistakeRestart {
            pendingMistakeRestart = false
            if running { restartAfterMistake(now: now) }
        }
    }

    /// Death Mode: The started passage is discarded (no `completePass`) and starts over at the beginning of
    /// the section. The wrong key remains briefly red.
    private func restartAfterMistake(now: Double) {
        switch phase {
        case .waitingForStep, .countIn, .playing: break
        default: return
        }
        let keys = wrongKeys
        output.stop()
        mistakeRestarts += 1
        beginPass(fromMeasure: sectionMeasures.lowerBound)
        if !keys.isEmpty {
            wrongKeys = keys
            wrongKeysUntil = now + wrongKeyDisplaySeconds
        }
        ignoreInputUntil = max(ignoreInputUntil, now + mistakeRestartQuiet)
        onMistakeRestart?(mistakeRestarts)
    }

    private func collectPlayedEvents() {
        let played = output.takePlayedEvents()
        guard let pass = tempoPass, let id = pass.playbackID else { return }
        for p in played where p.playbackID == id {
            pass.anchor(using: p)
            guard let s = p.selfSound else { continue }
            let host = p.hostTimeValid ? s.hostTime : pass.clock.host(p.event.time)
            pass.addSelfSound(midi: s.midi, hostTime: host, duration: s.duration)
        }
    }

    private func receive(_ output: LiveListenerOutput, now: Double) {
        switch output {
        case .heard(let h):
            if h.keys != heardKeys { heardKeys = h.keys }
        case .level, .keyLevels, .strikes:
            break
        case .notes(let events):
            guard running else { return }
            let usable = events.filter { $0.time >= ignoreInputUntil }
            guard !usable.isEmpty else { return }
            switch phase {
            case .waitingForStep:
                guard let pass = waitPass else { return }
                if usable.contains(where: { $0.kind == .on }) {
                    hesitation.noteActivity(at: now)
                    waitAttemptWrong = false
                }
                applyWait(pass.handle(usable, sounding: heardKeys), now: now)
            case .countIn, .playing:
                guard let pass = tempoPass else { return }
                applyTempo(pass.handle(usable, sounding: heardKeys), now: now)
            default:
                break // // Pause, preview, end: do not rate.
            }
        }
    }

    // MARK: Passages

    private func beginPass(fromMeasure measure: Int) {
        let now = clock.now()
        pendingMistakeRestart = false
        passStartMeasure = measure
        passStartHost = now
        passMinTempo = tempoPercent
        carried = []
        pausedMeasure = nil
        liveStats = LiveStats()
        resolvedHighlights = [:]
        eventCorrect = [:]
        noteFeedback = [:]
        wrongKeys = []
        missingKeys = []
        helpSuggested = false
        effectiveHelpLevel = configuration.helpLevel
        waitPass = nil
        tempoPass = nil
        if configuration.mode == .wait {
            let steps = timeline.steps.filter { $0.measureIndex >= measure }
            waitPass = WaitPass(steps: steps, parameters: configuration.judgeParameters,
                                chordWindow: configuration.chordWindow, tempoFactor: tempoPercent / 100,
                                evaluateDuration: configuration.evaluateDuration, now: now, sounding: heardKeys)
            hesitation = HesitationMonitor(delay: configuration.hesitationDelay, now: now)
            waitAttemptWrong = false
            phase = .waitingForStep
            updateWaitDisplay()
            if steps.isEmpty { completeWaitPass() }
        } else {
            beginTempoSegment(fromMeasure: measure)
        }
    }

    private func beginTempoSegment(fromMeasure measure: Int) {
        let now = clock.now()
        let factor = tempoPercent / 100
        let from = measureStartSeconds(measure)
        let end = sectionEndSeconds
        let info = score.measures[measure]
        let beat = Sequencer.pulseSeconds(in: fullTimeline, atSeconds: from)
        let beats = max(0, configuration.countInBars) * max(1, info.time.pulsesPerMeasure)
        let countIn = Metronome.countIn(beats: beats, bpm: 60 / beat)

        var events: [SequencedEvent] = []
        if configuration.metronome {
            events += Metronome.clicks(for: fullTimeline).filter { $0.time >= from - 1e-6 && $0.time < end - 1e-6 }
        }
        if configuration.playOtherHand, let other = otherHandTimeline {
            let scale = max(0.05, min(1, configuration.otherHandVelocityScale))
            let voiced = PianoVoicing.velocities(for: other)
            events += other.notes.filter { $0.measureIndex >= measure }.map {
                .note($0.midi, at: $0.onsetSeconds, duration: max(0.01, $0.durationSeconds),
                      velocity: max(1, Int((Double(voiced[$0.id] ?? $0.velocity) * scale).rounded())), tag: $0.id)
            }
        }
        let planned = SequencedEvent.withCountIn(events, countIn: countIn, before: from)
        let anchor = now + countIn.startDelay(tempoFactor: factor) + preRoll

        let pass = TempoPass(notes: timeline.notes.filter { $0.measureIndex >= measure }, startPiece: from, endPiece: end,
                             clock: PieceClock(anchorHost: anchor, anchorPiece: from, factor: factor),
                             latency: configuration.latencyCompensation, parameters: configuration.judgeParameters,
                             windows: configuration.timingWindows, evaluateDuration: configuration.evaluateDuration,
                             measures: score.measures, tempos: fullTimeline.tempos, startedHost: passStartHost)
        if planned.isEmpty {
            output.stop()
        } else {
            pass.playbackID = output.play(planned, tempoFactor: factor, from: from, at: anchor)
        }
        tempoPass = pass
        segmentStartMeasure = measure
        segmentCountInBeats = beats
        countInBeatSeconds = beat / factor
        phase = beats > 0 ? .countIn(beatsLeft: beats) : .playing
        updateTempoDisplay(pass, now: now)
    }

    private func waitTick(_ pass: WaitPass, now: Double) {
        applyWait(pass.tick(time: now - configuration.recognitionDelay, sounding: heardKeys), now: now)
        guard running, waitPass === pass else { return }
        // Death Mode: Restart is coming up (wrong keys in the same package as the last correct step) – do not
        // complete and save this run again (like `tempoTick`).
        if pendingMistakeRestart { return }
        if pass.isFinished {
            completeWaitPass()
            return
        }
        if hesitation.check(now: now), let step = pass.currentStep {
            helpSuggested = true
            effectiveHelpLevel = configuration.helpLevel.looser
            onHelpSuggested?(step)
        }
    }

    private func tempoTick(_ pass: TempoPass, now: Double) {
        let judgeTime = now - configuration.recognitionDelay
        applyTempo(pass.tick(judgeTime: judgeTime, sounding: heardKeys), now: now)
        // Death Mode: Restart is coming – do not complete this run anymore.
        if pendingMistakeRestart { return }
        if segmentCountInBeats > 0 && now < pass.startHost {
            let left = max(1, Int(((pass.startHost - now) / max(0.01, countInBeatSeconds)).rounded(.up)))
            let shown = min(left, segmentCountInBeats)
            if phase != .countIn(beatsLeft: shown) { phase = .countIn(beatsLeft: shown) }
        } else if phase != .playing {
            phase = .playing
        }
        updateTempoDisplay(pass, now: now)
        if pass.isComplete(judgeTime: judgeTime) { completeTempoPass() }
    }

    private func completeWaitPass() {
        guard let pass = waitPass else { return }
        waitPass = nil
        completePass(outcomes: pass.outcomes, steps: pass.completed, firstTryCorrect: pass.firstTryCorrect)
    }

    private func completeTempoPass() {
        guard let pass = tempoPass else { return }
        tempoPass = nil
        passMinTempo = min(passMinTempo, pass.minFactor * 100)
        let outcomes = (carried + pass.finalize()).sorted { ($0.time ?? 0) < ($1.time ?? 0) }
        carried = []
        completePass(outcomes: outcomes, steps: nil, firstTryCorrect: nil)
    }

    private func completePass(outcomes: [NoteOutcome], steps: Int?, firstTryCorrect: Int?) {
        let now = clock.now()
        let measures: ClosedRange<Int>? = passStartMeasure == sectionMeasures.lowerBound
            ? configuration.effectiveMeasures : passStartMeasure...sectionMeasures.upperBound
        let attempt = AttemptResult(
            mode: configuration.mode, hands: configuration.hands,
            tempoPercent: configuration.mode == .wait ? tempoPercent : passMinTempo,
            targetTempoPercent: configuration.targetTempoPercent, outcomes: outcomes, steps: steps,
            firstTryCorrect: firstTryCorrect, measures: measures, scoreKey: configuration.scoreKey,
            startedAt: sessionStartDate.addingTimeInterval(passStartHost - sessionStartHost),
            duration: max(0, now - passStartHost),
            // Set starting pace: a clean run through it is enough for ★★. Never use the
            // (user-reduced) session pace – otherwise the step-up gate would be avoidable.
            startTempoPercent: configuration.prescribedStartTempoPercent.map(PracticeConfiguration.clampTempo))
        let stars = configuration.passRules.stars(for: attempt)
        let best = ([configuration.previousBestAccuracy].compactMap { $0 }
            + attempts.filter(\.isScorable).map(\.accuracy)).max()
        let context = FeedbackContext(measureCount: score.measures.count, measureNumbers: score.measures.map(\.number),
                                      key: score.initialKey, sessionStart: sessionStartDate,
                                      sessionAttempts: attempts, previousBestAccuracy: best)
        let hints = FeedbackEngine(maxHints: 2).hints(for: attempt, context: context)
        let next = configuration.effectiveAutoTempo
            ? configuration.autoTempoRule.nextTempo(after: attempt, current: tempoPercent,
                                                    target: configuration.targetTempoPercent)
            : tempoPercent
        let summary = PassSummary(index: passSummaries.count, attempt: attempt, stars: stars, hints: hints,
                                  nextTempoPercent: next)
        passSummaries.append(summary)
        seriesCompleted += 1
        progress = PracticeProgress(done: progress.total, total: progress.total)
        onPassCompleted?(summary)
        guard running else { return } // // The recall may end the session.
        if configuration.effectiveRepetitions.allowsPass(after: seriesCompleted) {
            if next != tempoPercent { tempoPercent = PracticeConfiguration.clampTempo(next) }
            beginPass(fromMeasure: sectionMeasures.lowerBound)
        } else {
            finish(attempt)
        }
    }

    private func finish(_ attempt: AttemptResult) {
        running = false
        output.stop()
        input.stop()
        ticker.stop()
        waitPass = nil
        tempoPass = nil
        expectedKeys = []
        missingKeys = []
        currentStepIndex = nil
        helpSuggested = false
        phase = .finished(attempt)
    }

    // MARK: Listen

    private func updateDemonstration(now: Double) {
        guard let d = demo else { return }
        let piece = d.startPiece + max(0, min(now, d.endHost) - d.startHost) * d.factor
        currentPosition = position(atPiece: piece)
        if now >= ignoreInputUntil { endDemonstration(now: now) }
    }

    private func endDemonstration(now: Double) {
        guard demo != nil else { return }
        demo = nil
        phase = phaseAfterDemo
        if case .waitingForStep = phase, let pass = waitPass {
            pass.restartStep(at: now, sounding: heardKeys.union(demoMidis))
            hesitation.reset(at: now)
            updateWaitDisplay()
        }
        if demoStartedTicker && !running {
            ticker.stop()
            demoStartedTicker = false
        }
    }

    // MARK: Display

    private func applyWait(_ updates: [WaitPass.Update], now: Double) {
        for u in updates {
            switch u {
            case .advanced(let step, let firstTry, let spread):
                for n in step.notes { resolvedHighlights[n.eventID] = .correct }
                liveStats.stepsCompleted += 1
                if firstTry {
                    liveStats.firstTryCorrect += 1
                    liveStats.hits += step.notes.count
                }
                if step.notes.count > 1 { liveStats.lastChordSpread = spread }
                missingKeys = []
                waitAttemptWrong = false
                helpSuggested = false
                effectiveHelpLevel = configuration.helpLevel
                hesitation.reset(at: now)
            case .wrong(_, let keys, _):
                wrongKeys = keys
                wrongKeysUntil = now + wrongKeyDisplaySeconds
                liveStats.wrong += keys.count
                waitAttemptWrong = true
                if configuration.restartOnMistake { pendingMistakeRestart = true }
            case .incomplete(_, let missing):
                missingKeys = missing
                liveStats.missed += missing.count
            }
        }
        if !updates.isEmpty { updateWaitDisplay() }
    }

    private func updateWaitDisplay() {
        guard let pass = waitPass else { return }
        let step = pass.currentStep
        if currentStepIndex != step?.id { currentStepIndex = step?.id }
        let keys = step?.midiSet ?? []
        if keys != expectedKeys { expectedKeys = keys }
        var h = resolvedHighlights
        if let next = pass.nextStep {
            for n in next.notes where h[n.eventID] == nil { h[n.eventID] = .upcoming }
        }
        if let step {
            for n in step.notes { h[n.eventID] = waitAttemptWrong ? .wrong : .current }
            currentPosition = position(atPiece: step.onsetSeconds)
        }
        if h != highlights { highlights = h }
        let p = PracticeProgress(done: pass.completed, total: pass.steps.count)
        if p != progress { progress = p }
    }

    private func applyTempo(_ resolutions: [TempoPass.Resolution], now: Double) {
        for r in resolutions {
            switch r {
            case .resolved(let note, let outcome):
                switch outcome.result {
                case .hit: liveStats.hits += 1
                case .early:
                    liveStats.early += 1
                    noteFeedback[note.eventID] = .early
                case .late:
                    liveStats.late += 1
                    noteFeedback[note.eventID] = .late
                case .missed:
                    liveStats.missed += 1
                    resolvedHighlights[note.eventID] = .missed
                case .wrong:
                    break
                }
                if outcome.result.isCorrectPitch {
                    eventCorrect[note.eventID, default: 0] += 1
                    if resolvedHighlights[note.eventID] != .missed,
                       eventCorrect[note.eventID, default: 0] >= eventNoteCount[note.eventID, default: 1] {
                        resolvedHighlights[note.eventID] = .correct
                    }
                }
            case .wrong(let outcome, let near):
                liveStats.wrong += 1
                if let m = outcome.playedMIDI {
                    wrongKeys.insert(m)
                    wrongKeysUntil = now + wrongKeyDisplaySeconds
                }
                if let near, resolvedHighlights[near.eventID] == nil { resolvedHighlights[near.eventID] = .wrong }
                // Death Mode, but not in the count-in (it's not scored there anyway).
                if configuration.restartOnMistake, let pass = tempoPass, now >= pass.startHost {
                    pendingMistakeRestart = true
                }
            }
        }
    }

    private func updateTempoDisplay(_ pass: TempoPass, now: Double) {
        let piece = pass.clock.piece(now)
        let shown = max(pass.startPiece, min(piece, pass.endPiece))
        currentPosition = position(atPiece: shown)
        // Show "now" just before use: the eye and hand need some lead time.
        let lead = 0.15 * pass.clock.factor
        let current = pass.notes.filter {
            $0.onsetSeconds <= piece + lead && piece < $0.onsetSeconds + max($0.durationSeconds, 0.1)
        }
        let keys = Set(current.map(\.midi))
        if keys != expectedKeys { expectedKeys = keys }
        var h = resolvedHighlights
        for n in current where h[n.eventID] == nil { h[n.eventID] = .current }
        if let nextOnset = pass.notes.first(where: { $0.onsetSeconds > piece + lead })?.onsetSeconds {
            for n in pass.notes where n.onsetSeconds == nextOnset && h[n.eventID] == nil { h[n.eventID] = .upcoming }
        }
        if h != highlights { highlights = h }
        let stepID = timeline.steps.last(where: { $0.onsetSeconds <= piece + lead })?.id
        if stepID != currentStepIndex { currentStepIndex = stepID }
        let total = timeline.notes.filter { $0.measureIndex >= passStartMeasure }.count
        let done = carried.filter(\.isExpected).count + pass.resolvedCount
        let p = PracticeProgress(done: min(done, total), total: total)
        if p != progress { progress = p }
    }

    // MARK: Helper functions

    private func measureStartSeconds(_ index: Int) -> Double {
        guard score.measures.indices.contains(index) else { return 0 }
        return fullTimeline.seconds(at: score.measures[index].offset)
    }

    private var sectionEndSeconds: Double {
        fullTimeline.seconds(at: score.measures[sectionMeasures.upperBound].end)
    }

    private func position(atPiece seconds: Double) -> PracticePosition {
        let whole = tempoMap.position(atSeconds: max(0, seconds))
        let index = score.measures.lastIndex { $0.offset.doubleValue <= whole + 1e-9 } ?? 0
        return PracticePosition(seconds: seconds, wholeNotes: whole, measureIndex: index)
    }
}
