import Foundation

/// A break as the analyses read it: every entry of one id folded into one. A postponed break that
/// comes back logs twice under one id (research 03, 2.3).
public struct LoggedBreak: Sendable, Equatable {
    public let id: UUID
    /// The first entry's slot, else its first showing, else its end. Break now keeps the slot it
    /// pulled forward, so it is due where that slot was.
    public let dueAt: Date
    /// The last entry's showing, else the earliest any entry of the id had.
    public let shownAt: Date?
    /// When the rest ended, for a completed break; nil otherwise.
    public let restEnd: Date?
    /// The outcome of the entry with the latest `endedAt`; `postponed` means due and unresolved.
    public let outcome: BreakRecord.Outcome
    public let via: BreakRecord.Via
    public let source: BreakRecord.Source

    /// A skip the user chose: screen sharing's "skip break" was the setting's choice (03, 2.12).
    /// Dropped and postponed are not skips.
    var isSkip: Bool {
        (outcome == .skipped || outcome == .escaped) && via != .screenSharingSkip
    }

    /// The time rested. Idle credit is a point at its end: the idle length is not logged (03, 2.4).
    var rest: DateInterval? {
        guard let restEnd else { return nil }
        if via == .idleCredit { return DateInterval(start: restEnd, end: restEnd) }
        return DateInterval(start: min(shownAt ?? restEnd, restEnd), end: restEnd)
    }
}

public struct DayTimeline: Sendable, Equatable {
    public let breaks: [LoggedBreak]
    public let away: [DateInterval]
    public let paused: [DateInterval]
    public let stretches: [DateInterval]
}

public struct StretchSummary: Sendable, Equatable {
    public let longest: TimeInterval?
    /// The lower middle of an even count: two durations are never averaged into one nobody worked.
    public let median: TimeInterval?
    public let count: Int
}

public struct HourBucket: Sendable, Equatable {
    public let hour: Int
    public var due: Int
    public var skipped: Int
}

public struct WeekSummary: Sendable, Equatable {
    /// Monday 00:00.
    public let start: Date
    public let completed: Int
    public let skipped: Int
    public let longestStretch: TimeInterval?
}

/// The Statistics analyses over the history log (`HistoryLogFile.entries(around:folder:)`).
/// Entries are read in file order, never sorted by date: a dropped or settled break carries a
/// late `endedAt` (03, section 3). Past days are judged by today's schedules, as streaks are.
public struct HistoryAnalysis: Sendable {
    /// One per id, in the order each id first appears. Groups with an unknown outcome or source
    /// (a newer build's) are left out.
    public let breaks: [LoggedBreak]
    let away: [DateInterval]
    let paused: [DateInterval]
    /// Pomodoro sessions that cover the breaks. A covered focus is work away from the Mac, so it
    /// is not time at the Mac.
    let coveredBreakSessions: [DateInterval]
    let notRunning: [DateInterval]
    let schedules: [Schedule]
    let calendar: Calendar
    let now: Date
    let dataStart: Date?

    /// Not a stretch: shorter than the shortest break interval (`recoverability.md`).
    static let minimumStretch: TimeInterval = 60

    /// `dataStart` is `HistoryLogFile.firstEntryDate(in:)`; nil means there is no log yet.
    public init(entries: [HistoryEntry], schedules: [Schedule], calendar: Calendar, now: Date, dataStart: Date?) {
        self.schedules = schedules
        self.calendar = calendar
        self.now = now
        self.dataStart = dataStart

        var groups: [UUID: [BreakRecord]] = [:]
        var order: [UUID] = []
        var away: [DateInterval] = []
        var paused: [DateInterval] = []
        var sessions: [DateInterval] = []
        var notRunning: [DateInterval] = []
        var openPause: (start: Date, until: Date)?
        var openSession: (start: Date, cover: PomodoroCover?)?
        var lastWritten: Date?
        var quitAt: Date?

        // A pause closes at its `until` at the latest: one that runs out during a coordinator
        // rebuild logs no `resumed`.
        func closePause(at end: Date) {
            guard let pause = openPause else { return }
            paused.append(.between(pause.start, min(pause.until, end)))
            openPause = nil
        }
        func closeSession(at end: Date) {
            guard let session = openSession else { return }
            if session.cover == .breaks { sessions.append(.between(session.start, end)) }
            openSession = nil
        }

        for entry in entries {
            switch entry {
            case .break(let record):
                if groups[record.id] == nil { order.append(record.id) }
                groups[record.id, default: []].append(record)
            case .away(let start, let end):
                away.append(.between(start, end))
            case .launched(let date):
                // Not running from the last thing the previous run wrote: a quit, or the last
                // entry before an unclean exit (03, 2.7). A rebuild's second start or pause is a
                // no-op, but a launch closes whatever the last run left open.
                closePause(at: date)
                closeSession(at: date)
                notRunning.append(.between(min(lastWritten ?? .distantPast, date), date))
                quitAt = nil
            case .quit(let date):
                closePause(at: date)
                closeSession(at: date)
                quitAt = date
            case .paused(let date, let until):
                if let pause = openPause, pause.until <= date { closePause(at: pause.until) }
                if openPause == nil { openPause = (date, until) }
            case .resumed(let date):
                closePause(at: date)
            case .pomodoroStarted(let date, let cover):
                if openSession == nil { openSession = (date, cover) }
            case .pomodoroEnded(let date):
                closeSession(at: date)
            case .unknown:
                continue
            }
            lastWritten = entry.writtenAt ?? lastWritten
        }
        closePause(at: .distantFuture)
        closeSession(at: now)
        if let quitAt { notRunning.append(.between(quitAt, .distantFuture)) }
        notRunning.append(.between(.distantPast, dataStart ?? .distantFuture))

        self.breaks = order.compactMap { id in Self.fold(groups[id] ?? []) }
        self.away = away
        self.paused = paused
        self.coveredBreakSessions = sessions
        self.notRunning = notRunning
    }

