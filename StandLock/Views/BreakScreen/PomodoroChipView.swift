import SwiftUI
import StandLockCore

/// Marks a Pomodoro break beside `LevelPill`: the same metrics, outline only, a `timer` glyph
/// in place of the dot.
struct PomodoroChipView: View {
    let chip: PomodoroChip
    let palette: BreakPalette
    @EnvironmentObject private var languageStore: LanguageStore
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "timer")
                .font(.system(size: 10, weight: .semibold))
            Text(text.uppercased(with: locale))
                .font(BreakTypography.label(size: 11, weight: .semibold))
                .tracking(3.08)
        }
        .foregroundStyle(palette.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .overlay(
            Capsule()
                .strokeBorder(palette.accent.opacity(0.6), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(spokenLabel)
    }

    private var text: String {
        if chip.fromSchedule { return languageStore.string("Eye break") }
        let detail = if chip.isEyeBreak {
            languageStore.string("Eye break")
        } else if chip.isFocus {
            languageStore.string("Focus \(chip.round)/\(chip.rounds)")
        } else if chip.isLong {
            languageStore.string("Long break")
        } else {
            "\(chip.round)/\(chip.rounds)"
        }
        return languageStore.string("Pomodoro") + " · " + detail
    }

    private var spokenLabel: String {
        if chip.fromSchedule { return languageStore.string("Eye break") }
        if chip.isEyeBreak { return languageStore.string("Pomodoro, eye break") }
        if chip.isFocus { return languageStore.string("Pomodoro, focus \(chip.round) of \(chip.rounds)") }
        return chip.isLong
            ? languageStore.string("Pomodoro, long break")
            : languageStore.string("Pomodoro, round \(chip.round) of \(chip.rounds)")
    }
}
