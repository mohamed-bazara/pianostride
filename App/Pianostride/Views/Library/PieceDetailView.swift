import MusicCore
import Notation
import Persistence
import Practice
import SwiftUI

/// Detailed view of a piece: Scores, versions, medal, exam and all practice paths.
struct PieceDetailView: View {
    var entryID: String

    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var confirmDelete = false

    var body: some View {
        let library = model.library
        if let entry = library.entry(entryID), let variant = library.variant(for: entry) {
            content(entry, variant: variant, library: library)
                .navigationTitle(entry.title)
                .confirmationDialog("Remove “\(entry.title)” from the library?", isPresented: $confirmDelete) {
                    Button("Remove", role: .destructive) { Task { await library.delete(entry) } }
                } message: {
                    Text("The notation file and your own simplifications will be deleted. Your practice statistics are kept.")
                }
                .onDisappear { library.playback.stop() }
        } else {
            EmptyState(symbol: "music.note", text: "Piece not found – maybe it was just removed.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Palette.page)
        }
    }

    @ViewBuilder
    private func content(_ entry: LibraryEntry, variant: LibraryVariant, library: LibraryCoordinator) -> some View {
        let score = try? library.score(for: entry, variant: variant)
        let progress = library.progress(for: entry)
        let inner = VStack(alignment: .leading, spacing: Theme.Space.xl) {
            DetailHeader(entry: entry, variant: variant, score: score)
            if entry.variants.count > 1 { variantPicker(entry, variant: variant, library: library) }
            actions(entry, variant: variant, score: score, library: library)
            if let message = library.message { MessageBanner(text: message) { library.message = nil } }
            HStack(alignment: .top, spacing: Theme.Space.l) {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    NotationCard(score: score, cursor: library.playback.position, label: library.playback.label)
                    if let score {
                        GuidedPlanCard(entry: entry, variant: variant, score: score)
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    MedalCard(entry: entry, variant: variant, progress: progress)
                    if let score { ValidationCard(entry: entry, variant: variant, score: score) }
                    SourceCard(entry: entry, variant: variant)
                }
                .frame(width: 300)
            }
        }
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.vertical, Theme.Space.xl)
        .frame(maxWidth: Theme.contentMaxWidth)
        .frame(maxWidth: .infinity)
        Group {
            if isSnapshot { inner } else { ScrollView { inner } }
        }
        .background(Theme.Palette.page)
    }

