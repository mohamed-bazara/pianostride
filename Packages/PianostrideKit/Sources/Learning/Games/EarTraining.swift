import Foundation
import MusicCore

/// Types of tasks of hearing training (FEATURE-SPECIFIC §8.2), in the order of learning.
public enum EarTaskKind: String, Codable, Sendable, CaseIterable {
    /// Two tones; play the higher one.
    case higherLower
    /// Reference C4, then target tone; play the target tone.
    case echoNoteWithReference
    /// Target tone without reference, the range is mentioned.
    case noteWithoutReference
    /// Two notes in succession; play the second note or choose an interval.
    case interval
    /// Listen to the triad: major or minor? Then play it back.
    case majorMinor
    /// Play along with the short melody (2–6 notes).
    case echoMelody

    /// Advertisement name according to the glossary (the only source; the app shows it in training, in
    /// lessons and in the daily plan).
    public var displayName: String {
        switch self {
        case .higherLower: return "High or Low?"
        case .echoNoteWithReference: return "Play Back a Note (with Middle C)"
        case .noteWithoutReference: return "Note Without Reference"
        case .interval: return "Intervals"
        case .majorMinor: return "Major or Minor?"
        case .echoMelody: return "Echo Melodies"
        }
    }

    /// What the app plays and what you should play – clearly, without specific notes (introduction to the
    /// game). Earlier versions: “Should I play middle C too?” – that’s why every type explicitly states
    /// *which* note is being played back.
    public var instruction: String {
        switch self {
        case .higherLower:
            return "The app plays two notes one after another. Play back only the higher of the two."
        case .echoNoteWithReference:
            return "The app first plays middle C as the reference, then a second note. Play back only the second note."
        case .noteWithoutReference:
            return "The app plays a single note without a reference. Play it back – the range is given."
        case .interval:
            return "The app plays two notes one after another, the lower one first. Choose the interval – or play back only the second note."
        case .majorMinor:
            return "The app plays a chord (three notes at once). Choose major (bright) or minor (dark) – or play back the chord."
        case .echoMelody:
            return "The app plays a short melody. Play back all notes in the same order."
        }
    }

    /// Short note, as soon as it's your turn ("It's your turn").
    public var answerCue: String {
        switch self {
        case .higherLower: return "Now play the higher note."
        case .echoNoteWithReference: return "Now play only the second note – not middle C."
        case .noteWithoutReference: return "Now play the note."
        case .interval: return "Choose the interval or play the second note."
        case .majorMinor: return "Choose major or minor – or play the chord."
        case .echoMelody: return "Now play back the melody."
        }
    }

    /// Highest difficulty level of this type of task.
    public var maxLevel: Int {
        switch self {
        case .higherLower: return 3
        case .echoNoteWithReference: return 4
        case .noteWithoutReference: return 3
        case .interval: return 3
        case .majorMinor: return 2
        case .echoMelody: return 5
        }
    }
}

/// An auditory task: what the app plays and what is expected.
public struct EarTask: Codable, Hashable, Sendable {
    public var kind: EarTaskKind
    public var level: Int
    /// Sound sequence to play along with; each element sounds simultaneously (a note or a chord).
    public var playback: [[Int]]
    /// Reference tone (part of `playback`), if available.
    public var reference: Int?
    /// Expected played notes (order matters except in major/minor, where it is as a chord).
    public var expected: [Int]
    /// Answer buttons; empty = answer only with the keys.
    public var choices: [String]
    public var correctChoice: Int?
    /// Displayed area ("between C4 and G4") for tasks without reference.
    public var rangeHint: ClosedRange<Int>?
    /// Task text.
    public var prompt: String
}

/// Result of a completed hearing task.
public struct EarAnswer: Hashable, Sendable {
    public var isCorrect: Bool
    /// Correctly played notes (in positions for echo melodies), otherwise 0/1.
    public var correctCount: Int
    public var total: Int
}

/// Generates hearing tasks depending on type and stage, deterministic with seed.
///
/// Why fixed tone inventories per stage instead of freely scalable parameters? The stages follow the learning
/// path pedagogy (first C-level, first large intervals, first few notes). An author only selects `kind` +
/// `level` in the learning path; finer controls would make the content incomparable (best performances apply
/// per type and stage).
public struct EarTrainingGenerator: Sendable {
    public let kind: EarTaskKind
    public let level: Int
    private var rng: SeededRandom
    private var lastExpected: [Int]?

