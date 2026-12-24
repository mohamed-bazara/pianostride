import Learning
import MusicCore
import Practice
import SwiftUI

/// Narrow control bar at the top of the player: Title, mode, hands, tempo, metronome, loop, Death Mode, view,
/// help, preview, "Easy", End.
struct PlayerControlBar: View {
    @Bindable var controller: PlayerController
    @State private var showTempo = false
    @State private var showLoopEditor = false

    private var custom: Bool { controller.request.allowsCustomization }

    var body: some View {
        // Full labeling, if there is space (focus mode without side bar); otherwise symbols.
        ViewThatFits(in: .horizontal) {
            bar(compact: 0)
            bar(compact: 1)
            bar(compact: 2)
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.vertical, Theme.Space.s + 2)
    }

    /// `compact`: 0 = everything labeled, 1 = mode and "lighter" than symbol, 2 = symbols only.
    private func bar(compact: Int) -> some View {
        HStack(spacing: Theme.Space.s) {
            // In the entire top-left window (`ActivityHost`): go back to where the practice started. Only
            // evaluate after at least one pass (`requestExit`).
            ActivityBackButton(title: "End", help: "Stop practicing (Esc)", action: { controller.requestExit() })

            titleBlock
                .padding(.leading, Theme.Space.xs)

            Spacer(minLength: Theme.Space.s)

            modeControl(compact: compact >= 1)
            handsControl
            BarDivider()
            tempoControl
            metronomeControl
            loopControl
            deathModeControl
            BarDivider()
            viewControl
            helpControl
            demonstrateControl(compact: compact >= 2)
            if custom { easierControl(compact: compact >= 1) }
        }
    }

