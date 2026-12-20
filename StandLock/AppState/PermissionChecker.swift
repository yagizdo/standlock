import SwiftUI
import EventKit
import ApplicationServices
import Detection
import StandLockCore

enum PermissionStatus {
    case granted, notGranted, denied, needsRestart
}

enum PermissionType {
    case accessibility
    case inputMonitoring
    case calendar

    var settingsURLs: [URL] {
        switch self {
        case .accessibility:
            [
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
                "x-apple.systempreferences:com.apple.preference.security?Privacy",
            ].compactMap { URL(string: $0) }
        case .inputMonitoring:
            [
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
                "x-apple.systempreferences:com.apple.preference.security?Privacy",
            ].compactMap { URL(string: $0) }
        case .calendar:
            [
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars",
                "x-apple.systempreferences:com.apple.preference.security?Privacy",
            ].compactMap { URL(string: $0) }
        }
    }
}

@MainActor
final class PermissionChecker: ObservableObject {
    @Published var inputMonitoringGranted: Bool
    @Published var accessibilityGranted: Bool
    @Published var calendarStatus: EKAuthorizationStatus
    @Published var inputMonitoringProbeSucceeded = false
    @Published var calendarNeedsRestart = false

    private let eventStore = EKEventStore()
    /// The alerts below are AppKit, so they cannot lean on the environment locale the way a
    /// `Text(LocalizedStringKey:)` does -- every string they show is resolved through here.
    private let languageStore: LanguageStore

    init(languageStore: LanguageStore) {
        self.languageStore = languageStore
        inputMonitoringGranted = CGPreflightListenEventAccess()
        accessibilityGranted = AXIsProcessTrusted()
        calendarStatus = EKEventStore.authorizationStatus(for: .event)
        let probe = probeInputMonitoringAccess()
        if probe {
            inputMonitoringGranted = true
            inputMonitoringProbeSucceeded = true
            lastProbeTime = Date()
        }
    }

    var accessibilityStatus: PermissionStatus {
        accessibilityGranted ? .granted : .notGranted
    }

    var inputMonitoringStatus: PermissionStatus {
        guard inputMonitoringGranted else { return .notGranted }
        guard inputMonitoringProbeSucceeded else { return .needsRestart }
        return .granted
    }

    var calendarPermissionStatus: PermissionStatus {
        if CalendarDetector.isAuthorized(calendarStatus) { return .granted }
        switch calendarStatus {
        case .denied, .restricted: return .denied
        default: return calendarNeedsRestart ? .needsRestart : .notGranted
        }
    }

    private var lastProbeTime: Date = .distantPast
    private let probeInterval: TimeInterval = 10

