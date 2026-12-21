import SwiftUI
import Charts
import StandLockCore

/// For each hour a break was due: how many were due and how many of those were skipped. Hours
/// with no break due are left out. A text list of the busiest skip hours sits below the chart.
struct SkipsByHourCard: View {
    let buckets: [HourBucket]
    @Environment(\.locale) private var locale

    private var shown: [HourBucket] { buckets.filter { $0.due > 0 } }

    var body: some View {
        StatisticsCard("Skips by Hour", note: "The hours of the day when you skip breaks.") {
            if shown.isEmpty {
                StatisticsStateLine(Text("No data yet. It fills in as breaks come due."))
            } else {
                chart
                legend
                busiestHours
            }
        }
    }

    private func label(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return StatisticsFormat.time(date, locale: locale)
    }

    private var chart: some View {
        let step = max(1, Int((Double(shown.map(\.due).max() ?? 1) / 4).rounded(.up)))
        return Chart(shown, id: \.hour) { bucket in
            // Explicit start and end: two marks on one hour overlay instead of stacking.
            BarMark(x: .value(PlotLabel.hour, label(bucket.hour)), yStart: .value(PlotLabel.from, 0), yEnd: .value(PlotLabel.due, bucket.due))
                .foregroundStyle(Color.blue.opacity(0.3))
                .accessibilityLabel(Text(label(bucket.hour)))
                .accessibilityValue(Text("\(bucket.skipped) of \(bucket.due) skipped"))
            BarMark(x: .value(PlotLabel.hour, label(bucket.hour)), yStart: .value(PlotLabel.from, 0), yEnd: .value(PlotLabel.skipped, bucket.skipped))
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
        }
        .chartYAxis {
            AxisMarks(values: .stride(by: Double(step))) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .frame(height: 150)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            swatch(Color.blue.opacity(0.3), "Breaks due")
            swatch(.orange, "Skipped")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private func swatch(_ color: Color, _ title: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(title)
        }
    }

    private var busiestHours: some View {
        let top = shown.filter { $0.skipped > 0 }
            .sorted { ($0.skipped, $1.hour) > ($1.skipped, $0.hour) }
            .prefix(3)
        return Group {
            if top.isEmpty {
                StatisticsStateLine(Text("No skipped breaks in this period."))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(top), id: \.hour) { bucket in
                        Text("\(label(bucket.hour)): \(bucket.skipped) of \(bucket.due) skipped")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
