import DiagCore
import Foundation

// diag-templates: Experiment "Sound Template Matching". How
// exactly can the pressed key be determined from the spectrum of the first milliseconds when comparing it
// with a pattern for each key? Markdown to stdout.

let usage = """
Usage: diag-templates <export> [<export> …] [options]

  The first export with a “Klangvorlagen” subfolder gives the patterns (or --templates <export>).

  --templates <export>   export whose sound templates give the patterns
  --parts <a,c,b,d>      parts of the report (default: all): a single strikes, c noises,
                         b patterns from one day, d chords
  --inspect <export,sequence,from,to>
                         all level rises of a time span with matching (export = part of the name, e.g. "Test 6")
  --window <ms>          end of the analysis window for the details in a and for b
                         (default: best variant or 150)
"""

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

var paths: [String] = []
var templatePath: String?
var parts: Set<String> = ["a", "b", "c", "d"]
var window: Double?
var inspections: [[String]] = []
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--templates":
        guard !args.isEmpty else { fail(usage) }
        templatePath = args.removeFirst()
    case "--parts":
        guard !args.isEmpty else { fail(usage) }
        parts = Set(args.removeFirst().split(separator: ",").map(String.init))
    case "--window":
        guard !args.isEmpty, let ms = Double(args.removeFirst()) else { fail(usage) }
        window = ms / 1000
    case "--inspect":
        guard !args.isEmpty else { fail(usage) }
        inspections.append(args.removeFirst().split(separator: ",").map(String.init))
    case "-h", "--help":
        print(usage)
        exit(0)
    default: paths.append(a)
    }
}
guard !paths.isEmpty else { fail(usage) }

do {
    let lab = KeyTemplateLab()
    let folders = try paths.map { try ExportFolder.open($0) }
    let source = try templatePath.map { try ExportFolder.open($0) } ?? folders.first { !$0.templates.isEmpty }
    guard let source, !source.templates.isEmpty else { fail("No export with sound templates found.") }
    try lab.loadTemplates(source)
    for f in folders { try lab.load(f) }
    let detail = window.map { KeyTemplateLab.Variant(end: $0, fft: 4_096) }
    print("# Sound Template Matching – Output of diag-templates\n")
    if parts.contains("a") { print(lab.reportSingles(detail: detail)) }
    if parts.contains("c") { print(lab.reportNoise()) }
    if parts.contains("b") { print(lab.reportCrossDay(detail ?? KeyTemplateLab.Variant(end: 0.15, fft: 4_096))) }
    if parts.contains("d") { print(lab.reportChords()) }
    for i in inspections where i.count == 4 {
        print(lab.inspect(export: i[0], sequence: i[1], from: Double(i[2]) ?? 0, to: Double(i[3]) ?? 0,
                          variant: detail ?? KeyTemplateLab.Variant(end: 0.25, fft: 4_096)))
    }
    print(lab.reportNotes())
} catch {
    fail("Error: \(error.localizedDescription)")
}