    public init(kind: EarTaskKind, level: Int, seed: UInt64) {
        self.kind = kind
        self.level = min(max(1, level), kind.maxLevel)
        self.rng = SeededRandom(seed: seed)
    }

    /// White keys in a section.
    static func whiteKeys(_ range: ClosedRange<Int>) -> [Int] { range.filter { !KeyboardRange.isBlackKey($0) } }

    /// Interval stock per stage.
    public static func intervalPool(level: Int) -> [Interval] {
        switch level {
        case ...1: return [.majorSecond, .majorThird, .perfectFifth, .octave]
        case 2: return [.majorSecond, .minorThird, .majorThird, .perfectFourth, .perfectFifth, .majorSixth, .octave]
        default: return Interval.allCases.filter { $0 != .unison }
        }
    }

    /// Next task. The same expected answer never comes twice in a row (unless the inventory leaves no other
    /// option).
    public mutating func next() -> EarTask {
        var task = make()
        var tries = 0
        while task.expected == lastExpected && tries < 20 {
            task = make()
            tries += 1
        }
        lastExpected = task.expected
        return task
    }

    public mutating func tasks(count: Int) -> [EarTask] { (0..<max(0, count)).map { _ in next() } }

    private func name(_ midi: Int) -> String { TheoryNames.displayName(midi: midi, withOctave: true) }

    private mutating func make() -> EarTask {
        switch kind {
        case .higherLower:
            // Stage 1: clearly (5–12 half tones), stage 3: finely (1–4 half tones).
            let distances: ClosedRange<Int> = level == 1 ? 5...12 : level == 2 ? 3...7 : 1...4
            let d = rng.nextInt(in: distances)
            let low = rng.nextInt(in: 53...(72 - d))
            let pair = rng.chance(0.5) ? [low, low + d] : [low + d, low]
            return EarTask(kind: kind, level: level, playback: pair.map { [$0] }, reference: nil,
                           expected: [low + d], choices: [], correctChoice: nil, rangeHint: nil,
                           prompt: "The app plays two notes one after another. Play back only the higher of the two.")
        case .echoNoteWithReference:
            let pool: [Int]
            switch level {
            case 1: pool = EarTrainingGenerator.whiteKeys(60...67)
            case 2: pool = EarTrainingGenerator.whiteKeys(60...72)
            case 3: pool = Array(60...72)
            default: pool = Array(48...72)
            }
            let target = rng.pick(pool.filter { $0 != 60 }) ?? 62
            return EarTask(kind: kind, level: level, playback: [[60], [target]], reference: 60,
                           expected: [target], choices: [], correctChoice: nil, rangeHint: nil,
                           prompt: "The app first plays middle C as the reference, then a second note. Play back only the second note.")
        case .noteWithoutReference:
            let range: ClosedRange<Int> = level == 1 ? 60...67 : 60...72
            let pool = level <= 2 ? EarTrainingGenerator.whiteKeys(range) : Array(range)
            let target = rng.pick(pool) ?? 60
            return EarTask(kind: kind, level: level, playback: [[target]], reference: nil, expected: [target],
                           choices: [], correctChoice: nil, rangeHint: range,
                           prompt: "The app plays a single note without a reference. Play it back – it lies between \(name(range.lowerBound)) and \(name(range.upperBound)).")
        case .interval:
            let pool = EarTrainingGenerator.intervalPool(level: level)
            let interval = rng.pick(pool) ?? .perfectFifth
            let low = rng.nextInt(in: 55...(79 - interval.rawValue))
            let high = low + interval.rawValue
            return EarTask(kind: kind, level: level, playback: [[low], [high]], reference: low, expected: [high],
                           choices: pool.map(\.displayName), correctChoice: pool.firstIndex(of: interval),
                           rangeHint: nil, prompt: "The app plays two notes one after another, the lower one first. Which interval is it? Choose it – or play back only the second note.")
        case .majorMinor:
            // Stage 1: basic position; stage 2: also reversals.
            let quality: ChordQuality = rng.chance(0.5) ? .major : .minor
            let root = rng.nextInt(in: 53...64)
            var tones = quality.intervals.map { root + $0 }
            if level >= 2 {
                for _ in 0..<rng.nextInt(in: 0...2) { tones.append(tones.removeFirst() + 12) }
            }
            return EarTask(kind: kind, level: level, playback: [tones], reference: nil, expected: tones,
                           choices: ["major", "minor"], correctChoice: quality == .major ? 0 : 1, rangeHint: nil,
                           prompt: "The app plays a chord (three notes at once). Does it sound major (bright) or minor (dark)? Choose – or play back the chord.")
        case .echoMelody:
            let length = min(6, level + 1)
            let pool = level <= 2 ? EarTrainingGenerator.whiteKeys(60...67) : EarTrainingGenerator.whiteKeys(60...72)
            var notes: [Int] = []
            var index = rng.nextInt(in: 0...(pool.count - 1))
            for _ in 0..<length {
                notes.append(pool[index])
                // Prefer steps, also thirds on higher stages.
                let maxJump = level <= 2 ? 1 : 2
                let jump = rng.nextInt(in: -maxJump...maxJump)
                index = min(max(0, index + (jump == 0 ? 1 : jump)), pool.count - 1)
            }
            return EarTask(kind: kind, level: level, playback: notes.map { [$0] }, reference: nil, expected: notes,
                           choices: [], correctChoice: nil, rangeHint: nil,
                           prompt: "The app plays a melody of \(length) notes. Play back all \(length) in the same order.")
        }
    }
}

