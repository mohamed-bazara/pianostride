import Foundation
import MusicCore

// MARK: - Output

/// Type of block in the daily plan (FEATURE-SPEC §11).
public enum PlanBlockKind: String, Codable, Sendable, CaseIterable {
    case warmUp, review, newLesson, sightReading, rhythm, ear, piece, improvise, game

    public var displayName: String {
        switch self {
        case .warmUp: return "Warm-Up"
        case .review: return "Review"
        case .newLesson: return "New Lesson"
        case .sightReading: return "Sight-Reading"
        case .rhythm: return "Rhythm"
        case .ear: return "Ear Training"
        case .piece: return "Piece"
        case .improvise: return "Improvisation"
        case .game: return "Game"
        }
    }
}

/// Which refers to a block (the surface thereby opens the appropriate exercise).
public enum PlanTarget: Codable, Hashable, Sendable {
    /// Repetition exercise, e.g., "fiveFinger:C:right" or "loosen".
    case exercise(String)
    case lesson(String)
    case piece(String)
    /// Short excerpt (a section) from a piece, short plan “5 min.”; which section the app decides on at
    /// startup (the first one still without ★★, so it can proceed). New in round 14: older saved plans do not
    /// include the case and can be read unchanged.
    case pieceExcerpt(String)
    /// Due fact cards of a kind.
    case cards(kind: CardKind, ids: [String])
    /// Note Flash with exactly these notes (weaknesses) or empty = stage's default setting.
    case noteFlash(midis: [Int])
    case chordFlash(level: Int)
    case sightReading(level: Int)
    case rhythm(level: Int)
    case ear(kind: EarTaskKind, level: Int)
    case improvise(scale: ScaleType, tonic: String, backing: String)
    /// Find the keys (stage 0).
    case findKeys
}

public struct PlanBlock: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var kind: PlanBlockKind
    public var title: String
    public var minutes: Int
    public var target: PlanTarget?
    /// Section of the content (interleaving test, colored dot).
    public var strand: Strand?
    /// Brings new material (new lesson, unknown sight-reading)?
    public var isNewMaterial: Bool
}

public struct DailyPlan: Codable, Hashable, Sendable {
    public var date: Date
    public var targetMinutes: Int
    public var blocks: [PlanBlock]

    public var totalMinutes: Int { blocks.reduce(0) { $0 + $1.minutes } }
}

// MARK: - Input

/// An overdue refresher (lesson or piece) with display data.
public struct ReviewCandidate: Hashable, Sendable {
    public var id: String
    public var kind: RefreshItem.Kind
    public var title: String
    public var strand: Strand
    public var due: Date

    public init(id: String, kind: RefreshItem.Kind, title: String, strand: Strand, due: Date) {
        self.id = id
        self.kind = kind
        self.title = title
        self.strand = strand
        self.due = due
    }
}

public struct PieceRef: Hashable, Sendable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

/// Next open lesson.
public struct LessonRef: Hashable, Sendable {
    public var id: String
    public var title: String
    public var strands: [Strand]
    public var estimatedMinutes: Int

    public init(id: String, title: String, strands: [Strand], estimatedMinutes: Int = 10) {
        self.id = id
        self.title = title
        self.strands = strands
        self.estimatedMinutes = estimatedMinutes
    }

    public init(_ lesson: Lesson) {
        self.init(id: lesson.id, title: lesson.title, strands: lesson.strands, estimatedMinutes: lesson.estimatedMinutes)
    }
}

/// A recently completed activity (in contrast to repeating yesterday).
public struct PlannerActivity: Hashable, Sendable {
    public var kind: PlanBlockKind
    public var date: Date
    public init(kind: PlanBlockKind, date: Date) { self.kind = kind; self.date = date }
}

public struct PlannerInput: Sendable {
    /// 5 or 30 (other values are distributed proportionally, at least 5).
    public var targetMinutes: Int
    public var date: Date
    public var calendar: Calendar
    /// Current stage (0–8).
    public var stage: Int
    /// Next open lessons in order: the recommended and up to two following ones of the same stage.
    public var nextLessons: [LessonRef]
    /// Compatibility: the recommended lesson (`nextLessons.first`).
    public var nextLesson: LessonRef? {
        get { nextLessons.first }
        set { nextLessons = newValue.map { [$0] } ?? [] }
    }
    /// Due cards (already filtered or all - due status is checked again here).
    public var cards: [Card]
    public var dueReviews: [ReviewCandidate]
    public var currentPiece: PieceRef?
    public var repertoire: [PieceRef]
    /// Error rate per MIDI key (heatmap, last 30 days).
    public var weakNotes: [Int: Double]
    public var readingLevel: Int
    public var recentActivities: [PlannerActivity]
    public var seed: UInt64

