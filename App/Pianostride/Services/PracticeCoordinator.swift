import Foundation
import Learning
import MusicCore
import Observation
import os
import Persistence
import Practice

/// Stores what has been practiced in the player: Practice session, attempts with note events, medals (library
/// pieces) and XP.
///
/// Why a queue instead of parallel tasks? Several steps depend on each other for each run (create session →
/// save attempt → medal from all attempts → XP/session time). If two runs come quickly after each other
/// (short loop), they must run in order, otherwise each person creates their own session. Errors are only
/// logged: A full storage medium should never block practice.
@MainActor
@Observable
final class PracticeCoordinator {
    weak var app: AppModel?

    /// Last memory error (for diagnostics only; practice continues).
    private(set) var lastSaveError: String?

    @ObservationIgnored private let log = Logger(subsystem: "de.tastenweg", category: "Practice")
    @ObservationIgnored private var queue: Task<Void, Never>?

    /// A player session from the database's perspective (a `PracticeSessionRecord`).
    @MainActor
    final class Recording {
        let context: PracticeContext
        let startedAt = Date()
        let sessionKind: PracticeSessionKind
        let sessionRefID: String?
        let attemptKind: AttemptKind
        let attemptRefID: String
        /// For medals: sections and measures of the original (not the simplified version).
        let sections: [ClosedRange<Int>]
        let measureCount: Int
        let requiredHands: HandSelection

        fileprivate(set) var sessionID: Int64?
        fileprivate(set) var activeSeconds: Double = 0
        fileprivate(set) var minuteXP = 0
        fileprivate(set) var xpEarned = 0
        fileprivate(set) var medal: MasteryLevel?

        init(request: PracticeRequest) {
            context = request.context
            let score = request.score
            sections = SectionPlanner.sections(for: score).map(\.measures)
            measureCount = score.measures.count
            requiredHands = Timeline(score: score, hands: .left).notes.isEmpty ? .right : .both
            switch request.context {
            case .lesson(let lessonID, _):
                sessionKind = .lesson
                sessionRefID = lessonID
                attemptKind = .lesson
                attemptRefID = lessonID
            case .piece(let pieceID, _):
                sessionKind = .piece
                sessionRefID = pieceID
                attemptKind = .piece
                attemptRefID = pieceID
            case .daily(let blockID):
                sessionKind = .daily
                sessionRefID = blockID
                attemptKind = .exercise
                attemptRefID = "daily.\(blockID)"
            case .free:
                sessionKind = .free
                sessionRefID = nil
                attemptKind = .exercise
                let title = score.title.trimmingCharacters(in: .whitespacesAndNewlines)
                attemptRefID = "free.\(title.isEmpty ? "stueck" : title)"
            }
        }
    }

    /// What is saved additionally for an attempt (`AttemptRecord.detailsJSON`). The complete `AttemptResult`
    /// allows medals, error cards, and statistics to be retrieved later without re-evaluation.
    struct AttemptDetails: Codable {
        var attempt: AttemptResult
        var variant: String?
        var stepIndex: Int?
        var simplified: Bool
        var helpLevel: String
    }

    // MARK: Flow

    func beginRecording(for request: PracticeRequest) -> Recording {
        Recording(request: request)
    }

