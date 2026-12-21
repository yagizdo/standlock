import Foundation
import StandLockCore

/// Writes the break history log (`HistoryLogFile`) on one serial queue, so a break's end never
/// waits for the disk. A failed write is dropped: the log is a record, not a gate.
final class HistoryLogWriter: Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "com.yagizdokumaci.standlock.history-log", qos: .utility)

    /// UserDefaults date of the first launch of a build that logs pauses and Pomodoro sessions.
    static let lifecycleSinceKey = "historyLifecycleSince"

    init(folder: URL = HistoryLogWriter.defaultFolder()) {
        self.folder = folder
    }

    static func defaultFolder() -> URL {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return BreakImageLibrary.ownerFolder(applicationSupport: applicationSupport, bundleIdentifier: Bundle.main.bundleIdentifier)
            .appendingPathComponent(HistoryLogFile.folderName, isDirectory: true)
    }

    /// The month is the one of the moment this is called, not of the write.
    func record(_ entry: HistoryEntry) {
        let now = Date()
        queue.async { [folder] in try? HistoryLogFile.append(entry, in: folder, now: now) }
    }

    /// Reads on the writer's queue, so it sees every entry recorded before the call. Only the file
    /// reads run here: `flush()` at quit waits for this queue, so no analysis goes on it.
    func read(around interval: DateInterval) async -> (entries: [HistoryEntry], firstEntry: Date?) {
        await withCheckedContinuation { continuation in
            queue.async { [folder] in
                continuation.resume(returning: (
                    HistoryLogFile.entries(around: interval, folder: folder),
                    HistoryLogFile.firstEntryDate(in: folder)
                ))
            }
        }
    }

    func prune() {
        let now = Date()
        queue.async { [folder] in HistoryLogFile.prune(in: folder, now: now) }
    }

    /// Called from `willTerminate`: waits for the queued writes, so the process cannot exit first.
    func flush() {
        queue.sync {}
    }
}