    /// `nextLessons` has priority; without them, `nextLesson` is considered the only open lesson.
    public init(targetMinutes: Int = 30, date: Date, calendar: Calendar, stage: Int = 0, nextLesson: LessonRef? = nil,
                nextLessons: [LessonRef]? = nil,
                cards: [Card] = [], dueReviews: [ReviewCandidate] = [], currentPiece: PieceRef? = nil,
                repertoire: [PieceRef] = [], weakNotes: [Int: Double] = [:], readingLevel: Int = 1,
                recentActivities: [PlannerActivity] = [], seed: UInt64 = 0) {
        self.targetMinutes = targetMinutes
        self.date = date
        self.calendar = calendar
        self.stage = stage
        self.nextLessons = nextLessons ?? nextLesson.map { [$0] } ?? []
        self.cards = cards
        self.dueReviews = dueReviews
        self.currentPiece = currentPiece
        self.repertoire = repertoire
        self.weakNotes = weakNotes
        self.readingLevel = readingLevel
        self.recentActivities = recentActivities
        self.seed = seed
    }
}

// MARK: - Planer

/// Create the daily plan "Today's turn" (only 5 or 30 minutes left).
///
/// Focus areas (default order): **the path first**, pieces second, the small games (rhythm, ear training,
/// cards) included daily, but briefly.
/// - **5 min.:** exactly one lesson (3) and a short excerpt from a piece (2) – no practice, no games. Without
///   lesson: due lesson review, otherwise a second excerpt; without piece (stage 0): a short rhythm or ear
///   block.
/// - **30 min.:** Warm-up 2 → Path 15 (up to three lessons, remainder as lesson review) → short training
///   5 (at most two blocks of ≤ 3: due cards, then Rhythm/Ear/Sight-Reading) → Piece 8 (current piece,
///   optionally a due repertoire piece, e.g., 5 + 3).
///
/// Principles:
/// - **New never twice:** After the lessons, no block of the same strand with new material follows
///   (e.g., no sight reading after a reading lesson) – two new, similar contents one after another interfere
///   with each other.
/// - **Fallbacks:** no lesson open → piece or sight reading; no piece → improvisation (30) or Rhythm/Ear (5).
///   stage 0 → blocks no longer than 5 minutes (concentration and hands for beginners); the path is spread
///   over several lessons, games are never extended – only what simply cannot fit will become an additional,
///   different type of block.
/// - **Deterministic:** same input + seed + day ⇒ same plan (recall on the same day shows the same plan).
public struct DailyPlanner: Sendable {
    public var scheduler: FSRSScheduler

    public init(scheduler: FSRSScheduler = FSRSScheduler()) { self.scheduler = scheduler }

    /// Minutes per area.
    public struct Budget: Hashable, Sendable {
        public var warmUp: Int
        public var path: Int
        public var piece: Int
        public var mini: Int
        public var total: Int { warmUp + path + piece + mini }

        public init(warmUp: Int, path: Int, piece: Int, mini: Int) {
            self.warmUp = warmUp
            self.path = path
            self.piece = piece
            self.mini = mini
        }

        /// Short plan (5 min.): only lesson and excerpt.
        public var isShort: Bool { warmUp == 0 && mini == 0 }
    }

    /// Play in, away, piece, short training: 5 → (0, 3, 2, 0), 30 → (2, 15, 8, 5). Other values (only
    /// tests/old data) are distributed proportionally, at least 5 minutes.
    public static func budget(targetMinutes: Int) -> Budget {
        let target = max(5, targetMinutes)
        if target == 5 { return Budget(warmUp: 0, path: 3, piece: 2, mini: 0) }
        if target == 30 { return Budget(warmUp: 2, path: 15, piece: 8, mini: 5) }
        let template = target < 18 ? [0, 3, 2, 0] : [2, 15, 8, 5]
        let sum = Double(template.reduce(0, +))
        var m = template.map { $0 == 0 ? 0 : max(1, Int((Double($0) * Double(target) / sum).rounded())) }
        m[1] += target - m.reduce(0, +)  // // Rounding remainder in the way
        while m[1] < 1, let i = [0, 2, 3].filter({ m[$0] > 1 }).max(by: { m[$0] < m[$1] }) {
            m[i] -= 1
            m[1] += 1
        }
        return Budget(warmUp: m[0], path: m[1], piece: m[2], mini: m[3])
    }

