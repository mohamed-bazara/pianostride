import DiagCore
import Foundation
import Recognition

// diag-eval: evaluates an exported diagnostic folder from the app with the real live chain. Markdown to
// stdout, progress to stderr, optional JSON (--json).

let usage = """
Usage: diag-eval <folder|ZIP> [options]

  --sequence <id>          only this sequence (e.g. einzeltoene)
  --templates              also evaluate all sound templates (subfolder “Klangvorlagen”)
  --verbose                more details (arrival times, activations, event lists)
  --json <file>            also write the full report as JSON
  --profile <microphone|cable>   input profile (default: from reference.json)
  --noise-floor <dB|auto|preset> noise floor in dBFS (default: auto = estimated from the recordings)
  --gate <dB>              level threshold above the noise floor
  --min-salience <dB|off>  partial check (minimum salience)
  --ghost-ratio <x|off>    partial detection
  --retrigger-rise <dB|off> repeated report of the same key only with this much level rise
  --fifth-ratio <x|off>    filter: fifth above a much stronger note as an artifact
  --sub-octave-ratio <x>   suboctave artifacts
  --min-sustain <x>        “uncertain” below this
  --candidate <x>          onset threshold for candidates
  --confirm-frames <n>     confirmation after n frames
  --unexpected <x>         filter: minimum confidence for unexpected notes
  --expected <x>           filter: minimum evidence for expected notes
  --block <n>              block size in device samples (default 512)
  --arrival-delay <ms>     additional delay until the app evaluates (default 0)
  --latency-ms <ms>        latency for the metronome comparison (default: from result.json, else 0)
  --live-tolerance <ms>    tolerance for the comparison with the live log (default 50)
  --check-listener         cross-check: also run every recording through the real LiveListener
  --quiet                  no progress on stderr
  --redetections           list repeated reports of the same key with the level curve
  --releases               release of held keys: reference (fine level) vs. tracker off vs. partial energy
  --release-clicks <dB>    also mix in metronome clicks (sound of the app, with reverb) at this level relative to the loudest point
  --release-bpm <bpm>      tempo of the mixed-in clicks (default 72)
  --release-trace          level curve per strike on stderr
"""

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

func number(_ s: String, _ option: String) -> Float {
    guard let v = Float(s.replacingOccurrences(of: ",", with: ".")) else { fail("\(option): number expected, not “\(s)”") }
    return v
}

func optionalNumber(_ s: String, _ option: String) -> Float? {
    ["off", "off", "none", "nil"].contains(s.lowercased()) ? nil : number(s, option)
}

struct Parsed {
    var options = EvalOptions(folder: "")
    var jsonPath: String?
    var quiet = false
}

func parse(_ args: [String]) -> Parsed {
    var p = Parsed()
    var folder: String?
    var i = 0
    func value() -> String {
        i += 1
        guard i < args.count else { fail("Value missing for \(args[i - 1])\n\n\(usage)") }
        return args[i]
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "--sequence": p.options.sequence = value()
        case "--templates": p.options.templates = true
        case "--verbose", "-v": p.options.verbose = true
        case "--json": p.jsonPath = value()
        case "--profile":
            let v = value()
            guard let profile = InputProfile(rawValue: v) else { fail("--profile: microphone or cable") }
            p.options.profile = profile
        case "--noise-floor":
            let v = value().lowercased()
            p.options.noiseFloor = v == "auto" ? .auto : (v == "preset" ? .preset : .value(number(v, a)))
        case "--gate": p.options.overrides.gateDB = number(value(), a)
        case "--min-salience": p.options.overrides.minSalienceDB = .some(optionalNumber(value(), a))
        case "--ghost-ratio": p.options.overrides.ghostRatio = .some(optionalNumber(value(), a))
        case "--retrigger-rise": p.options.overrides.retriggerRiseDB = .some(optionalNumber(value(), a))
        case "--fifth-ratio": p.options.overrides.fifthArtifactRatio = .some(optionalNumber(value(), a))
        case "--sub-octave-ratio": p.options.overrides.subOctaveRatio = number(value(), a)
        case "--min-sustain": p.options.overrides.minSustain = number(value(), a)
        case "--candidate": p.options.overrides.candidateThreshold = number(value(), a)
        case "--confirm-frames": p.options.overrides.confirmFrames = Int(number(value(), a))
        case "--unexpected": p.options.overrides.unexpectedThreshold = number(value(), a)
        case "--expected": p.options.overrides.expectedThreshold = number(value(), a)
        case "--block": p.options.blockSize = max(16, Int(number(value(), a)))
        case "--arrival-delay": p.options.arrivalDelayMs = Double(number(value(), a))
        case "--latency-ms": p.options.latencyMs = Double(number(value(), a))
        case "--live-tolerance": p.options.liveToleranceMs = Double(number(value(), a))
        case "--check-listener": p.options.checkListener = true
        case "--quiet", "-q": p.quiet = true
        case "--redetections": p.options.redetections = true
        case "--releases": p.options.releases = true
        case "--release-clicks": p.options.releases = true; p.options.releaseClicksDB = number(value(), a)
        case "--release-bpm": p.options.releaseClicksBPM = Double(number(value(), a))
        case "--release-trace": p.options.releases = true; p.options.releaseTrace = true
        case "--probe":
            // --probe tonleiter-slow@18.16:83
            let v = value()
            let parts = v.split(separator: "@")
            let rest = parts.count == 2 ? parts[1].split(separator: ":") : []
            guard parts.count == 2, rest.count == 2, let t = Double(rest[0]), let m = Int(rest[1]) else { fail("--probe <sequence>@<time>:<midi>") }
            p.options.probe = (String(parts[0]), t, m)
        default:
            if a.hasPrefix("-") { fail("Unknown option \(a)\n\n\(usage)") }
            if let folder { fail("Only one folder allowed (\(folder), \(a))") }
            folder = a
        }
        i += 1
    }
    guard let folder else { fail(usage) }
    p.options.folder = folder
    return p
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
    print(usage)
    exit(arguments.isEmpty ? 2 : 0)
}
let parsed = parse(arguments)
let opts = parsed.options
let quiet = parsed.quiet

let started = Date()
let evaluator = Evaluator(options: opts) { text in
    if !quiet { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}
do {
    let report = try evaluator.run()
    print(MarkdownReport.render(report, verbose: opts.verbose), terminator: "")
    if let jsonPath = parsed.jsonPath {
        let url = URL(fileURLWithPath: (jsonPath as NSString).expandingTildeInPath)
        try ExportJSON.encoder.encode(report).write(to: url)
        if !quiet { FileHandle.standardError.write(Data("JSON: \(url.path)\n".utf8)) }
    }
    if !quiet {
        FileHandle.standardError.write(Data("Done in \(Fmt.num(Date().timeIntervalSince(started), 1)) s.\n".utf8))
    }
} catch {
    fail("Error: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
}
