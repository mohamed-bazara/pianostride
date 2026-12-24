import AVFoundation
import Foundation
import SoundEngine

public enum DiagError: Error, LocalizedError {
    case notFound(String)
    case unreadable(String)
    case usage(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let s): return "Not found: \(s)"
        case .unreadable(let s): return "Not readable: \(s)"
        case .usage(let s): return s
        }
    }
}

/// Mono-audio with sampling rate.
public struct MonoAudio: Sendable {
    public var samples: [Float]
    public var sampleRate: Double
    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
}

public enum AudioFiles {
    /// Reads like `CalibrationService.readMono` (Channel 0 of the file, device sampling rate).
    public static func readMono(_ url: URL) throws -> MonoAudio {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw DiagError.unreadable("\(url.lastPathComponent): \(error.localizedDescription)") }
        guard file.length > 0 else { return MonoAudio(samples: [], sampleRate: file.processingFormat.sampleRate) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw DiagError.unreadable(url.lastPathComponent)
        }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else { throw DiagError.unreadable(url.lastPathComponent) }
        let n = Int(buffer.frameLength)
        return MonoAudio(samples: Array(UnsafeBufferPointer(start: data[0], count: n)), sampleRate: file.processingFormat.sampleRate)
    }

    /// Writes like `CalibrationService.writeCAF` (SoundEngine.Recorder, Float32-CAF, mono).
    public static func writeCAF(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let recorder = Recorder()
        try recorder.start(url: url, format: .caf, sampleRate: sampleRate)
        recorder.append(samples)
        _ = recorder.stop()
    }
}

/// An exported diagnostic folder (or ZIP of it).
public struct ExportFolder {
    public var directory: URL
    public var reference: ReferenceFile?
    public var result: ResultFile?
    /// Sound templates per key (MIDI → file), if the subdirectory exists.
    public var templates: [Int: URL]
    public var templateDirectory: URL?

    public static let templateFolderName = "Klangvorlagen"

    /// Opens a folder; a ZIP file is unzipped into a temporary folder first.
    public static func open(_ path: String) throws -> ExportFolder {
        var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw DiagError.notFound(url.path) }
        if !isDir.boolValue {
            guard url.pathExtension.lowercased() == "zip" else { throw DiagError.usage("Expected a folder or a ZIP file: \(url.path)") }
            url = try unzip(url)
        }
        url = locateRoot(url)
        let fm = FileManager.default
        let refURL = url.appendingPathComponent("reference.json")
        var reference: ReferenceFile?
        if fm.fileExists(atPath: refURL.path) {
            do {
                reference = try ExportJSON.decoder.decode(ReferenceFile.self, from: Data(contentsOf: refURL))
            } catch {
                throw DiagError.unreadable("reference.json: \(error)")
            }
        }
        let resURL = url.appendingPathComponent("result.json")
        let result = fm.fileExists(atPath: resURL.path)
            ? try? ExportJSON.decoder.decode(ResultFile.self, from: Data(contentsOf: resURL)) : nil
        let tdir = url.appendingPathComponent(templateFolderName, isDirectory: true)
        var templates: [Int: URL] = [:]
        if let files = try? fm.contentsOfDirectory(atPath: tdir.path) {
            for f in files where f.lowercased().hasSuffix(".caf") {
                if let m = Int(f.dropLast(4)) { templates[m] = tdir.appendingPathComponent(f) }
            }
        }
        return ExportFolder(directory: url, reference: reference, result: result, templates: templates,
                            templateDirectory: templates.isEmpty ? nil : tdir)
    }

    public func audioURL(for s: ReferenceFile.Sequence) -> URL { directory.appendingPathComponent(s.file) }

    /// The app packs the session folder into a ZIP file itself; reference.json is then one level lower.
    static func locateRoot(_ url: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.appendingPathComponent("reference.json").path)
            || fm.fileExists(atPath: url.appendingPathComponent(templateFolderName).path) { return url }
        let children = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && !$0.lastPathComponent.hasPrefix("__MACOSX") }
        for c in children where (try? c.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if fm.fileExists(atPath: c.appendingPathComponent("reference.json").path)
                || fm.fileExists(atPath: c.appendingPathComponent(templateFolderName).path) { return c }
        }
        return url
    }

    static func unzip(_ zip: URL) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("diag-eval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, target.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw DiagError.unreadable("ZIP \(zip.lastPathComponent) (ditto \(p.terminationStatus))") }
        return target
    }
}
