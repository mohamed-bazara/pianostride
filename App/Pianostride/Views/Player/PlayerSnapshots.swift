import Content
import Learning
import MusicCore
import Practice
import SwiftUI

/// Snapshot scenes of this section for tools/snapshot-ui.sh (light/dark mode visibility check). Note:
/// ImageRenderer does not render ScrollView/NSView content – in snapshot mode (`@Environment(\.isSnapshot)`)
/// static variants are shown.
extension SnapshotRunner {
    static var playerScenes: [Scene] {
        guard let score = PlayerSamples.ode else { return [] }
        return [
            Scene(name: "player-wait", section: .library, view: AnyView(PlayerSamples.waitMode(score))),
            Scene(name: "player-falling", section: .library, view: AnyView(PlayerSamples.falling(score))),
            Scene(name: "player-ready", section: .path, view: AnyView(PlayerSamples.ready(score))),
            Scene(name: "player-result", section: .library, view: AnyView(PlayerSamples.results(score))),
            Scene(name: "player-microphone", section: .library, view: AnyView(PlayerSamples.microphone(score))),
        ]
    }
}

/// Static example states (without microphone and engine).
@MainActor
enum PlayerSamples {
    static var ode: Score? {
        try? ContentLibrary.bundled.score(pieceID: "ode-an-die-freude", variantID: "beidhaendig")
    }

    static func request(_ score: Score, mode: PracticeMode, level: Int, tempo: Double = 100) -> PracticeRequest {
        var r = PracticeRequest(title: "Ode to Joy", subtitle: "Beethoven · both hands", score: score)
        r.mode = mode
        r.level = level
        r.tempoPercent = tempo
        r.helpLevel = PracticeConfiguration.defaultHelpLevel(level: level)
        r.context = .piece(pieceID: "ode-an-die-freude", variant: "beidhaendig")
        return r
    }

    private static func controller(_ request: PracticeRequest,
                                   microphone: PlayerController.Microphone = .offline) -> PlayerController {
        let c = PlayerController(request: request) { _ in }
        c.prepareOffline(microphone: microphone)
        return c
    }

    private static func position(_ step: TimelineStep) -> PracticePosition {
        PracticePosition(seconds: step.onsetSeconds, wholeNotes: step.onset.doubleValue, measureIndex: step.measureIndex)
    }

    /// Wait mode, score display, help A: five steps completed, just one wrong key.
    static func waitMode(_ score: Score) -> some View {
        let c = controller(request(score, mode: .wait, level: 1))
        c.viewMode = .notation
        let timeline = Timeline(score: score)
        let steps = timeline.steps
        var f = PlayerFrame(timeline: timeline, time: { 0 })
        for s in steps.prefix(5) { for n in s.notes { f.highlights[n.eventID] = .correct } }
        let current = steps[5]
        for n in current.notes { f.highlights[n.eventID] = .current }
        for n in steps[6].notes { f.highlights[n.eventID] = .upcoming }
        f.phase = .waitingForStep
        f.isRunning = true
        f.expectedKeys = current.midiSet
        f.wrongKeys = [64]
        f.heardKeys = [64, 48, 55]
        f.position = position(current)
        f.progress = PracticeProgress(done: 5, total: steps.count)
        f.stats.stepsCompleted = 5
        f.stats.firstTryCorrect = 4
        f.helpSuggested = true
        f.notesByEvent = Dictionary(grouping: timeline.notes, by: \.eventID)
        let t = current.onsetSeconds
        f.time = { t }
        return PlayerScreen(controller: c, frame: f)
    }

    /// Tempo mode with falling notes, measure 2 is playing, a note is missed.
    static func falling(_ score: Score) -> some View {
        let c = controller(request(score, mode: .tempo, level: 0, tempo: 80))
        c.viewMode = .falling
        let timeline = Timeline(score: score)
        let steps = timeline.steps
        var f = PlayerFrame(timeline: timeline, time: { 0 })
        let currentIndex = 7
        for (i, s) in steps.prefix(currentIndex).enumerated() {
            for n in s.notes { f.highlights[n.eventID] = i == 3 ? .missed : .correct }
        }
        let current = steps[currentIndex]
        for n in current.notes { f.highlights[n.eventID] = .current }
        f.phase = .playing
        f.isRunning = true
        f.tempoPercent = 80
        f.expectedKeys = current.midiSet
        f.heardKeys = current.midiSet
        f.position = position(current)
        f.progress = PracticeProgress(done: 9, total: timeline.notes.count)
        f.stats.hits = 7
        f.stats.late = 1
        f.stats.missed = 1
        f.notesByEvent = Dictionary(grouping: timeline.notes, by: \.eventID)
        let t = current.onsetSeconds + 0.12
        f.time = { t }
        return PlayerScreen(controller: c, frame: f)
    }

