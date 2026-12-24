import Learning
import MusicCore
import Observation
import Recognition
import SoundEngine
import SwiftUI

// MARK: - Presets

/// Improvisation settings (FEATURE-SPEC §8.7), from the easiest to the freest.
struct ImprovisePreset: Identifiable {
    var id: Int
    var title: String
    var detail: String
    var step: ImproviseStep

    static let all: [ImprovisePreset] = [
        ImprovisePreset(id: 0, title: "Pentatonic on the Black Keys",
                        detail: "Black keys only – every note sounds good here. Ideal for beginners.",
                        step: ImproviseStep(title: "Pentatonic on the Black Keys", scale: .majorPentatonic, tonic: "F#",
                                            backing: "I IV I V", bars: 8, callAndResponse: true, tempo: 72)),
        ImprovisePreset(id: 1, title: "C Major Pentatonic",
                        detail: "White keys without F and B, over C, Am, F and G.",
                        step: ImproviseStep(title: "C Major Pentatonic", scale: .majorPentatonic, tonic: "C",
                                            backing: "I vi IV V", bars: 8, callAndResponse: true, tempo: 76)),
        ImprovisePreset(id: 2, title: "Blues Scale in C",
                        detail: "12-bar blues with C7, F7 and G7 – the blue note is F♯.",
                        step: ImproviseStep(title: "Blues Scale in C", scale: .blues, tonic: "C",
                                            backing: "C7 C7 C7 C7 F7 F7 C7 C7 G7 F7 C7 G7", bars: 12, callAndResponse: true, tempo: 84)),
        ImprovisePreset(id: 3, title: "C Major over I–V–vi–IV",
                        detail: "Free play over the best-known chord progression in pop (C, G, Am, F).",
                        step: ImproviseStep(title: "C Major over I–V–vi–IV", scale: .major, tonic: "C",
                                            backing: "I V vi IV", bars: 8, callAndResponse: false, tempo: 80)),
    ]

    static func clamped(_ index: Int) -> ImprovisePreset { all[min(max(0, index), all.count - 1)] }
}

/// Selection of the default setting in the settings sheet.
struct ImprovisePresetChoice: View {
    @Binding var selection: Int