    private func variantPicker(_ entry: LibraryEntry, variant: LibraryVariant, library: LibraryCoordinator) -> some View {
        HStack(spacing: Theme.Space.s) {
            Text("Version").font(Theme.Typo.meta.weight(.medium)).foregroundStyle(Theme.Palette.inkSoft)
            if entry.variants.count <= 4 {
                LibrarySegmented(options: entry.variants.map { ($0.id, $0.name, $0.isOwnSimplification ? "wand.and.stars" : nil) },
                                 selection: Binding(get: { variant.id }, set: { library.selectedVariant[entry.id] = $0 }))
            } else {
                LibraryMenu(title: variant.name, symbol: "square.stack", active: true) {
                    ForEach(entry.variants) { v in Button(v.name) { library.selectedVariant[entry.id] = v.id } }
                }
            }
            if variant.isOwnSimplification {
                Button {
                    Task { await library.deleteVariant(entry, variant: variant) }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(LibraryButtonStyle(kind: .quiet))
                .help("Delete this version you created")
                .accessibilityLabel("Delete Version")
            }
            Spacer(minLength: 0)
        }
    }

    private func actions(_ entry: LibraryEntry, variant: LibraryVariant, score: Score?,
                         library: LibraryCoordinator) -> some View {
        HStack(spacing: Theme.Space.s) {
            Button { library.practice(entry, variant: variant) } label: {
                Label("Practice", systemImage: "play.fill")
            }
            .buttonStyle(LibraryButtonStyle(kind: .prominent, large: true))
            .keyboardShortcut(.return, modifiers: .command)
            .help("Practice in the player – set mode, hands and tempo there (⌘↩)")
            .disabled(score == nil)

            Button { startGuided(entry, variant: variant, library: library) } label: {
                Label("Guided Practice", systemImage: "list.number")
            }
            .buttonStyle(LibraryButtonStyle(large: true))
            .help("Section by section: first each hand slowly on its own, then together up to the target tempo")
            .disabled(score == nil)

            Button { library.listen(entry, variant: variant) } label: {
                Label(library.playback.isPlaying ? "Stop" : "Listen",
                      systemImage: library.playback.isPlaying ? "stop.fill" : "speaker.wave.2")
            }
            .buttonStyle(LibraryButtonStyle(large: true))
            .keyboardShortcut("p", modifiers: .command)
            .help("Have the piece played for you (⌘P)")
            .disabled(score == nil)

            LibraryMenu(title: "Simplify", symbol: "wand.and.stars", large: true) {
                ForEach(SimplificationLevel.allCases, id: \.self) { level in
                    Button(LibraryText.simplificationName(level)) { Task { await library.simplify(entry, variant: variant, level: level) } }
                        .help(LibraryText.simplificationHelp(level))
                }
            }
            .help("Create and save a new, easier version")

            LibraryMenu(title: "Export", symbol: "square.and.arrow.up", large: true) {
                ForEach(LibraryStorage.ExportFormat.allCases) { format in
                    Button { Task { await library.export(entry, variant: variant, format: format) } } label: {
                        Label(format.title, systemImage: format.symbol)
                    }
                }
            }
            Spacer(minLength: 0)
            if entry.kind == .imported {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(LibraryButtonStyle(kind: .quiet, large: true))
            }
        }
    }

    private func startGuided(_ entry: LibraryEntry, variant: LibraryVariant, library: LibraryCoordinator) {
        guard let plan = library.guidedPlan(for: entry, variant: variant) else { return }
        let passed = library.guidedPassed(entryID: entry.id, variantID: variant.id)
        let next = plan.stages.indices.first { !passed.contains($0) } ?? 0
        library.startGuided(entry, variant: variant, stage: next)
    }
}

// MARK: - Header

private struct DetailHeader: View {
    var entry: LibraryEntry
    var variant: LibraryVariant
    var score: Score?

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.l) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(entry.title).font(Theme.Typo.display).foregroundStyle(Theme.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(byline).font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft).lineLimit(1)
                }
                HStack(spacing: 6) {
                    if entry.verification == .recognized || entry.verification == .needsReview {
                        TwBadge(text: entry.verification.label, symbol: entry.verification.symbol, tone: .attention)
                    } else {
                        LibraryBadge(text: entry.verification.label, symbol: entry.verification.symbol, tint: entry.verification.tint)
                    }
                    if let stage = variant.stage { LibraryBadge(text: "Stage \(stage)", symbol: "stairs") }
                    LibraryBadge(text: "Difficulty \(variant.difficulty)/10", symbol: "dial.medium")
                    if let score {
                        LibraryBadge(text: LibraryText.keyName(score.initialKey), symbol: "music.note")
                        LibraryBadge(text: "\(score.initialTime.beats)/\(score.initialTime.beatType) Time")
                        LibraryBadge(text: "♩ = \(Int(score.initialTempo.bpm.rounded()))")
                        LibraryBadge(text: "\(score.measures.count) measures")
                    }
                }
            }
            Spacer(minLength: Theme.Space.m)
        }
    }

    private var kindLine: String {
        switch entry.kind {
        case .piece: return "Included piece"
        case .imported:
            if let d = entry.addedAt { return "Own import · \(LibraryText.date(d))" }
            return "Own Import"
        }
    }

    /// One line: Composer · Year · Genre (instead of a separate gray line above the title).
    private var byline: String {
        let parts = [entry.composer, entry.year].compactMap { $0 }.filter { !$0.isEmpty }
        return (parts + [kindLine]).joined(separator: " · ")
    }
}

// MARK: - Notes

private struct NotationCard: View {
    var score: Score?
    var cursor: Double?
    var label: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                Text("Sheet Music").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Spacer()
                if let label {
                    Label(label, systemImage: "speaker.wave.2.fill")
                        .font(Theme.Typo.small.weight(.medium))
                        .foregroundStyle(Theme.upcoming)
                }
            }
            if let score {
                NotationView(score: score, options: Self.options, cursor: cursor)
                    .frame(height: 430)
            } else {
                EmptyState(symbol: "exclamationmark.triangle", text: "Notes not available – the notation file could not be read.")
                    .frame(height: 220)
            }
        }
        .card()
    }

    static var options: LayoutOptions {
        var o = LayoutOptions.screen
        o.showTitle = false
        o.staffSpace = 8.5
        return o
    }
}

