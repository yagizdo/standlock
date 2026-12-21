import Foundation

/// Chart value labels as plain strings: a literal would become a catalog key nobody sees, because
/// every mark sets its own accessibility label.
enum PlotLabel {
    static let start = "start", end = "end", row = "row", hour = "hour", from = "from", due = "due", skipped = "skipped"
}

/// Times and durations for the Statistics log cards. Every call takes the environment locale:
/// the app language can differ from the system one.
enum StatisticsFormat {
    /// Whole minutes, at least one: "1 hr, 5 min".
    static func duration(_ seconds: TimeInterval, locale: Locale) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        return Duration.seconds(minutes * 60)
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
    }

    /// Hour and minute, 24 h or 12 h by the locale. Not `.hour()` alone: Chinese prints "6时".
    static func time(_ date: Date, locale: Locale) -> String {
        date.formatted(.dateTime.hour().minute().locale(locale))
    }

    static func day(_ date: Date, locale: Locale) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
    }
}
