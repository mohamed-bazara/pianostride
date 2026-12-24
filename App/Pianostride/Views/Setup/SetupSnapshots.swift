import Foundation
import Persistence
import Recognition
import SwiftUI

/// Snapshot scenes of this section for tools/snapshot-ui.sh (light/dark mode visibility check). Note:
/// ImageRenderer does not render ScrollView/NSView content – in snapshot mode (`@Environment(\.isSnapshot)`)
/// static variants are shown.
extension SnapshotRunner {
    static var setupScenes: [Scene] {
        let sample = CalibrationService.sample()
        return [
            Scene(name: "setup-overview", section: .setup, view: AnyView(TopAligned { SetupView() })),
            Scene(name: "setup-assistant-key", section: .setup,
                  view: AnyView(TopAligned { KeyboardAssistantView(initialStep: 5) })),
            Scene(name: "setup-listening-test", section: .setup,
                  view: AnyView(TopAligned { Page(title: "Keyboard Assistant", subtitle: "Listening Test") { HearingTestPanel(calibration: .sample(transposedMiddleC: true)) } })),
            Scene(name: "setup-calibration", section: .setup,
                  view: AnyView(TopAligned { AudioCalibrationView(calibration: sample, sampleLevel: (rms: -30, peak: -16)) })),
            Scene(name: "setup-diagnostics-report", section: .setup, view: AnyView(TopAligned { DiagnoseView(service: .sample()) })),
            Scene(name: "setup-diagnostics-session", section: .setup, view: AnyView(TopAligned { DiagnoseView(service: .sampleRestored()) })),
            Scene(name: "setup-diagnostics-sessions", section: .setup, view: AnyView(DiagnoseSessionsSnapshot(service: .sampleRestored()))),
            Scene(name: "setup-diagnostics-noises", section: .setup,
                  view: AnyView(TopAligned { DiagnoseView(service: .sampleNoiseRecording()) })),
            // "Who is practicing today?" appears at the start in the entire window (profiles of the example
            // data).
            Scene(name: "profile-picker", section: .today, view: AnyView(ProfilePickerView()), fullWindow: true),
            Scene(name: "onboarding-welcome", section: .today, view: AnyView(OnboardingSnapshot(step: .welcome))),
            Scene(name: "onboarding-input", section: .today, view: AnyView(OnboardingSnapshot(step: .input))),
            Scene(name: "onboarding-posture", section: .today, view: AnyView(OnboardingSnapshot(step: .posture))),
            Scene(name: "onboarding-start", section: .today, view: AnyView(OnboardingSnapshot(step: .start))),
        ]
    }
}

/// Align long pages at the top (otherwise they will protrude evenly at the top and bottom of the snapshot).
private struct TopAligned<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { geo in
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .clipped()
        }
    }
}

/// First-start sheet over a dimmed window (as it appears during the first start).
private struct OnboardingSnapshot: View {
    var step: OnboardingFlowView.Step

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
            OnboardingFlowView(initialStep: step)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline))
                .compositingGroup()
                .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension CalibrationService {
    /// Example values for snapshots – calculated using the actual estimators from synthetic signals, so that
    /// texts and judgments look exactly like they would from a real measurement. `transposedMiddleC`: middle
    /// C a half note too high (example of a tuned transposition).
    static func sample(transposedMiddleC: Bool = false) -> CalibrationService {
        let c = CalibrationService()
        let rate = 48_000.0
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func noise(_ n: Int, amp: Float) -> [Float] {
            (0..<n).map { _ in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return (Float(seed >> 40) / Float(1 << 24) * 2 - 1) * amp
            }
        }
        func tone(_ x: inout [Float], at start: Int, freq: Double, seconds: Double, amp: Float, partials: [Float]) {
            for i in 0..<Int(seconds * rate) where start + i < x.count {
                let t = Double(i) / rate
                var v: Float = 0
                for (k, a) in partials.enumerated() { v += a * Float(sin(2 * .pi * freq * Double(k + 1) * t)) }
                x[start + i] += amp * v * Float(exp(-2.5 * t))
            }
        }

        var estimator = NoiseFloorEstimator(sampleRate: rate)
        estimator.add(noise(Int(rate * 5), amp: 0.0022))
        c.noise = try? estimator.result()

        var playing = noise(Int(rate * 6), amp: 0.0022)
        for k in 0..<6 {
            tone(&playing, at: Int(Double(k) * rate), freq: [262, 330, 392, 131, 523, 196][k], seconds: 0.9,
                 amp: 0.12, partials: [1, 0.5, 0.25])
        }
        var check = LevelCheck(sampleRate: rate, noiseFloorDB: c.noise?.floorDB ?? -60)
        check.add(playing)
        c.level = try? check.result()

        var measurer = LatencyMeasurer(sampleRate: rate)
        var clicks = noise(Int(rate * 4.5), amp: 0.0022)
        for i in 0..<5 {
            let emitted = 0.4 + Double(i) * 0.7
            let delay = 0.038 + Double(i % 2) * 0.001
            tone(&clicks, at: Int((emitted + delay) * rate), freq: 2_000, seconds: 0.03, amp: 0.3, partials: [1])
            measurer.addEmission(hostTime: 1_000 + emitted)
        }
        measurer.addRecording(clicks, hostTime: 1_000)
        c.latency = measurer.measure()

        for (midi, cents, partials) in [(36, 1.5, [Float(0.05), 1, 0.7, 0.4, 0.2]), (60, 2.0, [1, 0.6, 0.3, 0.15]),
                                        (96, -1.0, [1, 0.3])] {
            let shift = transposedMiddleC && midi == 60 ? 1.0 : 0
            let freq = 440 * pow(2, (Double(midi - 69) + shift + cents / 100) / 12)
            var x = noise(Int(rate * 1.6), amp: 0.0022)
            tone(&x, at: Int(0.05 * rate), freq: freq, seconds: 1.5, amp: 0.2, partials: partials)
            c.tones[midi] = try? TuningEstimator.estimate(samples: x, sampleRate: rate, expectedMIDI: midi)
        }
        // Normal case under setup: Every measurement is already saved.
        c.markSavedForSnapshot(profile: CalibrationProfileRecord(
            inputDeviceUID: "BuiltInMicrophoneDevice", inputKind: .mic,
            noiseFloorDB: Double(c.noise?.recommendedTrackerFloorDB ?? -65), gainDB: c.level.map { Double($0.playingDB) },
            latencyMs: c.latency?.medianMs ?? 38, tuningCents: c.measuredTuningCents ?? 0,
            createdAt: Date(timeIntervalSince1970: 1_794_150_660), isActive: true),
            deviceName: "MacBook Air Microphone")
        return c
    }
}