    public func plan(_ input: PlannerInput) -> DailyPlan {
        let day = UInt64(max(0, Int(input.calendar.startOfDay(for: input.date).timeIntervalSince1970 / 86_400)))
        var rng = SeededRandom(seed: SeededRandom.combine(input.seed, day))
        let budget = DailyPlanner.budget(targetMinutes: input.targetMinutes)
        var blocks = budget.isShort ? shortPlan(input, budget: budget, rng: &rng)
                                    : fullPlan(input, budget: budget, rng: &rng)
        for i in blocks.indices { blocks[i].id = i }
        return DailyPlan(date: input.calendar.startOfDay(for: input.date), targetMinutes: max(5, input.targetMinutes),
                         blocks: blocks)
    }

    // MARK: Short plan (5 Min.)

    private func shortPlan(_ input: PlannerInput, budget: Budget, rng: inout SeededRandom) -> [PlanBlock] {
        let piece = input.currentPiece ?? input.repertoire.first
        var main: PlanBlock?
        if let l = input.nextLessons.first {
            main = lessonBlock(l, minutes: budget.path)
        } else if let r = dueLessonReviews(input).first {
            main = block(.review, "Refresh: \(r.title)", budget.path, .lesson(r.id), r.strand)
        }
        if let main {
            if let piece { return [main, excerptBlock(piece, minutes: budget.piece)] }
            // Stage 0 without piece: a short rhythm or ear block.
            let short = skillBlock(input, minutes: budget.piece, avoid: [main.strand].compactMap { $0 },
                                   allowSightReading: false, rng: &rng)
            return [main, short]
        }
        if let piece {
            // No learning path step open: a second excerpt - from another piece, otherwise a long one.
            let others = ([input.currentPiece].compactMap { $0 } + input.repertoire).filter { $0.id != piece.id }
            if let other = others.first {
                return [excerptBlock(piece, minutes: budget.path), excerptBlock(other, minutes: budget.piece)]
            }
            return [excerptBlock(piece, minutes: budget.total)]
        }
        let first = newMaterialFallback(input, minutes: budget.path)
        let second = skillBlock(input, minutes: budget.piece, avoid: [first.strand].compactMap { $0 },
                                allowSightReading: false, rng: &rng)
        return [first, second]
    }

    // MARK: Ganzer Plan (30 Min.)

    private func fullPlan(_ input: PlannerInput, budget: Budget, rng: inout SeededRandom) -> [PlanBlock] {
        let maxBlock = input.stage == 0 ? 5 : Int.max
        var blocks: [PlanBlock] = []
        var overflow = 0

        // 1. Warm-up
        if budget.warmUp > 0 {
            blocks.append(warmUp(input, minutes: min(budget.warmUp, maxBlock), rng: &rng))
            overflow += max(0, budget.warmUp - maxBlock)
        }

        // 2. Way: Lessons, rest as a review (Way minutes that are not to be included go to the pieces, not to
        //    the games.)
        let (path, pathOverflow) = pathBlocks(input, minutes: budget.path, maxBlock: maxBlock)
        blocks += path

        // 3. Short training (not part of the new lessons)
        let newStrands = path.filter(\.isNewMaterial).compactMap(\.strand)
        blocks += miniBlocks(input, minutes: budget.mini, avoid: newStrands, rng: &rng)

        // 4. Piece(s)
        let usedPieces = Set(blocks.compactMap { b -> String? in if case .piece(let id)? = b.target { return id }; return nil })
        let (pieces, pieceOverflow) = pieceBlocks(input, minutes: budget.piece + pathOverflow, maxBlock: maxBlock,
                                                   excluding: usedPieces)
        overflow += pieceOverflow

        // Stage 0: what cannot be accommodated as an additional block before completion.
        while overflow > 0 {
            let minutes = min(overflow, maxBlock)
            let neighbours = [blocks.last?.strand, pieces.first?.strand].compactMap { $0 }
            blocks.append(extraBlock(input, minutes: minutes, avoid: neighbours, used: Set(blocks.map(\.kind)), rng: &rng))
            overflow -= minutes
        }
        blocks += pieces
        return blocks
    }