/// Evaluate hearing tasks.
public struct EarTrainingEvaluator: Sendable {
    /// The same pitch class in a different octave counts as correct (for beginners and singing).
    public var octaveTolerant: Bool

    public init(octaveTolerant: Bool = false) { self.octaveTolerant = octaveTolerant }

    private func same(_ a: Int, _ b: Int) -> Bool {
        octaveTolerant ? ((a - b) % 12 + 12) % 12 == 0 : a == b
    }

    /// Answer using the keys. For single-note tasks, the first note played counts (first attempt); for
    /// major/minor, the number of note classes counts (octave always irrelevant, as in Chord Blitz).
    public func evaluate(_ task: EarTask, played: [Int]) -> EarAnswer {
        switch task.kind {
        case .majorMinor:
            let ok = !played.isEmpty && Set(played.map { (($0 % 12) + 12) % 12 }) == Set(task.expected.map { $0 % 12 })
            return EarAnswer(isCorrect: ok, correctCount: ok ? 1 : 0, total: 1)
        case .echoMelody:
            let matches = zip(task.expected, played).filter { same($0, $1) }.count
            let ok = matches == task.expected.count && played.count == task.expected.count
            return EarAnswer(isCorrect: ok, correctCount: matches, total: task.expected.count)
        default:
            guard let target = task.expected.first, let first = played.first else {
                return EarAnswer(isCorrect: false, correctCount: 0, total: 1)
            }
            let ok = same(first, target)
            return EarAnswer(isCorrect: ok, correctCount: ok ? 1 : 0, total: 1)
        }
    }

    /// Answer via a button (interval, major/minor).
    public func evaluate(_ task: EarTask, choice: Int) -> EarAnswer {
        let ok = task.correctChoice == choice
        return EarAnswer(isCorrect: ok, correctCount: ok ? 1 : 0, total: 1)
    }

    /// What was wrong with a wrong answer – the basis for a helpful hint instead of just “wrong”. `nil` if
    /// the answer is correct.
    public func mistake(_ task: EarTask, played: [Int], choice: Int? = nil) -> EarMistake? {
        if let choice {
            return evaluate(task, choice: choice).isCorrect ? nil : .choice(choice)
        }
        guard !evaluate(task, played: played).isCorrect else { return nil }
        guard let first = played.first else { return .noAnswer }
        switch task.kind {
        case .majorMinor:
            return .chord(played: played)
        case .echoMelody:
            for (i, pair) in zip(task.expected, played).enumerated() where !same(pair.0, pair.1) {
                return .melodyNote(position: i, played: pair.1, expected: pair.0)
            }
            return .melodyLength(played: played.count)
        default:
            guard let target = task.expected.first else { return .noAnswer }
            if let ref = task.reference, first == ref, ref != target { return .playedReference(ref) }
            if task.kind == .higherLower, let low = task.playback.flatMap({ $0 }).min(), first == low, low != target {
                return .playedLowerTone(low)
            }
            let diff = target - first
            if diff % 12 == 0 { return .wrongOctave(played: first, octaves: -diff / 12) }
            return .missed(played: first, halfSteps: diff)
        }
    }
}

