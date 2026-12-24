import CoreGraphics
import Foundation
import MusicCore

/// A visible bar in the falling-note view.
public struct FallingNoteRect: Sendable, Equatable, Identifiable {
    /// `TimelineNote.id`.
    public var id: Int
    public var midi: Int
    public var eventID: Int
    public var hand: Hand
    public var finger: Int?
    public var isBlackKey: Bool
    /// Rectangle in view coordinates (y downward), cut off at the case surface.
    public var frame: CGRect
    /// Uncut rectangle (can protrude over the fall surface).
    public var fullFrame: CGRect
    /// The note sounds right now (strike over, not yet at the end).
    public var isSounding: Bool
}

/// Tactical line in the case area.
public struct FallingGridLine: Sendable, Equatable {
    public var y: CGFloat
    /// Index in `Timeline.measures`.
    public var measureIndex: Int
    public var measureNumber: Int
}

/// Geometry of the falling-note view ("synthesia style") over a `KeyboardGeometry`.
///
/// Time model: `time` is the position in the piece in seconds at the ORIGINAL SPEED (i.e., on the axis of
/// `TimelineNote.onsetSeconds`). Slow practice (`tempoFactor` 0.5) does not make the bars fall slower, but
/// instead pulls them apart: one pixel always corresponds to the same actual waiting time. Scaling the fall
/// speed with the tempo was discarded — otherwise, at half tempo everything would be compressed and short
/// notes would be barely readable.
///
/// The hit line (top edge of the keyboard) is located at `hitLineY`; a bar touches it exactly at the moment
/// of its strike. Bars are located above (smaller y) in the future.
public struct FallingNotesGeometry: Sendable {
    public let keyboard: KeyboardGeometry
    /// Case surface (usually directly above the keyboard).
    public let area: CGRect
    /// Pixel per real second.
    public let pixelsPerSecond: CGFloat
    /// Playback speed relative to the original (1 = original speed, 0.5 = half as fast).
    public let tempoFactor: Double
    /// Minimum height of a bar so that staccato notes stay visible.
    public var minimumNoteHeight: CGFloat = 4
    /// Distance between bars of neighboring tones (point, on each side).
    public var horizontalInset: CGFloat = 1

    /// Sorted by strike (for binary search).
    private let notes: [TimelineNote]
    private let maxDuration: Double
    private let measureStarts: [(seconds: Double, index: Int, number: Int)]

    /// - Parameters:
    ///   - Notes: Timeline notes (e.g., `Timeline.notes`, optionally manually filtered).
    ///   - area: Area; without specifying the keyboard width and `height` above it.
    public init(notes: [TimelineNote], keyboard: KeyboardGeometry, area: CGRect? = nil, height: CGFloat = 300,
                pixelsPerSecond: CGFloat = 120, tempoFactor: Double = 1, timeline: Timeline? = nil) {
        self.keyboard = keyboard
        self.area = area ?? CGRect(x: keyboard.origin.x, y: keyboard.origin.y - max(0, height),
                                   width: keyboard.size.width, height: max(0, height))
        self.pixelsPerSecond = max(1, pixelsPerSecond)
        self.tempoFactor = tempoFactor.isFinite && tempoFactor > 0.01 ? tempoFactor : 1
        self.notes = notes.sorted { ($0.onsetSeconds, $0.midi) < ($1.onsetSeconds, $1.midi) }
        maxDuration = notes.map(\.durationSeconds).max() ?? 0
        if let timeline {
            measureStarts = timeline.measures.enumerated().map { i, m in
                (timeline.seconds(at: m.offset), i, m.number)
            }
        } else {
            measureStarts = []
        }
    }

    /// More convenient layout from a single timeline (with time signatures).
    public init(timeline: Timeline, keyboard: KeyboardGeometry, height: CGFloat = 300,
                pixelsPerSecond: CGFloat = 120, tempoFactor: Double = 1) {
        self.init(notes: timeline.notes, keyboard: keyboard, height: height, pixelsPerSecond: pixelsPerSecond,
                  tempoFactor: tempoFactor, timeline: timeline)
    }

