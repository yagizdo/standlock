import Foundation

/// The break history log: one JSON array per local month (`2026-12.json`) in `folderName`,
/// beside the break images in the app's own folder (`BreakImageLibrary.ownerFolder`). Reset
/// deletes the folder (`RelaunchScript`); launch prunes it to about 400 days.
public enum HistoryLogFile {
    /// One path component with no space, so the reset shell can check it (`RelaunchScript`).
    public static let folderName = "History"
    static let unreadableSuffix = ".unreadable"
    /// At least 400 days: 14 whole months before the current one are 424 days or more. 13 lost up
    /// to a week of day 400's month early in a month.
    static let monthsKept = 14

    public static func monthFileName(for date: Date, timeZone: TimeZone = .current) -> String {
        let (year, month) = yearMonth(of: date, timeZone: timeZone)
        return monthFileName(index: year * 12 + month)
    }

    /// The file name of `year * 12 + month`, the inverse of `monthIndex(of:)`.
    private static func monthFileName(index: Int) -> String {
        String(format: "%04ld-%02ld.json", (index - 1) / 12, (index - 1) % 12 + 1)
    }

    /// Adds `entry` to the month of `now`. The file is kept as raw JSON, never decoded into
    /// `HistoryEntry` and written back: an older build would drop every entry a newer one wrote.
    /// A file that is not a JSON array is moved to `<name>.unreadable` and a new month started.
    public static func append(_ entry: HistoryEntry, in folder: URL, now: Date = Date(), timeZone: TimeZone = .current) throws {
        let manager = FileManager.default
        // The folder is gone after a Reset.
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(monthFileName(for: now, timeZone: timeZone))
        var items: [Any] = []
        if manager.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url), let array = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                items = array
            } else {
                let aside = url.appendingPathExtension(String(unreadableSuffix.dropFirst()))
                try? manager.removeItem(at: aside)
                try manager.moveItem(at: url, to: aside)
            }
        }
        items.append(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)))
        try JSONSerialization.data(withJSONObject: items).write(to: url, options: .atomic)
    }

    /// The month's entries; an element this build cannot read is left out, the rest kept.
    public static func load(month fileName: String, in folder: URL) -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items.compactMap(\.entry)
    }

    /// Every entry of the month files from the month before `interval` starts to the month after
    /// it ends, oldest month first, each in file order. Not filtered by date: the entry that opened
    /// a run, pause or session before the interval is needed, and what crossed midnight into the
    /// next month sits in that month's file. Reads files: call off the main actor.
    public static func entries(around interval: DateInterval, folder: URL, timeZone: TimeZone = .current) -> [HistoryEntry] {
        let (startYear, startMonth) = yearMonth(of: interval.start, timeZone: timeZone)
        let (endYear, endMonth) = yearMonth(of: interval.end, timeZone: timeZone)
        let first = startYear * 12 + startMonth - 1
        let last = endYear * 12 + endMonth + 1
        return (first...last).flatMap { load(month: monthFileName(index: $0), in: folder) }.filter { $0 != .unknown }
    }

    /// When the log begins: the first readable entry of the oldest month file; nil with no log.
    public static func firstEntryDate(in folder: URL) -> Date? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        let months = names.filter { !$0.hasSuffix(unreadableSuffix) }
            .compactMap { name in monthIndex(of: name).map { (index: $0, name: name) } }
            .sorted { $0.index < $1.index }
        for month in months {
            if let date = load(month: month.name, in: folder).lazy.compactMap(\.startDate).first { return date }
        }
        return nil
    }

    /// Deletes month files more than `monthsKept` months before the month of `now`, and their
    /// `.unreadable` copies. Any other name in the folder is left alone.
    public static func prune(in folder: URL, now: Date = Date(), timeZone: TimeZone = .current) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return }
        let (year, month) = yearMonth(of: now, timeZone: timeZone)
        let current = year * 12 + month
        for name in names {
            guard let index = monthIndex(of: name), current - index > monthsKept else { continue }
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// `year * 12 + month` for `YYYY-MM.json` or its `.unreadable` copy, else nil.
    static func monthIndex(of name: String) -> Int? {
        let base = name.hasSuffix(unreadableSuffix) ? String(name.dropLast(unreadableSuffix.count)) : name
        let digits = base.utf8.filter { (0x30...0x39).contains($0) }.count
        guard base.utf8.count == 12, digits == 6, base.hasSuffix(".json"), Array(base.utf8)[4] == UInt8(ascii: "-"),
              let year = Int(base.prefix(4)), let month = Int(base.dropFirst(5).prefix(2)), (1...12).contains(month)
        else { return nil }
        return year * 12 + month
    }

    private static func yearMonth(of date: Date, timeZone: TimeZone) -> (Int, Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month], from: date)
        return (parts.year ?? 0, parts.month ?? 0)
    }

    /// An element that fails reads as nil instead of failing the array.
    private struct Item: Decodable {
        let entry: HistoryEntry?
        init(from decoder: Decoder) throws { entry = try? HistoryEntry(from: decoder) }
    }
}