    /// Up to three lessons (as long as their estimated minutes fit into the budget, at least one), remaining
    /// minutes for overdue lesson reviews, otherwise distributed among the lessons.
    private func pathBlocks(_ input: PlannerInput, minutes: Int, maxBlock: Int) -> ([PlanBlock], Int) {
        guard minutes > 0 else { return ([], 0) }
        var lessons: [LessonRef] = []
        var estimates: [Int] = []
        for l in input.nextLessons.prefix(3) {
            let est = min(max(1, l.estimatedMinutes), maxBlock)
            if !lessons.isEmpty && estimates.reduce(0, +) + est > minutes { break }
            lessons.append(l)
            estimates.append(est)
        }
        let refreshers = dueLessonReviews(input)
        var result: [PlanBlock] = []
        var refresherBlocks: [PlanBlock] = []
        if lessons.isEmpty {
            // No learning path step open: Main component from piece/sight reading, along with refresher
            // courses.
            var left = minutes
            for r in refreshers.prefix(2) where left >= 4 {
                refresherBlocks.append(block(.review, "Refresh: \(r.title)", 3, .lesson(r.id), r.strand))
                left -= 3
            }
            let mainMinutes = min(left, maxBlock)
            result.append(newMaterialFallback(input, minutes: mainMinutes))
            return (result + refresherBlocks, left - mainMinutes)
        }
        var left = minutes - estimates.reduce(0, +)
        for r in refreshers.prefix(2) where left >= 2 {
            let m = min(3, left, maxBlock)
            refresherBlocks.append(block(.review, "Refresh: \(r.title)", m, .lesson(r.id), r.strand))
            left -= m
        }
        let lessonTotal = minutes - refresherBlocks.reduce(0) { $0 + $1.minutes }
        var (share, rest) = DailyPlanner.distribute(lessonTotal, weights: estimates, cap: maxBlock)
        result = zip(lessons, share).map { lessonBlock($0, minutes: $1) }
        // Stage 0 (blocks ≤ 5): What doesn't fit stays in the way – further due refreshes, then a second pass
        // (consolidating) for each lesson – before moving on to other areas.
        for r in refreshers.dropFirst(refresherBlocks.count) where rest >= 2 {
            let m = min(rest, maxBlock)
            refresherBlocks.append(block(.review, "Refresh: \(r.title)", m, .lesson(r.id), r.strand))
            rest -= m
        }
        for l in lessons where rest >= 2 {
            let m = min(rest, maxBlock)
            refresherBlocks.append(block(.review, "Once more: \(l.title)", m, .lesson(l.id), l.strands.first ?? .reading))
            rest -= m
        }
        if rest == 1, let i = refresherBlocks.indices.last, refresherBlocks[i].minutes < maxBlock {
            refresherBlocks[i].minutes += 1
            rest = 0
        }
        return (result + refresherBlocks, rest)
    }

    /// Distributes `total` minutes in proportion to the weights (at least 1 each, at most `cap`). Returns the
    /// proportions and the remainder that could not be accommodated due to `cap`.
    static func distribute(_ total: Int, weights: [Int], cap: Int) -> ([Int], Int) {
        guard !weights.isEmpty else { return ([], max(0, total)) }
        let sum = Double(max(1, weights.reduce(0, +)))
        var share = weights.map { min(cap, max(1, Int(Double($0) * Double(total) / sum))) }
        var rest = total - share.reduce(0, +)
        // Distribute the remainder evenly (largest weights first), subtract the excess from the largest
        // proportions.
        let order = weights.indices.sorted { weights[$0] != weights[$1] ? weights[$0] > weights[$1] : $0 < $1 }
        var progressed = true
        while rest > 0 && progressed {
            progressed = false
            for i in order where rest > 0 && share[i] < cap {
                share[i] += 1
                rest -= 1
                progressed = true
            }
        }
        while rest < 0, let i = order.filter({ share[$0] > 1 }).max(by: { share[$0] < share[$1] }) {
            share[i] -= 1
            rest += 1
        }
        return (share, max(0, rest))
    }

