import SwiftUI

/// "Are you still there?" over a lesson (see `IdleWatch`): visible countdown, "Continue" and "Leave lesson".
///
/// Why a separate layer instead of `.alert`? A macOS alert retains its text when it appears and does not
/// count down visibly. And another sheet overlaying the lesson sheet would have to close itself first before
/// the lesson can be closed. The layer is located in the lesson sheet and disappears with it.
struct LessonIdleQuestion: View {
    var secondsLeft: Int
    var total: Int
    var onContinue: () -> Void
    var onLeave: () -> Void
    @ReduceMotion private var reduceMotion

    var body: some View {
        ZStack {
            // Clicks next to the question do not reach the lesson.
            Color.black.opacity(0.22)
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            VStack(spacing: Theme.Space.l) {
                countdown
                VStack(spacing: Theme.Space.s) {
                    Text("Are you still there?").font(Theme.Typo.title).foregroundStyle(Theme.Palette.ink)
                    Text("The app hasn't heard a key for a while. Without an answer, the lesson will be closed shortly and doesn't count – as if you had never started it.")
                        .font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Theme.Space.m) {
                    Button("Leave Lesson", action: onLeave)
                        .buttonStyle(.twSecondary)
                        .controlSize(.large)
                    Button(action: onContinue) {
                        Text("Continue").padding(.horizontal, Theme.Space.m)
                    }
                    .buttonStyle(.twPrimary)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .help("Continue lesson (↩)")
                }
            }
            .padding(Theme.Space.xxl)
            .frame(width: 440)
            .background(Theme.Palette.raised, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.Palette.line))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .transition(.opacity)
    }

    private var countdown: some View {
        let fraction = Double(secondsLeft) / Double(max(1, total))
        return ZStack {
            Circle().stroke(Theme.Palette.track, lineWidth: 6)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Theme.Palette.brand, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 0.9), value: secondsLeft)
            Text("\(secondsLeft)")
                .font(Theme.Typo.number(size: 32))
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
        }
        .frame(width: 80, height: 80)
        .accessibilityElement()
        .accessibilityLabel("\(secondsLeft) seconds left")
    }
}
