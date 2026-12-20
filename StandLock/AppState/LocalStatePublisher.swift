import Combine
import Foundation
import StandLockCore

/// Keeps the local state file (`LocalStateSnapshot`) in step with the app while the user has it
/// on, for tools on this Mac to read. Owned by `AppCoordinator` for the app's whole life: the
/// Settings window comes and goes, the file must not.
@MainActor
final class LocalStatePublisher {
    private let file: LocalStateFile
    private var enabledCancellable: AnyCancellable?
    private var stateCancellable: AnyCancellable?

    init(coordinator: AppCoordinator) {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let bundleIdentifier = Bundle.main.bundleIdentifier
        file = LocalStateFile(
            url: BreakImageLibrary.ownerFolder(applicationSupport: applicationSupport, bundleIdentifier: bundleIdentifier)
                .appendingPathComponent(LocalStateSnapshot.fileName),
            notification: Notification.Name("\(bundleIdentifier ?? "StandLock.unbundled").stateChanged")
        )
        // Off at launch also removes a file a crashed run left behind.
        enabledCancellable = coordinator.$preferences
            .map(\.sharesLocalState)
            .removeDuplicates()
            .sink { [weak self, unowned coordinator] isOn in
                self?.setEnabled(isOn, coordinator: coordinator)
            }
    }

    private func setEnabled(_ isOn: Bool, coordinator: AppCoordinator) {
        guard isOn else {
            stateCancellable = nil
            file.remove()
            return
        }
        // A fresh pipeline on every switch on: `removeDuplicates` would still hold the snapshot
        // from before it was off and skip the first write.
        stateCancellable = coordinator.objectWillChange
            // It fires before the write, and a break's end and the next slot arrive as separate
            // events a turn apart: waiting for the burst to settle writes the pair once, without
            // a moment where `until` still points at the slot that just ended.
            // The forced first write joins the burst too: at launch the coordinator starts a turn later.
            .prepend(())
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .map { [unowned coordinator] in coordinator.localStateSnapshot() }
            // The last minute's 1 s publishes map to the same snapshot and write nothing.
            .removeDuplicates { $0.hasSameState(as: $1) }
            .sink { [file] in file.write($0) }
    }

    /// Called from `willTerminate`. Waits for the delete, so the process cannot exit first.
    func removeForQuit() {
        enabledCancellable = nil
        stateCancellable = nil
        file.removeForQuit()
    }
}

extension AppCoordinator {
    func localStateSnapshot(now: Date = Date()) -> LocalStateSnapshot {
        LocalStateSnapshot(
            state: nextBreakState, pomodoro: pomodoroStatus, breakEndsAt: breakEndsAt,
            interval: currentIntervalPosition, lastBreak: lastBreak,
            pid: ProcessInfo.processInfo.processIdentifier, now: now
        )
    }
}

/// The file and its notification, written on one serial queue off the main thread. Every
/// stored value is read or changed only on `queue`.
final class LocalStateFile: @unchecked Sendable {
    private let url: URL
    private let notification: Notification.Name
    private let queue = DispatchQueue(label: "com.yagizdokumaci.standlock.local-state")
    private var isTerminating = false

    init(url: URL, notification: Notification.Name) {
        self.url = url
        self.notification = notification
    }

    func write(_ snapshot: LocalStateSnapshot) {
        queue.async { [self] in
            guard !isTerminating, let data = try? snapshot.encoded() else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                // An atomic write replaces the file, so the mode is set after each one.
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                // The old file stays; the next change tries again.
                return
            }
            post()
        }
    }

    func remove() {
        queue.async { [self] in removeNow() }
    }

    /// Sync, and sets the flag in the same block, so a write still queued cannot bring the file back.
    func removeForQuit() {
        queue.sync {
            isTerminating = true
            removeNow()
        }
    }

    private func removeNow() {
        guard (try? FileManager.default.removeItem(at: url)) != nil else { return }
        post()
    }

    private func post() {
        DistributedNotificationCenter.default().postNotificationName(
            notification, object: nil, userInfo: nil, deliverImmediately: true
        )
    }
}
