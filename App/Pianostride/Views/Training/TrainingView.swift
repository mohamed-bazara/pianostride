import Learning
import MusicCore
import SwiftUI

/// Training overview: one card per game with best performance and "play".
struct TrainingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var settingsFor: TrainingGame?
    /// Game that starts after the settings are closed (first close the sheet, then use the whole window).
    @State private var pendingLaunch: GameLaunch?
    @AppStorage("training.improvisePreset") private var improvisePreset = 0

    var body: some View {
        Page(title: "Training", subtitle: "Short games, a few minutes each",
             info: "Games for \(Strand.reading.displayName), \(Strand.ear.displayName), \(Strand.rhythm.displayName) and \(Strand.harmony.displayName). All games listen through the microphone and check pitch and timing. The app can't judge how loud or soft you play.") {
            Grid(horizontalSpacing: Theme.Space.l, verticalSpacing: Theme.Space.l) {
                ForEach(Array(stride(from: 0, to: TrainingGame.allCases.count, by: 2)), id: \.self) { row in
                    GridRow {
                        ForEach(TrainingGame.allCases[row..<min(row + 2, TrainingGame.allCases.count)]) { game in
                            card(game)
                        }
                    }
                }
            }
        }
        .trainingSnapshotTop()
        .task { if !isSnapshot { await model.training.refreshBests() } }
        .sheet(item: $settingsFor, onDismiss: {
            if let p = pendingLaunch { pendingLaunch = nil; model.startGame(p) }
        }) { game in
            TrainingSettingsSheet(game: game, improvisePreset: $improvisePreset,
                                  onCancel: { settingsFor = nil },
                                  onPlay: { pendingLaunch = gameLaunch(game); settingsFor = nil })
                .environment(model)
        }
    }

    private func card(_ game: TrainingGame) -> some View {
        TrainingGameCard(game: game, best: model.training.overviewBest(for: game),
                         setting: settingLine(game), badge: badge(game),
                         onPlay: { start(game) }, onSettings: { settingsFor = game }) {
            if game == .sightReading {
                Button {
                    model.startGame(.lessonGame(GameStep(title: "Weekly Check", game: .readingCheck)))
                } label: {
                    Label("Weekly Check", systemImage: "checkmark.seal").fixedSize()
                }
                .buttonStyle(.twSecondary)
                .help("Adaptive reading check: from 80% on it gets harder; after three failed attempts it ends.")
            }
        }
    }

    private func start(_ game: TrainingGame) {
        model.startGame(gameLaunch(game))
    }

    private func gameLaunch(_ game: TrainingGame) -> GameLaunch {
        let t = model.training
        switch game {
        case .noteFlash: return .noteFlash(t.noteFlashConfig)
        case .ear: return .ear(kind: t.earKind, level: min(t.earLevel, t.earKind.maxLevel), count: 10)
        case .rhythm: return .rhythm(level: t.rhythmLevel, count: 6, patternTNT: nil)
        case .chordFlash: return .chordFlash(level: t.chordFlashConfig.level)
        case .sightReading: return .sightReading(level: t.sightReadingLevel)
        case .scales: return .scales(level: t.scalesLevel)
        case .improvise: return .improvise(ImprovisePreset.all[min(max(0, improvisePreset), ImprovisePreset.all.count - 1)].step)
        case .accompany: return .accompany(t.accompany)
        }
    }

    private func settingLine(_ game: TrainingGame) -> String {
        let t = model.training
        switch game {
        case .noteFlash:
            let c = t.noteFlashConfig
            return [c.mode.termLabel, c.clef.termLabel, c.rangeTermLabel].joined(separator: " · ")
        case .ear:
            return "\(t.earKind.termLabel) · Level \(min(t.earLevel, t.earKind.maxLevel))"
        case .rhythm:
            return "\(t.rhythmMode.termLabel) · Level \(t.rhythmLevel) · \(RhythmLevels.summary(t.rhythmLevel))"
        case .chordFlash:
            return "Level \(t.chordFlashConfig.level) · \(ChordLevels.summary(t.chordFlashConfig.level)) · \(t.chordFlashConfig.mode.termLabel)"
        case .sightReading:
            return isSnapshot || t.readingLevel > 0 ? "Reading level \(isSnapshot ? 2 : t.sightReadingLevel) per weekly check · 2–3 minutes"
                : "Reading level 1 · no weekly check yet"
        case .scales:
            return ScaleExercise.forLevel(t.scalesLevel).title
        case .improvise:
            return ImprovisePreset.all[min(max(0, improvisePreset), ImprovisePreset.all.count - 1)].title
        case .accompany:
            return AccompanyPresets.summary(t.accompany)
        }
    }

    private func badge(_ game: TrainingGame) -> String? {
        game == .sightReading && model.training.readingCheckDue && !isSnapshot ? "Weekly check due" : nil
    }
}

