import Foundation

public enum CoordinatorEvent: Sendable {
    case nextBreakScheduled(Date)
    case breakStarted(BreakEvent)
    case breakCompleted(BreakEvent)
    case breakSkipped(BreakEvent)
    case breakEscaped(BreakEvent)
    /// A lock or sleep took a schedule break off screen. Nothing is counted yet: the return
    /// sends `breakCompleted` when the time away covered the rest, or `breakStarted` again.
    case breakInterrupted(BreakEvent)
    case breakDeferred(DeferralReason, nextAttempt: Date)
    case schedulePaused(until: Date)
    case scheduleResumed
    /// True while a break that ended with nobody at the Mac waits for their return to arm the
    /// next one; false once anything ends that wait, armed or not.
    case waitingForUser(Bool)
    case statisticsUpdated(BreakStatistics)
    case breakCue(BreakCue)
    /// A session phase began or its end moved; nil when the session ended.
    case pomodoroChanged(PomodoroStatus?)
    /// A session ended because the time away crossed midnight; the app records it as abandoned
    /// on the day it started, as for a relaunch on a later day.
    case pomodoroDropped(PomodoroSession)
    /// An entry for the break history log, sent after the counting it records.
    case historyEntry(HistoryEntry)
}