    /// At most two short blocks: due cards (the most urgent type) or difficult notes, then
    /// Rhythm/Ear/Sight-Reading.
    private func miniBlocks(_ input: PlannerInput, minutes: Int, avoid: [Strand], rng: inout SeededRandom) -> [PlanBlock] {
        guard minutes > 0 else { return [] }
        let first = minutes >= 4 ? (minutes + 1) / 2 : minutes
        let second = minutes - first
        var result: [PlanBlock] = []
        if let review = cardReviewBlock(input, minutes: first) {
            result.append(review)
        } else if input.stage >= 1, let flash = weakNotesBlock(input, minutes: first) {
            result.append(flash)
        }
        if result.isEmpty {
            let a = skillBlock(input, minutes: first, avoid: avoid, rng: &rng)
            result.append(a)
            if second > 0 {
                result.append(skillBlock(input, minutes: second, avoid: avoid, excluding: [a.kind], rng: &rng))
            }
        } else if second > 0 {
            result.append(skillBlock(input, minutes: second, avoid: avoid, rng: &rng))
        }
        return result
    }

    // MARK: Blocks

    private func block(_ kind: PlanBlockKind, _ title: String, _ minutes: Int, _ target: PlanTarget?,
                       _ strand: Strand?, new: Bool = false) -> PlanBlock {
        PlanBlock(id: 0, kind: kind, title: title, minutes: minutes, target: target, strand: strand, isNewMaterial: new)
    }

    private func warmUp(_ input: PlannerInput, minutes: Int, rng: inout SeededRandom) -> PlanBlock {
        switch input.stage {
        case ...0:
            return block(.warmUp, "Warm-up: loosen up and explore the keys", minutes, .exercise("loosen"), .technique)
        case 1...2:
            return block(.warmUp, "Warm-up: C position (right hand)", minutes,
                         .exercise("fiveFinger:C:right"), .technique)
        case 3:
            return block(.warmUp, "Warm-up: C position (both hands)", minutes,
                         .exercise("fiveFinger:C:both"), .technique)
        default:
            // From stage 4 the situation changes - the keys of the stages alternate.
            let keys = input.stage >= 5 ? ["C", "G", "F", "D", "A", "Bb"] : ["C", "G", "F"]
            let k = rng.pick(keys) ?? "C"
            // The app plays the five-finger position up and down for this purpose (TodayView.fiveFingerTNT) -
            // the title therefore refers to the position, not a whole scale (docs/GLOSSARY.md: "C Position").
            let what = TheoryNames.pitch(k, octave: 4).map { Pentascale(tonic: $0, mode: .major).displayName } ?? "\(k) Position"
            return block(.warmUp, "Warm-up: \(what) (both hands)", minutes,
                         .exercise((input.stage >= 5 ? "scale:" : "fiveFinger:") + k + ":both"), .technique)
        }
    }

    private func lessonBlock(_ l: LessonRef, minutes: Int) -> PlanBlock {
        block(.newLesson, "New lesson: \(l.title)", minutes, .lesson(l.id), l.strands.first ?? .reading, new: true)
    }

    /// A short excerpt from a piece (which section the app decides at startup).
    private func excerptBlock(_ p: PieceRef, minutes: Int) -> PlanBlock {
        block(.piece, "Excerpt: \(p.title)", minutes, .pieceExcerpt(p.id), .technique)
    }

    /// No open learning path step: continue with the current piece, otherwise read unfamiliar material.
    private func newMaterialFallback(_ input: PlannerInput, minutes: Int) -> PlanBlock {
        if let p = input.currentPiece {
            return block(.piece, "Practice piece: \(p.title)", minutes, .piece(p.id), .technique)
        }
        if input.stage >= 1 {
            let level = max(1, input.readingLevel)
            return block(.sightReading, "Sight-reading (reading level \(level))", minutes, .sightReading(level: level), .reading, new: true)
        }
        return block(.game, "Finding keys: groups and Cs", minutes, .findKeys, .reading)
    }

    /// Due lesson reviews (due the longest first), without the lessons planned for today.
    private func dueLessonReviews(_ input: PlannerInput) -> [ReviewCandidate] {
        let planned = Set(input.nextLessons.map(\.id))
        return input.dueReviews
            .filter { $0.kind == .lesson && $0.due <= input.date && !planned.contains($0.id) }
            .sorted { $0.due != $1.due ? $0.due < $1.due : $0.id < $1.id }
    }