/// Overview of a game's card: title, a line of description, the current setting as a mute button (opens
/// settings), "Play," and the best performance. No Petrol main button per card: in the overview, none of the
/// eight games is more important than the others.
struct TrainingGameCard<Extra: View>: View {
    var game: TrainingGame
    var best: TrainingBest?
    var setting: String
    var badge: String?
    var onPlay: () -> Void
    var onSettings: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: game.symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(game.tint)
                .frame(width: 44, height: 44)
                .background(game.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: Theme.smallCorner + 2, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Theme.Space.s) {
                        Text(game.title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                        if let badge { TwBadge(text: badge, symbol: "clock", tone: .attention) }
                    }
                    Text(game.summary).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: onSettings) {
                    Label {
                        Text(setting).font(Theme.Typo.meta).lineLimit(1).truncationMode(.tail)
                    } icon: {
                        Image(systemName: "slider.horizontal.3").foregroundStyle(Theme.Palette.inkSoft)
                    }
                }
                .buttonStyle(.tw(.inline, size: .small))
                .help("Settings for \(game.title)")
                .accessibilityLabel("Settings for \(game.title): \(setting)")
                Spacer(minLength: 0)
                HStack(spacing: Theme.Space.s) {
                    Button(action: onPlay) {
                        Label(game == .sightReading ? "Practice" : "Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.twSecondary)
                    extra
                    Spacer(minLength: Theme.Space.s)
                    bestView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var bestView: some View {
        if let best {
            HStack(spacing: 5) {
                Image(systemName: "trophy.fill").foregroundStyle(Theme.Palette.brass)
                Text(best.value).font(Theme.Typo.number(size: 14)).foregroundStyle(Theme.Palette.ink)
            }
            .help(best.detail)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Personal best \(best.value), \(best.detail)")
        } else if game == .improvise {
            TwBadge(text: "not scored")
        }
    }
}

// MARK: - Settings

/// Settings sheet per game (Note Flash with all options, compact for others).
struct TrainingSettingsSheet: View {
    var game: TrainingGame
    @Binding var improvisePreset: Int
    var onCancel: () -> Void
    var onPlay: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var training = model.training
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: game.symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(game.tint)
                Text("\(game.title) einstellen").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
            }
            .padding([.horizontal, .top], Theme.Space.xl)
            .padding(.bottom, Theme.Space.l)
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                switch game {
                case .noteFlash: NoteFlashSettings(config: $training.noteFlashConfig)
                case .ear: EarSettings(kind: $training.earKind, level: $training.earLevel)
                case .rhythm: RhythmSettings(mode: $training.rhythmMode, level: $training.rhythmLevel)
                case .chordFlash: ChordFlashSettings(config: $training.chordFlashConfig)
                case .sightReading: SightReadingSettings(level: $training.readingLevel)
                case .scales: LevelChoice(title: "Exercise", levels: Array(1...ScaleExercise.levelCount), selection: $training.scalesLevel,
                                          describe: { ScaleExercise.forLevel($0).title })
                case .improvise: ImprovisePresetChoice(selection: $improvisePreset)
                case .accompany: AccompanyBuilder(step: $training.accompany)
                }
            }
            .padding(.horizontal, Theme.Space.xl)
            TwDivider().padding(.top, Theme.Space.xl)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.twSecondary)
                    .keyboardShortcut(.cancelAction)
                Button(action: onPlay) { Label("Play", systemImage: "play.fill") }
                    .buttonStyle(.twPrimary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Theme.Space.l)
        }
        .frame(width: 620)
        .twSheet()
    }
}