    private static func fold(_ records: [BreakRecord]) -> LoggedBreak? {
        guard let first = records.first,
              let last = records.max(by: { $0.endedAt < $1.endedAt }),
              last.outcome != .unknown, last.source != .unknown else { return nil }
        var restEnd: Date?
        if last.outcome == .completed {
            // Settled on the return from a lock: `endedAt` is the unlock; the away entry holds
            // the rest of that time (03, 2.2). A dropped break's `endedAt` is never a time.
            if last.via == .settledAfterAway, let shown = last.shownAt {
                restEnd = min(last.endedAt, shown.addingTimeInterval(last.plannedDuration))
            } else {
                restEnd = last.endedAt
            }
        }
        return LoggedBreak(
            id: first.id, dueAt: first.slotAt ?? first.shownAt ?? first.endedAt,
            shownAt: last.shownAt ?? records.compactMap(\.shownAt).min(),
            restEnd: restEnd, outcome: last.outcome, via: last.via, source: last.source
        )
    }

    /// Time at the Mac with no rest, inside `interval` and before `now`. Coverage is today's
    /// schedule windows of each day plus sessions that cover the breaks, while the app ran,
    /// minus time away and paused. Only a completed break ends a stretch: after a skip, escape,
    /// postpone or drop the user kept working (03, 2.3).
    public func stretches(in interval: DateInterval) -> [DateInterval] {
        let end = min(interval.end, now)
        guard interval.start < end else { return [] }
        let span = DateInterval(start: interval.start, end: end)
        let covered = (scheduleWindows(in: span) + coveredBreakSessions).normalized().intersecting([span])
        let gaps = notRunning + away + paused + breaks.compactMap(\.rest)
        return covered.subtracting(gaps).filter { $0.duration >= Self.minimumStretch }
    }

    public func stretchSummary(in interval: DateInterval) -> StretchSummary {
        let durations = stretches(in: interval).map(\.duration).sorted()
        return StretchSummary(
            longest: durations.last,
            median: durations.isEmpty ? nil : durations[(durations.count - 1) / 2],
            count: durations.count
        )
    }

    /// Everything clipped to the local day of `day`. A break belongs to the day it was due or
    /// first shown on.
    public func timeline(for day: Date) -> DayTimeline {
        guard let range = calendar.dateInterval(of: .day, for: day) else {
            return DayTimeline(breaks: [], away: [], paused: [], stretches: [])
        }
        return DayTimeline(
            breaks: breaks.filter { range.holds($0.dueAt) || $0.shownAt.map(range.holds) == true },
            away: away.normalized().intersecting([range]),
            paused: paused.normalized().intersecting([range]),
            stretches: stretches(in: range)
        )
    }

    /// 24 buckets, by the local hour a break was due. Schedule and Break now breaks only: a
    /// Pomodoro break has no due time and its own tallies. Every skip counts under its due hour,
    /// a menu bar skip too. On a fall-back day one hour happens twice and folds into one bucket.
    public func skipsByHour(in interval: DateInterval) -> [HourBucket] {
        var buckets = (0..<24).map { HourBucket(hour: $0, due: 0, skipped: 0) }
        for item in dueBreaks(in: interval) {
            let hour = calendar.component(.hour, from: item.dueAt)
            guard buckets.indices.contains(hour) else { continue }
            buckets[hour].due += 1
            if item.isSkip { buckets[hour].skipped += 1 }
        }
        return buckets
    }