    /// So far the best accuracy of the piece (praise only for real improvement).
    func previousBestAccuracy(for request: PracticeRequest) async -> Double? {
        guard case .piece(let pieceID, let variant) = request.context, let db = app?.data.database else { return nil }
        do {
            let record = try await db.pieces.fetch(pieceID: pieceID, variant: variant)
            return record.flatMap { $0.bestAccuracy > 0 ? $0.bestAccuracy : nil }
        } catch {
            log.error("Best result not readable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Booked a completed passage (runs in the background, never blocks).
    func record(_ attempt: AttemptResult, stars: Int, simplified: Bool, helpLevel: HelpLevel,
                in recording: Recording) {
        guard let db = app?.data.database else { return }
        enqueue { [weak self] in
            await self?.save(attempt, stars: stars, simplified: simplified, helpLevel: helpLevel,
                             recording: recording, db: db)
        }
    }

    /// Ends recording: Practice time without a completed pass (for example, ended in the middle of the
    /// waiting mode) still counts as practice time starting at 10 seconds.
    func close(_ recording: Recording, extraActiveSeconds: Double) {
        guard extraActiveSeconds >= 10, extraActiveSeconds.isFinite, let db = app?.data.database else { return }
        enqueue { [weak self] in
            await self?.addActiveTime(extraActiveSeconds, recording: recording, db: db)
        }
    }

    private func addActiveTime(_ seconds: Double, recording: Recording, db: AppDatabase) async {
        do {
            if recording.sessionID == nil {
                let session = try await db.practice.startSession(kind: recording.sessionKind,
                                                                 refID: recording.sessionRefID,
                                                                 at: recording.startedAt)
                recording.sessionID = session.id
            }
            guard let sessionID = recording.sessionID else { return }
            recording.activeSeconds += seconds
            let minuteXP = XP.points(for: .activeMinutes(recording.activeSeconds / 60))
            let delta = max(0, minuteXP - recording.minuteXP)
            recording.minuteXP = max(recording.minuteXP, minuteXP)
            if delta > 0 {
                try await db.profile.update { profile in
                    profile.xp += delta
                    profile.level = LevelCurve.level(forXP: profile.xp)
                }
                recording.xpEarned += delta
            }
            try await db.practice.finishSession(id: sessionID, endedAt: Date(),
                                                activeSeconds: recording.activeSeconds,
                                                xpEarned: recording.xpEarned)
        } catch {
            report("Practice time", error)
        }
    }

    /// Wait until all previously submitted saves are complete (including those that are added during the
    /// wait).
    func flush() async {
        var last: Task<Void, Never>?
        while let current = queue, current != last {
            last = current
            await current.value
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    // MARK: Save

    private func save(_ attempt: AttemptResult, stars: Int, simplified: Bool, helpLevel: HelpLevel,
                      recording: Recording, db: AppDatabase) async {
        // 1. Practice session (once per player session, on the first pass).
        if recording.sessionID == nil {
            do {
                let session = try await db.practice.startSession(kind: recording.sessionKind,
                                                                 refID: recording.sessionRefID,
                                                                 at: recording.startedAt)
                recording.sessionID = session.id
            } catch {
                report("Practice session", error)
                return
            }
        }
        guard let sessionID = recording.sessionID else { return }

        // 2. Try with note events.
        var saved = false
        do {
            var record = AttemptRecord(
                sessionID: sessionID, kind: recording.attemptKind, refID: recording.attemptRefID,
                mode: attempt.mode == .wait ? .wait : .tempo, hands: attempt.hands,
                tempoPercent: min(1000, max(1, Int(attempt.tempoPercent.rounded()))),
                accuracy: Self.unit(attempt.accuracy), timing: Self.unit(attempt.timing),
                stars: min(3, max(0, stars)), startedAt: attempt.startedAt,
                durationSeconds: max(0, attempt.duration.isFinite ? attempt.duration : 0))
            var variant: String?
            var stepIndex: Int?
            switch recording.context {
            case .piece(_, let v): variant = v
            case .lesson(_, let s): stepIndex = s
            default: break
            }
            try record.setDetails(AttemptDetails(attempt: attempt, variant: variant, stepIndex: stepIndex,
                                                 simplified: simplified, helpLevel: helpLevel.rawValue))
            // Events without any key would reject the database (and thus the entire attempt).
            let events = attempt.outcomes.filter { $0.expectedMIDI != nil || $0.playedMIDI != nil }.map(Self.noteEvent)
            _ = try await db.practice.saveAttempt(record, noteEvents: events)
            saved = true
        } catch {
            report("Attempt", error)
        }

        // 3. Active time and XP (minutes are counted over the whole session, so that rounding down per pass
        //    does not lose anything).
        recording.activeSeconds += max(0, attempt.duration.isFinite ? attempt.duration : 0)
        let minuteXP = XP.points(for: .activeMinutes(recording.activeSeconds / 60))
        var xpDelta = max(0, minuteXP - recording.minuteXP)
        recording.minuteXP = max(recording.minuteXP, minuteXP)

        // 4. Medal (only library pieces in original version).
        if case .piece(let pieceID, let variant) = recording.context, !simplified {
            xpDelta += await updateMedal(pieceID: pieceID, variant: variant, attempt: attempt,
                                         includeCurrent: !saved, recording: recording, db: db)
        }

        if xpDelta > 0 {
            do {
                let delta = xpDelta
                try await db.profile.update { profile in
                    profile.xp += delta
                    profile.level = LevelCurve.level(forXP: profile.xp)
                }
                recording.xpEarned += delta
            } catch {
                report("XP", error)
            }
        }

        do {
            try await db.practice.finishSession(id: sessionID, endedAt: Date(),
                                                activeSeconds: recording.activeSeconds,
                                                xpEarned: recording.xpEarned)
        } catch {
            report("Session end", error)
        }
    }

    /// Computes the medal from all attempts at this piece and records it. Returns the XP for a newly earned
    /// medal.
    private func updateMedal(pieceID: String, variant: String, attempt: AttemptResult, includeCurrent: Bool,
                             recording: Recording, db: AppDatabase) async -> Int {
        do {
            let records = try await db.practice.attempts(kind: .piece, refID: pieceID)
            var attempts = records.compactMap { try? $0.details(as: AttemptDetails.self) }
                .filter { $0.variant == variant && !$0.simplified }
                .map(\.attempt)
            if includeCurrent { attempts.append(attempt) }
            let evaluator = MasteryEvaluator(calendar: .current, requiredHands: recording.requiredHands)
            let level = evaluator.level(attempts: attempts, sections: recording.sections,
                                        measureCount: recording.measureCount)
            let previous = try await db.pieces.fetch(pieceID: pieceID, variant: variant)?.medal ?? .noMedal
            // Best values are obtained only from trials over the entire piece; parts are delivered 0 (best
            // values only increase).
            let whole = attempt.measures.map { $0.lowerBound <= 0 && $0.upperBound >= recording.measureCount - 1 } ?? true
            let scorable = whole && attempt.isScorable
            _ = try await db.pieces.recordResult(
                pieceID: pieceID, variant: variant, medal: max(previous, Self.medal(level)),
                accuracy: scorable ? Self.unit(attempt.accuracy) : 0,
                timing: scorable && attempt.mode.isTimed ? Self.unit(attempt.timing) : 0,
                tempoPercent: scorable ? max(0, Int(attempt.tempoPercent.rounded())) : 0, at: Date())
            recording.medal = level
            return XP.points(for: .medal(level, previous: Self.masteryLevel(previous)))
        } catch {
            report("Medal", error)
            return 0
        }
    }

    private func report(_ what: String, _ error: Error) {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        log.error("Saving failed (\(what, privacy: .public)): \(text, privacy: .public)")
        lastSaveError = "\(what): \(text)"
    }

    // MARK: Conversions

    private static func unit(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    private static func noteEvent(_ o: NoteOutcome) -> NoteEventRecord {
        let result: Persistence.NoteResult = switch o.result {
        case .hit: .hit
        case .early: .early
        case .late: .late
        case .missed: .missed
        case .wrong: .wrong
        }
        let deviation = o.deviation.flatMap { $0.isFinite ? $0 * 1000 : nil }
        return NoteEventRecord(expectedMIDI: o.expectedMIDI, playedMIDI: o.playedMIDI, result: result,
                               deviationMs: deviation, measureIndex: o.measureIndex, hand: o.hand,
                               time: o.time.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0)
    }

    private static func medal(_ level: MasteryLevel) -> Medal {
        switch level {
        case .none: return .noMedal
        case .bronze: return .bronze
        case .silver: return .silver
        case .gold: return .gold
        }
    }

    private static func masteryLevel(_ medal: Medal) -> MasteryLevel {
        switch medal {
        case .noMedal: return .none
        case .bronze: return .bronze
        case .silver: return .silver
        case .gold: return .gold
        }
    }
}