/// Type of error in hearing training (for the hint after a wrong answer).
public enum EarMistake: Sendable, Hashable {
    /// Resolved without a response ("Show solution").
    case noAnswer
    /// Played the root tone (Middle C or the first note of the interval) instead of the second note.
    case playedReference(Int)
    /// "High or low?": played the lower of the two tones.
    case playedLowerTone(Int)
    /// Correct key, other octave; `octaves` > 0 = that many octaves too high, < 0 = too low.
    case wrongOctave(played: Int, octaves: Int)
    /// In addition; `halfSteps` > 0 = the desired note is half steps higher, < 0 = lower.
    case missed(played: Int, halfSteps: Int)
    /// Echo melody: first offbeat note (position 0 based).
    case melodyNote(position: Int, played: Int, expected: Int)
    /// Echo melody: the right notes, but too few or too many.
    case melodyLength(played: Int)
    /// Sharp/flat over the keys: played notes do not fit the chord.
    case chord(played: [Int])
    /// Wrong answer button.
    case choice(Int)
}

// MARK: - The course of a round

/// Process of a hearing training session: phases and allowed transitions, without audio.
///
/// Why in the package? Earlier versions: After the first answer, no further task could be solved. "Next"
/// played the next task, but kept the phase at "solved" (it intentionally kept playing the preview so that
/// "Play again" after solving wouldn't hide the solution) – after that, no answers were ever waited for
/// again, and the buttons did nothing. The transitions are therefore here and have been tested: Every phase
/// except `intro`/`finished` has at least one way forward (`availableActions`), and after an error, you can
/// listen to the task again, try again, or continue.
///
/// The game starts playing as soon as a method provides a playback identifier, and reports the end with
/// `playbackFinished(_:)`. A delayed end of an older playback doesn't change anything.
public struct EarSessionFlow: Sendable {
    public enum Phase: Sendable, Equatable { case intro, listening, answering, resolved, finished }

    public enum Action: Sendable, Hashable {
        /// Start round (new).
        case start
        /// Listen to the task (again).
        case replay
        /// Answer on the keyboard.
        case play
        /// Answer by button (interval, major/minor).
        case choose
        /// Show the solution without a response.
        case reveal
        /// Try the same task again after an error (no longer counts for the evaluation).
        case retry
        /// Next task or evaluation.
        case next
    }

    public struct Resolution: Sendable, Equatable {
        public var correct: Bool
        public var played: [Int]
        public var choice: Int?
        /// Points for this task (0 for repetitions).
        public var points: Int
        /// First attempt: counts for grading and points. Repetitions are practice.
        public var counted: Bool
        /// Resolved without a response ("Show solution").
        public var revealed: Bool
        public var mistake: EarMistake?
    }

    public private(set) var tasks: [EarTask]
    public private(set) var phase: Phase = .intro
    public private(set) var index = 0
    /// 0 = first attempt at the current task, followed by repetitions.
    public private(set) var attempt = 0
    /// Result of the first attempt for each task.
    public private(set) var results: [Bool] = []
    public private(set) var points = 0
    public private(set) var resolution: Resolution?
    /// Identifier of the last started preview playback.
    public private(set) var playbackID = 0
    public var evaluator: EarTrainingEvaluator

    public init(tasks: [EarTask], evaluator: EarTrainingEvaluator = EarTrainingEvaluator()) {
        self.tasks = tasks
        self.evaluator = evaluator
    }

    public var task: EarTask? { tasks.indices.contains(index) ? tasks[index] : nil }
    public var isRetry: Bool { attempt > 0 }
    public var hasChoices: Bool { !(task?.choices.isEmpty ?? true) }
    public var accuracy: Double { results.isEmpty ? 0 : Double(results.filter { $0 }.count) / Double(results.count) }
    public var isLastTask: Bool { index + 1 >= tasks.count }

