import SwiftUI
import StandLockCore

struct StatisticsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.locale) private var locale
    @State private var selectedPeriod: StatsPeriod = .month
    @State private var cachedHeatmap: HeatmapData?
    @State private var cachedStats: AggregateStats = .empty
    @StateObject private var logModel = StatisticsLogModel()

    var body: some View {
        SettingsPageLayout(title: Text("Statistics"), accessory: { periodPicker }) {
            metricsGrid
            if !cachedStats.pomodoro.isEmpty {
                PomodoroStatsCard(tallies: cachedStats.pomodoro, formattedTime: formattedTime)
            }
            Group {
                switch selectedPeriod {
                case .today:
                    if let log = currentLog, let timeline = log.timeline {
                        DayTimelineCard(timeline: timeline, day: log.day, scheduleHours: log.scheduleHours,
                                        hasLog: log.dataStart != nil, stretchStart: log.stretchStart)
                        StretchCard(summary: log.stretch, day: log.day, stretchStart: log.stretchStart)
                    }
                case .week:
                    WeekCardsView(history: coordinator.breakHistory,
                                  activeDays: cachedStats.activeDays)
                    if let log = currentLog {
                        if let counts = log.weekCounts, let stretch = log.weekStretch {
                            WeekComparisonCard(counts: counts, stretch: stretch)
                        }
                        if let buckets = log.skipsByHour { SkipsByHourCard(buckets: buckets) }
                    }
                case .month:
                    MonthCalendarView(history: coordinator.breakHistory,
                                      activeDays: cachedStats.activeDays)
                    if let buckets = currentLog?.skipsByHour { SkipsByHourCard(buckets: buckets) }
                case .year:
                    if let heatmap = cachedHeatmap {
                        YearHeatmapView(data: heatmap,
                                        activeDays: cachedStats.activeDays)
                    }
                    if let buckets = currentLog?.skipsByHour { SkipsByHourCard(buckets: buckets) }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: selectedPeriod)
        }
        .onAppear { rebuildCache() }
        .onChange(of: coordinator.breakHistory.revision) { _ in rebuildCache(settle: true) }
        .onChange(of: selectedPeriod) { _ in rebuildCache() }
        .task { await rebuildAtDayBoundary() }
    }

    /// Both caches are windowed on "now", so they go stale if the panel stays open across
    /// midnight -- nothing else invalidates them until the next break is recorded.
    private func rebuildAtDayBoundary() async {
        let calendar = Calendar.current
        let midnight = DateComponents(hour: 0, minute: 0, second: 0)

        while !Task.isCancelled {
            let now = Date()
            guard let nextDay = calendar.nextDate(after: now, matching: midnight,
                                                  matchingPolicy: .nextTime) else { return }
            try? await Task.sleep(for: .seconds(nextDay.timeIntervalSince(now) + 1))
            guard !Task.isCancelled else { return }
            rebuildCache()
        }
    }

    private func rebuildCache(settle: Bool = false) {
        let now = Date()
        // Only the year tab renders the heatmap and building it walks 365 days. The previous
        // one is left in place rather than cleared so returning to the tab has nothing to
        // re-render from empty.
        if selectedPeriod == .year {
            cachedHeatmap = HeatmapData(history: coordinator.breakHistory, referenceDate: now, locale: locale)
        }
        cachedStats = coordinator.breakHistory.aggregateStats(for: selectedPeriod, referenceDate: now)
        // The log is read and analysed off the main actor; the result arrives later.
        logModel.load(period: selectedPeriod, schedules: coordinator.schedules,
                      history: coordinator.breakHistory, log: coordinator.historyLog, settle: settle)
    }

    /// The loaded log result, only while it belongs to the selected period.
    private var currentLog: StatisticsLogResult? {
        logModel.result.flatMap { $0.period == selectedPeriod ? $0 : nil }
    }

    private var periodPicker: some View {
        Picker("Period", selection: $selectedPeriod) {
            ForEach(StatsPeriod.allCases) { period in
                Text(LocalizedStringKey(period.rawValue)).tag(period)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var metricsGrid: some View {
        let s = cachedStats
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            StatCard(icon: "checkmark.circle", label: "Completed", value: "\(s.totalCompleted)", color: .green)
            StatCard(icon: "forward.end", label: "Skipped", value: "\(s.totalSkipped)", color: .orange)
            StatCard(icon: "chart.bar", label: "Completion", value: "\(Int(s.completionRate * 100))%", color: .blue)
            StatCard(icon: "flame", label: "Streak", value: "\(s.currentStreak)d", color: .red)
            StatCard(icon: "trophy", label: "Best Streak", value: "\(s.bestStreak)d", color: .purple)
            StatCard(icon: "clock", label: "Break Time", value: formattedTime(s.totalBreakTime), color: .cyan)
        }
    }

    private func formattedTime(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds) / 3600
        let minutes = (Int(seconds) % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }
}

// MARK: - Pomodoro Card

/// The period's Pomodoro numbers, shown only when a session ran in it.
private struct PomodoroStatsCard: View {
    let tallies: PomodoroTallies
    let formattedTime: (TimeInterval) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pomodoro").font(.subheadline).fontWeight(.semibold)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                StatCard(icon: "timer", label: "Focus time", value: formattedTime(tallies.focusSeconds), color: .orange)
                StatCard(icon: "repeat", label: "Rounds", value: "\(tallies.rounds)", color: .blue)
                StatCard(icon: "flag.checkered", label: "Finished", value: "\(tallies.sessionsFinished)", color: .green)
                StatCard(icon: "stop.circle", label: "Unfinished", value: "\(tallies.sessionsAbandoned)", color: .secondary)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Heatmap Color

private func heatmapColor(count: Int, maxCount: Int) -> Color {
    guard maxCount > 0, count > 0 else {
        return Color(.systemGray).opacity(0.15)
    }
    let ratio = Double(count) / Double(maxCount)
    switch ratio {
    case ..<0.25: return .green.opacity(0.3)
    case ..<0.50: return .green.opacity(0.5)
    case ..<0.75: return .green.opacity(0.7)
    default:      return .green.opacity(1.0)
    }
}

// MARK: - Year Heatmap View

private struct YearHeatmapView: View {
    let data: HeatmapData
    @Environment(\.locale) private var locale
    let activeDays: Int

    private let cellSize: CGFloat = 11
    private let cellSpacing: CGFloat = 3
    private let labelWidth: CGFloat = 28

    private var gridWidth: CGFloat {
        CGFloat(data.weeks.count) * (cellSize + cellSpacing) - cellSpacing
    }

    private var gridHeight: CGFloat {
        7 * (cellSize + cellSpacing) - cellSpacing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Break Activity").font(.subheadline).fontWeight(.semibold)
                Spacer()
                Text("\(activeDays) days with breaks")
                    .font(.caption).foregroundStyle(.secondary)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        monthLabelsRow
                        HStack(alignment: .top, spacing: 0) {
                            dayLabelsColumn
                            canvas
                            Color.clear.frame(width: 1, height: 1).id("heatmap-end")
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo("heatmap-end", anchor: .trailing)
                }
            }

            legendRow
        }
        .padding(16)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    private var canvas: some View {
        Canvas { context, _ in
            for col in 0..<data.weeks.count {
                for row in 0..<7 {
                    let x = CGFloat(col) * (cellSize + cellSpacing)
                    let y = CGFloat(row) * (cellSize + cellSpacing)
                    let rect = CGRect(x: x, y: y, width: cellSize, height: cellSize)
                    let path = Path(roundedRect: rect, cornerRadius: 2)

                    if let day = data.weeks[col][row] {
                        let color = heatmapColor(count: day.breakCount, maxCount: data.maxCount)
                        context.fill(path, with: .color(color))
                        if day.dateKey == data.todayKey {
                            context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
                        }
                    }
                }
            }
        }
        .frame(width: gridWidth, height: gridHeight)
    }

    private var monthLabelsRow: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: labelWidth, height: 12)
            ForEach(0..<data.weeks.count, id: \.self) { col in
                if let label = data.monthLabels[col] {
                    Text(label)
                        .font(.caption2)
                        .fixedSize()
                        .foregroundStyle(.secondary)
                        .frame(width: cellSize + cellSpacing, alignment: .leading)
                } else {
                    Color.clear.frame(width: cellSize + cellSpacing, height: 12)
                }
            }
        }
    }

    private var dayLabelsColumn: some View {
        VStack(spacing: cellSpacing) {
            ForEach(0..<7, id: \.self) { row in
                if row == 0 || row == 2 || row == 4 {
                    Text(WeekdaySymbols(locale: locale).mondayFirst[row])
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                        .frame(width: labelWidth, height: cellSize, alignment: .trailing)
                } else {
                    Color.clear.frame(width: labelWidth, height: cellSize)
                }
            }
        }
    }

    private var legendRow: some View {
        HStack(spacing: 3) {
            Spacer()
            Text("Less").font(.system(size: 10)).foregroundStyle(.secondary)
            ForEach([0.15, 0.3, 0.5, 0.7, 1.0], id: \.self) { opacity in
                RoundedRectangle(cornerRadius: 2)
                    .fill(opacity == 0.15 ? Color(.systemGray).opacity(0.15) : .green.opacity(opacity))
                    .frame(width: cellSize, height: cellSize)
            }
            Text("More").font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Month Calendar View

private struct MonthCalendarView: View {
    let history: BreakHistory
    @Environment(\.locale) private var locale
    let activeDays: Int

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let calendar = Calendar.current
        let now = Date()
        let components = calendar.dateComponents([.year, .month], from: now)
        let monthStart = calendar.date(from: components)!
        let daysInMonth = calendar.range(of: .day, in: .month, for: monthStart)!.count
        let firstWeekday = calendar.component(.weekday, from: monthStart)
        let offset = (firstWeekday + 5) % 7
        let todayKey = DailyBreakRecord.dateKey(from: now)
        let maxCount = maxBreakCount(calendar: calendar, monthStart: monthStart, daysInMonth: daysInMonth)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(monthYearString(from: now)).font(.subheadline).fontWeight(.semibold)
                Spacer()
                Text("\(activeDays) days with breaks")
                    .font(.caption).foregroundStyle(.secondary)
            }

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(WeekdaySymbols(locale: locale).mondayFirst, id: \.self) { name in
                    Text(name)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                // Negative IDs keep leading blanks from colliding with the 1...daysInMonth cells
                // that share this grid's ID space.
                ForEach(-offset..<0, id: \.self) { _ in
                    Color.clear.frame(height: 44)
                }

                ForEach(1...daysInMonth, id: \.self) { day in
                    let date = calendar.date(byAdding: .day, value: day - 1, to: monthStart)!
                    let key = DailyBreakRecord.dateKey(from: date)
                    let count = history.record(for: key)?.breaksCompleted ?? 0
                    let isToday = key == todayKey

                    VStack(spacing: 2) {
                        Text("\(day)").font(.caption)
                        if count > 0 {
                            Text("\(count)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(heatmapColor(count: count, maxCount: maxCount))
                    )
                    .overlay {
                        if isToday {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.accentColor, lineWidth: 1.5)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    private func maxBreakCount(calendar: Calendar, monthStart: Date, daysInMonth: Int) -> Int {
        var result = 0
        for day in 0..<daysInMonth {
            let date = calendar.date(byAdding: .day, value: day, to: monthStart)!
            let count = history.record(for: DailyBreakRecord.dateKey(from: date))?.breaksCompleted ?? 0
            if count > result { result = count }
        }
        return result
    }

    private func monthYearString(from date: Date) -> String {
        date.formatted(.dateTime.month(.wide).year().locale(locale))
    }
}

// MARK: - Week Calendar View

private struct WeekCardsView: View {
    @Environment(\.locale) private var locale
    let history: BreakHistory
    let activeDays: Int

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let calendar = Calendar.current
        let now = Date()
        let todayWeekday = calendar.component(.weekday, from: now)
        let daysFromMonday = (todayWeekday - 2 + 7) % 7
        let monday = calendar.date(byAdding: .day, value: -daysFromMonday,
                                   to: calendar.startOfDay(for: now))!
        let todayKey = DailyBreakRecord.dateKey(from: now)

        let weekDates: [(day: Int, key: String, count: Int)] = (0..<7).map { i in
            let date = calendar.date(byAdding: .day, value: i, to: monday)!
            let key = DailyBreakRecord.dateKey(from: date)
            let count = history.record(for: key)?.breaksCompleted ?? 0
            return (day: calendar.component(.day, from: date), key: key, count: count)
        }
        let maxCount = weekDates.map(\.count).max() ?? 0

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("This Week").font(.subheadline).fontWeight(.semibold)
                Spacer()
                Text("\(activeDays) days with breaks")
                    .font(.caption).foregroundStyle(.secondary)
            }

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(WeekdaySymbols(locale: locale).mondayFirst, id: \.self) { name in
                    Text(name)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                ForEach(0..<7, id: \.self) { i in
                    let entry = weekDates[i]
                    let isToday = entry.key == todayKey

                    VStack(spacing: 2) {
                        Text("\(entry.day)").font(.caption)
                        if entry.count > 0 {
                            Text("\(entry.count)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(heatmapColor(count: entry.count, maxCount: maxCount))
                    )
                    .overlay {
                        if isToday {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.accentColor, lineWidth: 1.5)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }
}

// MARK: - Stat Card

private struct StatCard: View {
    let icon: String
    let label: LocalizedStringKey
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.caption2).accessibilityHidden(true)
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title2).fontWeight(.bold)
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Heatmap Data

private struct HeatmapData {
    struct HeatmapDay {
        let dateKey: String
        let breakCount: Int
    }

    let weeks: [[HeatmapDay?]]
    let monthLabels: [Int: String]
    let maxCount: Int
    let todayKey: String

    init(history: BreakHistory, referenceDate: Date, locale: Locale) {
        let calendar = Calendar.current
        let monthNames = shortMonthSymbols(for: calendar, locale: locale)
        todayKey = DailyBreakRecord.dateKey(from: referenceDate)

        var weeksArray: [[HeatmapDay?]] = Array(repeating: Array(repeating: nil, count: 7), count: 53)
        var labels: [Int: String] = [:]
        var maxBreaks = 0
        var lastMonth = -1
        var lastLabelCol = -10

        let startDate = calendar.date(byAdding: .day, value: -364, to: referenceDate) ?? referenceDate
        // Column 0 begins on the Monday of the earliest week so every column is one real
        // Mon-Sun week. Slicing the window into raw 7-day blocks would put two different
        // calendar weeks in the same column whenever the window does not start on a Monday.
        let startColumnOffset = (calendar.component(.weekday, from: startDate) + 5) % 7

        for dayOffset in 0..<365 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: startDate) else { continue }
            let key = DailyBreakRecord.dateKey(from: day)
            let weekday = calendar.component(.weekday, from: day)
            let row = (weekday + 5) % 7
            let col = (startColumnOffset + dayOffset) / 7

            let breakCount = history.record(for: key)?.breaksCompleted ?? 0
            if breakCount > maxBreaks { maxBreaks = breakCount }

            weeksArray[col][row] = HeatmapDay(dateKey: key, breakCount: breakCount)

            let month = calendar.component(.month, from: day)
            if month != lastMonth {
                lastMonth = month
                if col - lastLabelCol >= 3 {
                    labels[col] = monthNames[month - 1]
                    lastLabelCol = col
                }
            }
        }

        weeks = weeksArray
        monthLabels = labels
        self.maxCount = maxBreaks
    }
}