    /// Due cards of the most urgent kind as a block.
    private func cardReviewBlock(_ input: PlannerInput, minutes: Int) -> PlanBlock? {
        let due = scheduler.dueCards(input.cards, at: input.date)
        let byKind = Dictionary(grouping: due, by: \.kind)
        var best: (kind: CardKind, cards: [Card], urgency: Double)?
        for kind in CardKind.allCases {
            guard let cards = byKind[kind], !cards.isEmpty else { continue }
            let urgency = cards.map { 1 - scheduler.retrievability(of: $0, at: input.date) }.max() ?? 0
            if best == nil || urgency > best!.urgency + 1e-9 { best = (kind, cards, urgency) }
        }
        guard let (kind, cards, _) = best else { return nil }
        let ids = cards.map(\.id)
        let title: String
        let target: PlanTarget
        switch kind {
        case .note:
            let midis = Array(Set(ids.compactMap { CardID($0)?.midi })).sorted()
            title = "Review: Note Flash with \(midis.count) due note\(midis.count == 1 ? "" : "s")"
            target = .noteFlash(midis: midis)
        case .chord:
            title = "Review: Chord Flash (\(ids.count) chord\(ids.count == 1 ? "" : "s"))"
            target = .cards(kind: kind, ids: ids)
        case .interval:
            title = "Review: hearing intervals (\(ids.count) card\(ids.count == 1 ? "" : "s"))"
            target = .cards(kind: kind, ids: ids)
        case .rhythm:
            title = "Review: note values (\(ids.count) card\(ids.count == 1 ? "" : "s"))"
            target = .cards(kind: kind, ids: ids)
        case .key, .term:
            title = "Review: \(kind == .key ? "keys" : "terms") (\(ids.count) card\(ids.count == 1 ? "" : "s"))"
            target = .cards(kind: kind, ids: ids)
        }
        return block(.review, title, minutes, target, kind.strand)
    }

