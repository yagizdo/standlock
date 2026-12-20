import Foundation
import Testing
@testable import StandLockCore

@Suite("History log")
struct HistoryLogTests {
    /// 2026-12-20 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1797768000)
    private let utc = TimeZone(identifier: "UTC")!

    private func makeFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID())/History")
    }

    /// A newer build's kind, outcome, path, source and level read as unknown or Gentle, and the
    /// entries around them survive, with a plain decoder: one new case must not cost the month.
    @Test func entriesFromANewerBuildDecode() throws {
        let json = """
        [{"kind":"break","id":"267A1E26-45E5-4E32-84C0-86B2FADD1212","endedAt":10,"outcome":"lapsed",
          "via":"watch","source":"calendar","level":"brutal","plannedDuration":300},
         {"kind":"focusMode","at":5},
         {"kind":"launched","at":1}]
        """
        let entries = try JSONDecoder().decode([HistoryEntry].self, from: Data(json.utf8))
        #expect(entries.count == 3)
        guard case .break(let record) = entries.first else { Issue.record("not a break"); return }
        #expect(record.outcome == .unknown && record.via == .unknown && record.source == .unknown)
        #expect(record.level == .gentle)
        #expect(entries[1] == .unknown)
        #expect(entries[2] == .launched(Date(timeIntervalSinceReferenceDate: 1)))
    }

    /// An older build appending to a newer build's month keeps every element it cannot read,
    /// and what it writes reads back as it was.
    @Test func appendKeepsWhatItCannotRead() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let newer = #"[{"kind":"focusMode","at":5,"app":"Xcode","nested":{"a":[1,2]}}]"#
        let url = folder.appendingPathComponent("2026-12.json")
        try Data(newer.utf8).write(to: url)
        let record = BreakRecord(
            id: UUID(), slotAt: now.addingTimeInterval(-400), shownAt: now.addingTimeInterval(-300), endedAt: now,
            outcome: .completed, via: .timer, source: .breakNow, scheduleID: UUID(), level: .firm, plannedDuration: 300
        )

        try HistoryLogFile.append(.break(record), in: folder, now: now, timeZone: utc)

        let items = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [NSDictionary])
        let original = try #require(try JSONSerialization.jsonObject(with: Data(newer.utf8)) as? [NSDictionary])
        #expect(items.count == 2)
        #expect(items[0] == original[0])
        #expect(HistoryLogFile.load(month: "2026-12.json", in: folder) == [.unknown, .break(record)])
    }

    /// One damaged file must not stop the log: it moves aside and the month starts again.
    @Test func aFileThatIsNotAnArrayMovesAside() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("2026-12.json")
        try Data("{\"half".utf8).write(to: url)

        try HistoryLogFile.append(.quit(now), in: folder, now: now, timeZone: utc)

        #expect(HistoryLogFile.load(month: "2026-12.json", in: folder) == [.quit(now)])
        #expect(try Data(contentsOf: folder.appendingPathComponent("2026-12.json.unreadable")) == Data("{\"half".utf8))
    }

    /// At least 400 days: a month more than 14 back goes, the rest of the folder stays.
    @Test func pruneDeletesOnlyOldMonthFiles() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = ["2025-09.json", "2025-09.json.unreadable", "2025-10.json", "2025-12.json",
                     "2025-12.json.unreadable", "notes.json", "1999-01.txt"]
        for name in names { try Data("[]".utf8).write(to: folder.appendingPathComponent(name)) }

        HistoryLogFile.prune(in: folder, now: now, timeZone: utc)

        let left = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(left == ["2025-10.json", "2025-12.json", "2025-12.json.unreadable", "notes.json", "1999-01.txt"])
    }
}
