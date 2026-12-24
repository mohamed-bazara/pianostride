import SwiftUI

/// Calm banner for notices of the `HealthMonitor` (break, weekly load, “Something hurts”).
///
/// It hangs centrally above all areas (`RootView`) and in the exercise sheets (Player, Games, Lesson) - that
/// is, where it is actually being practiced: `.healthNoticeInset()`.
struct HealthNoticeBanner: View {
    var monitor: HealthMonitor
    @ReduceMotion private var reduceMotion

    var body: some View {
        Group {
            if let notice = monitor.notice {
                content(notice)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: monitor.notice)
    }

    private func content(_ notice: HealthMonitor.Notice) -> some View {
        let text = HealthMonitor.text(for: notice)
        let tint = notice == .pain ? Theme.wrong : Theme.rightHand
        return HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: text.symbol)
                .font(.system(size: 20))
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(text.title).font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                Text(text.body).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.ink).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Space.s) {
                    switch notice {
                    case .breakHint:
                        Button("Break Taken") { monitor.tookBreak() }.buttonStyle(.twPrimary)
                        Button("Remind Me in 10 Minutes") { monitor.snooze() }.buttonStyle(.twSecondary)
                    case .breakStrong:
                        Button("Break Taken") { monitor.tookBreak() }.buttonStyle(.twPrimary)
                        Button("Dismiss") { monitor.dismiss() }.buttonStyle(.twQuiet)
                    case .weeklyLoad:
                        Button("Got It") { monitor.dismiss() }.buttonStyle(.twSecondary)
                    case .pain:
                        Button("I'm Taking a Break") { monitor.tookBreak() }.buttonStyle(.twPrimary)
                        Button("Dismiss") { monitor.dismiss() }.buttonStyle(.twQuiet)
                    }
                }
                .controlSize(.small)
                .padding(.top, Theme.Space.xs)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.l)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(tint.opacity(0.25)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.title)
    }
}

/// “Something hurts” button: ends recording, playback and listening and shows a calm notice. Works in all
/// areas (`WorkshopCoordinator.stopForPain` and `HealthMonitor.painReported`), even if it is pressed in the
/// settings window.
struct PainButton: View {
    var monitor: HealthMonitor

    var body: some View {
        Button {
            monitor.reportPain()
        } label: {
            Label("Something Hurts", systemImage: "hand.raised")
        }
        .buttonStyle(.twSecondary)
        .help("Stops recording and playback and shows what helps now.")
        .accessibilityHint("Stops recording and playback and shows advice about taking a break and seeing a doctor.")
    }
}

/// Break reminder as a calm bar above the content. Only appears if there is a notice; the content then moves
/// down instead of being covered.
///
/// Why an overlay plus a measured distance instead of `safeAreaInset`? A `safeAreaInset` counts toward the
/// *minimum size* of the content. `NavigationSplitView` (and a sheet window) asks for this minimum size with
/// almost zero width – the wrapping notice text then reports a height of thousands of points. The whole
/// window layout became 3381 pt high (window 820 pt) and was shifted: sidebar empty, content displaced, no
/// click landed anymore. An overlay never affects the size; the distance at the top is a fixed number
/// measured at the real width (`HealthNoticeLayout`).
private struct HealthNoticeInset: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var bannerHeight: CGFloat = 0

    func body(content: Content) -> some View {
        let health = model.workshop.health
        let showing = health.notice != nil
        content
            .safeAreaPadding(.top, HealthNoticeLayout.topPadding(showing: showing, measured: bannerHeight))
            .overlay(alignment: .top) {
                if showing {
                    HealthNoticeBanner(monitor: health)
                        .frame(maxWidth: Theme.contentMaxWidth)
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.vertical, Theme.Space.m)
                        .frame(maxWidth: .infinity)
                        .background(Theme.Palette.page)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bannerHeight = $0 }
                }
            }
    }
}

/// Spacing for the content below the note: measured height, but never more than half a screen (a tab when
/// measuring must not make the side unusable).
enum HealthNoticeLayout {
    static let maxTopPadding: CGFloat = 360

    static func topPadding(showing: Bool, measured: CGFloat) -> CGFloat {
        guard showing, measured.isFinite, measured > 0 else { return 0 }
        return min(measured, maxTopPadding)
    }
}

extension View {
    /// Displays pause indicator, weekly load, and "Something hurts" over this content (main window, exercise
    /// sheets). Requires `AppModel` in the environment.
    func healthNoticeInset() -> some View { modifier(HealthNoticeInset()) }
}