    var body: some View {
        SettingGroup(title: "What Do You Want to Improvise Over?",
                     footnote: "In “Call and Response” the app plays two measures, then you answer for two measures. That way the microphone hears only you.") {
            VStack(spacing: Theme.Space.s) {
                ForEach(ImprovisePreset.all) { preset in
                    let selected = preset.id == selection
                    Button { selection = preset.id } label: {
                        HStack(spacing: Theme.Space.m) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selected ? Theme.Palette.brand : Theme.Palette.inkSoft)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.title).font(Theme.Typo.body.weight(.semibold))
                                Text(preset.detail).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Text(preset.step.callAndResponse ? "Call and Response" : "Free")
                                .font(Theme.Typo.small.weight(.medium)).foregroundStyle(Theme.Palette.inkSoft)
                        }
                        .padding(Theme.Space.m)
                        .background(selected ? Theme.Palette.brand.opacity(0.10) : Theme.Palette.fill,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: - Match

/// Improvisation (FEATURE-SPEC §8.7): quiet accompaniment, call and response, or free.
///
/// Feedback without true/false (`ImprovisationFeedback`): Proportion of scale tones, range, rhythmic variety,
/// pauses. The microphone should only evaluate you – that's why there are two protective layers:
/// 1. In Call and Response, only sounds in your response measures count; without headphones/cable, the app
///    only plays quiet clicks there.
/// 2. Notes that match a note the app is playing right now (or its overtone) are discarded – the app knows
///    what it played and when.
@MainActor
@Observable
final class ImproviseGame {
    enum Phase: Equatable { case intro, countIn, playing, finished }

    /// A sound that the app plays itself (time relative to position 0).
    struct AppNote: Hashable { var midi: Int; var start: Double; var duration: Double; var isCall: Bool }

    let step: ImproviseStep
    let chords: [Chord]
    let scalePitchClasses: Set<Int>
    let tonicPitchClass: Int
    let beatsPerBar = 4

    var callAndResponse: Bool
    private(set) var phase: Phase = .intro
    /// Seconds since position 0 (after the count-in); nil before the start.
    private(set) var position: Double?
    private(set) var recent: [Int] = []
    private(set) var noteCount = 0
    private(set) var report: ImprovisationReport?
    private(set) var appNotes: [AppNote] = []
    /// Is the app audio separate from the microphone through headphones/cable?
    private(set) var soundIsSeparated = false

    @ObservationIgnored private var played: [PlayedNote] = []
    @ObservationIgnored private var listener: GameListener?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var handle: PlaybackHandle?
    @ObservationIgnored private var zeroTime: Double?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var startHost: Double = 0
    @ObservationIgnored private var rng = SeededRandom(seed: UInt64.random(in: 1...UInt64.max))

    init(step: ImproviseStep) {
        self.step = step
        callAndResponse = step.callAndResponse
        let minorScale: Set<ScaleType> = [.naturalMinor, .harmonicMinor, .minorPentatonic]
        let keyName = step.tonic + (minorScale.contains(step.scale) ? "m" : "")
        let key = TheoryNames.keySignature(keyName) ?? .cMajor
        let parsed = TheoryNames.progressionTokens(step.backing).compactMap { TheoryNames.progressionChord($0, in: key) }
        chords = parsed.isEmpty ? [Chord(root: key.tonic.step, alter: key.tonic.alter, quality: key.mode == .major ? .major : .minor)] : parsed
        let tonic = TheoryNames.pitchClass(step.tonic) ?? 0
        tonicPitchClass = tonic
        scalePitchClasses = Set(step.scale.intervals.map { (tonic + $0) % 12 })
    }

    var tempo: Double { min(160, max(40, step.tempo)) }
    var beatSeconds: Double { 60 / tempo }
    var barSeconds: Double { beatSeconds * Double(beatsPerBar) }
    /// Call and Response: two measures app, two measures you.
    var exchanges: Int { max(2, step.bars / 2) }
    var totalBars: Int { callAndResponse ? exchanges * 4 : max(8, step.bars) }
    var duration: Double { Double(totalBars) * barSeconds }
    var scaleName: String {
        TrainingTerms.scale(tonic: TheoryNames.pitch(step.tonic, octave: 4) ?? SpelledPitch(.c, octave: 4), type: step.scale)
    }
    var title: String { step.title ?? scaleName }

    func chord(atBar bar: Int) -> Chord { chords[((bar % chords.count) + chords.count) % chords.count] }
    var currentBar: Int? { position.map { min(totalBars - 1, max(0, Int($0 / barSeconds))) } }
    /// Is this measure a call from the app?
    func isCall(bar: Int) -> Bool { callAndResponse && bar % 4 < 2 }
    var isUsersTurn: Bool { currentBar.map { !isCall(bar: $0) } ?? false }

    /// Progress in the current section (call or answer, 2 measures each; free: total).
    var segmentProgress: Double {
        guard let p = position else { return 0 }
        if !callAndResponse { return min(1, p / duration) }
        let seg = barSeconds * 2
        return min(1, p.truncatingRemainder(dividingBy: seg) / seg)
    }

    /// Press the scale keys on the keyboard (C2–C7).
    var scaleKeys: Set<Int> { GameListener.keys(withPitchClasses: scalePitchClasses) }

    /// Just ringing app tones (for the keyboard).
    var soundingCallKeys: Set<Int> {
        guard let p = position else { return [] }
        return Set(appNotes.filter { $0.isCall && p >= $0.start && p < $0.start + $0.duration }.map(\.midi))
    }

    // MARK: Flow

    func attach(_ app: AppModel) async {
        self.app = app
        soundIsSeparated = app.audio.inputProfile == .cable || Self.outputIsPrivate
        let l = GameListener(audio: app.audio)
        l.onEvents = { [weak self] events in self?.handle(events) }
        listener = l
        await l.start()
    }

    /// Headphones on your Mac? (Then the microphone won't hear the accompaniment.)
    static var outputIsPrivate: Bool {
        guard let out = AudioDevices.defaultOutput() else { return false }
        if out.headphonesConnected == true { return true }
        let n = out.name.lowercased()
        return n.contains("kopfhörer") || n.contains("headphone") || n.contains("airpods")
    }

    func begin() {
        guard let app else { return }
        clock?.cancel()
        played = []
        recent = []
        noteCount = 0
        report = nil
        if phase == .intro { startedAt = Date(); startHost = GameListener.now }
        appNotes = makeAppNotes()
        var events = appNotes.map { SequencedEvent.note($0.midi, at: $0.start, duration: $0.duration, velocity: velocity(for: $0)) }
        if callAndResponse && !soundIsSeparated {
            // Without headphones, only quiet clicks in the response measures - the microphone hardly hears
            // it.
            for bar in 0..<totalBars where !isCall(bar: bar) {
                for beat in 0..<beatsPerBar {
                    events.append(.click(at: (Double(bar * beatsPerBar + beat)) * beatSeconds, accent: beat == 0))
                }
            }
        }
        let countIn = Metronome.countIn(beats: beatsPerBar, bpm: tempo)
        let called = GameListener.now
        handle = app.audio.engine.play(events, countIn: countIn)
        zeroTime = called + countIn.duration + 0.03
        position = nil
        phase = .countIn
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                self?.tick()
            }
        }
    }

    private func velocity(for n: AppNote) -> Int {
        if n.isCall { return 84 }
        // Accompaniment quietly; in response measures even quieter.
        let bar = Int(n.start / barSeconds)
        return isCall(bar: bar) || !callAndResponse ? 46 : 36
    }

    private func tick() {
        guard let zero = zeroTime, phase == .countIn || phase == .playing else { return }
        if let z = app?.audio.engine.zeroHostTime(of: handle) { zeroTime = z }
        let t = GameListener.now - (zeroTime ?? zero)
        if t >= 0 {
            position = t
            if phase == .countIn { phase = .playing }
        }
        if t >= duration + 0.4 { finishRound() }
    }

    private func handle(_ events: [NoteEvent]) {
        guard phase == .countIn || phase == .playing, let zero = zeroTime, let listener else { return }
        for n in listener.accept(events, expected: scaleKeys) {
            let t = n.time - zero
            guard t >= -0.2, t <= duration + 0.3 else { continue }
            // For call & answer, only the answer measures count.
            if callAndResponse && !inAnswerWindow(t) { continue }
            guard !isSelfSound(midi: n.midi, at: t) else { continue }
            played.append(PlayedNote(midi: n.midi, onset: t))
            noteCount = played.count
            recent = Array((recent + [n.midi]).suffix(8))
        }
    }

    /// Response measures (3rd and 4th of each four-block group), with some tolerance on the edges.
    private func inAnswerWindow(_ t: Double) -> Bool {
        let cycle = 4 * barSeconds
        let local = t - (t / cycle).rounded(.down) * cycle
        if local >= 2 * barSeconds - 0.15 { return true }
        return t >= cycle && local < 0.4
    }

    /// Does the note match an app note struck right now (same, octave, overtone)?
    private func isSelfSound(midi: Int, at t: Double) -> Bool {
        if soundIsSeparated { return false }
        return appNotes.contains { a in
            [0, 12, 19, 24, -12].contains(midi - a.midi) && t >= a.start - 0.08 && t <= a.start + 0.35
        }
    }

    func finishRound() {
        guard phase == .countIn || phase == .playing else { return }
        clock?.cancel()
        app?.audio.engine.stopPlayback()
        phase = .finished
        report = ImprovisationFeedback.evaluate(evaluationNotes(), scale: step.scale, tonicPitchClass: tonicPitchClass, tempo: tempo)
    }

    /// In call & answer, the answers should be listed consecutively without gaps - otherwise, the call
    /// measures of the app would be counted as the player's "pauses".
    private func evaluationNotes() -> [PlayedNote] {
        guard callAndResponse else { return played }
        let callLength = 2 * barSeconds
        let cycle = 4 * barSeconds
        return played.map { n in
            // Exchange k = call k + response k. Late response tones that fit into the next call within 0.4 s
            // (`inAnswerWindow`) still belong to the previous response.
            var exchange = (max(0, n.onset) / cycle).rounded(.down)
            let local = max(0, n.onset) - exchange * cycle
            if exchange >= 1 && local < 0.4 { exchange -= 1 }
            return PlayedNote(midi: n.midi, onset: n.onset - (exchange + 1) * callLength, duration: n.duration)
        }
    }

    func stop() {
        clock?.cancel()
        if phase == .countIn || phase == .playing { app?.audio.engine.stopPlayback() }
        listener?.stop()
    }

    func close() -> GameOutcome {
        // Abrupt termination in the middle of the round (Esc, Close) does not count as completed.
        let aborted = phase == .countIn || phase == .playing
        stop()
        if phase != .intro {
            app?.training.logSession(refID: "improvise", startedAt: startedAt, activeSeconds: GameListener.now - startHost)
        }
        // No evaluation: "completed" means "played a round to the end" (at least four notes).
        guard !aborted, let report, report.noteCount >= 4 else { return .cancelled }
        return GameOutcome(score: nil, accuracy: report.inScaleShare, passed: true, cancelled: false)
    }

    // MARK: Call and accompaniment

    private func makeAppNotes() -> [AppNote] {
        var out: [AppNote] = []
        for bar in 0..<totalBars {
            let start = Double(bar) * barSeconds
            let c = chord(atBar: bar)
            var voicing = c.voicing(octave: 3).map(\.midi)
            if voicing.count > 3 { voicing = Array(voicing.prefix(4)) }
            let root = voicing.first.map { $0 - 12 } ?? 48
            out.append(AppNote(midi: root, start: start, duration: barSeconds * 0.95, isCall: false))
            for half in 0..<2 {
                for m in voicing {
                    out.append(AppNote(midi: m, start: start + Double(half) * 2 * beatSeconds, duration: 2 * beatSeconds * 0.9, isCall: false))
                }
            }
            if callAndResponse && bar % 4 == 0 { out += callMelody(startBar: bar) }
        }
        return out
    }

    /// Two measures are called out from the scale (C4–E5): quarter, eighth, half; ends one beat before the
    /// response to a chord tone.
    private func callMelody(startBar: Int) -> [AppNote] {
        let pool = (60...76).filter { scalePitchClasses.contains($0 % 12) }
        guard !pool.isEmpty else { return [] }
        let start = Double(startBar) * barSeconds
        let firstChord = chord(atBar: startBar).pitchClasses
        var index = pool.indices.min { abs(pool[$0] - 67) + (firstChord.contains(pool[$0] % 12) ? 0 : 5)
            < abs(pool[$1] - 67) + (firstChord.contains(pool[$1] % 12) ? 0 : 5) } ?? 0
        var notes: [AppNote] = []
        var beat = 0.0
        let lastBeat = Double(beatsPerBar * 2 - 2)
        while beat < lastBeat {
            let room = lastBeat - beat
            let r = rng.nextDouble()
            let lengths: [Double] = r < 0.3 ? [0.5, 0.5] : (r < 0.8 || room < 2 ? [1] : [2])
            for len in lengths {
                notes.append(AppNote(midi: pool[index], start: start + beat * beatSeconds, duration: len * beatSeconds * 0.9, isCall: true))
                beat += len
                var move = rng.nextInt(in: -2...2)
                if move == 0 { move = rng.chance(0.5) ? 1 : -1 }
                index = min(pool.count - 1, max(0, index + move))
            }
        }
        // Ending on a chord tone of the second measure.
        let target = chord(atBar: startBar + 1).pitchClasses
        let previous = notes.last?.midi ?? 67
        let ending = pool.filter { target.contains($0 % 12) }.min { abs($0 - previous) < abs($1 - previous) } ?? pool[index]
        notes.append(AppNote(midi: ending, start: start + lastBeat * beatSeconds, duration: beatSeconds * 0.9, isCall: true))
        return notes
    }

    // MARK: Examples (snapshots)

    static func samplePlaying() -> ImproviseGame {
        let g = ImproviseGame(step: ImprovisePreset.all[1].step)
        g.rng = SeededRandom(seed: 5)
        g.appNotes = g.makeAppNotes()
        g.phase = .playing
        g.position = g.barSeconds * 2.6
        g.recent = [64, 67, 69, 67, 72]
        g.noteCount = 5
        return g
    }

    static func sampleFinished() -> ImproviseGame {
        let g = ImproviseGame(step: ImprovisePreset.all[1].step)
        let notes: [(Int, Double)] = [(64, 0), (67, 0.4), (69, 0.8), (67, 1.6), (72, 2.4), (69, 2.8), (67, 3.2), (64, 4.8),
                                      (62, 5.2), (60, 5.6), (62, 6.4), (64, 7.2), (67, 7.6), (69, 8.0), (65, 8.4), (64, 8.8)]
        g.played = notes.map { PlayedNote(midi: $0.0, onset: $0.1) }
        g.noteCount = notes.count
        g.callAndResponse = false
        g.report = ImprovisationFeedback.evaluate(g.played, scale: .majorPentatonic, tonicPitchClass: 0, tempo: 76)
        g.phase = .finished
        return g
    }
}

// MARK: - View

struct ImproviseGameView: View {
    @State private var game: ImproviseGame
    let finish: (GameOutcome) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.isSnapshot) private var isSnapshot
    @ReduceMotion private var reduceMotion

    init(step: ImproviseStep, finish: @escaping (GameOutcome) -> Void) {
        _game = State(initialValue: ImproviseGame(step: step))
        self.finish = finish
    }

    init(sample: ImproviseGame) {
        _game = State(initialValue: sample)
        finish = { _ in }
    }

    var body: some View {
        GameShell(game: .improvise, title: "Improvisation", subtitle: "\(game.title) · \(Int(game.tempo)) bpm",
                  onClose: { finish(game.close()) }) {
            if game.phase == .playing || game.phase == .countIn {
                HStack(spacing: Theme.Space.xl) {
                    HeaderStat(value: "\(game.noteCount)", label: "Notes")
                    HeaderStat(value: "\(min(game.totalBars, (game.currentBar ?? 0) + 1))/\(game.totalBars)", label: "Measure")
                }
            }
        } content: {
            switch game.phase {
            case .intro: intro
            case .countIn, .playing: playing
            case .finished: result
            }
        }
        .task { if !isSnapshot { await game.attach(app) } }
        .onDisappear { game.stop() }
    }

    // MARK: Start

    private var intro: some View {
        GameIntro(game: .improvise, heading: game.title,
                  lines: [game.callAndResponse
                            ? "The app plays two measures, then you answer for two measures – with notes from the highlighted scale."
                            : "A quiet accompaniment is running, you play freely over it – with notes from the highlighted scale.",
                          "There is no right or wrong. Afterwards you get a small suggestion for next time."],
                  startTitle: "Begin", onStart: { game.begin() }) {
            VStack(spacing: Theme.Space.m) {
                SegmentedChoice(selection: $game.callAndResponse, options: [
                    (true, "Call and Response", "bubble.left.and.bubble.right"), (false, "Play Freely", "music.note.list"),
                ])
                .frame(width: 360)
                chordRow(highlight: nil)
                if !game.callAndResponse && !game.soundIsSeparated && !isSnapshot {
                    InfoBanner(kind: .tip, text: "The microphone also hears the accompaniment track from the speakers – it works most reliably with headphones on the Mac.")
                        .frame(maxWidth: 560)
                }
            }
        }
    }

    // MARK: Running round

    private var playing: some View {
        VStack(spacing: Theme.Space.l) {
            barStrip
            turnCard
            heardRow.frame(height: 30)
            HStack {
                Text("Highlighted: \(game.scaleName)").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                Spacer()
                Button("End Round") { game.finishRound() }
                    .buttonStyle(.twQuiet)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            PianoKeyboardView(marks: keyMarks, labels: .cOnly).frame(height: 100)
        }
        .padding(Theme.Space.xl)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var barStrip: some View {
        HStack(spacing: 4) {
            ForEach(0..<game.totalBars, id: \.self) { bar in
                let current = bar == game.currentBar
                let call = game.isCall(bar: bar)
                Text(TrainingTerms.chordSymbol(game.chord(atBar: bar), showInversion: false))
                    .font(Theme.Typo.meta.weight(current ? .bold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(barFill(call: call, current: current), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(current ? Theme.Palette.brand : .clear, lineWidth: 2))
                    .foregroundStyle(current ? Theme.Palette.ink : Theme.Palette.inkSoft)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Measure \((game.currentBar ?? 0) + 1) of \(game.totalBars)")
    }

    private func barFill(call: Bool, current: Bool) -> Color {
        if call { return Theme.Palette.heard.opacity(current ? 0.24 : 0.12) }
        return current ? Theme.Palette.brand.opacity(0.16) : Theme.Palette.fill
    }

    private var turnCard: some View {
        let mine = !game.callAndResponse || game.isUsersTurn
        let counting = game.phase == .countIn
        let (symbol, text, detail, tint): (String, String, String, Color) = {
            if counting { return ("metronome", "Count-in …", "Here we go – listen to the beat.", Theme.Palette.inkSoft) }
            if !game.callAndResponse {
                return ("music.note.list", "Play freely", "Chord now: \(currentChordName). Mix long and short notes, rests are welcome too.", Theme.Palette.brand)
            }
            return mine
                ? ("pianokeys", "Your Turn", "Answer for two measures – pick up an idea from the call or play something of your own.", Theme.Palette.brand)
                : ("speaker.wave.2.fill", "Listen", "The app is calling – the microphone waits until it's your turn.", Theme.Palette.inkSoft)
        }()
        return VStack(spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 72, height: 72)
                .background(tint.opacity(0.12), in: Circle())
                .symbolEffect(.variableColor.iterative, isActive: !mine && !counting && !reduceMotion && !isSnapshot)
            // As in Ear Training: the state as the card title in the color of the state.
            Text(text).font(Theme.Typo.heading).foregroundStyle(tint)
            Text(detail).font(Theme.Typo.body).foregroundStyle(Theme.Palette.inkSoft).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520)
            SoftProgressBar(value: game.segmentProgress, tint: tint)
                .frame(maxWidth: 420)
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, minHeight: 250, maxHeight: .infinity)
        .card()
        .accessibilityElement(children: .combine)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: mine)
    }

    private var currentChordName: String {
        TrainingTerms.chordName(game.chord(atBar: game.currentBar ?? 0))
    }

    @ViewBuilder
    private var heardRow: some View {
        if game.recent.isEmpty {
            FeedbackLine(tone: .neutral, text: game.callAndResponse ? "Your notes appear here" : "Your notes appear here – no right or wrong")
        } else {
            FeedbackLine(tone: .info, text: "Heard: " + game.recent.map { PitchLabel.name($0) }.joined(separator: " "))
        }
    }

    private var keyMarks: [Int: KeyMark] {
        var marks: [Int: KeyMark] = [:]
        // Scale tones with a dot instead of a brass surface (brass belongs to the rewards).
        for k in game.scaleKeys { marks[k] = .dot }
        for k in game.soundingCallKeys { marks[k] = .next(nil) }
        if !isSnapshot { for k in app.audio.heardKeys { marks[k] = .heard } } else { for k in game.recent.suffix(1) { marks[k] = .heard } }
        return marks
    }

    private func chordRow(highlight: Int?) -> some View {
        let count = min(game.chords.count, 12)
        return HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Text(TrainingTerms.chordSymbol(game.chords[i], showInversion: false))
                    .font(Theme.Typo.meta.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.Palette.brandSoft, in: Capsule())
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Accompaniment: " + game.chords.prefix(count).map { TrainingTerms.chordName($0) }.joined(separator: ", "))
    }

    // MARK: Evaluation

    private var result: some View {
        let r = game.report
        return GameResultView(title: "Improvisation Finished", message: r.map { Self.message($0, scaleName: game.scaleName) },
                              badge: nil,
                              tiles: r.map { r in [
                                  ResultTile(value: "\(r.noteCount)", label: "Notes played", symbol: "music.note", tint: Theme.Palette.brand),
                                  ResultTile(value: TrainingFormat.percent(r.noteCount > 0 ? r.inScaleShare : nil), label: "from the scale",
                                             symbol: "pianokeys", tint: Theme.upcoming),
                                  ResultTile(value: "\(r.rangeSemitones)", label: "Range (half steps)", symbol: "arrow.left.and.right", tint: Theme.Palette.brand),
                                  ResultTile(value: Self.varietyText(r.rhythmicVariety), label: "Rhythmic variety", symbol: "waveform", tint: Theme.warm),
                              ] } ?? [],
                              onAgain: { game.begin() }, onDone: { finish(game.close()) }) {
            Text("No points: the numbers only describe what you played. The app doesn't judge dynamics.")
                .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Prompt from the package (`ImprovisationFeedback.message`, a text source), with the scale name in the
    /// notation of the exercise (“B♭ major Scale” instead of “A♯ …”).
    static func message(_ r: ImprovisationReport, scaleName: String) -> String {
        ImprovisationFeedback.message(for: r, scaleName: scaleName)
    }

    static func varietyText(_ v: Double) -> String {
        v >= 0.6 ? "varied" : v >= 0.35 ? "mixed" : "uniform"
    }
}