    /// Start the round (with "Again" with new tasks). Return the identifier for the playback of the first
    /// task, `nil` without tasks (then `finished`).
    @discardableResult
    public mutating func start(tasks newTasks: [EarTask]? = nil) -> Int? {
        if let newTasks { tasks = newTasks }
        index = 0
        results = []
        points = 0
        return present()
    }

    /// Listen to the task. The app does not listen (`listening`) before the answer; after the solution is
    /// displayed, the solution remains on screen (only listening).
    @discardableResult
    public mutating func replay() -> Int? {
        switch phase {
        case .listening, .answering:
            phase = .listening
            return newPlayback()
        case .resolved:
            return newPlayback()
        case .intro, .finished:
            return nil
        }
    }

    /// End of a playback: After that, the response will be waiting - only for the most recently started one.
    public mutating func playbackFinished(_ id: Int) {
        guard phase == .listening, id == playbackID else { return }
        phase = .answering
    }

    /// Answer with the keys (played notes in order) or with a button (`choice`). A button may be pressed
    /// while the demo is still playing.
    @discardableResult
    public mutating func answer(played: [Int], choice: Int? = nil) -> Resolution? {
        guard let task, phase == .answering || (choice != nil && phase == .listening) else { return nil }
        let a = choice.map { evaluator.evaluate(task, choice: $0) } ?? evaluator.evaluate(task, played: played)
        let counted = attempt == 0
        let p = counted && a.total > 0 ? 100 * a.correctCount / a.total : 0
        if counted {
            results.append(a.isCorrect)
            points += p
        }
        let r = Resolution(correct: a.isCorrect, played: played, choice: choice, points: p, counted: counted, revealed: false,
                           mistake: evaluator.mistake(task, played: played, choice: choice))
        resolution = r
        phase = .resolved
        return r
    }

    /// Show the solution without answering (e.g., when the recognition doesn't hear the tone). The first
    /// attempt counts as not solved.
    public mutating func reveal() {
        guard task != nil, phase == .listening || phase == .answering else { return }
        let counted = attempt == 0
        if counted { results.append(false) }
        resolution = Resolution(correct: false, played: [], choice: nil, points: 0, counted: counted, revealed: true,
                                mistake: .noAnswer)
        phase = .resolved
    }

    /// After a mistake, do the same task again: play it back, then answer again.
    @discardableResult
    public mutating func retry() -> Int? {
        guard phase == .resolved, let r = resolution, !r.correct else { return nil }
        attempt += 1
        resolution = nil
        phase = .listening
        return newPlayback()
    }

    /// Next task (identification of its playback) or end of the round (`nil`, phase `finished`).
    @discardableResult
    public mutating func next() -> Int? {
        guard phase == .resolved else { return nil }
        index += 1
        return present()
    }

    /// What is possible in the current phase (buttons in the view).
    public var availableActions: Set<Action> {
        switch phase {
        case .intro, .finished:
            return [.start]
        case .listening:
            return hasChoices ? [.reveal, .choose] : [.reveal]
        case .answering:
            return hasChoices ? [.replay, .play, .reveal, .choose] : [.replay, .play, .reveal]
        case .resolved:
            return resolution?.correct == true ? [.replay, .next] : [.replay, .retry, .next]
        }
    }

    /// Show next task: The resolution is left, *before* playing back (otherwise the phase would remain stuck
    /// - the error from earlier versions).
    private mutating func present() -> Int? {
        attempt = 0
        resolution = nil
        guard task != nil else {
            phase = .finished
            return nil
        }
        phase = .listening
        return newPlayback()
    }

    private mutating func newPlayback() -> Int {
        playbackID += 1
        return playbackID
    }

    // MARK: Examples (preview, snapshots)

    /// State for preview: Task `index` with previous results, waiting for the answer.
    public static func preview(tasks: [EarTask], index: Int, results: [Bool], points: Int) -> EarSessionFlow {
        var f = EarSessionFlow(tasks: tasks)
        f.index = min(max(0, index), max(0, tasks.count - 1))
        f.results = results
        f.points = points
        f.phase = .answering
        return f
    }
}
