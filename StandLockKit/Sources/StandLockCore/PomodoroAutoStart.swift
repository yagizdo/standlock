import Foundation

/// Decides whether a Pomodoro session may start by itself at the user's first input of the day.
/// The app asks when it arms the wait and again when the input arrives: the setting, the cover
/// or the day can change in between.
public enum PomodoroAutoStart {
    /// One session a day: a session that ran today, stopped or finished, leaves a tally, so a
    /// Stop is the day's answer and a relaunch does not undo it. A focus cover is never started
    /// this way, because it would cover the screen right after login.
    public static func shouldStart(
        _ configuration: PomodoroConfiguration,
        sessionRunning: Bool,
        tallies: PomodoroTallies?,
        onboardingDone: Bool
    ) -> Bool {
        configuration.startAtFirstInput
            && configuration.cover == .breaks
            && !sessionRunning
            && tallies?.isEmpty != false
            && onboardingDone
    }
}
