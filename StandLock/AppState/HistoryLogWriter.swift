import Foundation
import StandLockCore

/// Writes the break history log (`HistoryLogFile`) on one serial queue, so a break's end never
/// waits for the disk. A failed write is dropped: the log is a record, not a gate.
final class HistoryLogWriter: Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "com.yagizdokumaci.standlock.history-log", qos: .utility)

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

    func prune() {
        let now = Date()
        queue.async { [folder] in HistoryLogFile.prune(in: folder, now: now) }
    }

    /// Called from `willTerminate`: waits for the queued writes, so the process cannot exit first.
    func flush() {
        queue.sync {}
    }
}
