import DiagCore
import Foundation

// diag-mistakes: where do real wrong keys get lost in the lesson task “Find the keys”? Markdown on stdout
// (the overall benchmark score at the top), progress on stderr with the overall score again in its last
// lines, optionally JSON (--json).

let usage = """
Usage: diag-mistakes <export> [<export> …] [options]

  Several diagnostic exports (folders or ZIPs); the first one is preferred for the clips
  of the test sequences and gives the settings of the chain.

  --only-app               only the app (version 6) and “App + sound templates” (no comparison variants)
  --variant <description>  additional variant, e.g.
                           "Name:unexpected=0.6,sustained=0.45/0.5,uncertain=0.7/0.2,credible,low=48/0.45,nopartial,strike=0.08,repeat=0.5"
                           With sound templates (based on “App + sound templates”, real VerifiedExpectationFilter):
                           "Name:templates,sure=0.88/0.06,tone=0.85,weak=0.5,strong=0.7,timeout=0.45,
                            ctone=0.85,relaxed=0.84/0.11/0.88,immediate=0.8,noisewrong=0.9,cluster=0.08,agree=0.4/0.75,
                            foreign=0.78/0.87,overlap=0.75,upgrade=1,plain=1,lowsim=0.72,
                            second=0.05,precursor=0.15,prestrong=1,secondon=1"
                           (sure/ctone/relaxed: when a verdict is confident · tone: noise · weak/strong: evidence
                            of an expected hit · immediate: immediate hit · noisewrong: wrong key for “noise” ·
                            cluster: window of one strike · agree: agreement of verdict/Basic Pitch, 0 = off ·
                            foreign: clear tone of a foreign key = wrong key, 0 = off · overlap: for this long after a
                            clear tone “noise” counts only as uncertain · upgrade: better second verdict counts, 0 = off ·
                            plain: wrong key from Basic Pitch takes precedence over the key of an uncertain verdict, 0 = off ·
                            lowsim: below this similarity no wrong key and no weak hit, 0 = off ·
                            second: uncertain verdict waits for the second one if a report comes this much later, 0 = off ·
                            precursor: wrong key of a precursor waits this long for the next strike, 0 = off ·
                            prestrong: precursor only if the later strike is reported more strongly, 0 = off ·
                            secondon: second verdict goes to the waiting strike whose note-on requested it, 0 = off)
  --no-scenarios           no mixed test sequences (only “Every strike is wrong” and regression)
  --no-synthetic-noise     noise check only with real recordings (without the synthetic one)
  --templates-from <export> export whose “Klangvorlagen” subfolder gives the patterns for the verdicts of the
                           matching (default: the first export with this subfolder)
  --no-templates           chain without verdicts (no variant with sound templates)
  --no-corrections         don't correct the truth (Test 6, repetitions: C4 played instead of the
                           G4 shown) – state of the benchmark before round 10
  --gaps <a,b,…>           gaps of the five wrong strikes (default 0.15,0.25,0.4,0.7)
  --neighbor-gaps <a,b,…>  gap neighboring key → C (default 0.4,0.7,1.0)
  --instances <n>          sets of clips (default 3)
  --verbose                details for all comparison variants too
  --json <file>            also write the full report as JSON
  --strike-csv <file>      features of all level rises (check of the strike search) as CSV
  --quiet                  no progress on stderr
"""

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

func number(_ s: String, _ what: String) -> Double {
    guard let v = Double(s.replacingOccurrences(of: ",", with: ".")) else { fail("\(what): number expected, not “\(s)”") }
    return v
}

