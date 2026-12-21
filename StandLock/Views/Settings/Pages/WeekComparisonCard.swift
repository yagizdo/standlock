import SwiftUI
import StandLockCore

/// The last two whole weeks side by side. A week with no data is "no data yet", never zeros.
struct WeekComparisonCard: View {
    let counts: WeekPair
    let stretch: WeekPair
    @Environment(\.locale) private var locale

    var body: some View {
        StatisticsCard("Week Over Week", note: "The last two full weeks, Monday to Sunday.") {
            if counts.current == nil && counts.previous == nil {
                StatisticsStateLine(Text("No data yet. It needs a full week of breaks."))
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                        heading(counts.previous)
                        heading(counts.current)
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    row("Completed", counts.previous.map { Text(verbatim: "\($0.completed)") }, counts.current.map { Text(verbatim: "\($0.completed)") })
                    row("Skipped", counts.previous.map { Text(verbatim: "\($0.skipped)") }, counts.current.map { Text(verbatim: "\($0.skipped)") })
                    row("Longest stretch",
                        counts.previous.map { _ in longest(of: stretch.previous) },
                        counts.current.map { _ in longest(of: stretch.current) })
                }
            }
        }
    }

    private func heading(_ week: WeekSummary?) -> some View {
        Group {
            if let week {
                Text("Week of \(StatisticsFormat.day(week.start, locale: locale))")
            } else {
                Text("No data yet")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .gridColumnAlignment(.leading)
    }

    private func row(_ label: LocalizedStringKey, _ previous: Text?, _ current: Text?) -> some View {
        GridRow {
            Text(label).font(.callout)
            (previous ?? Text(verbatim: "-")).font(.title3.weight(.semibold))
            (current ?? Text(verbatim: "-")).font(.title3.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
    }

    /// A nil week from the stretch analysis is "collecting"; a week without a stretch is "none".
    private func longest(of week: WeekSummary?) -> Text {
        guard let week else { return Text("Collecting") }
        guard let longest = week.longestStretch else { return Text("None") }
        return Text(verbatim: StatisticsFormat.duration(longest, locale: locale))
    }
}