    /// Nothing due, but difficult notes known: Note Flash exactly with these.
    private func weakNotesBlock(_ input: PlannerInput, minutes: Int) -> PlanBlock? {
        let weak = input.weakNotes.filter { $0.value > 0.15 && KeyboardRange.contains($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(6).map(\.key)
        guard !weak.isEmpty else { return nil }
        return block(.game, "Note Flash: your difficult notes", minutes, .noteFlash(midis: weak.sorted()), .reading)
    }

    static func rhythmLevel(stage: Int) -> Int { min(7, max(1, stage)) }

    static func earTask(stage: Int) -> (EarTaskKind, Int) {
        switch stage {
        case ...0: return (.higherLower, 1)
        case 1: return (.echoNoteWithReference, 1)
        case 2: return (.echoMelody, 1)
        case 3: return (.noteWithoutReference, 1)
        case 4: return (.majorMinor, 1)
        case 5: return (.interval, 2)
        default: return (.echoMelody, min(5, stage - 2))
        }
    }

    private func skillBlock(_ input: PlannerInput, minutes: Int, avoid: [Strand], excluding kinds: Set<PlanBlockKind> = [],
                            allowSightReading: Bool = true, rng: inout SeededRandom) -> PlanBlock {
        var options: [(PlanBlock, Double)] = []
        if input.stage >= 1 && allowSightReading {
            let level = max(1, input.readingLevel)
            let weight = input.weakNotes.values.contains { $0 > 0.15 } ? 1.5 : 1.0
            options.append((block(.sightReading, "Sight-reading (reading level \(level))", minutes, .sightReading(level: level),
                                  .reading, new: true), weight))
        }
        let rl = DailyPlanner.rhythmLevel(stage: input.stage)
        options.append((block(.rhythm, "Play back rhythm", minutes, .rhythm(level: rl), .rhythm), 1))
        let (kind, level) = DailyPlanner.earTask(stage: input.stage)
        options.append((block(.ear, "Ear Training: \(kind.displayName)", minutes, .ear(kind: kind, level: level), .ear), 1))

        let allowed = options.filter { !kinds.contains($0.0.kind) }
        let base = allowed.isEmpty ? options : allowed
        var filtered = base.filter { o in !avoid.contains(where: { $0 == o.0.strand }) }
        if filtered.isEmpty { filtered = base }
        // Only practiced what was practiced yesterday, if there is nothing else.
        let yesterday = input.calendar.date(byAdding: .day, value: -1, to: input.calendar.startOfDay(for: input.date)) ?? input.date
        let recent = Set(input.recentActivities.filter { $0.date >= yesterday && $0.date <= input.date }.map(\.kind))
        let fresh = filtered.filter { !recent.contains($0.0.kind) }
        let pool = fresh.isEmpty ? filtered : fresh
        return rng.pickWeighted(pool, weight: { $0.1 })?.0 ?? pool[0].0
    }

    /// Piece range: current piece, plus a due repertoire piece if there is space (e.g., 5 + 3); improvisation
    /// without a piece. Provides the blocks and the minutes that cannot be included (stage 0).
    private func pieceBlocks(_ input: PlannerInput, minutes: Int, maxBlock: Int,
                             excluding used: Set<String>) -> ([PlanBlock], Int) {
        guard minutes > 0 else { return ([], 0) }
        var candidates: [PlanBlock] = []
        var seen = used
        if let p = input.currentPiece, !seen.contains(p.id) {
            candidates.append(block(.piece, "Piece: \(p.title)", minutes, .piece(p.id), .technique))
            seen.insert(p.id)
        }
        if input.stage >= 1 {
            for r in input.dueReviews where r.kind == .piece && r.due <= input.date && !seen.contains(r.id) {
                candidates.append(block(.piece, "Refresh: \(r.title)", minutes, .piece(r.id), .technique))
                seen.insert(r.id)
            }
            for r in input.repertoire where !seen.contains(r.id) {
                candidates.append(block(.piece, "Repertoire: \(r.title)", minutes, .piece(r.id), .technique))
                seen.insert(r.id)
            }
        }
        if candidates.isEmpty {
            let m = min(minutes, maxBlock)
            return ([improviseBlock(input, minutes: m)], minutes - m)
        }
        var result: [PlanBlock] = []
        if candidates.count >= 2 && minutes >= 6 {
            result = [candidates[0], candidates[1]]
            result[0].minutes = min(minutes - 3, maxBlock)
            result[1].minutes = min(3, maxBlock)
        } else {
            result = [candidates[0]]
            result[0].minutes = min(minutes, maxBlock)
        }
        // Stage 0: Remaining minutes as a excerpt of the same piece (a specific section), not as a
        // performance.
        var rest = minutes - result.reduce(0) { $0 + $1.minutes }
        if rest >= 2, case .piece(let id)? = result[0].target,
           let ref = ([input.currentPiece].compactMap { $0 } + input.repertoire).first(where: { $0.id == id })
            ?? input.dueReviews.first(where: { $0.id == id }).map({ PieceRef(id: $0.id, title: $0.title) }) {
            let m = min(rest, maxBlock)
            result.append(excerptBlock(ref, minutes: m))
            rest -= m
        }
        return (result, rest)
    }

    private func improviseBlock(_ input: PlannerInput, minutes: Int) -> PlanBlock {
        let (scale, tonic, backing): (ScaleType, String, String)
        switch input.stage {
        case ...3: (scale, tonic, backing) = (.majorPentatonic, "F#", "I IV V I")  // // Black keys
        case 4: (scale, tonic, backing) = (.majorPentatonic, "C", "I V vi IV")
        default: (scale, tonic, backing) = (.blues, "C", "I IV I V")
        }
        let name = TheoryNames.pitch(tonic, octave: 4).map { PitchNaming.standard.letterName($0) } ?? tonic
        let what = input.stage <= 3 ? "on the black keys" : "in \(name) \(scale.displayName)"
        return block(.improvise, "Improvise \(what)", minutes,
                     .improvise(scale: scale, tonic: tonic, backing: backing), .creative)
    }

    private func extraBlock(_ input: PlannerInput, minutes: Int, avoid: [Strand], used: Set<PlanBlockKind>,
                            rng: inout SeededRandom) -> PlanBlock {
        let rl = DailyPlanner.rhythmLevel(stage: input.stage)
        let (kind, level) = DailyPlanner.earTask(stage: input.stage)
        let options = [
            block(.ear, "Ear Training: \(kind.displayName)", minutes, .ear(kind: kind, level: level), .ear),
            block(.rhythm, "Play back rhythm", minutes, .rhythm(level: rl), .rhythm),
            block(.game, "Finding keys: groups and Cs", minutes, .findKeys, .reading),
        ]
        let fitting = options.filter { o in !avoid.contains(where: { $0 == o.strand }) }
        let unused = fitting.filter { !used.contains($0.kind) }
        return rng.pick(unused.isEmpty ? (fitting.isEmpty ? options : fitting) : unused) ?? options[0]
    }
}
