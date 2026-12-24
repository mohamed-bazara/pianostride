import Foundation

/// "Are you still there?" in lessons: notices when something last happened, and says when the question comes
/// and when the lesson is left without an answer.
///
/// Why? Anyone who leaves in the middle of a lesson has so far left it open—with the microphone running—until
/// someone turned it off. Now the app checks `idleSeconds` once without a strike; if it doesn’t get a
/// response in `countdownSeconds`, the lesson ends as if it hadn’t started.
///
/// Rules:
/// 1. Only counting continues as long as the lesson is truly waiting for the keys (`resume`); otherwise, the
///    timer pauses (`pause`), and the time before that does not count. What it means for the app to “wait” is
///    determined by the app itself: the step is listening, the microphone is on, there are no other sheets or
///    dialogues open, and the pianostride is active (active app). The timer is therefore paused in the
///    background; a new resting phase begins at the front.
/// 2. Every strike, a step change, and "Next" in the question start a new quiet phase (`activity`). An open
///    question disappears with that.
/// 3. The question comes up at most once during each rest period; your countdown begins when it appears—even
///    if a measure arrives late (the Mac's sleep state). Time never runs out without the question being
///    visible.
/// 4. It is finally over: The lesson is being left.
public struct IdleWatch: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// The lesson is not waiting for keys right now - nothing matters.
        case paused
        /// Silence counts; the question comes after `idleSeconds`.
        case watching
        /// Question is; full seconds until leaving (down from `countdownSeconds` to 1).
        case asking(secondsLeft: Int)
        /// No answer: Leave the lesson without evaluating anything.
        case expired
    }

    public let idleSeconds: Double
    public let countdownSeconds: Double
    /// Start of the current rest period; `nil` as long as the clock is resting.
    private var quietSince: Date?
    /// Since when has the question been asked (`nil`: no question).
    private var askedAt: Date?
    private var hasExpired = false

    public init(idleSeconds: Double = 10, countdownSeconds: Double = 10) {
        self.idleSeconds = idleSeconds
        self.countdownSeconds = countdownSeconds
    }

    /// The lesson is waiting for keys (again). If the clock is already running, nothing changes.
    public mutating func resume(now: Date) {
        guard !hasExpired, quietSince == nil else { return }
        quietSince = now
    }

    /// The lesson is not waiting for keys right now: nothing counts, an open question disappears.
    public mutating func pause() {
        guard !hasExpired else { return }
        quietSince = nil
        askedAt = nil
    }

    /// strike, step change, or "Continue": new resting phase. If the clock rests, it remains still.
    public mutating func activity(now: Date) {
        guard !hasExpired, quietSince != nil else { return }
        quietSince = now
        askedAt = nil
    }

    /// State at the time of `now`; asks the question or allows time to pass.
    public mutating func tick(now: Date) -> State {
        if hasExpired { return .expired }
        guard let quietSince else { return .paused }
        if let askedAt {
            let left = countdownSeconds - now.timeIntervalSince(askedAt)
            if left <= 0 {
                hasExpired = true
                return .expired
            }
            return .asking(secondsLeft: Int(left.rounded(.up)))
        }
        guard now.timeIntervalSince(quietSince) >= idleSeconds else { return .watching }
        askedAt = now
        return .asking(secondsLeft: Int(countdownSeconds.rounded(.up)))
    }
}