    private func probeInputMonitoringAccess() -> Bool {
        let eventMask: CGEventMask = 1 << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) else { return false }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        return true
    }

    struct PermissionTransitions {
        var accessibilityBecameGranted = false
        var inputMonitoringBecameGranted = false
        var calendarBecameGranted = false
    }

    private func refreshStatusAndDetectTransitions() -> PermissionTransitions {
        let prevAX = accessibilityGranted
        let prevIM = inputMonitoringGranted
        let prevCal = calendarStatus

        refreshStatus()

        var transitions = PermissionTransitions()
        transitions.accessibilityBecameGranted = !prevAX && accessibilityGranted
        transitions.inputMonitoringBecameGranted = !prevIM && inputMonitoringGranted
        transitions.calendarBecameGranted =
            !CalendarDetector.isAuthorized(prevCal) &&
            CalendarDetector.isAuthorized(calendarStatus)
        return transitions
    }

    private func updateInputMonitoringProbe() {
        guard Date().timeIntervalSince(lastProbeTime) >= probeInterval else { return }
        lastProbeTime = Date()
        let result = probeInputMonitoringAccess()
        inputMonitoringProbeSucceeded = result
        if result && !inputMonitoringGranted {
            inputMonitoringGranted = true
        }
    }

    func refreshStatus() {
        let preflight = CGPreflightListenEventAccess()
        inputMonitoringGranted = preflight || inputMonitoringProbeSucceeded
        accessibilityGranted = AXIsProcessTrusted()
        calendarStatus = EKEventStore.authorizationStatus(for: .event)
    }

    func pollContinuously() async {
        refreshStatus()
        updateInputMonitoringProbe()

        let activationTask = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification
            ) {
                guard let self else { return }
                let transitions = self.refreshStatusAndDetectTransitions()
                self.updateInputMonitoringProbe()
                self.handleTransitions(transitions)
            }
        }

        defer { activationTask.cancel() }

        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            let transitions = refreshStatusAndDetectTransitions()
            updateInputMonitoringProbe()
            handleTransitions(transitions)
            showPendingRestartAlert()
        }
    }

    private func handleTransitions(_ transitions: PermissionTransitions) {
        if transitions.accessibilityBecameGranted {
            if !AXIsProcessTrusted() {
                showRestartAlertIfNeeded(for: "Accessibility")
            }
        }

        if transitions.inputMonitoringBecameGranted {
            if !probeInputMonitoringAccess() {
                showRestartAlertIfNeeded(for: "Input Monitoring")
            } else {
                inputMonitoringProbeSucceeded = true
            }
        }

        if transitions.calendarBecameGranted {
            calendarNeedsRestart = true
        }
    }

    @MainActor private static var shownRestartAlerts: Set<String> = []
    /// Restart alerts held back while a break, a Settings sheet or unsaved edits stood in the
    /// way; the poll shows one once nothing does.
    @MainActor private static var pendingRestartAlerts: Set<String> = []

    private(set) static var isRelaunching = false

    /// What `applicationShouldTerminate` would refuse, asked without its side effects:
    /// `shouldQuit` queues a quit of its own. `isRelaunching` skips those checks, and a quit
    /// refused under a sheet would leave that flag set for every later quit.
    static var canRelaunchNow: Bool {
        !isBreakOnScreen && !NSApp.windows.contains { window in
            guard let delegate = window.delegate as? SettingsWindowDelegate else { return false }
            return window.attachedSheet != nil || delegate.navigation.unsavedEdits?() == true
        }
    }

    static var isBreakOnScreen: Bool {
        NSApp.windows.contains { $0 is BreakOverlayWindow && $0.isVisible }
    }

    /// Skips both quit vetoes, so a caller checks `canRelaunchNow` first. The new process opens
    /// only once this one is gone; a domain to wipe is deleted in that gap (`RelaunchScript`).
    static func relaunch(wipingDefaultsDomain domain: String? = nil, deletingImageFolder imageFolder: URL? = nil,
                         deletingHistoryFolder historyFolder: URL? = nil) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = RelaunchScript.arguments(
            bundlePath: Bundle.main.bundlePath,
            pid: ProcessInfo.processInfo.processIdentifier,
            wipingDefaultsDomain: domain,
            deletingImageFolder: imageFolder,
            deletingHistoryFolder: historyFolder
        )
        try task.run()
        isRelaunching = true
        NSApp.terminate(nil)
        // Reached only when the quit was refused (a SwiftUI `.sheet` does that). Left running,
        // the shell would reopen the app after the user's next deliberate quit.
        task.terminate()
        isRelaunching = false
        throw CocoaError(.userCancelled)
    }

    /// Does nothing while `canRelaunchNow` is false: a relaunch skips the quit vetoes, so during
    /// a break it would end the break as a clean quit.
    func relaunchApp() {
        guard Self.canRelaunchNow else { return }
        do {
            try Self.relaunch()
        } catch {
            let alert = NSAlert()
            alert.messageText = languageStore.string("Restart Failed")
            alert.informativeText = languageStore.string(
                "Could not relaunch StandLock. Please reopen the app manually."
            )
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    private func showRestartAlertIfNeeded(for permissionName: String) {
        guard !Self.shownRestartAlerts.contains(permissionName) else { return }
        Self.shownRestartAlerts.insert(permissionName)
        // A modal under the overlay takes its clicks; the alert waits for the break to end. Not
        // on top of another modal either: a break's `abortModal` closes only the top one.
        guard !Self.isBreakOnScreen, NSApp.modalWindow == nil else {
            Self.pendingRestartAlerts.insert(permissionName)
            return
        }
        presentRestartAlert(for: permissionName)
    }

    private func showPendingRestartAlert() {
        guard let permissionName = Self.pendingRestartAlerts.first, Self.canRelaunchNow,
              NSApp.modalWindow == nil else { return }
        Self.pendingRestartAlerts.remove(permissionName)
        presentRestartAlert(for: permissionName)
    }

    private func presentRestartAlert(for permissionName: String) {
        // `permissionName` stays English: it is the key both for the catalog lookup and for
        // the shown-already set above, which must not change when the user switches language.
        let localizedName = languageStore.string(key: permissionName)
        let alert = NSAlert()
        alert.messageText = languageStore.string("\(localizedName) Permission Granted")
        alert.informativeText = languageStore.string(
            "StandLock needs to restart to apply this permission."
        )
        alert.addButton(withTitle: languageStore.string("Restart Now"))
        alert.addButton(withTitle: languageStore.string("Later"))
        alert.alertStyle = .informational

        switch alert.runModal() {
        case .alertFirstButtonReturn where Self.canRelaunchNow:
            relaunchApp()
        // Closed by a break that opened over it, or Restart Now refused: ask again later.
        case .alertFirstButtonReturn, .abort:
            Self.pendingRestartAlerts.insert(permissionName)
        default:
            break
        }
    }

    // MARK: - Feature Gates

    var strictModeAvailable: Bool { accessibilityGranted && inputMonitoringGranted }

    /// Why Strict cannot run right now, or nil when it can. Shared by the level picker, the
    /// schedule page and Permissions so they never drift into describing the same block differently.
    var strictModeBlockedReason: String? {
        if strictModeAvailable { return nil }
        if !accessibilityGranted && !inputMonitoringGranted {
            return "Strict mode requires Accessibility and Input Monitoring permissions."
        }
        if !accessibilityGranted {
            return "Strict mode requires Accessibility permission to block input during breaks."
        }
        return "Strict mode requires Input Monitoring permission for the escape key combo."
    }
    /// True when the schedule reads Strict but the break will run as Firm. Shared by the schedule
    /// page, the Permissions badge and the menu bar so none can leave the downgrade unmentioned.
    func strictIsInactive(for schedule: Schedule) -> Bool {
        scheduleNeedsStrictPermission(schedule, strictAvailable: strictModeAvailable)
    }

    var calendarIntegrationAvailable: Bool { CalendarDetector.isAuthorized(calendarStatus) }

    /// Each caller passes its own availability flag: the permission a detection needs is not
    /// always the one its settings section implies.
    func gatedToggle(
        for preference: Binding<Bool>,
        available: Bool,
        onDenied: @escaping () -> Void
    ) -> Binding<Bool> {
        Binding(
            get: { available && preference.wrappedValue },
            set: { newValue in
                if newValue && !available {
                    onDenied()
                } else {
                    preference.wrappedValue = newValue
                }
            }
        )
    }

    func openSystemSettings(for permission: PermissionType) {
        for url in permission.settingsURLs {
            if NSWorkspace.shared.open(url) { return }
        }
    }

    /// Opens whichever of the two Strict permissions is still missing.
    func requestStrictPermission() {
        if !accessibilityGranted {
            requestAccessibility()
        } else {
            requestInputMonitoring()
        }
    }

    func requestAccessibility() {
        if AXIsProcessTrusted() {
            refreshStatus()
            return
        }
        openSystemSettings(for: .accessibility)
        pollAfterSettingsOpened()
    }

    func requestInputMonitoring() {
        if probeInputMonitoringAccess() {
            inputMonitoringGranted = true
            inputMonitoringProbeSucceeded = true
            lastProbeTime = Date()
            return
        }

        if CGPreflightListenEventAccess() {
            refreshStatus()
            return
        }
        openSystemSettings(for: .inputMonitoring)
        pollAfterSettingsOpened()
    }

    private func requestCalendarAccess() async -> Bool {
        if #available(macOS 14, *) {
            return (try? await eventStore.requestFullAccessToEvents()) ?? false
        } else {
            return (try? await eventStore.requestAccess(to: .event)) ?? false
        }
    }

    func requestCalendar() {
        Task {
            let granted = await requestCalendarAccess()
            refreshStatus()
            let hasAccess = CalendarDetector.isAuthorized(calendarStatus)
            if !granted && !hasAccess {
                openSystemSettings(for: .calendar)
                pollAfterSettingsOpened()
            }
        }
    }

    private var settingsPollingTask: Task<Void, Never>?

    private func pollAfterSettingsOpened() {
        settingsPollingTask?.cancel()
        settingsPollingTask = Task {
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                refreshStatus()
            }
        }
    }
}