    /// The last two whole Monday-Sunday weeks before `now`, Monday by the same rule as the
    /// Statistics grids, not `firstWeekday` (03, 2.11). A week is nil when the log began after
    /// its Monday or no break was due in it: a partial week must not read as a bad one.
    public func weeklyComparison() -> (current: WeekSummary?, previous: WeekSummary?) {
        let today = calendar.startOfDay(for: now)
        let sinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
        guard let thisWeek = calendar.date(byAdding: .day, value: -sinceMonday, to: today),
              let current = calendar.date(byAdding: .day, value: -7, to: thisWeek),
              let previous = calendar.date(byAdding: .day, value: -14, to: thisWeek) else { return (nil, nil) }
        return (week(from: current, to: thisWeek), week(from: previous, to: current))
    }

    private func week(from start: Date, to end: Date) -> WeekSummary? {
        guard let dataStart, dataStart <= start else { return nil }
        let range = DateInterval(start: start, end: end)
        let due = dueBreaks(in: range)
        guard !due.isEmpty else { return nil }
        return WeekSummary(
            start: start,
            completed: due.filter { $0.outcome == .completed }.count,
            skipped: due.filter(\.isSkip).count,
            longestStretch: stretchSummary(in: range).longest
        )
    }

    private func dueBreaks(in interval: DateInterval) -> [LoggedBreak] {
        breaks.filter { ($0.source == .schedule || $0.source == .breakNow) && interval.holds($0.dueAt) }
    }

    private func scheduleWindows(in span: DateInterval) -> [DateInterval] {
        var windows: [DateInterval] = []
        var day = calendar.startOfDay(for: span.start)
        while day < span.end, let next = calendar.dateInterval(of: .day, for: day)?.end {
            windows += schedules.flatMap { $0.activeIntervals(on: day, calendar: calendar) }
            day = next
        }
        return windows
    }
}

private extension HistoryEntry {
    /// About when the app wrote it: the latest date the entry holds.
    var writtenAt: Date? {
        switch self {
        case .break(let record): record.endedAt
        case .away(_, let end): end
        case .launched(let date), .quit(let date), .paused(let date, _), .resumed(let date),
             .pomodoroStarted(let date, _), .pomodoroEnded(let date): date
        case .unknown: nil
        }
    }
}

extension DateInterval {
    /// Never reversed: a later start gives an empty interval at it.
    static func between(_ start: Date, _ end: Date) -> DateInterval {
        DateInterval(start: start, end: max(start, end))
    }

    /// Half-open, unlike `contains`.
    func holds(_ date: Date) -> Bool { date >= start && date < end }
}

extension Array where Element == DateInterval {
    /// Sorted and merged. Empty intervals are dropped unless `keepingPoints`.
    func normalized(keepingPoints: Bool = false) -> [DateInterval] {
        var merged: [DateInterval] = []
        for item in sorted(by: { $0.start < $1.start }) where keepingPoints || item.duration > 0 {
            if let last = merged.last, item.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: Swift.max(last.end, item.end))
            } else {
                merged.append(item)
            }
        }
        return merged
    }

    /// Both normalized.
    func intersecting(_ other: [DateInterval]) -> [DateInterval] {
        var result: [DateInterval] = []
        var i = 0, j = 0
        while i < count, j < other.count {
            let start = Swift.max(self[i].start, other[j].start)
            let end = Swift.min(self[i].end, other[j].end)
            if start < end { result.append(DateInterval(start: start, end: end)) }
            if self[i].end < other[j].end { i += 1 } else { j += 1 }
        }
        return result
    }

    /// `self` normalized. A cut of no length (an idle credit) splits the piece it falls in.
    func subtracting(_ cuts: [DateInterval]) -> [DateInterval] {
        let cuts = cuts.normalized(keepingPoints: true)
        var result: [DateInterval] = []
        var first = 0
        for piece in self {
            while first < cuts.count, cuts[first].end <= piece.start { first += 1 }
            var start = piece.start
            var k = first
            while k < cuts.count, cuts[k].start < piece.end {
                if cuts[k].start > start { result.append(DateInterval(start: start, end: cuts[k].start)) }
                start = Swift.max(start, cuts[k].end)
                k += 1
            }
            if start < piece.end { result.append(DateInterval(start: start, end: piece.end)) }
        }
        return result
    }
}
