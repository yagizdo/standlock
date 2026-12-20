import Foundation
import Testing
@testable import StandLockCore

@Suite("History analysis")
struct HistoryAnalysisTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }()

    /// December 2026, Istanbul time. The 7th is a Monday.
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    static func span(_ day: Int, _ from: (Int, Int), _ to: (Int, Int)) -> DateInterval {
        DateInterval(start: at(day, from.0, from.1), end: at(day, to.0, to.1))
    }

    static let breakID = UUID(uuidString: "6F1C2E1A-0000-4000-8000-000000000001")!

    static func logged(
        slot: Date?, shown: Date?, ended: Date, _ outcome: BreakRecord.Outcome, _ via: BreakRecord.Via,
        source: BreakRecord.Source = .schedule, id: UUID = breakID
    ) -> HistoryEntry {
        .break(BreakRecord(id: id, slotAt: slot, shownAt: shown, endedAt: ended, outcome: outcome, via: via,
                           source: source, scheduleID: nil, level: .gentle, plannedDuration: 300))
    }

    static func monday(_ window: TimeWindow) -> Schedule {
        Schedule(name: "Work", days: .custom([.monday]), windows: [window], breakInterval: 3600, breakDuration: 300)
    }

    static let nineToFive = TimeWindow(startHour: 9, startMinute: 0, endHour: 17, endMinute: 0)

    static func analysis(_ entries: [HistoryEntry], schedules: [Schedule] = [monday(nineToFive)],
                         dataStart: Date? = at(7, 8), now: Date = at(8, 12)) -> HistoryAnalysis {
        HistoryAnalysis(entries: entries, schedules: schedules, calendar: calendar, now: now, dataStart: dataStart)
    }

    // MARK: Normalizing

    /// A postponed break that comes back logs twice under one id; read as two due breaks it
    /// doubles the denominator of every rate.
    @Test func postponedThenCompletedIsOneDueBreak() {
        let entries = [
            Self.logged(slot: Self.at(7, 10), shown: Self.at(7, 10), ended: Self.at(7, 10, 1), .postponed, .postpone),
            Self.logged(slot: Self.at(7, 10), shown: Self.at(7, 10, 6), ended: Self.at(7, 10, 11), .completed, .timer),
        ]
        #expect(Self.analysis(entries).breaks == [
            LoggedBreak(id: Self.breakID, dueAt: Self.at(7, 10), shownAt: Self.at(7, 10, 6), restEnd: Self.at(7, 10, 11),
                        outcome: .completed, via: .timer, source: .schedule),
        ])
    }

    static let windowCases: [(TimeWindow, [DateInterval])] = [
        (TimeWindow(startHour: 9, startMinute: 0, endHour: 17, endMinute: 0), [span(7, (9, 0), (17, 0))]),
        (TimeWindow(startHour: 22, startMinute: 0, endHour: 2, endMinute: 0),
         [span(7, (0, 0), (2, 0)), DateInterval(start: at(7, 22), end: at(8, 0))]),
    ]

    /// An overnight window counts on its own weekday for both parts, as the engine arms breaks;
    /// one that spills into Tuesday disagrees with it.
    @Test(arguments: windowCases)
    func overnightWindowStaysOnItsDay(window: TimeWindow, expected: [DateInterval]) {
        let schedule = Self.monday(window)
        #expect(schedule.activeIntervals(on: Self.at(7, 12), calendar: Self.calendar) == expected)
        #expect(schedule.activeIntervals(on: Self.at(8, 12), calendar: Self.calendar) == [])
    }

    // MARK: Stretches

    static let launch = HistoryEntry.launched(at(7, 8))

    static let stretchCases: [(String, [HistoryEntry], Date, [DateInterval])] = [
        ("completed break ends it", [launch, logged(slot: at(7, 10), shown: at(7, 10), ended: at(7, 10, 5), .completed, .timer)],
         at(7, 8), [span(7, (9, 0), (10, 0)), span(7, (10, 5), (17, 0))]),
        ("skip does not", [launch, logged(slot: at(7, 10), shown: at(7, 10), ended: at(7, 10, 1), .skipped, .overlaySkip)],
         at(7, 8), [span(7, (9, 0), (17, 0))]),
        ("pause", [launch, .paused(at(7, 12), until: at(7, 13, 30)), .resumed(at(7, 13))],
         at(7, 8), [span(7, (9, 0), (12, 0)), span(7, (13, 0), (17, 0))]),
        ("away", [launch, .away(start: at(7, 12), end: at(7, 12, 30))],
         at(7, 8), [span(7, (9, 0), (12, 0)), span(7, (12, 30), (17, 0))]),
        ("quit", [launch, .quit(at(7, 15))], at(7, 8), [span(7, (9, 0), (15, 0))]),
        ("covered focus", [launch, .pomodoroStarted(at(7, 18), cover: .focus), .pomodoroEnded(at(7, 19))],
         at(7, 8), [span(7, (9, 0), (17, 0))]),
        ("covered breaks", [launch, .pomodoroStarted(at(7, 18), cover: .breaks), .pomodoroEnded(at(7, 19))],
         at(7, 8), [span(7, (9, 0), (17, 0)), span(7, (18, 0), (19, 0))]),
        ("launched the day before", [.launched(at(6, 20))], at(6, 20), [span(7, (9, 0), (17, 0))]),
        ("pause ran out in a rebuild", [launch, .paused(at(7, 12), until: at(7, 12, 30))],
         at(7, 8), [span(7, (9, 0), (12, 0)), span(7, (12, 30), (17, 0))]),
    ]

    /// Each case: a pause, lock or quit read as work, a skip read as rest, a covered focus read as
    /// time at the Mac, a long-running app read as not running, or a pause a rebuild cut short
    /// left open.
    @Test(arguments: stretchCases)
    func stretchEndsOnlyAtRestAndGaps(_ name: String, entries: [HistoryEntry], dataStart: Date, expected: [DateInterval]) {
        let day = DateInterval(start: Self.at(7, 0), end: Self.at(8, 0))
        #expect(Self.analysis(entries, dataStart: dataStart).stretches(in: day) == expected)
    }

    // MARK: Skips and weeks

    static let skipCases: [(String, HistoryEntry, [HourBucket])] = [
        ("overlay skip", logged(slot: at(7, 10, 15), shown: at(7, 10, 15), ended: at(7, 10, 16), .skipped, .overlaySkip),
         [HourBucket(hour: 10, due: 1, skipped: 1)]),
        ("screen sharing", logged(slot: at(7, 10, 15), shown: nil, ended: at(7, 10, 15), .skipped, .screenSharingSkip),
         [HourBucket(hour: 10, due: 1, skipped: 0)]),
        ("dropped", logged(slot: at(7, 10, 15), shown: at(7, 10, 15), ended: at(7, 14), .dropped, .settledAfterAway),
         [HourBucket(hour: 10, due: 1, skipped: 0)]),
        ("break now", logged(slot: at(7, 11), shown: at(7, 10, 40), ended: at(7, 10, 45), .completed, .timer, source: .breakNow),
         [HourBucket(hour: 11, due: 1, skipped: 0)]),
        ("pomodoro", logged(slot: nil, shown: nil, ended: at(7, 10, 15), .skipped, .pomodoroSkipPhase, source: .pomodoro),
         []),
    ]

    /// A skip the user did not choose counted against them, or a Break now counted in the wrong
    /// hour, misplaces the bars.
    @Test(arguments: skipCases)
    func skipCountingRules(_ name: String, entry: HistoryEntry, expected: [HourBucket]) {
        let buckets = Self.analysis([Self.launch, entry]).skipsByHour(in: DateInterval(start: Self.at(7, 0), end: Self.at(8, 0)))
        #expect(buckets.count == 24)
        #expect(buckets.filter { $0.due > 0 } == expected)
    }

    /// A first week the log only partly covers would show as zeros and read as a bad week.
    @Test func weekWithoutDataIsNil() {
        let weekdays = Schedule(name: "Work", days: .weekdays, windows: [Self.nineToFive], breakInterval: 3600, breakDuration: 300)
        let entries = [
            HistoryEntry.launched(Self.at(2, 9)),
            Self.logged(slot: Self.at(3, 10), shown: Self.at(3, 10), ended: Self.at(3, 10, 5), .completed, .timer, id: UUID()),
            Self.logged(slot: Self.at(8, 10), shown: Self.at(8, 10), ended: Self.at(8, 10, 5), .completed, .timer, id: UUID()),
            Self.logged(slot: Self.at(9, 11), shown: Self.at(9, 11), ended: Self.at(9, 11, 1), .skipped, .overlaySkip, id: UUID()),
        ]
        let weeks = Self.analysis(entries, schedules: [weekdays], dataStart: Self.at(2, 9), now: Self.at(15, 12)).weeklyComparison()
        #expect(weeks.previous == nil)
        #expect(weeks.current == WeekSummary(start: Self.at(7, 0), completed: 1, skipped: 1, longestStretch: 8 * 3600))
    }
}
