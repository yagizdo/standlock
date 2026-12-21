import Foundation
import StandLockCore

/// Two weeks of the weekly comparison, from one analysis.
struct WeekPair: Sendable, Equatable {
    let current: WeekSummary?
    let previous: WeekSummary?
}

/// What the Statistics cards draw from the history log: values only, so a chart view never
/// holds the coordinator.
struct StatisticsLogResult: Sendable, Equatable {
    let period: StatsPeriod
    /// Start of the local day the Today cards describe.
    let day: Date
    /// When the log begins; nil with no log yet.
    let dataStart: Date?
    /// When stretch figures begin: the later of `dataStart` and the first launch of a build that
    /// logs pauses and Pomodoro sessions. Nil while that is unknown, which reads as collecting.
    let stretchStart: Date?
    let timeline: DayTimeline?
    let stretch: StretchSummary?
    /// Today's schedule hours, first start to last end; nil when no schedule runs today.
    let scheduleHours: DateInterval?
    let skipsByHour: [HourBucket]?
    /// Completed and skipped counts, from `dataStart`.
    let weekCounts: WeekPair?
    /// Longest stretch of the same weeks, from `stretchStart`. A nil week here with a present
    /// one in `weekCounts` is "collecting"; a present week with a nil `longestStretch` is
    /// "no stretch".
    let weekStretch: WeekPair?
}

/// Loads the log for the Statistics page. The file reads run on the history writer's queue and
/// the analyses in a nonisolated function, so nothing here touches the disk or walks the log on
/// the main actor. `load` returns at once; `result` arrives later.
@MainActor
final class StatisticsLogModel: ObservableObject {
    @Published private(set) var result: StatisticsLogResult?
    private var generation = 0

    /// `settle`: a break's counters change before its log entry is sent, so a reload that a
    /// counter change triggers waits a moment for the entry to reach the writer queue.
    func load(period: StatsPeriod, schedules: [Schedule], history: BreakHistory, log: HistoryLogWriter,
              settle: Bool = false) {
        generation += 1
        let current = generation
        let now = Date()
        let calendar = Calendar.current
        let periodStart = calendar.startOfDay(for: history.windowStart(for: period, referenceDate: now, calendar: calendar))
        let dayEnd = calendar.dateInterval(of: .day, for: now)?.end ?? now
        // Week also needs the two whole weeks before this one, for the comparison.
        let readStart = period == .week ? (calendar.date(byAdding: .day, value: -14, to: periodStart) ?? periodStart) : periodStart
        let lifecycleSince = UserDefaults.standard.object(forKey: HistoryLogWriter.lifecycleSinceKey) as? Date

        Task { [weak self] in
            if settle { try? await Task.sleep(for: .milliseconds(300)) }
            let log = await log.read(around: DateInterval(start: readStart, end: max(readStart, dayEnd)))
            let result = await Self.makeResult(
                period: period, entries: log.entries, firstEntry: log.firstEntry, lifecycleSince: lifecycleSince,
                schedules: schedules, calendar: calendar, now: now, periodStart: periodStart, dayEnd: dayEnd
            )
            guard let self, current == self.generation else { return }
            self.result = result
        }
    }

    /// `nonisolated`: a `Task` started in this class would otherwise run the analysis on the
    /// main actor. Not on the writer queue either: `flush()` at quit waits for that queue.
    nonisolated private static func makeResult(
        period: StatsPeriod, entries: [HistoryEntry], firstEntry: Date?, lifecycleSince: Date?,
        schedules: [Schedule], calendar: Calendar, now: Date, periodStart: Date, dayEnd: Date
    ) async -> StatisticsLogResult {
        let stretchStart = firstEntry.flatMap { first in lifecycleSince.map { max(first, $0) } }
        let counts = HistoryAnalysis(entries: entries, schedules: schedules, calendar: calendar, now: now, dataStart: firstEntry)
        let stretches = HistoryAnalysis(entries: entries, schedules: schedules, calendar: calendar, now: now, dataStart: stretchStart)
        let day = calendar.startOfDay(for: now)
        let span = DateInterval(start: periodStart, end: max(periodStart, dayEnd))

        switch period {
        case .today:
            return StatisticsLogResult(
                period: period, day: day, dataStart: firstEntry, stretchStart: stretchStart,
                timeline: stretches.timeline(for: now),
                stretch: stretches.stretchSummary(in: DateInterval(start: day, end: max(day, dayEnd))),
                scheduleHours: scheduleHours(of: schedules, on: now, calendar: calendar), skipsByHour: nil, weekCounts: nil, weekStretch: nil
            )
        case .week:
            let weeks = counts.weeklyComparison()
            let stretchWeeks = stretches.weeklyComparison()
            return StatisticsLogResult(
                period: period, day: day, dataStart: firstEntry, stretchStart: stretchStart,
                timeline: nil, stretch: nil, scheduleHours: nil, skipsByHour: counts.skipsByHour(in: span),
                weekCounts: WeekPair(current: weeks.current, previous: weeks.previous),
                weekStretch: WeekPair(current: stretchWeeks.current, previous: stretchWeeks.previous)
            )
        case .month, .year:
            return StatisticsLogResult(
                period: period, day: day, dataStart: firstEntry, stretchStart: stretchStart,
                timeline: nil, stretch: nil, scheduleHours: nil, skipsByHour: counts.skipsByHour(in: span),
                weekCounts: nil, weekStretch: nil
            )
        }
    }

    nonisolated private static func scheduleHours(of schedules: [Schedule], on day: Date, calendar: Calendar) -> DateInterval? {
        let windows = schedules.flatMap { $0.activeIntervals(on: day, calendar: calendar) }
        guard let start = windows.map(\.start).min(), let end = windows.map(\.end).max() else { return nil }
        return DateInterval(start: start, end: end)
    }
}
