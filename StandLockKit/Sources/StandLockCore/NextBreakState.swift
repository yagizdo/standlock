import Foundation

/// What the Settings sidebar and the menu bar panel say about the next break. The order is the
/// priority: a running break hides a pause, and a pause hides a deferral.
public enum NextBreakState: Equatable, Sendable {
    case breakActive
    case paused(until: Date)
    case deferred(DeferralReason)
    /// A break ended with nobody at the Mac: the next interval starts at their return.
    case waitingForUser
    case countingDown(to: Date)
    /// The next break is on a later calendar day: readers show its day and time, not a countdown.
    case laterDay(next: Date)
    case noSchedules
    case noActiveSchedules

    public init(
        isBreakActive: Bool,
        isPaused: Bool,
        pausedUntil: Date?,
        deferralReason: DeferralReason?,
        isWaitingForUser: Bool = false,
        nextBreakTime: Date?,
        hasSchedules: Bool,
        isSessionRunning: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        if isBreakActive {
            self = .breakActive
        } else if isPaused, let pausedUntil {
            self = .paused(until: pausedUntil)
        } else if let deferralReason {
            self = .deferred(deferralReason)
        } else if isWaitingForUser {
            self = .waitingForUser
        } else if let nextBreakTime {
            // A session's phase end is minutes away even when it falls after midnight.
            let isLaterDay = !isSessionRunning
                && calendar.startOfDay(for: nextBreakTime) > calendar.startOfDay(for: now)
            self = isLaterDay ? .laterDay(next: nextBreakTime) : .countingDown(to: nextBreakTime)
        } else if hasSchedules {
            self = .noActiveSchedules
        } else {
            self = .noSchedules
        }
    }
}
