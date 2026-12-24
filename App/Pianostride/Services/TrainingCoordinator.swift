import Foundation
import Learning
import MusicCore
import Observation
import os
import Persistence
import Recognition
import SoundEngine
import SwiftUI

/// The training matches of the overview (FEATURE-SPEC §8).
enum TrainingGame: String, CaseIterable, Identifiable {
    case noteFlash, ear, rhythm, chordFlash, sightReading, scales, improvise, accompany

    var id: String { rawValue }

    var title: String {
        switch self {
        case .noteFlash: return "Note Flash"
        case .ear: return "Ear Training"
        case .rhythm: return "Rhythm"
        case .chordFlash: return "Chord Flash"
        case .sightReading: return "Sight-Reading"
        case .scales: return "Scales & Technique"
        case .improvise: return "Improvisation"
        case .accompany: return "Accompaniment Builder"
        }
    }

    var summary: String {
        switch self {
        case .noteFlash: return "A note appears – play it as fast as you can."
        case .ear: return "The app plays, you find the notes on the keys."
        case .rhythm: return "Read or hear a rhythm and play it back on one key."
        case .chordFlash: return "Read a chord symbol or notes and play the chord."
        case .sightReading: return "Look at unfamiliar notes briefly, then play them once in tempo."
        case .scales: return "C position, G position and scales, evenly with the metronome."
        case .improvise: return "Call and response over an accompaniment – no right or wrong."
        case .accompany: return "Choose a chord progression, key and pattern and practice the accompaniment."
        }
    }

    var symbol: String {
        switch self {
        case .noteFlash: return "bolt.fill"
        case .ear: return "ear"
        case .rhythm: return "metronome"
        case .chordFlash: return "square.stack.3d.up"
        case .sightReading: return "eye"
        case .scales: return "stairs"
        case .improvise: return "sparkles"
        case .accompany: return "hands.and.sparkles"
        }
    }

    /// A color for all games (Petrol); distinction by symbol and name.
    var tint: Color { Theme.Palette.brand }

    /// Identifier in `GameScoreRecord.game` (Improvisation is not scored).
    var scoreKey: String? { self == .improvise ? nil : rawValue }
}

/// Summary of a best performance for overview.
struct TrainingBest: Hashable {
    var value: String
    var detail: String
}

/// Condition and procedures for: training matches, best performances, game sessions (training area).
///
/// Why here instead of in the game views? Best performances, repeat cards, and practice time are stored in
/// the same database as lessons and pieces; the games only report their results. The coordinator saves
/// settings (such as the last selected note flash mode, etc.) so that "playing" can continue with a single
/// click where you left off.
@MainActor
@Observable
final class TrainingCoordinator {
    weak var app: AppModel?

    /// Best performance per game and mode (key `game|modeKey`).
    private(set) var bests: [String: GameBest] = [:]
    private(set) var lastSaveError: String?

    // MARK: Settings (per user, UserDefaults)
    // Belong to each profile (`ProfileSession.perProfileKeys`), therefore always via `ProfileSession.key`.

