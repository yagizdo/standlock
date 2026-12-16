import SwiftUI
import StandLockCore

/// Starts a Pomodoro session or the next break now, or stops a session and skips its phase. One
/// pill tall in both states, so the panel keeps its height.
struct PomodoroRow: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var languageStore: LanguageStore
    @State private var isConfirmingBreakNow = false

    var body: some View {
        HStack(spacing: 5) {
            if coordinator.pomodoroStatus == nil {
                Button {
                    coordinator.startPomodoro()
                } label: {
                    MenuBarPillLabel("Start Pomodoro", symbol: "timer")
                }
                .buttonStyle(MenuBarPillStyle())

                breakNowButton
            } else {
                Button {
                    coordinator.stopPomodoro()
                } label: {
                    MenuBarPillLabel("Stop", symbol: "stop.fill")
                }
                .buttonStyle(MenuBarPillStyle())
                // The panel's Pause also stops breaks; the spoken name says which.
                .accessibilityLabel(Text("Stop Pomodoro"))

                Button {
                    coordinator.skipPomodoroPhase()
                } label: {
                    MenuBarPillLabel("Skip phase", symbol: "forward.frame")
                }
                .buttonStyle(MenuBarPillStyle())
            }
        }
        // Kit refuses all of them while a break is on screen; the overlay's own exits apply there.
        .disabled(coordinator.isBreakActive)
    }

    /// Pulls the armed schedule break forward (#155). Strict always asks first: its break cannot
    /// be skipped.
    private var breakNowButton: some View {
        let level = coordinator.breakNowLevel
        return Button {
            guard let level = coordinator.breakNowLevel else { return }
            if level == .strict || coordinator.preferences.confirmEveryBreakNow {
                isConfirmingBreakNow = true
            } else {
                coordinator.takeNextBreakNow()
            }
        } label: {
            MenuBarPillLabel("Break now", symbol: "cup.and.saucer")
        }
        .buttonStyle(MenuBarPillStyle())
        .disabled(level == nil)
        .popover(isPresented: $isConfirmingBreakNow, arrowEdge: .bottom) {
            // A popover is a new hosting root, so the language does not reach it otherwise.
            LocalizedRoot(store: languageStore) {
                PanelConfirmationView(
                    title: "Start your break now?",
                    message: level == .strict
                        ? "This is a Strict break, so there's no Skip button. To end it early, hold Control, Option and Command."
                        : "Your next break starts now. When it ends, a new work interval starts.",
                    confirmTitle: "Start Break",
                    confirmIsDefault: false,
                    cancel: { isConfirmingBreakNow = false },
                    confirm: {
                        isConfirmingBreakNow = false
                        coordinator.takeNextBreakNow()
                    }
                )
            }
        }
        // A break that starts under the question is not the one it asked about.
        .onChange(of: coordinator.isBreakActive) { active in
            if active { isConfirmingBreakNow = false }
        }
    }
}