// MARK: - Practice guided

private struct GuidedPlanCard: View {
    var entry: LibraryEntry
    var variant: LibraryVariant
    var score: Score
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.library
        let _ = library.guidedRevision
        let plan = SectionPlanner.guidedPlan(for: score)
        let passed = library.guidedPassed(entryID: entry.id, variantID: variant.id)
        let next = plan.stages.indices.first { !passed.contains($0) }
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionTitle(title: "Guided Practice", subtitle: "\(plan.sections.count) sections",
                         info: "First each hand slowly on its own, then together up to the target tempo. After that the sections are linked and the whole piece is played at the target tempo.",
                         style: .heading) {
                Text("\(passed.count) of \(plan.stages.count)").font(Theme.Typo.number(size: 14)).foregroundStyle(Theme.Palette.ink)
            }
            LibraryProgressBar(value: plan.stages.isEmpty ? 0 : Double(passed.count) / Double(plan.stages.count),
                               tint: Theme.correct)
            VStack(spacing: 0) {
                ForEach(Array(visibleStages(plan, next: next).enumerated()), id: \.element) { i, index in
                    if i > 0 { TwDivider() }
                    stageRow(plan.stages[index], index: index, done: passed.contains(index), isNext: index == next, library: library)
                }
            }
        }
        .card()
    }

    /// Excerpt around the next stage (up to six lines).
    private func visibleStages(_ plan: GuidedPlan, next: Int?) -> [Int] {
        let n = plan.stages.count
        guard n > 6 else { return Array(0..<n) }
        let start = max(0, min(n - 6, (next ?? 0) - 1))
        return Array(start..<(start + 6))
    }

    private func stageRow(_ stage: GuidedStage, index: Int, done: Bool, isNext: Bool,
                          library: LibraryCoordinator) -> some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: done ? "checkmark.circle.fill" : (isNext ? "arrow.right.circle.fill" : "circle"))
                .foregroundStyle(done ? Theme.correct : (isNext ? Theme.Palette.brand : Theme.Palette.inkFaint))
            Text(LibraryText.guidedStageTitle(stage, score: score)).font(Theme.Typo.meta.weight(isNext ? .semibold : .regular))
                .foregroundStyle(Theme.Palette.ink).lineLimit(1)
            Spacer(minLength: Theme.Space.s)
            // Only "Practice" at the top is Petrol (a main button on each side); the next stage as a frame
            // button.
            Button(isNext ? "Start" : "Practice") { library.startGuided(entry, variant: variant, stage: index) }
                .buttonStyle(LibraryButtonStyle(kind: isNext ? .normal : .quiet))
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Sidebar

private struct MedalCard: View {
    var entry: LibraryEntry
    var variant: LibraryVariant
    var progress: LibraryProgress