    var noteFlashConfig: NoteFlashConfig { didSet { store(noteFlashConfig, ProfileSession.key("training.noteFlash")) } }
    var chordFlashConfig: ChordFlashConfig { didSet { store(chordFlashConfig, ProfileSession.key("training.chordFlash")) } }
    var earKind: EarTaskKind { didSet { defaults.set(earKind.rawValue, forKey: ProfileSession.key("training.earKind")) } }
    var earLevel: Int { didSet { defaults.set(earLevel, forKey: ProfileSession.key("training.earLevel")) } }
    var rhythmLevel: Int { didSet { defaults.set(rhythmLevel, forKey: ProfileSession.key("training.rhythmLevel")) } }
    /// Read the rhythm (one-line system) or play along by ear (notes only afterwards).
    var rhythmMode: RhythmExerciseMode { didSet { defaults.set(rhythmMode.rawValue, forKey: ProfileSession.key("training.rhythmMode")) } }
    var scalesLevel: Int { didSet { defaults.set(scalesLevel, forKey: ProfileSession.key("training.scalesLevel")) } }
    /// Result of the last week's check (0 = none yet).
    var readingLevel: Int { didSet { defaults.set(readingLevel, forKey: ProfileSession.key("training.readingLevel")) } }
    var readingCheckDate: Date? { didSet { defaults.set(readingCheckDate, forKey: ProfileSession.key("training.readingCheckDate")) } }
    var accompany: AccompanyStep { didSet { store(accompany, ProfileSession.key("training.accompany")) } }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let log = Logger(subsystem: "de.tastenweg", category: "Training")
    @ObservationIgnored private var queue: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        noteFlashConfig = Self.load(NoteFlashConfig.self, ProfileSession.key("training.noteFlash")) ?? NoteFlashConfig()
        chordFlashConfig = Self.load(ChordFlashConfig.self, ProfileSession.key("training.chordFlash")) ?? ChordFlashConfig()
        earKind = EarTaskKind(rawValue: d.string(forKey: ProfileSession.key("training.earKind")) ?? "") ?? .echoNoteWithReference
        earLevel = max(1, d.integer(forKey: ProfileSession.key("training.earLevel")))
        rhythmLevel = max(1, d.integer(forKey: ProfileSession.key("training.rhythmLevel")))
        rhythmMode = RhythmExerciseMode(rawValue: d.string(forKey: ProfileSession.key("training.rhythmMode")) ?? "") ?? .read
        scalesLevel = max(1, d.integer(forKey: ProfileSession.key("training.scalesLevel")))
        readingLevel = d.integer(forKey: ProfileSession.key("training.readingLevel"))
        readingCheckDate = d.object(forKey: ProfileSession.key("training.readingCheckDate")) as? Date
        accompany = Self.load(AccompanyStep.self, ProfileSession.key("training.accompany"))
            ?? AccompanyStep(progression: ["I", "V", "vi", "IV"], key: "C", pattern: .halfBlock, tempo: 70, bars: 8)
    }

    /// Reading level for free sheet music exercises: the stage that was most recently passed in the weekly
    /// check (where reading feels easy – exactly right for daily sight reading), at least 1. The next higher
    /// stage is only tried in the next weekly check.
    var sightReadingLevel: Int { min(SightReadingLevel.levels.upperBound, max(1, readingLevel)) }

    /// Is a new weekly check due (never or more than 6 days ago)?
    var readingCheckDue: Bool {
        guard let d = readingCheckDate else { return true }
        return Date().timeIntervalSince(d) > 6 * 86_400
    }

    // MARK: Personal bests

    func refreshBests() async {
        guard !SnapshotRunner.isActive, let db = app?.data.database else { return }
        do {
            let all = try await db.games.bestPerMode()
            bests = Dictionary(all.map { ("\($0.game)|\($0.modeKey)", $0) }, uniquingKeysWith: { a, _ in a })
        } catch {
            report("Personal Bests", error)
        }
    }

    func best(game: String, modeKey: String) -> GameBest? { bests["\(game)|\(modeKey)"] }

    /// Best performance for the overview card (Flash score: for the current setting).
    func overviewBest(for game: TrainingGame) -> TrainingBest? {
        if SnapshotRunner.isActive { return TrainingSamples.best(for: game) }
        switch game {
        case .noteFlash:
            if let b = best(game: "noteFlash", modeKey: noteFlashConfig.bestScoreKey) {
                return TrainingBest(value: "\(TrainingFormat.points(b.best.score)) points", detail: noteFlashConfig.mode.termLabel)
            }
        case .sightReading, .improvise:
            // Sheet play: the reading level is already in the settings line.
            return nil
        default:
            break
        }
        guard let key = game.scoreKey else { return nil }
        let candidates = bests.values.filter { $0.game == key }
        guard let top = candidates.max(by: { $0.best.score < $1.best.score }) else { return nil }
        let plays = candidates.reduce(0) { $0 + $1.playCount }
        let value = game == .scales ? "\(top.best.score)% even" : "\(TrainingFormat.points(top.best.score)) points"
        return TrainingBest(value: value, detail: plays == 1 ? "1 round" : "\(plays) rounds")
    }

    // MARK: Save

    /// Stores a player's result and reports whether it is a new record.
    func record(game: String, modeKey: String, score: Int, accuracy: Double, avgReactionMs: Double = 0,
                details: [String: String] = [:]) async -> SavedGameScore? {
        guard !SnapshotRunner.isActive, let db = app?.data.database else { return nil }
        let json = (try? String(data: JSONEncoder().encode(details), encoding: .utf8)) ?? "{}"
        let record = GameScoreRecord(game: game, modeKey: modeKey, score: max(0, score),
                                     accuracy: accuracy.isFinite ? min(1, max(0, accuracy)) : 0,
                                     avgReactionMs: avgReactionMs.isFinite ? max(0, avgReactionMs) : 0,
                                     playedAt: Date(), detailsJSON: json)
        do {
            let saved = try await db.games.record(record)
            await refreshBests()
            return saved
        } catch {
            report("Game result", error)
            return nil
        }
    }

    /// Game session as practice time (counts for minutes, series and XP).
    func logSession(refID: String, startedAt: Date, activeSeconds: Double) {
        guard !SnapshotRunner.isActive, activeSeconds.isFinite, activeSeconds >= 5,
              let db = app?.data.database else { return }
        enqueue { [weak self] in
            do {
                let session = try await db.practice.startSession(kind: .game, refID: refID, at: startedAt)
                guard let id = session.id else { return }
                let xp = XP.points(for: .activeMinutes(activeSeconds / 60))
                if xp > 0 {
                    try await db.profile.update { profile in
                        profile.xp += xp
                        profile.level = LevelCurve.level(forXP: profile.xp)
                    }
                }
                try await db.practice.finishSession(id: id, endedAt: startedAt.addingTimeInterval(activeSeconds),
                                                    activeSeconds: activeSeconds, xpEarned: xp)
            } catch {
                self?.report("Practice time", error)
            }
        }
    }

    // MARK: Review cards (FSRS)

    /// Weights for the Note Flash from the note cards (difficult notes come more often).
    func noteWeights() async -> [Int: Double] {
        guard !SnapshotRunner.isActive, let db = app?.data.database else { return [:] }
        do {
            let cards = try await db.srs.fetchAll(kind: CardKind.note.rawValue).map(Card.init(record:))
            return WeaknessWeights.noteFlashWeights(cards: cards, at: Date())
        } catch {
            report("Note cards", error)
            return [:]
        }
    }

    /// Rate cards (each card receives the worst rating of this round) and save them.
    func review(_ ratings: [String: ReviewRating]) {
        guard !SnapshotRunner.isActive, !ratings.isEmpty, let db = app?.data.database else { return }
        enqueue { [weak self] in
            do {
                let now = Date()
                let scheduler = FSRSScheduler()
                var updated: [SRSCardRecord] = []
                for (id, rating) in ratings {
                    let existing = try await db.srs.fetch(id).map(Card.init(record:)) ?? Card(id: id, createdAt: now)
                    updated.append(SRSCardRecord(card: scheduler.review(existing, rating: rating, at: now)))
                }
                try await db.srs.save(updated)
            } catch {
                self?.report("Review cards", error)
            }
        }
    }

    // MARK: Aids

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    /// Reset after displaying the warning (result view).
    func clearSaveError() { lastSaveError = nil }

    private func report(_ what: String, _ error: Error) {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        log.error("Training (\(what, privacy: .public)): \(text, privacy: .public)")
        lastSaveError = "\(what): \(text)"
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Cards ↔ database

extension Card {
    init(record r: SRSCardRecord) {
        self.init(id: r.id, createdAt: r.due)
        state = CardState(rawValue: r.state.rawValue) ?? .new
        due = r.due
        stability = r.stability
        difficulty = r.difficulty
        reps = r.reps
        lapses = r.lapses
        lastReview = r.lastReview
    }
}

extension SRSCardRecord {
    init(card c: Card) {
        self.init(id: c.id, kind: c.kind.rawValue, due: c.due, stability: c.stability, difficulty: c.difficulty,
                  reps: c.reps, lapses: c.lapses, lastReview: c.lastReview,
                  state: SRSCardState(rawValue: c.state.rawValue) ?? .new)
    }
}

// MARK: - Microphone for games

/// Microphone connection of a game: starts listening if needed, subscribes to detection and mutes its own
/// playback. Nothing happens in snapshot mode.
///
/// The app's own tones are covered in two ways: `AudioService` discards them before distribution (own-sound
/// mask: app key, overtones, and invented undertones up to `PianoSound.tailSeconds` = 0.9 s after the end of
/// the notes, also in `sounding`). `mute(for:)` remains in effect additionally for the time during which no
/// response is generally counted yet (e.g., while the listening training is playing – including other keys).
///
/// Raw recognition events are never considered "played" directly: games with step logic report them to
/// `StepJudge` (with `parameters`), and all others retrieve the played notes via `accept(_:expected:)` – this
/// is processed through `ExpectationFilter` (expected keys require little evidence, unexpected ones require a
/// lot; overtones do not count). Without expectation, only certain notes count.
///
/// Time axis: `NoteEvent.time` is based on the host clock (`HostClock`, input latency already subtracted).
/// The detection itself takes ≈ 110 ms (model context), but the timestamps are independent of this – reaction
/// times and timing are measured accordingly without detection latency.
@MainActor
final class GameListener {
    /// An accepted tone with attack time (host clock).
    struct Note: Hashable {
        var midi: Int
        var time: Double
        /// Onset strength of recognition (0...1).
        var confidence: Float = 1
    }

    private let audio: AudioService
    /// Stage for the thresholds (`AudioService.judgeParameters(level:)`): initially generous.
    let level: Int
    private var token: UUID?
    private var startedHere = false
    /// `stop()` had already run – a `start()` that is still waiting may no longer turn anything on
    /// afterwards.
    private var stopped = false
    private var filter: ExpectationFilter
    /// Events before this host time are ignored (the app is currently playing it itself).
    var ignoreUntil: Double = 0
    var onEvents: (([NoteEvent]) -> Void)?
    /// Partial energy per key and frame (only for those who need it, e.g. Rhythm: holding). Set before
    /// `start()`.
    var onKeyLevels: ((KeyLevelFrames) -> Void)?
    private var keyLevelToken: UUID?

    init(audio: AudioService, level: Int = 1) {
        self.audio = audio
        self.level = level
        filter = ExpectationFilter(parameters: audio.judgeParameters(level: level))
    }

    static var now: Double { HostClock.now() }

    /// Keys sounding right now (for the overtone check and the display), without the app's own notes.
    var sounding: Set<Int> { audio.heardKeys }

    /// Matching thresholds suitable for input (microphone/cable) and stage - also for `StepJudge`.
    var parameters: JudgeParameters { audio.judgeParameters(level: level) }

    func start() async {
        guard !SnapshotRunner.isActive, token == nil, !stopped else { return }
        token = audio.subscribe { [weak self] events in self?.handle(events) }
        if onKeyLevels != nil {
            keyLevelToken = audio.subscribeKeyLevels { [weak self] frames in self?.onKeyLevels?(frames) }
        }
        if !audio.isListening {
            await audio.startListening()
            // Right-click selection and the first loading of the model may take some time. If the game was
            // closed during this time, turn it off immediately again—otherwise, the microphone will remain
            // without an owner.
            if stopped {
                if audio.isListening { audio.stopListening() }
                return
            }
            startedHere = audio.isListening
        }
        // Only with a running listener are the thresholds of the input profile set.
        filter.parameters = parameters
    }

    func stop() {
        stopped = true
        if let token { audio.unsubscribe(token) }
        token = nil
        if let keyLevelToken { audio.unsubscribeKeyLevels(keyLevelToken) }
        keyLevelToken = nil
        if startedHere { audio.stopListening() }
        startedHere = false
    }

    /// Do not count own playback (until `seconds` from now, plus decay) as an answer. Default decay: release
    /// and room sound of the grand piano (`AudioEngine.pianoTailSeconds`).
    func mute(for seconds: Double, tail: Double = AudioEngine.pianoTailSeconds) {
        ignoreUntil = max(ignoreUntil, Self.now + seconds + tail)
    }

    /// Played notes from an event block (via `ExpectationFilter`, state is preserved across blocks).
    /// `expected` = currently expected keys; empty = free play. Expected notes are optionally mapped back to
    /// the expected octave (bass tolerance).
    /// - Parameters:
    ///   - minimumConfidence: Minimum onset strength required by the game itself (e.g., Rhythm). Applied
    ///     *before* summarization to ensure that a weak pre-notification does not displace the actual strike
    ///     as a "doublet."
    ///   - sameStrike: Messages of the same key that are so close together are a strike (seconds). Fast
    ///     patterns give a smaller value.
    func accept(_ events: [NoteEvent], expected: Set<Int>, minimumConfidence: Float = 0,
                sameStrike: Double = GameListener.sameStrike) -> [Note] {
        // Evaluate as a block: partials and subharmonics of the same strike only explain each other if the
        // filter sees all reports at once (fed one by one, a sub-octave sorted before its fundamental counted
        // as a wrong note). Every accepted note keeps its strike time.
        var out: [Note] = []
        for d in filter.evaluate(events, expected: expected, sounding: audio.heardKeys) {
            guard let m = d.counted, d.event.confidence >= minimumConfidence else { continue }
            let note = Note(midi: m, time: d.event.time, confidence: d.event.confidence)
            // The same key twice in one strike (directly and mapped through its octave, e.g. G♯2 and G♯3 →
            // G♯2) is one strike: the stronger report counts.
            if let last = lastAccepted[m], abs(note.time - last.time) < sameStrike {
                guard note.confidence > last.confidence else { continue }
                if let i = out.lastIndex(where: { $0.midi == m && abs($0.time - last.time) < 1e-9 }) {
                    out[i] = note
                    lastAccepted[m] = note
                    continue
                }
                // The weaker one already came in an earlier block: both report that the game summarizes it.
            }
            lastAccepted[m] = note
            out.append(note)
        }
        if lastAccepted.count > 64 {
            let newest = out.map(\.time).max() ?? 0
            lastAccepted = lastAccepted.filter { newest - $0.value.time < 2 }
        }
        return out
    }

    /// Messages of the same key that are so close together are a strike (seconds).
    static let sameStrike = 0.12
    private var lastAccepted: [Int: Note] = [:]

    /// All keyboard keys (C2–C7) with these tone classes – Expectation when the octave doesn't matter.
    static func keys(withPitchClasses pcs: Set<Int>) -> Set<Int> {
        Set((36...96).filter { pcs.contains($0 % 12) })
    }

    private func handle(_ events: [NoteEvent]) {
        let fresh = events.filter { $0.time >= ignoreUntil }
        if !fresh.isEmpty { onEvents?(fresh) }
    }
}

/// Merges strikes that are closer together than `gap` (a chord or a double report).
enum TapMerge {
    static func merged(_ times: [Double], gap: Double = 0.06) -> [Double] {
        var out: [Double] = []
        for t in times.sorted() where out.last.map({ t - $0 >= gap }) ?? true { out.append(t) }
        return out
    }

    /// Like `merged`, but a group retains the time of its strongest strike: A weak side note just before the
    /// actual strike otherwise shifts it forward.
    static func merged(_ taps: [(time: Double, strength: Float)], gap: Double) -> [Double] {
        var groups: [[(time: Double, strength: Float)]] = []
        for t in taps.sorted(by: { $0.time < $1.time }) {
            if let last = groups.last?.last, t.time - last.time < gap { groups[groups.count - 1].append(t) } else { groups.append([t]) }
        }
        return groups.compactMap { g in g.max { $0.strength < $1.strength }?.time }
    }
}

// MARK: - Example values for snapshots

@MainActor
enum TrainingSamples {
    static func best(for game: TrainingGame) -> TrainingBest? {
        switch game {
        case .noteFlash: return TrainingBest(value: "4,860 points", detail: "60 seconds")
        case .ear: return TrainingBest(value: "700 points", detail: "12 rounds")
        case .rhythm: return TrainingBest(value: "540 points", detail: "5 rounds")
        case .chordFlash: return TrainingBest(value: "1,920 points", detail: "3 rounds")
        case .scales: return TrainingBest(value: "86% even", detail: "7 rounds")
        case .accompany: return TrainingBest(value: "88 points", detail: "4 rounds")
        case .sightReading, .improvise: return nil
        }
    }
}
