import Foundation
import Testing
@testable import StandLockCore

@Suite("Problem report")
struct ProblemReportTests {
    /// 2026-12-23, a Wednesday, at `hour`:`minute` UTC.
    private static func time(_ hour: Int, _ minute: Int) -> Date {
        Date(timeIntervalSince1970: 1797984000 + TimeInterval(hour * 3600 + minute * 60))
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func report(state: NextBreakState = .noSchedules, preferences: AppPreferences = AppPreferences(),
                        schedules: [Schedule] = [], history: [HistoryEntry] = [], now: Date) -> String {
        let app = ProblemReport.AppFacts(
            version: "1.0", build: "1", system: "Version 27.0", architecture: "arm64", language: "en",
            isHomebrew: false, opensAtLogin: true, displays: 1,
            accessibility: "granted", inputMonitoring: "granted", calendar: "notGranted",
            launchedAt: now.addingTimeInterval(-60), lastUncleanExit: nil,
            idle: IdleReadings(kernel: 0, combined: 0, hid: 0)
        )
        return ProblemReport(
            app: app, state: state, today: BreakStatistics(date: now), pomodoro: nil,
            preferences: preferences, schedules: schedules, history: history, now: now, calendar: utc
        ).text
    }

    private func schedule(id: UUID = UUID(), name: String = "Work", interval: TimeInterval = 25 * 60,
                          cycle: [IntervalStep]? = nil) -> Schedule {
        Schedule(id: id, name: name, days: .everyDay,
                 windows: [TimeWindow(startHour: 9, startMinute: 0, endHour: 17, endMinute: 0)],
                 breakInterval: interval, breakDuration: 300, intervalCycle: cycle)
    }

    /// A new setting cannot be left out of the report without someone deciding it is personal.
    @Test func everyStoredFieldIsClassified() {
        func labels(_ value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.compactMap(\.label))
        }
        #expect(Set(ProblemReport.preferenceFields.map(\.name)) == labels(AppPreferences()))
        #expect(Set(ProblemReport.breakScreenFields.map(\.name)) == labels(BreakScreenPreferences()))
        #expect(Set(ProblemReport.pomodoroFields.map(\.name)) == labels(PomodoroConfiguration.standard))
        #expect(Set(ProblemReport.scheduleFields(now: Date(), calendar: .current).map(\.name)) == labels(schedule()))
    }

    /// Nothing the user typed, and no id, may end up in a public issue. The huge interval and date
    /// are values a file can hold: they must not trap.
    @Test func freeTextNeverReachesTheReport() {
        let now = Self.time(12, 0)
        let marker = "PRIVATE-MARKER"
        var preferences = AppPreferences(firmEscapePhrase: marker, selectedCalendarIdentifiers: [marker])
        preferences.breakScreen = BreakScreenPreferences(
            backgroundHex: marker, textHex: marker, message: marker, imageName: marker)
        let scheduleID = UUID(), breakID = UUID()
        let record = BreakRecord(
            id: breakID, slotAt: now, shownAt: Date(timeIntervalSinceReferenceDate: 1e300), endedAt: now,
            outcome: .completed, via: .timer, source: .schedule, scheduleID: scheduleID, level: .gentle,
            plannedDuration: 300)

        let text = report(
            preferences: preferences,
            schedules: [schedule(id: scheduleID, name: marker, interval: 1e300,
                                 cycle: [IntervalStep(duration: 600, label: marker)])],
            history: [.break(record)], now: now)

        #expect(text.contains("break 1, schedule 1"))
        #expect(!text.contains(marker))
        #expect(!text.contains(scheduleID.uuidString))
        #expect(!text.contains(breakID.uuidString))
    }

    /// Time left minus the interval would publish when the user starts work.
    @Test(arguments: [
        // Before the window: the slot is its start plus the interval.
        (time(8, 0), time(9, 25), "next break time not shown"),
        // Just after the window began, the same slot still gives the start away.
        (time(9, 3), time(9, 25), "next break time not shown"),
        (time(10, 0), time(10, 20), "next break in 20m 00s"),
    ])
    func timeLeftDoesNotShowTheHours(now: Date, next: Date, expected: String) {
        let text = report(state: .countingDown(to: next), schedules: [schedule()], now: now)
        #expect(text.contains("Now: counting down, \(expected)\n"))
    }

    /// A pause "until tomorrow" resumes at local midnight: the offset would give the time zone.
    @Test func aResumeAtMidnightIsLeftOut() {
        let text = report(history: [.resumed(Self.time(0, 0).addingTimeInterval(1)), .resumed(Self.time(11, 0))],
                          now: Self.time(12, 0))
        #expect(text.components(separatedBy: "resumed").count == 2)
        #expect(text.contains("-1h 00m 00s  resumed"))
    }
}
