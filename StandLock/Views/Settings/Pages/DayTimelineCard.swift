import SwiftUI
import Charts
import StandLockCore

/// Today as rows of bars: work stretches, finished breaks, skips, time away, pauses. Below it a
/// text list of the day's breaks, which is also what VoiceOver users get on macOS 13.
struct DayTimelineCard: View {
    let timeline: DayTimeline
    let day: Date
    /// Today's schedule hours; the axis starts and ends there, widened to cover every mark.
    let scheduleHours: DateInterval?
    let hasLog: Bool
    /// When the stretch figures start; later than the start of today on the upgrade day.
    let stretchStart: Date?
    @Environment(\.locale) private var locale

    var body: some View {
        StatisticsCard("Today's Timeline", note: "Your day hour by hour: work, breaks, skips, time away and pauses.") {
            if hasLog {
                let domain = chartDomain
                chart(domain: domain)
                breakList
                if let stretchStart, stretchStart > day {
                    StatisticsStateLine(Text("Stretch figures start at \(StatisticsFormat.time(stretchStart, locale: locale)) today."))
                }
            } else {
                StatisticsStateLine(Text("No history yet. It fills in as you take breaks."))
            }
        }
    }

    // MARK: - Chart

    private func chart(domain: DateInterval) -> some View {
        let segments = Self.segments(of: timeline, in: domain, minimumWidth: domain.duration / 120)
        let rows = TimelineRow.allCases.map { $0.plotName(locale: locale) }
        return Chart(segments) { segment in
            BarMark(
                xStart: .value(PlotLabel.start, segment.start),
                xEnd: .value(PlotLabel.end, segment.drawEnd),
                y: .value(PlotLabel.row, segment.row.plotName(locale: locale)),
                height: 14
            )
            .foregroundStyle(segment.row.color)
            .accessibilityLabel(Text(segment.row.title))
            .accessibilityValue(spoken(segment))
        }
        .chartLegend(.hidden)
        // Room for the last hour label, which would overflow the plot's right edge.
        .chartPlotStyle { $0.padding(.trailing, 36) }
        .chartXScale(domain: domain.start...domain.end)
        .chartYScale(domain: rows)
        .chartXAxis {
            AxisMarks(preset: .aligned, values: .stride(by: .hour, count: Self.hourStep(for: domain))) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.hour().minute().locale(locale))
            }
        }
        .chartYAxis {
            AxisMarks(preset: .extended, position: .leading, values: rows) { value in
                AxisValueLabel {
                    if let name = value.as(String.self) { Text(verbatim: name) }
                }
            }
        }
        .frame(height: CGFloat(rows.count) * 24 + 26)
    }

    private func spoken(_ segment: TimelineSegment) -> Text {
        let start = StatisticsFormat.time(segment.start, locale: locale)
        if segment.isInstant { return Text("At \(start)") }
        return Text("From \(start) to \(StatisticsFormat.time(segment.end, locale: locale))")
    }

    /// Full day, or the schedule hours widened to hold every mark, to whole hours.
    private var chartDomain: DateInterval {
        let calendar = Calendar.current
        let full = calendar.dateInterval(of: .day, for: day) ?? DateInterval(start: day, duration: 86_400)
        guard let hours = scheduleHours else { return full }
        let marks = Self.segments(of: timeline, in: full, minimumWidth: 0)
        let lowest = min(hours.start, marks.map(\.start).min() ?? hours.start)
        let highest = max(hours.end, marks.map(\.end).max() ?? hours.end)
        let lower = calendar.dateInterval(of: .hour, for: lowest)?.start ?? lowest
        var upper = highest
        if let hour = calendar.dateInterval(of: .hour, for: highest), hour.start < highest { upper = hour.end }
        let clampedLower = max(full.start, lower)
        let clampedUpper = min(full.end, upper)
        return DateInterval(start: clampedLower, end: max(clampedLower.addingTimeInterval(3_600), clampedUpper))
    }

    private static func hourStep(for domain: DateInterval) -> Int {
        let hours = domain.duration / 3_600
        return hours <= 8 ? 1 : hours <= 14 ? 2 : hours <= 20 ? 3 : 4
    }

    // MARK: - Segments

    static func segments(of timeline: DayTimeline, in domain: DateInterval, minimumWidth: TimeInterval) -> [TimelineSegment] {
        var result: [TimelineSegment] = []
        func add(_ row: TimelineRow, _ start: Date, _ end: Date) {
            guard end >= domain.start, start <= domain.end else { return }
            let clippedStart = max(start, domain.start)
            let clippedEnd = min(max(end, clippedStart), domain.end)
            result.append(TimelineSegment(
                id: result.count, row: row, start: clippedStart, end: clippedEnd,
                drawEnd: max(clippedEnd, clippedStart.addingTimeInterval(minimumWidth))
            ))
        }
        for interval in timeline.stretches { add(.stretch, interval.start, interval.end) }
        for interval in timeline.away { add(.away, interval.start, interval.end) }
        for interval in timeline.paused { add(.paused, interval.start, interval.end) }
        for item in timeline.breaks {
            switch item.outcome {
            case .completed:
                guard let end = item.restEnd else { continue }
                // An idle credit is a point: the idle length is not logged.
                add(.rest, item.via == .idleCredit ? end : min(item.shownAt ?? end, end), end)
            case .skipped, .escaped:
                guard item.via != .screenSharingSkip else { continue }
                let moment = item.shownAt ?? item.dueAt
                add(.skipped, moment, moment)
            default:
                continue
            }
        }
        return result
    }

    // MARK: - Text list

    private var breakList: some View {
        let items = timeline.breaks.sorted { ($0.shownAt ?? $0.dueAt) < ($1.shownAt ?? $1.dueAt) }
        return Group {
            if items.isEmpty {
                StatisticsStateLine(Text("No breaks yet today."))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(items, id: \.id) { item in
                        (Text(verbatim: StatisticsFormat.time(item.shownAt ?? item.dueAt, locale: locale) + " ") + Text(Self.outcomeTitle(item)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private static func outcomeTitle(_ item: LoggedBreak) -> LocalizedStringKey {
        switch item.outcome {
        case .completed: "Completed"
        case .skipped, .escaped: "Skipped"
        case .postponed: "Postponed"
        default: "Missed"
        }
    }
}

enum TimelineRow: String, CaseIterable {
    case stretch, rest, skipped, away, paused

    /// The plot category is also what VoiceOver reads for a row with several marks, so it is localized.
    func plotName(locale: Locale) -> String {
        switch self {
        case .stretch: String(localized: LocalizedStringResource("Working", locale: locale))
        case .rest: String(localized: LocalizedStringResource("Break", locale: locale))
        case .skipped: String(localized: LocalizedStringResource("Skipped", locale: locale))
        case .away: String(localized: LocalizedStringResource("Away", locale: locale))
        case .paused: String(localized: LocalizedStringResource("Paused", locale: locale))
        }
    }

    /// Literals, so the catalog extraction sees them.
    var title: LocalizedStringKey {
        switch self {
        case .stretch: "Working"
        case .rest: "Break"
        case .skipped: "Skipped"
        case .away: "Away"
        case .paused: "Paused"
        }
    }

    var color: Color {
        switch self {
        case .stretch: .blue
        case .rest: .green
        case .skipped: .orange
        case .away: .gray
        case .paused: .purple
        }
    }
}

struct TimelineSegment: Identifiable {
    let id: Int
    let row: TimelineRow
    let start: Date
    let end: Date
    /// `end`, pushed out to a width a mark can show.
    let drawEnd: Date

    var isInstant: Bool { end == start }
}
