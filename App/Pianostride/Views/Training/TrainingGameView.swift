import Learning
import MusicCore
import SwiftUI

/// Starts a training session (from a lesson, daily plan, or training overview). Contract: calls `onFinish`
/// exactly once (also when interrupted with Esc or closing the sheet).
struct TrainingGameView: View {
    let game: GameLaunch
    let onFinish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var model
    @State private var finished = false

    var body: some View {
        content
            .healthNoticeInset()
            .frame(minWidth: 860, minHeight: 600)
            // An older storage warning (e.g., practice time of the previous game) does not belong to the
            // evaluation of this game.
            .onAppear { model.training.clearSaveError() }
            .onDisappear { finish(.cancelled) }
            // “Something hurts” (from the settings window): End the game as you would with “End.”
            .onReceive(NotificationCenter.default.publisher(for: HealthMonitor.painReported)) { _ in finish(.cancelled) }
    }

    @ViewBuilder
    private var content: some View {
        switch ResolvedGame(game, training: model.training) {
        case .noteFlash(let config, let target):
            NoteFlashGameView(config: config, targetScore: target, finish: finish)
        case .chordFlash(let config, let target):
            ChordFlashGameView(config: config, targetScore: target, finish: finish)
        case .ear(let kind, let level, let count):
            EarGameView(kind: kind, level: level, count: count, finish: finish)
        case .rhythm(let level, let count, let tnt, let mode):
            RhythmGameView(level: level, count: count, patternTNT: tnt, mode: mode, finish: finish)
        case .sightReading(let level, let target):
            SightReadingGameView(mode: .exercise(level), targetScore: target, finish: finish)
        case .readingCheck(let start):
            SightReadingGameView(mode: .weeklyCheck(startLevel: start), targetScore: nil, finish: finish)
        case .scales(let exercise, let target):
            ScalesGameView(exercise: exercise, targetScore: target, finish: finish)
        case .improvise(let step):
            ImproviseGameView(step: step, finish: finish)
        case .accompany(let step):
            AccompanyGameView(step: step, finish: finish)
        }
    }

    private func finish(_ outcome: GameOutcome) {
        guard !finished else { return }
        finished = true
        onFinish(outcome)
    }
}

/// A `GameLaunch`, broken down into concrete game parameters (lesson building blocks → game type).
enum ResolvedGame {
    case noteFlash(NoteFlashConfig, target: Int?)
    case chordFlash(ChordFlashConfig, target: Int?)
    case ear(EarTaskKind, level: Int, count: Int)
    case rhythm(level: Int, count: Int, patternTNT: String?, mode: RhythmExerciseMode)
    case sightReading(SightReadingLevel, target: Int?)
    case readingCheck(startLevel: Int)
    case scales(ScaleExercise, target: Int?)
    case improvise(ImproviseStep)
    case accompany(AccompanyStep)

    @MainActor
    init(_ launch: GameLaunch, training: TrainingCoordinator) {
        switch launch {
        case .noteFlash(let c): self = .noteFlash(c, target: nil)
        case .ear(let kind, let level, let count): self = .ear(kind, level: level, count: max(1, count))
        case .rhythm(let level, let count, let tnt, let mode):
            // The lesson determines the type of exercise. Otherwise, a fixed rhythm (TNT) is read, and
            // generated patterns follow the settings in training.
            self = .rhythm(level: level, count: max(1, count), patternTNT: tnt,
                           mode: mode ?? (tnt == nil ? training.rhythmMode : .read))
        case .chordFlash(let level):
            var c = training.chordFlashConfig
            c.level = min(max(1, level), ChordFlashVocabulary.levels.upperBound)
            c.chords = nil
            self = .chordFlash(c, target: nil)
        case .sightReading(let level): self = .sightReading(.preset(level), target: nil)
        case .scales(let level): self = .scales(ScaleExercise.forLevel(level), target: nil)
        case .improvise(let s): self = .improvise(s)
        case .accompany(let s): self = .accompany(s)
        case .lessonGame(let step):
            let target = step.targetScore
            switch step.game {
            case .noteFlash:
                self = .noteFlash((try? step.decodeParameters(NoteFlashConfig.self)) ?? NoteFlashConfig(), target: target)
            case .chordFlash:
                self = .chordFlash((try? step.decodeParameters(ChordFlashConfig.self)) ?? ChordFlashConfig(), target: target)
            case .sightReading:
                let p = try? step.decodeParameters(SightReadingParameters.self)
                self = .sightReading((p ?? SightReadingParameters()).resolved(default: training.sightReadingLevel), target: target)
            case .readingCheck:
                let p = try? step.decodeParameters(SightReadingParameters.self)
                self = .readingCheck(startLevel: p?.level ?? max(1, training.readingLevel - 1))
            case .scales:
                let p = try? step.decodeParameters(ScaleExerciseParameters.self)
                self = .scales(p.map(ScaleExercise.init(parameters:)) ?? ScaleExercise.forLevel(training.scalesLevel), target: target)
            }
        }
    }
}
