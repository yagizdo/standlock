import SwiftUI
import StandLockCore

/// Longest and median stretch of the day. Collecting and "no stretch" are different states.
struct StretchCard: View {
    let summary: StretchSummary?
    let day: Date
    let stretchStart: Date?
    @Environment(\.locale) private var locale

    var body: some View {
        StatisticsCard(
            "Stretches",
            info: "A stretch is time at the Mac between two finished breaks. Only your schedule hours and Pomodoro sessions with covered breaks count, and time away or paused does not. Skipping a break does not end a stretch. A break counted because you were already idle does end one, but the idle time before it still counts, so that stretch can look longer than it was.",
            note: "Time at the Mac between finished breaks."
        ) {
            if let stretchStart, let summary {
                if let longest = summary.longest, let median = summary.median {
                    HStack(spacing: 12) {
                        StatisticsFigure(label: "Longest", value: Text(verbatim: StatisticsFormat.duration(longest, locale: locale)))
                        StatisticsFigure(label: "Typical", value: Text(verbatim: StatisticsFormat.duration(median, locale: locale)))
                        StatisticsFigure(label: "Count", value: Text(verbatim: "\(summary.count)"))
                    }
                } else {
                    StatisticsStateLine(Text("No stretch of a minute or longer yet."))
                }
                if stretchStart > day {
                    StatisticsStateLine(Text("Stretch figures start at \(StatisticsFormat.time(stretchStart, locale: locale)) today."))
                }
            } else {
                StatisticsStateLine(Text("Collecting data. Stretches appear after your next breaks."))
            }
        }
    }
}
