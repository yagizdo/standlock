import Testing
@testable import StandLockCore

@Suite("Pomodoro auto-start decision")
struct PomodoroAutoStartTests {
    private func ask(
        startAtFirstInput: Bool = true, cover: PomodoroCover = .breaks, running: Bool = false,
        tallies: PomodoroTallies? = nil, onboardingDone: Bool = true
    ) -> Bool {
        PomodoroAutoStart.shouldStart(
            PomodoroConfiguration(focus: 60, shortBreak: 60, longBreak: 60, rounds: 1, cover: cover,
                                  startAtFirstInput: startAtFirstInput),
            sessionRunning: running, tallies: tallies, onboardingDone: onboardingDone
        )
    }

    @Test
    func startsOnlyWhenNothingRanToday() {
        #expect(ask())
        #expect(ask(tallies: PomodoroTallies()))
    }

    /// The last case: a session stopped earlier today must not come back at the next launch or unlock.
    @Test(arguments: [
        (false, PomodoroCover.breaks, false, nil, true),
        (true, PomodoroCover.focus, false, nil, true),
        (true, PomodoroCover.breaks, true, nil, true),
        (true, PomodoroCover.breaks, false, nil, false),
        (true, PomodoroCover.breaks, false, PomodoroTallies(sessionsAbandoned: 1), true),
    ] as [(Bool, PomodoroCover, Bool, PomodoroTallies?, Bool)])
    func refusals(
        startAtFirstInput: Bool, cover: PomodoroCover, running: Bool, tallies: PomodoroTallies?, onboardingDone: Bool
    ) {
        #expect(!ask(startAtFirstInput: startAtFirstInput, cover: cover, running: running, tallies: tallies,
                     onboardingDone: onboardingDone))
    }
}