    var body: some View {
        let record = progress.record(variant: variant.id)
        let medal = record?.medal ?? .noMedal
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                MedalBadge(medal: medal, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(medal == .noMedal ? "No medal yet" : "\(medal.displayName) medal")
                        .font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    Text("This version").font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft)
                }
            }
            if let record, record.bestAccuracy > 0 {
                Grid(alignment: .leading, horizontalSpacing: Theme.Space.m, verticalSpacing: 6) {
                    GridRow {
                        Text("Accuracy")
                        Text(LibraryText.percent(record.bestAccuracy)).monospacedDigit()
                    }
                    GridRow {
                        Text("Timing")
                        Text(LibraryText.percent(record.bestTiming)).monospacedDigit()
                    }
                    GridRow {
                        Text("Tempo")
                        Text(record.bestTempoPercent > 0 ? "\(record.bestTempoPercent)%" : "–").monospacedDigit()
                    }
                    if let last = record.lastPracticedAt {
                        GridRow {
                            Text("Latest")
                            Text(LibraryText.date(last))
                        }
                    }
                }
                .font(Theme.Typo.meta)
                .foregroundStyle(Theme.Palette.ink)
            }
            if let best = progress.records.max(by: { $0.medal < $1.medal }), best.medal > medal,
               let bestName = entry.variants.first(where: { $0.id == best.variant })?.name {
                Label("Best version: \(best.medal.displayName) (“\(bestName)”)", systemImage: "medal.fill")
                    .font(Theme.Typo.small)
                    .foregroundStyle(best.medal.tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if record?.inRepertoire == true {
                Label(record?.nextReviewAt.map { "In repertoire · again on \(LibraryText.date($0))" } ?? "In Repertoire",
                      systemImage: "arrow.clockwise")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.correctInk)
            }
            Label(nextGoal(medal), systemImage: medal == .gold ? "arrow.clockwise" : "flag")
                .font(Theme.Typo.small).foregroundStyle(Theme.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func nextGoal(_ medal: Medal) -> String {
        switch medal {
        case .noMedal: return "Next goal – " + Medal.bronze.requirement
        case .bronze: return "Next goal – " + Medal.silver.requirement
        case .silver: return "Next goal – " + Medal.gold.requirement
        case .gold: return "Gold pieces join your repertoire and are suggested for a refresher."
        }
    }
}

private struct ValidationCard: View {
    var entry: LibraryEntry
    var variant: LibraryVariant
    var score: Score
    @Environment(AppModel.self) private var model

    var body: some View {
        let report = ScoreValidator.validate(score)
        let shown = report.issues.filter { $0.severity >= .warning }.prefix(4)
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Automatic Check").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: report.isAutomaticallyVerified ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.isAutomaticallyVerified ? Theme.correct : Theme.warm)
                Text(report.isAutomaticallyVerified ? "Nothing unusual (measures, key, range)."
                                                    : "\(report.errors.count + report.warnings.count) issues found.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.Typo.meta)
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: report.fitsKeyboard ? "pianokeys" : "pianokeys.inverse")
                    .foregroundStyle(report.fitsKeyboard ? Theme.correct : Theme.wrong)
                Text(rangeText(report)).fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.Typo.meta)
            ForEach(Array(shown), id: \.id) { issue in
                Text("• " + LibraryText.issueText(issue, in: score))
                    .font(Theme.Typo.small).fixedSize(horizontal: false, vertical: true)
            }
            if !report.fitsKeyboard {
                Button {
                    Task { await model.library.adaptToKeyboard(entry, variant: variant) }
                } label: {
                    Label("Adapt to 61 Keys", systemImage: "arrow.up.and.down")
                }
                .buttonStyle(LibraryButtonStyle(kind: .normal))
                .help("Moves hands or individual notes by whole octaves and saves the result as a new version")
            }
        }
        .foregroundStyle(Theme.Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func rangeText(_ report: ValidationReport) -> String {
        guard let r = report.noteRange else { return "No notes found." }
        let span = "from \(LibraryText.pitchName(r.lowerBound)) to \(LibraryText.pitchName(r.upperBound))"
        return report.fitsKeyboard ? "The notes range \(span) – that fits your 61 keys."
                                   : "The notes range \(span) – more than your 61 keys (C2–C7)."
    }
}

private struct SourceCard: View {
    var entry: LibraryEntry
    var variant: LibraryVariant

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Text("Origin").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                if let source = entry.source, !source.isEmpty { InfoTip(text: source, title: "Source") }
            }
            Text(explanation).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink).fixedSize(horizontal: false, vertical: true)
            if let license = entry.license, !license.isEmpty {
                Label(license, systemImage: "doc.badge.ellipsis")
                    .font(Theme.Typo.small).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var explanation: String {
        if variant.isOwnSimplification { return "Version created by you. The original stays unchanged." }
        switch entry.verification {
        case .verified: return "Our own arrangement, compared with a public-domain source."
        case .unverified: return "Our own arrangement of a public-domain song. The comparison with a source is still pending."
        case .automatic: return "Imported from a notation file; the automatic check found nothing unusual."
        case .needsReview: return "Imported from a notation file; the automatic check reports issues."
        case .recognized: return "Recognized from an image and not checked. Listen to it and compare it with your original."
        case .userChecked: return "Recognized from an image and compared with the original by you."
        }
    }
}
