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

    /// A session stopped earlier today must not come back at the next launch or unlock.
    @Test
    func aSessionThatRanTodayBlocksIt() {
        #expect(!ask(tallies: PomodoroTallies(sessionsAbandoned: 1)))
    }

    @Test(arguments: [
        (false, PomodoroCover.breaks, false, true),
        (true, PomodoroCover.focus, false, true),
        (true, PomodoroCover.breaks, true, true),
        (true, PomodoroCover.breaks, false, false),
    ])
    func refusals(startAtFirstInput: Bool, cover: PomodoroCover, running: Bool, onboardingDone: Bool) {
        #expect(!ask(startAtFirstInput: startAtFirstInput, cover: cover, running: running, onboardingDone: onboardingDone))
    }
}