    /// Shared view (stage 0) before starting with the "Ready" card.
    static func ready(_ score: Score) -> some View {
        let c = controller(request(score, mode: .wait, level: 0))
        let timeline = Timeline(score: score)
        var f = PlayerFrame(timeline: timeline, time: { -0.5 })
        if let first = timeline.steps.first {
            for n in first.notes { f.highlights[n.eventID] = .current }
            f.expectedKeys = first.midiSet
        }
        f.progress = PracticeProgress(done: 0, total: timeline.steps.count)
        f.notesByEvent = Dictionary(grouping: timeline.notes, by: \.eventID)
        return PlayerScreen(controller: c, frame: f)
    }

    /// No microphone access: friendly card with directions to the facility.
    static func microphone(_ score: Score) -> some View {
        let c = controller(request(score, mode: .wait, level: 3), microphone: .denied)
        let timeline = Timeline(score: score)
        var f = PlayerFrame(timeline: timeline, time: { 0 })
        f.progress = PracticeProgress(done: 0, total: timeline.steps.count)
        return PlayerScreen(controller: c, frame: f)
    }

    /// Result: tempo mode 80%, ★★, two hints (timing in measure 3, mistakes in measure 6).
    static func results(_ score: Score) -> some View {
        let c = controller(request(score, mode: .tempo, level: 2, tempo: 80))
        let timeline = Timeline(score: score)
        let attempt = sampleAttempt(timeline: timeline)
        let stars = PassRules.standard.stars(for: attempt)
        let context = FeedbackContext(measureCount: score.measures.count, measureNumbers: score.measures.map(\.number),
                                      key: score.initialKey)
        let hints = FeedbackEngine(maxHints: 2).hints(for: attempt, context: context)
        c.results = PlayerResults(attempt: attempt, stars: stars, hints: hints, passCount: 2, title: "Ode to Joy")
        var f = PlayerFrame(timeline: timeline, time: { timeline.totalSeconds })
        for o in attempt.outcomes {
            guard let id = o.eventID else { continue }
            f.highlights[id] = o.result == .missed ? .missed : .correct
        }
        f.phase = .finished(attempt)
        f.tempoPercent = 80
        f.position = PracticePosition(seconds: timeline.totalSeconds, wholeNotes: score.duration.doubleValue,
                                      measureIndex: score.measures.count - 1)
        f.progress = PracticeProgress(done: timeline.notes.count, total: timeline.notes.count)
        f.lastPass = (stars, attempt.accuracy)
        f.stats.hits = attempt.onTimeCount
        f.stats.early = attempt.earlyCount
        f.stats.late = attempt.lateCount
        f.stats.missed = attempt.missedCount
        return PlayerScreen(controller: c, frame: f)
    }

    static func sampleAttempt(timeline: Timeline) -> AttemptResult {
        let factor = 0.8
        let outcomes: [NoteOutcome] = timeline.notes.map { n in
            var result = NoteResult.hit
            var deviation = 0.02
            if n.measureIndex == 2 && n.hand == .right && n.midi <= 62 { result = .early; deviation = -0.14 }
            if n.measureIndex == 5 && [67, 65, 64].contains(n.midi) { result = .missed }
            if n.measureIndex == 3 && n.midi == 62 && n.hand == .right { result = .late; deviation = 0.12 }
            return NoteOutcome(expectedMIDI: n.midi, playedMIDI: result == .missed ? nil : n.midi, result: result,
                               deviation: result == .missed ? nil : deviation,
                               durationRatio: result == .missed ? nil : 0.92,
                               measureIndex: n.measureIndex, hand: n.hand, eventID: n.eventID,
                               time: n.onsetSeconds / factor)
        }
        return AttemptResult(mode: .tempo, hands: .both, tempoPercent: 80, targetTempoPercent: 100,
                             outcomes: outcomes, scoreKey: "ode-an-die-freude.beidhaendig",
                             startedAt: Date(timeIntervalSince1970: 1_790_000_000),
                             duration: (timeline.totalSeconds / factor).rounded())
    }
}