/// "Name:unexpected=0.6,sustained=0.45/0.5,credible"
func parseVariant(_ text: String) -> LessonVariant {
    let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
    var v = LessonVariant(name: parts.count == 2 ? parts[0] : text)
    let spec = parts.count == 2 ? parts[1] : parts[0]
    // "templates": The app with sound templates is the basis, the other keys change them.
    if spec.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "templates" }) {
        let name = v.name
        v = .appTemplates
        v.name = name
    }
    for item in spec.split(separator: ",") {
        let kv = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let key = kv[0].lowercased(), value = kv.count > 1 ? kv[1] : ""
        let pair = value.split(separator: "/").map { number(String($0), key) }
        switch key {
        case "unexpected": v.unexpectedThreshold = Float(number(value, key))
        case "sustained":
            guard pair.count == 2 else { fail("sustained=<confidence>/<sustain>") }
            v.sustainedConfidence = Float(pair[0]); v.sustainedMinimum = Float(pair[1])
        case "uncertain":
            guard !pair.isEmpty else { fail("uncertain=<confidence>[/<sustain>]") }
            v.uncertainFrom = Float(pair[0]); if pair.count > 1 { v.uncertainMinSustain = Float(pair[1]) }
        case "credible": v.credibleHeardOnly = true
        case "low":
            guard pair.count == 2 else { fail("low=<MIDI>/<threshold>") }
            v.lowBelow = Int(pair[0]); v.lowThreshold = Float(pair[1])
        case "nopartial": v.noPartialMapping = true
        case "neighbor": v.neighborGhost = true
        case "strike": v.strikeWindow = number(value, key)
        case "repeat": v.repeatWindow = number(value, key)
        case "templates": v.usesVerdicts = true
        case "sure":
            guard pair.count == 2 else { fail("sure=<similarity>/<margin>") }
            v.verdictSimilarity = Float(pair[0]); v.verdictMargin = Float(pair[1])
        case "tone": v.verdictTone = Float(number(value, key))
        case "weak": v.weakExpectedEvidence = Float(number(value, key))
        case "strong": v.strongExpectedEvidence = Float(number(value, key))
        case "timeout": v.verdictTimeout = number(value, key)
        case "ctone": v.confidentTone = Float(number(value, key))
        case "relaxed":
            guard pair.count == 3 else { fail("relaxed=<similarity>/<margin>/<tone> (similarity ≥ 1 = off)") }
            v.relaxedSimilarity = Float(pair[0]); v.relaxedMargin = Float(pair[1]); v.relaxedTone = Float(pair[2])
        case "immediate": v.immediateHitConfidence = Float(number(value, key))
        case "cluster": v.verdictCluster = number(value, key)
        case "agree":
            guard !pair.isEmpty else { fail("agree=<confidence>[/<similarity>] (confidence 0 = off)") }
            v.agreeingConfidence = Float(pair[0]); if pair.count > 1 { v.agreeingSimilarity = Float(pair[1]) }
        case "noisewrong": v.noiseUnexpectedConfidence = Float(number(value, key))
        case "foreign":
            guard !pair.isEmpty else { fail("foreign=<similarity>[/<tone>] (similarity 0 = off)") }
            v.foreignToneSimilarity = Float(pair[0]); if pair.count > 1 { v.foreignTone = Float(pair[1]) }
        case "overlap": v.overlapWindow = number(value, key)
        case "upgrade": v.upgradesVerdict = value.isEmpty || number(value, key) != 0
        case "plain": v.keepsPlainMistake = value.isEmpty || number(value, key) != 0
        case "lowsim": v.lowSimilarityNoise = Float(number(value, key))
        case "second": v.secondVerdictGap = number(value, key)
        case "precursor": v.precursorWindow = number(value, key)
        case "prestrong": v.precursorNeedsStrongerFollower = value.isEmpty || number(value, key) != 0
        case "secondon": v.secondVerdictByNoteOn = value.isEmpty || number(value, key) != 0
        default: fail("Unknown key “\(key)” in --variant")
        }
    }
    return v
}

struct Parsed {
    var options = MistakesOptions(folders: [])
    var verbose = false
    var quiet = false
    var jsonPath: String?
}

func parse(_ args: [String]) -> Parsed {
    var p = Parsed()
    var extra: [LessonVariant] = []
    var onlyApp = false
    var i = 0
    func value() -> String {
        i += 1
        guard i < args.count else { fail("Value missing for \(args[i - 1])") }
        return args[i]
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "--only-app": onlyApp = true
        case "--variant": extra.append(parseVariant(value()))
        case "--no-scenarios": p.options.scenarios = false
        case "--no-synthetic-noise": p.options.syntheticNoise = false
        case "--templates-from": p.options.templatesFrom = value()
        case "--no-templates": p.options.useTemplates = false
        case "--no-corrections": p.options.corrections = false
        case "--gaps": p.options.gaps = value().split(separator: ",").map { number(String($0), a) }
        case "--neighbor-gaps": p.options.neighborGaps = value().split(separator: ",").map { number(String($0), a) }
        case "--instances": p.options.instances = max(1, Int(number(value(), a)))
        case "--verbose", "-v": p.verbose = true
        case "--json": p.jsonPath = value()
        case "--strike-csv": p.options.strikeCSV = value()
        case "--quiet", "-q": p.quiet = true
        default:
            if a.hasPrefix("-") { fail("Unknown option \(a)\n\n\(usage)") }
            p.options.folders.append(a)
        }
        i += 1
    }
    guard !p.options.folders.isEmpty else { fail(usage) }
    p.options.variants = (onlyApp ? [LessonVariant.app, .appTemplates] : MistakesRun.defaultVariants) + extra
    return p
}

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.contains("--help") || args.contains("-h") {
    print(usage)
    exit(args.isEmpty ? 2 : 0)
}
let parsed = parse(args)
let options = parsed.options
let verbose = parsed.verbose
let quiet = parsed.quiet
let jsonPath = parsed.jsonPath

let started = Date()
let runner = MistakesRun(options: options) { text in
    if !quiet { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}
do {
    let report = try runner.run()
    print(MistakesMarkdown.render(report, verbose: verbose), terminator: "")
    if let jsonPath {
        let url = URL(fileURLWithPath: (jsonPath as NSString).expandingTildeInPath)
        try ExportJSON.encoder.encode(report).write(to: url)
        if !quiet { FileHandle.standardError.write(Data("JSON: \(url.path)\n".utf8)) }
    }
    if !quiet { FileHandle.standardError.write(Data("Done in \(Fmt.num(Date().timeIntervalSince(started), 1)) s.\n".utf8)) }
    // Overall rating as the last lines, even with --quiet: It is the result of the benchmark.
    FileHandle.standardError.write(Data((BenchmarkMarkdown.summary(report).joined(separator: "\n") + "\n").utf8))
} catch {
    fail("Error: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
}
