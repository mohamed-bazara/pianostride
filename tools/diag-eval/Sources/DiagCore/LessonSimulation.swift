import Foundation
import Learning
import MusicCore
import Recognition

/// Does a single-tone recording sound as if the lesson task “Find the Keys” had experienced it: The target
/// keys are the tones of the steps in order, and as soon as one is found, the task *waits immediately* for
/// the next one – unlike the diagnostic tool, which pauses for 0.6 seconds after each step.
///
/// Why? In the lessons, many “wrong” results appeared although the playing was correct, while the diagnostic
/// tool showed hardly any false alarms. This simulation counts “wrong” exactly like the lesson
/// (`FindKeysProgress`, the same logic as `LessonFindKeysView`), once with fixed keys and once with “every
/// octave counts” (as in “Across the keyboard”). The old way of counting runs along for comparison.
public enum LessonSimulation {
    public struct Wrong: Codable, Sendable {
        public var time: Double
        public var midi: Int
        public var name: String
        public var confidence: Float
        public var sustain: Float
        /// The key that the task was just waiting for.
        public var target: Int
        /// Most recently found target key and distance (seconds) to its strike.
        public var previous: Int?
        public var sincePrevious: Double?
        /// Relationship to the last key found.
        public var relation: String
    }

    public struct Variant: Codable, Sendable {
        public var name: String
        public var found: Int
        public var targets: Int
        public var wrong: [Wrong]
    }

    public struct Report: Codable, Sendable {
        public var variants: [Variant]
    }

    /// nil, if the sequence is not a pure single-note sequence (Chords: no "find keys" task).
    public static func run(steps: [ReferenceFile.GuidedStep], run: ChainRun, judge: JudgeParameters) -> Report? {
        let playable = steps.filter { !$0.notes.isEmpty }
        guard !playable.isEmpty, playable.allSatisfy({ $0.notes.count == 1 }) else { return nil }
        let targets = playable.map { $0.notes[0] }
        let start = playable[0].shown
        var variants: [Variant] = []
        for anyOctave in [false, true] {
            let step = FindKeysStep(title: "", instruction: "", targets: targets, ordered: true, anyOctave: anyOctave)
            let suffix = anyOctave ? "every octave counts" : "fixed keys"
            variants.append(simulate(step: step, run: run, judge: judge, start: start, legacy: true, name: "Version 4, \(suffix)"))
            variants.append(simulate(step: step, run: run, judge: judge, start: start, legacy: false, name: "new, \(suffix)"))
        }
        return Report(variants: variants)
    }

    static func simulate(step: FindKeysStep, run: ChainRun, judge: JudgeParameters, start: Double, legacy: Bool,
                         name: String) -> Variant {
        // Like the app (`NoteListener`): Lesson thresholds, with "every octave counts" without partial
        // illustration.
        var filter = ExpectationFilter(parameters: legacy ? judge : judge.forFindKeys(partialMatches: !step.anyOctave))
        var progress = FindKeysProgress(step: step)
        var legacyPlayed: [Int] = []
        var lastFound: (midi: Int, time: Double)?
        var wrong: [Wrong] = []
        /// New counting method: Information about withheld errors until they are confirmed.
        var held: [String: Wrong] = [:]
        func key(_ midi: Int, _ time: Double) -> String { "\(midi)@\(time)" }

        func legacyState() -> (found: Int, next: Int?, wrong: Int) {
            let e = step.evaluate(played: legacyPlayed)
            var next = 0
            for p in legacyPlayed where next < step.targets.count && step.matches(played: p, target: step.targets[next]) { next += 1 }
            return (e.found, next < step.targets.count ? next : nil, e.wrong)
        }

        for d in run.deliveries where d.arrival >= start {
            let target: Int
            let expected: Set<Int>
            if legacy {
                guard let n = legacyState().next else { break }
                target = step.targets[n]
                expected = Set(step.anyOctave ? (36...96).filter { step.matches(played: $0, target: target) } : [target])
            } else {
                guard !progress.isComplete, let n = progress.nextTarget else { break }
                target = step.targets[n]
                expected = progress.expectedKeys
            }
            // Like the app: The most recently found key is considered to be ringing (`ringingKeys`), and with
            // "every octave counts" the low notes of the instrument are also counted (`partialSources`).
            let sources = FindKeysProgress.activeSources(progress.partialSources,
                                                         reported: d.events.filter { $0.kind == .on }.map(\.midi))
            let sounding = legacy ? d.sounding : d.sounding.union(progress.ringingKeys).union(sources)
            for decision in filter.evaluate(d.events, expected: expected, sounding: sounding) {
                guard let m = decision.counted else { continue }
                let e = decision.event
                let row = Wrong(time: e.time, midi: m, name: PitchLabel.name(m), confidence: e.confidence, sustain: e.sustain,
                                target: target, previous: lastFound?.midi, sincePrevious: lastFound.map { e.time - $0.time },
                                relation: relation(m, to: lastFound?.midi))
                if legacy {
                    let before = legacyState()
                    guard before.next != nil else { break }
                    legacyPlayed.append(m)
                    let after = legacyState()
                    if after.wrong > before.wrong { wrong.append(row) } else if after.found > before.found { lastFound = (m, e.time) }
                } else {
                    switch progress.register(m, at: e.time) {
                    case .found: lastFound = (m, e.time)
                    case .held: held[key(m, e.time)] = row
                    case .ignored, .complete: break
                    }
                    // Like the app: after scoring, record what is definitely over (recognition ≤ 0.6 s).
                    progress.flush(now: d.arrival - 0.6)
                }
            }
        }
        if !legacy {
            progress.flush(now: .infinity)
            wrong = progress.committedWrong.compactMap { held[key($0.midi, $0.time)] }
        }
        let found = legacy ? legacyState().found : progress.foundCount
        return Variant(name: name, found: found, targets: step.targets.count, wrong: wrong.sorted { $0.time < $1.time })
    }

    static func relation(_ midi: Int, to previous: Int?) -> String {
        guard let p = previous else { return "–" }
        let d = midi - p
        switch d {
        case 0: return "same key"
        case 12, -12, 24, -24, 36, -36: return d > 0 ? "octave above (+\(d))" : "octave below (\(d))"
        case 19, 28, 31, 34: return "partial (+\(d))"
        case -19: return "undertone (\(d))"
        case 7: return "fifth above (+7)"
        case -2 ... 2: return "neighbor (\(d > 0 ? "+" : "")\(d))"
        default: return "other (\(d > 0 ? "+" : "")\(d))"
        }
    }
}