/// Title of an attitude group (optional with ⓘ instead of duration tip).
struct SettingGroup<Content: View>: View {
    var title: String
    var footnote: String?
    var info: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Text(title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                if let info { InfoTip(text: info, title: title) }
            }
            content
            if let footnote {
                Text(footnote).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Selection as chips in multiple lines (for longer lists).
struct ChipChoice<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [(Value, String)]

    var body: some View {
        FlowRow(spacing: 6, lineSpacing: 6) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.0 == selection
                Button { selection = option.0 } label: {
                    Text(option.1)
                        .font(Theme.Typo.meta.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(selected ? Theme.Palette.brandSoft : Theme.Palette.fill, in: Capsule())
                        .overlay(Capsule().strokeBorder(selected ? Theme.Palette.brand.opacity(0.6) : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? Theme.Palette.brand : Theme.Palette.ink)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Stage selection with description of the selected stage.
struct LevelChoice: View {
    var title: String
    var levels: [Int]
    @Binding var selection: Int
    var describe: (Int) -> String
    var info: String?

    var body: some View {
        SettingGroup(title: title, footnote: describe(selection), info: info) {
            ChipChoice(selection: $selection, options: levels.map { ($0, "\($0)") })
        }
    }
}

struct NoteFlashSettings: View {
    @Binding var config: NoteFlashConfig

    var body: some View {
        SettingGroup(title: "Clef") {
            SegmentedChoice(selection: $config.clef, options: [
                (.treble, "Treble", "music.note"), (.bass, "Bass", "music.note"), (.both, "Both", "music.quarternote.3"),
            ])
        }
        SettingGroup(title: "Accidentals") {
            SegmentedChoice(selection: $config.accidentals, options: AccidentalSetting.allCases.map { a in
                (a, a == .natural ? "Without" : a == .sharps ? "With ♯" : a == .flats ? "With ♭" : "Mixed",
                 a == .natural ? "circle" : a == .sharps ? "arrow.up" : a == .flats ? "arrow.down" : "arrow.up.arrow.down")
            })
        }
        SettingGroup(title: "Range", footnote: rangeFootnote) {
            ChipChoice(selection: rangeChoice,
                       options: NoteRangePreset.allCases.map { (Optional($0), $0.termLabel) } + [(nil, "Custom Range")])
            if let range = config.customRange {
                HStack(spacing: Theme.Space.l) {
                    NoteStepper(title: "Lowest Note", midi: range.lowerBound, lowest: KeyboardRange.lowest,
                                highest: range.upperBound) { config.customRange = $0...range.upperBound }
                    NoteStepper(title: "Highest Note", midi: range.upperBound, lowest: range.lowerBound,
                                highest: KeyboardRange.highest) { config.customRange = range.lowerBound...$0 }
                }
                .padding(.top, 2)
            }
        }
        SettingGroup(title: "Mode") {
            SegmentedChoice(selection: $config.mode, options: NoteFlashMode.allCases.map { m in
                (m, m == .seconds20 ? "20 s" : m == .seconds60 ? "60 s" : m == .minutes5 ? "5 min" : m == .endless ? "Endless" : "Zen",
                 m == .zen ? "leaf" : m == .endless ? "infinity" : "timer")
            })
        }
        SettingGroup(title: "Task") {
            SegmentedChoice(selection: $config.submode, options: NoteFlashSubmode.allCases.map { s in
                (s, s.termLabel, s == .single ? "music.note" : s == .interval ? "arrow.up.and.down" : "music.note.list")
            })
        }
        Toggle(isOn: $config.weakSpots) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Weak Spots Mode").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Text("Notes you find difficult come up more often.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
        .toggleStyle(SnapshotSafeSwitchStyle())
    }

    /// Default or `nil` = own range (starts with the range of the current default).
    private var rangeChoice: Binding<NoteRangePreset?> {
        Binding(get: { config.customRange == nil ? config.preset : nil },
                set: { choice in
                    if let choice {
                        config.preset = choice
                        config.customRange = nil
                    } else if config.customRange == nil {
                        let clefs: [Clef] = config.clef == .both ? [.treble, .bass] : config.clef == .bass ? [.bass] : [.treble]
                        let ranges = clefs.map { config.preset.range(for: $0) }
                        config.customRange = (ranges.map(\.lowerBound).min() ?? 60)...(ranges.map(\.upperBound).max() ?? 72)
                    }
                })
    }

    private var rangeFootnote: String {
        let names = config.candidates().map { TrainingTerms.note($0.pitch) }
        guard let first = names.first, let last = names.last else { return "No notes in this range." }
        return "\(names.count) notes from \(first) to \(last) – all within the 61 keys of the keyboard."
    }
}

/// Select pitch with − / + (white keys in C2–C7, black only as a boundary once set). Custom buttons instead
/// of a pick: quiet, keyboard-operated, and representable in a snapshot.
struct NoteStepper: View {
    var title: String
    var midi: Int
    var lowest: Int
    var highest: Int
    var onChange: (Int) -> Void

    private var lower: Int? {
        midi > lowest ? (lowest..<midi).last { !KeyboardRange.isBlackKey($0) } : nil
    }

    private var higher: Int? {
        midi < highest ? ((midi + 1)...highest).first { !KeyboardRange.isBlackKey($0) } : nil
    }

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Text(title).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            Button { if let lower { onChange(lower) } } label: {
                Image(systemName: "minus").frame(width: 14, height: 14)
            }
            .disabled(lower == nil)
            .accessibilityLabel("\(title) lower")
            Text(PitchLabel.name(midi))
                .font(Theme.Typo.number(size: 15))
                .foregroundStyle(Theme.Palette.ink)
                .frame(minWidth: 40)
            Button { if let higher { onChange(higher) } } label: {
                Image(systemName: "plus").frame(width: 14, height: 14)
            }
            .disabled(higher == nil)
            .accessibilityLabel("\(title) up")
        }
        .buttonStyle(.twSecondary)
        .controlSize(.small)
        .accessibilityElement(children: .contain)
        .accessibilityValue(PitchLabel.name(midi))
    }
}

struct RhythmSettings: View {
    @Binding var mode: RhythmExerciseMode
    @Binding var level: Int

    var body: some View {
        SettingGroup(title: "Exercise Type", footnote: mode == .read
                     ? "The pattern is written on a single line – read it, then play."
                     : "The app plays the pattern, you play it back. The notes appear afterwards.") {
            SegmentedChoice(selection: $mode, options: [RhythmExerciseMode.read, .listenAndRepeat].map { ($0, $0.termLabel, $0.symbol) })
        }
        LevelChoice(title: "Level", levels: Array(RhythmPatternGenerator.levels), selection: $level,
                    describe: RhythmLevels.summary)
    }
}

struct EarSettings: View {
    @Binding var kind: EarTaskKind
    @Binding var level: Int

    var body: some View {
        SettingGroup(title: "Task") {
            ChipChoice(selection: Binding(get: { kind }, set: { kind = $0; level = min(level, $0.maxLevel) }),
                       options: EarTaskKind.allCases.map { ($0, $0.termLabel) })
        }
        LevelChoice(title: "Level", levels: Array(1...kind.maxLevel), selection: $level,
                    describe: { EarLevels.summary(kind: kind, level: $0) })
    }
}

struct ChordFlashSettings: View {
    @Binding var config: ChordFlashConfig
    @AppStorage(ChordFlashDisplay.storageKey) private var display: ChordFlashDisplay = .both

    var body: some View {
        LevelChoice(title: "Chord Set", levels: Array(ChordFlashVocabulary.levels), selection: $config.level,
                    describe: ChordLevels.summary)
        SettingGroup(title: "Display", footnote: display == .notes
                     ? "Only the notes appear – you see the chord symbol after your answer."
                     : display == .symbol ? "Only the chord symbol, without notes." : nil) {
            SegmentedChoice(selection: $display, options: ChordFlashDisplay.allCases.map { ($0, $0.termLabel, $0.symbol) })
        }
        SettingGroup(title: "Mode") {
            SegmentedChoice(selection: $config.mode, options: NoteFlashMode.allCases.map { m in
                (m, m == .seconds20 ? "20 s" : m == .seconds60 ? "60 s" : m == .minutes5 ? "5 min" : m == .endless ? "Endless" : "Zen",
                 m == .zen ? "leaf" : m == .endless ? "infinity" : "timer")
            })
        }
        Toggle(isOn: $config.requireInversion) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Require Inversion").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Text("The lowest note must be right (e.g. C/E = E at the bottom). Always from level 5.")
                    .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            }
        }
        .toggleStyle(SnapshotSafeSwitchStyle())
    }
}

struct SightReadingSettings: View {
    @Binding var level: Int

    var body: some View {
        LevelChoice(title: "Reading Level", levels: Array(SightReadingLevel.levels),
                    selection: Binding(get: { max(1, level) }, set: { level = $0 }),
                    describe: SightReadingLevels.summary,
                    info: "The weekly check determines your reading level automatically: from 80% on it gets harder; after three failed attempts it ends.")
    }
}

// MARK: - Descriptions of the levels

enum RhythmLevels {
    static func summary(_ level: Int) -> String {
        switch level {
        case 1: return "whole, half and quarter notes"
        case 2: return "with eighth notes"
        case 3: return "with dotted notes"
        case 4: return "with syncopation"
        case 5: return "with triplets"
        case 6: return "in 6/8 time"
        default: return "with sixteenth notes"
        }
    }
}

enum ChordLevels {
    static func summary(_ level: Int) -> String {
        switch level {
        case 1: return "C, F, G"
        case 2: return "C, F, G and Am, Dm, Em"
        case 3: return "plus D, A, E and B♭"
        case 4: return "minor and 7th chords"
        default: return "with inversions"
        }
    }
}

enum EarLevels {
    static func summary(kind: EarTaskKind, level: Int) -> String {
        switch kind {
        case .higherLower: return ["Clearly different (4th to octave)", "Medium (minor third to 5th)", "Fine (half step to major third)"][min(2, level - 1)]
        case .echoNoteWithReference: return ["C position, white keys", "One octave, white keys", "One octave with black keys", "Two octaves"][min(3, level - 1)]
        case .noteWithoutReference: return ["C4 to G4, white keys", "C4 to C5, white keys", "C4 to C5, all keys"][min(2, level - 1)]
        case .interval: return ["Major second, major third, perfect fifth, octave", "Plus minor third, perfect fourth, major sixth", "All intervals"][min(2, level - 1)]
        case .majorMinor: return level <= 1 ? "Triads in root position" : "Inversions Too"
        case .echoMelody: return "Play back \(min(6, level + 1)) notes"
        }
    }
}

enum SightReadingLevels {
    static func summary(_ level: Int) -> String {
        let l = SightReadingLevel.preset(level)
        let hands = l.hands == .both ? "both hands" : l.hands == .left ? "left hand" : "right hand"
        return "\(l.bars) measures, \(hands), \(Int(l.tempo)) bpm, \(TrainingFormat.keyName(l.key)), rhythm level \(l.rhythmLevel)"
    }
}