    /// y of the hit line (lower edge of the falling area).
    public var hitLineY: CGFloat { area.maxY }

    /// Pixel per second piece time (original tempo).
    public var pixelsPerScoreSecond: CGFloat { pixelsPerSecond / CGFloat(tempoFactor) }

    /// Visible time window in piece time: from `time` (hit line) to the top edge.
    public func visibleWindow(at time: Double) -> ClosedRange<Double> {
        time...(time + Double(area.height / pixelsPerScoreSecond))
    }

    /// y of a time point (piecewise time) at the current position `time`.
    public func y(forSeconds seconds: Double, at time: Double) -> CGFloat {
        hitLineY - CGFloat(seconds - time) * pixelsPerScoreSecond
    }

    /// Piece time at a y-position (inverse of `y(forSeconds:at:)`).
    public func seconds(forY y: CGFloat, at time: Double) -> Double {
        time + Double((hitLineY - y) / pixelsPerScoreSecond)
    }

    /// Horizontal lane of a key: white keys slightly narrower than the key, black ones as wide as the black
    /// key — so neighboring notes can always be told apart.
    public func lane(midi: Int) -> (minX: CGFloat, width: CGFloat)? {
        guard let f = keyboard.frame(midi: midi) else { return nil }
        if KeyboardRange.isBlackKey(midi) {
            return (f.minX + horizontalInset, max(1, f.width - 2 * horizontalInset))
        }
        let w = max(1, min(f.width, keyboard.blackKeyWidth * 1.25) - 2 * horizontalInset)
        return (f.midX - w / 2, w)
    }

    /// Unclipped rectangle of a note (`nil` if the key is not in the range).
    public func rect(for note: TimelineNote, at time: Double) -> CGRect? {
        guard let lane = lane(midi: note.midi) else { return nil }
        let bottom = y(forSeconds: note.onsetSeconds, at: time)
        let height = max(minimumNoteHeight, CGFloat(max(0, note.durationSeconds)) * pixelsPerScoreSecond)
        return CGRect(x: lane.minX, y: bottom - height, width: lane.width, height: height)
    }

    /// All (even partially) visible notes at position `time`, from bottom to top. Notes outside the keyboard
    /// range are omitted; the arrangement (octave shifts) is handled by MusicCore.
    public func visibleNotes(at time: Double) -> [FallingNoteRect] {
        let window = visibleWindow(at: time)
        let minHeightSeconds = Double(minimumNoteHeight / pixelsPerScoreSecond)
        let earliest = time - max(maxDuration, minHeightSeconds)
        var lo = 0
        var hi = notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if notes[mid].onsetSeconds < earliest { lo = mid + 1 } else { hi = mid }
        }
        var out: [FallingNoteRect] = []
        var i = lo
        while i < notes.count, notes[i].onsetSeconds <= window.upperBound {
            let n = notes[i]
            i += 1
            guard let full = rect(for: n, at: time) else { continue }
            let clipped = full.intersection(area)
            guard !clipped.isNull, clipped.height > 0 else { continue }
            let sounding = n.onsetSeconds <= time && time < n.onsetSeconds + n.durationSeconds
            out.append(FallingNoteRect(id: n.id, midi: n.midi, eventID: n.eventID, hand: n.hand, finger: n.finger,
                                       isBlackKey: KeyboardRange.isBlackKey(n.midi), frame: clipped,
                                       fullFrame: full, isSounding: sounding))
        }
        return out
    }

    /// Tactile start points in the visible window (only with timeline in the initializer).
    public func measureLines(at time: Double) -> [FallingGridLine] {
        let window = visibleWindow(at: time)
        return measureStarts.filter { window.contains($0.seconds) }.map {
            FallingGridLine(y: y(forSeconds: $0.seconds, at: time), measureIndex: $0.index, measureNumber: $0.number)
        }
    }
}
