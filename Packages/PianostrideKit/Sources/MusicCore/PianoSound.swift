import Foundation

/// Key data about the included piano sound, which also works with modules without audio dependency
/// (recognition, practice): How long does an app sound sound after the microphone can no longer hear it?
public enum PianoSound {
    /// Audible release tail after release in seconds: Release of the sound bank “Pianostride Grand”
    /// (envelope curve 0.9 s, clearly audible ~0.6 s) plus subtle room decay (`AudioEngine.pianoReverb`). A
    /// constant for all self‑tone windows, so that sound and recognition match.
    public static let tailSeconds: Double = 0.9
}