    // MARK: Title

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(controller.request.title)
                .font(Theme.Typo.heading)
                .lineLimit(1)
            Text(subtitle)
                .font(Theme.Typo.small)
                .foregroundStyle(Theme.Palette.inkSoft)
                .lineLimit(1)
        }
        .frame(minWidth: 90, maxWidth: 240, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        if let stage = controller.guidedStageTitle { return stage }
        var parts: [String] = []
        if let s = controller.request.subtitle, !s.isEmpty { parts.append(s) }
        if let level = controller.simplification { parts.append(level.displayName) }
        if parts.isEmpty { parts.append(controller.effectiveMode.displayName) }
        return parts.joined(separator: " · ")
    }

    // MARK: Mode and hands

    @ViewBuilder private func modeControl(compact: Bool) -> some View {
        if custom {
            ChipMenu(help: "Practice Mode") {
                Picker("Mode", selection: Binding(get: { controller.isGuided ? .guided : controller.mode },
                                                   set: { controller.setMode($0) })) {
                    Text("Wait – the app waits for the right note").tag(PracticeMode.wait)
                    Text("Tempo – the music keeps going, you play along").tag(PracticeMode.tempo)
                    Text("Run-through – the whole piece without stopping").tag(PracticeMode.runThrough)
                    if controller.isGuided { Text("Guided – section by section").tag(PracticeMode.guided) }
                }
                .pickerStyle(.inline)
            } label: {
                ChipLabel(title: modeTitle, symbol: modeSymbol, compact: compact)
            }
        } else {
            ChipBody { ChipLabel(title: modeTitle, symbol: modeSymbol, compact: compact) }
                .help(controller.effectiveMode.displayName)
        }
    }

    private var modeTitle: String {
        if controller.isGuided { return "Guided" }
        switch controller.mode {
        case .wait: return "Wait"
        case .tempo: return "Tempo"
        case .runThrough: return "Run-Through"
        case .guided: return "Guided"
        }
    }

    private var modeSymbol: String {
        if controller.isGuided { return "list.number" }
        switch controller.mode {
        case .wait: return "hourglass"
        case .tempo: return "metronome"
        case .runThrough: return "flag.checkered"
        case .guided: return "list.number"
        }
    }

    private var handsControl: some View {
        ChipSegmented(options: [
            .init(value: HandSelection.left, title: "L", symbol: nil, help: "Left hand only (H switches)"),
            .init(value: .right, title: "R", symbol: nil, help: "Right hand only (H switches)"),
            .init(value: .both, title: "Both", symbol: nil, help: "Both hands (H switches)"),
        ], selection: controller.hands, enabled: custom && !controller.isGuided) { controller.setHands($0) }
    }

    // MARK: Tempo, metronome, loop

    private var tempoControl: some View {
        HStack(spacing: 0) {
            Button { controller.nudgeTempo(-5) } label: { Image(systemName: "minus").frame(width: 22, height: 24) }
                .buttonStyle(.plain)
                .help("Slower (⌥←)")
                .accessibilityLabel("Slower")
            Button { showTempo.toggle() } label: {
                HStack(spacing: 3) {
                    if controller.autoTempo { Image(systemName: "arrow.up.right").font(Theme.Typo.small.weight(.bold)) }
                    Text("\(Int(controller.tempoPercent.rounded()))%").monospacedDigit()
                }
                .font(Theme.Typo.meta.weight(.semibold))
                .frame(minWidth: 48, minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Set Tempo")
            .accessibilityLabel("Tempo \(Int(controller.tempoPercent.rounded())) percent")
            .popover(isPresented: $showTempo, arrowEdge: .bottom) { TempoPopover(controller: controller) }
            Button { controller.nudgeTempo(5) } label: { Image(systemName: "plus").frame(width: 22, height: 24) }
                .buttonStyle(.plain)
                .help("Faster (⌥→)")
                .accessibilityLabel("Faster")
        }
        .font(Theme.Typo.meta.weight(.medium))
        .padding(.horizontal, 3)
        .frame(height: ChipMetrics.height)
        .background(Theme.Palette.fill, in: RoundedRectangle(cornerRadius: ChipMetrics.corner, style: .continuous))
    }

    private var metronomeControl: some View {
        Button { controller.toggleMetronome() } label: { Image(systemName: "metronome") }
            .buttonStyle(ChipButtonStyle(isOn: controller.metronome))
            .disabled(controller.effectiveMode == .wait)
            .help(controller.effectiveMode == .wait ? "Metronome (tempo modes only)" : "Metronome on/off")
            .accessibilityLabel("Metronome")
            .accessibilityValue(controller.metronome ? "an" : "off")
    }

    /// Death Mode: just a symbol to make sure the chip fits all three `ViewThatFits` variants.
    private var deathModeControl: some View {
        Button { controller.toggleDeathMode() } label: { Image(systemName: "flame") }
            .buttonStyle(ChipButtonStyle(isOn: controller.deathMode && controller.deathModeAvailable))
            .disabled(!controller.deathModeAvailable)
            .help(controller.deathModeAvailable
                ? "Death Mode: a wrong key takes you straight back to the start (X)"
                : "Death Mode (free practice only)")
            .accessibilityLabel("Death Mode")
            .accessibilityValue(controller.deathMode && controller.deathModeAvailable ? "an" : "off")
            .accessibilityHint("A wrong key takes you straight back to the start")
    }

    private var loopControl: some View {
        ChipMenu(help: "Loop (⌘L: current section)", isOn: controller.loop != nil) {
            if let section = controller.currentSection {
                Button("Loop current section (\(measureText(section.measures)))") {
                    controller.setLoop(section.measures)
                }
            }
            Section("Sections") {
                ForEach(controller.sections) { s in
                    Button(measureText(s.measures)) { controller.setLoop(s.measures) }
                }
            }
            Button("Choose From – To …") { showLoopEditor = true }
            if controller.effectiveMode == .tempo {
                Divider()
                Toggle("Auto tempo (+5% after a clean pass)", isOn: Binding(
                    get: { controller.autoTempo }, set: { _ in controller.toggleAutoTempo() }))
            }
            if controller.loop != nil {
                Divider()
                Button("Loop Off") { controller.setLoop(nil) }
            }
        } label: {
            Label(controller.loop.map(measureText) ?? "Loop", systemImage: "repeat")
        }
        .disabled(!custom || controller.isGuided || controller.mode == .runThrough)
        .popover(isPresented: $showLoopEditor, arrowEdge: .bottom) { LoopEditor(controller: controller) }
    }

    private func measureText(_ r: ClosedRange<Int>) -> String {
        let numbers = controller.score.measures.map(\.number)
        let a = numbers.indices.contains(r.lowerBound) ? numbers[r.lowerBound] : r.lowerBound + 1
        let b = numbers.indices.contains(r.upperBound) ? numbers[r.upperBound] : r.upperBound + 1
        return a == b ? "Measure \(a)" : "Measures \(a)–\(b)"
    }

    // MARK: View, aids, listen, easier

    private var viewControl: some View {
        ChipSegmented(options: PlayerController.ViewMode.allCases.map {
            .init(value: $0, title: nil, symbol: $0.symbol, help: "\($0.title) (⌘D switches)")
        }, selection: controller.viewMode) { controller.viewMode = $0 }
    }

    private var helpControl: some View {
        ChipMenu(help: "Help Level") {
            Picker("Help", selection: $controller.helpLevel) {
                Text("A – key lights up, fingering, note name").tag(HelpLevel.a)
                Text("B – fingering and note name").tag(HelpLevel.b)
                Text("C – fingering in new places").tag(HelpLevel.c)
                Text("D – notes only").tag(HelpLevel.d)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Help \(controller.helpLevel.rawValue)", systemImage: "lightbulb")
        }
    }

    private func demonstrateControl(compact: Bool) -> some View {
        ChipMenu(help: "Play for me (⌘P)") {
            Button("Current Position") { controller.demonstrate(.current) }
            if let section = controller.currentSection {
                Button("Section (\(measureText(section.measures)))") { controller.demonstrate(.measures(section.measures)) }
            }
            Button("All (\(controller.loop.map(measureText) ?? "whole piece"))") {
                controller.demonstrate(.measures(controller.loop ?? 0...(controller.measureCount - 1)))
            }
        } label: {
            ChipLabel(title: "Play for Me", symbol: "speaker.wave.2", compact: compact)
        }
    }

    private func easierControl(compact: Bool) -> some View {
        ChipMenu(help: "Play Easier", isOn: controller.isSimplified || controller.playOtherHand) {
            Picker("Version", selection: Binding(get: { controller.simplification },
                                                 set: { controller.setSimplification($0) })) {
                Text("Original").tag(SimplificationLevel?.none)
                ForEach(SimplificationLevel.allCases, id: \.self) { level in
                    Text(level.displayName).tag(SimplificationLevel?.some(level))
                }
            }
            .pickerStyle(.inline)
            if controller.hands != .both && controller.effectiveMode != .wait {
                Divider()
                Toggle("Play the other hand quietly", isOn: Binding(
                    get: { controller.playOtherHand }, set: { _ in controller.togglePlayOtherHand() }))
            }
        } label: {
            ChipLabel(title: "Easier", symbol: "wand.and.stars", compact: compact)
        }
        .disabled(controller.isGuided)
    }
}

/// Icon with text; compact only the icon (text remains for VoiceOver).
private struct ChipLabel: View {
    var title: String
    var symbol: String
    var compact: Bool

    var body: some View {
        if compact {
            Image(systemName: symbol).accessibilityLabel(title)
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

/// Speed controller 25–125% with quick selection.
private struct TempoPopover: View {
    @Bindable var controller: PlayerController

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text("Tempo").font(Theme.Typo.heading)
                Spacer()
                Text("\(Int(controller.tempoPercent.rounded()))%").font(Theme.Typo.heading.monospacedDigit())
            }
            Slider(value: Binding(get: { controller.tempoPercent }, set: { controller.setTempo($0) }),
                   in: 25...125, step: 5) {
                Text("Tempo")
            } minimumValueLabel: { Text("25%").font(Theme.Typo.small) } maximumValueLabel: { Text("125%").font(Theme.Typo.small) }
            HStack(spacing: Theme.Space.s) {
                ForEach([50, 70, 85, 100], id: \.self) { p in
                    Button("\(p)%") { controller.setTempo(Double(p)) }
                        .buttonStyle(ChipButtonStyle(isOn: Int(controller.tempoPercent.rounded()) == p))
                }
            }
            Text("Tip: slow and clean achieves more than fast and bumpy. ⌥← / ⌥→ change it by 5%.")
                .font(Theme.Typo.small)
                .foregroundStyle(Theme.Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.Space.l)
        .frame(width: 300)
    }
}

/// Choose loop area freely (from – to).
private struct LoopEditor: View {
    @Bindable var controller: PlayerController
    @Environment(\.dismiss) private var dismiss
    @State private var from = 0
    @State private var to = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Choose Loop").font(Theme.Typo.heading)
            let numbers = controller.score.measures.map(\.number)
            HStack {
                Picker("From measure", selection: $from) {
                    ForEach(numbers.indices, id: \.self) { Text("\(numbers[$0])").tag($0) }
                }
                Picker("to", selection: $to) {
                    ForEach(numbers.indices, id: \.self) { Text("\(numbers[$0])").tag($0) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Set Loop") {
                    controller.setLoop(min(from, to)...max(from, to))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.l)
        .frame(width: 320)
        .onAppear {
            let r = controller.loop ?? controller.currentSection?.measures ?? 0...0
            from = r.lowerBound
            to = r.upperBound
        }
    }
}
