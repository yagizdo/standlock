import SwiftUI
import StandLockCore

struct PomodoroSettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    var body: some View {
        SettingsPageLayout("Pomodoro") {
            SettingsSection(note: "Start a session from the menu bar. Changes apply to the next session.") {
                SettingsRow("Cover the screen", symbol: "rectangle.inset.filled") {
                    Picker("Cover the screen", selection: cover) {
                        Text("During breaks").tag(PomodoroCover.breaks)
                        Text("During focus").tag(PomodoroCover.focus)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRowDivider()
                minutesRow("Focus length", symbol: "timer", value: \.focus,
                           in: PomodoroConfiguration.focusRange(for: coordinator.preferences.pomodoro.cover))
                SettingsRowDivider()
                minutesRow("Short break", symbol: "cup.and.saucer", value: \.shortBreak, in: PomodoroConfiguration.breakRange)
                SettingsRowDivider()
                minutesRow("Long break", symbol: "moon.zzz", value: \.longBreak, in: PomodoroConfiguration.breakRange)
                SettingsRowDivider()
                SettingsRow("Rounds", symbol: "repeat") {
                    stepper("Rounds", value: $coordinator.preferences.pomodoro.rounds, in: PomodoroConfiguration.roundsRange) {
                        Text(verbatim: "\($0)")
                    }
                }
                // A focus cover would cover the screen right after login, so it never starts by itself,
                // and the screen is already covered during its focus, so it has no eye breaks.
                if coordinator.preferences.pomodoro.cover == .breaks {
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Start Each Day Automatically",
                        symbol: "sunrise",
                        description: "Starts a session at your first keyboard or mouse use of the day.",
                        detail: "Starts one session a day, at the first key press or mouse move after the app opens, after you unlock the Mac, or after it wakes up. If you press Stop, no new session starts that day. Breaks use the level of your strictest schedule, as with a session you start yourself.",
                        isOn: $coordinator.preferences.pomodoro.startAtFirstInput
                    )
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Eye Breaks During Focus",
                        symbol: "eye",
                        description: "Shows a 20-second break to look away every 20 minutes of focus.",
                        detail: "Based on the 20-20-20 rule: every 20 minutes, look at something about 6 m (20 ft) away for 20 seconds. Eye breaks don't show up in your stats, and you can always skip one. They don't come in the last 2 minutes of a focus, during a call or screen sharing, or after a minute away from the Mac.",
                        isOn: $coordinator.preferences.pomodoro.eyeBreaks
                    )
                }
            }
        }
    }

    /// Through `setCover`, so a focus longer than the cover allows is pulled in with it.
    private var cover: Binding<PomodoroCover> {
        Binding(
            get: { coordinator.preferences.pomodoro.cover },
            set: { coordinator.preferences.pomodoro.setCover($0) }
        )
    }

    /// Stored in seconds, edited in whole minutes.
    private func minutesRow(
        _ title: LocalizedStringKey,
        symbol: String,
        value: WritableKeyPath<PomodoroConfiguration, TimeInterval>,
        in range: ClosedRange<Int>
    ) -> some View {
        let minutes = Binding<Int>(
            get: { Int(coordinator.preferences.pomodoro[keyPath: value] / 60) },
            set: { coordinator.preferences.pomodoro[keyPath: value] = TimeInterval($0 * 60) }
        )
        return SettingsRow(title, symbol: symbol) {
            stepper(title, value: minutes, in: range) { Text("\($0) min") }
        }
    }

    /// The value sits beside the stepper, as on the other pages.
    private func stepper(
        _ title: LocalizedStringKey,
        value: Binding<Int>,
        in range: ClosedRange<Int>,
        label: @escaping (Int) -> Text
    ) -> some View {
        HStack(spacing: SettingsTokens.rowSpacing) {
            label(value.wrappedValue)
                .monospacedDigit()
                .accessibilityHidden(true)
            Stepper(title, value: value, in: range)
                .labelsHidden()
                .accessibilityValue(label(value.wrappedValue))
        }
    }
}
