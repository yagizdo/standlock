import SwiftUI
import Detection
import StandLockCore

/// The Troubleshooting row that builds the diagnostic report and opens it in a sheet. It only
/// gathers the app's facts: what the report says, and leaves out, is `ProblemReport` in Kit.
struct ProblemReportSection: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var permissionChecker: PermissionChecker
    @EnvironmentObject private var updateObserver: UpdateObserver
    @EnvironmentObject private var languageStore: LanguageStore
    @State private var report: Report?
    @State private var isBuilding = false

    private struct Report: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        SettingsSection("Report a Problem") {
            TroubleshootingRow("Diagnostic Report", symbol: "doc.text", text: Text(
                "A text with your versions, settings and breaks from the last 24 hours, to add to a bug report. StandLock never sends it."
            )) {
                Button("View Report…", action: build)
                    .disabled(isBuilding)
            }
        }
        .sheet(item: $report) { shown in
            LocalizedRoot(store: languageStore) {
                ProblemReportSheet(text: shown.text) { report = nil }
            }
        }
    }

    private func build() {
        isBuilding = true
        Task { @MainActor in
            let start = Date().addingTimeInterval(-24 * 60 * 60)
            let history = await coordinator.historyLog.read(around: DateInterval(start: start, end: Date())).entries
            let now = Date()
            report = Report(text: ProblemReport(
                app: appFacts, state: coordinator.nextBreakState, today: coordinator.todayStats,
                pomodoro: coordinator.pomodoroStatus, preferences: coordinator.preferences,
                schedules: coordinator.schedules, history: history, now: now, calendar: .current
            ).text)
            isBuilding = false
        }
    }

    /// Not `operatingSystemVersionString`: that one is translated, and the report is English.
    private static var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion) (\(String(decoding: build.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)))"
    }

    private var appFacts: ProblemReport.AppFacts {
        let info = Bundle.main.infoDictionary
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        return ProblemReport.AppFacts(
            version: info?["CFBundleShortVersionString"] as? String ?? "?",
            build: info?["CFBundleVersion"] as? String ?? "?",
            system: Self.systemVersion,
            architecture: architecture,
            language: languageStore.locale.identifier,
            isHomebrew: updateObserver.homebrew != nil,
            opensAtLogin: LaunchAtLogin.isEnabled,
            displays: NSScreen.screens.count,
            accessibility: String(describing: permissionChecker.accessibilityStatus),
            inputMonitoring: String(describing: permissionChecker.inputMonitoringStatus),
            calendar: String(describing: permissionChecker.calendarPermissionStatus),
            launchedAt: NSRunningApplication.current.launchDate,
            lastUncleanExit: UserDefaults.standard.object(forKey: AppCoordinator.lastUncleanExitKey) as? Date,
            idle: IdleDetector().idleReadings()
        )
    }
}
