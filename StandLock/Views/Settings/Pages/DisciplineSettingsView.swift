import SwiftUI
import StandLockCore

struct DisciplineSettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    var body: some View {
        SettingsPageLayout("Discipline") {
            SettingsSection(
                "Daily skip limits",
                note: "Strict has no Skip button. To end a break early, hold Control, Option and Command together; the break screen shows for how long."
            ) {
                skipLimitRow(
                    "Gentle",
                    symbol: "hand.raised",
                    stepperLabel: "Gentle Daily Skip Limit",
                    level: .gentle,
                    value: $coordinator.preferences.gentleDailySkipLimit
                )

                SettingsRowDivider()

                skipLimitRow(
                    "Firm",
                    symbol: "timer",
                    stepperLabel: "Firm Daily Skip Limit",
                    level: .firm,
                    value: $coordinator.preferences.firmDailySkipLimit
                )
            }

            SettingsSection {
                SettingsToggleRow(
                    "Skipping a break does not buy extra work time",
                    symbol: "forward.end",
                    description: "When you skip a break, the next one keeps its time.",
                    detail: "When on, skipping a break does not move the next one. For example, with a break every 55 minutes, if you skip the 10:00 break, the next one still comes at 10:55. When off, the 55 minutes start again from when you skip: skip at 10:04 and the next break comes at 10:59.",
                    isOn: skipKeepsTheSlot
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Ask before Break now",
                    symbol: "cup.and.saucer",
                    description: "Also ask before Gentle and Firm breaks. Strict always asks.",
                    detail: "Break now in the menu bar starts your next break right away. Strict breaks always ask first, because you can't skip them. Turn this on to get the same question before Gentle and Firm breaks.",
                    isOn: $coordinator.preferences.confirmEveryBreakNow
                )
            }
        }
    }

    /// Inverted: on is the stricter choice, and the stored default stays `true`.
    private var skipKeepsTheSlot: Binding<Bool> {
        Binding(
            get: { !coordinator.preferences.resetIntervalOnSkip },
            set: { coordinator.preferences.resetIntervalOnSkip = !$0 }
        )
    }

    /// The number sits beside the stepper because Show help can hide the description.
    private func skipLimitRow(
        _ title: LocalizedStringKey,
        symbol: String,
        stepperLabel: LocalizedStringKey,
        level: DisciplineLevel,
        value: Binding<Int>
    ) -> some View {
        let limit = level.dailySkipLimit(preferences: coordinator.preferences)
        // Gentle has one step above the top number: no limit.
        let top = DisciplineLevel.maximumDailySkipLimit + (level == .gentle ? 1 : 0)
        let shown = limit.map { Text(verbatim: "\($0)") } ?? Text("No limit")
        let description: LocalizedStringKey = if let limit {
            "You can skip \(limit) breaks a day."
        } else {
            "You can skip every break. Your skips still show in Statistics."
        }
        let detail: LocalizedStringKey? = if let limit {
            "You can skip \(limit) breaks a day. After that the Skip button is gone until tomorrow, and only the emergency exit is left: hold Control, Option and Command for 30 seconds."
        } else {
            nil
        }
        // A settings file can carry a number above the range: the stepper counts down from the top.
        let stepped = Binding(get: { min(value.wrappedValue, top) }, set: { value.wrappedValue = $0 })
        return SettingsRow(title, symbol: symbol, description: description, detail: detail) {
            HStack(spacing: SettingsTokens.rowSpacing) {
                shown
                    .monospacedDigit()
                    .accessibilityHidden(true)
                Stepper(stepperLabel, value: stepped, in: 1...top)
                    .labelsHidden()
                    .accessibilityValue(shown)
            }
        }
    }
}
