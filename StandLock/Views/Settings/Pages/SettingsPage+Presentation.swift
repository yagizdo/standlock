import SwiftUI
import StandLockCore

extension SettingsPage {
    static let sidebarTopPages: [SettingsPage] = [.general, .menuBar]
    static let sidebarBreakPages: [SettingsPage] = [.breakScreen, .discipline, .detection, .pomodoro]
    static let sidebarBottomPages: [SettingsPage] = [.permissions, .statistics, .integrations, .troubleshooting, .about]

    var title: LocalizedStringKey { LocalizedStringKey(titleResource.key) }

    /// The title for text composed outside a `Text`, such as an alert message.
    var titleResource: LocalizedStringResource {
        switch self {
        case .general: "General"
        case .menuBar: "Menu Bar"
        case .breakScreen: "Break Screen"
        case .discipline: "Discipline"
        case .schedule: "Schedules"
        case .newSchedule: "Add Schedule"
        case .detection: "Detection"
        case .pomodoro: "Pomodoro"
        case .permissions: "Permissions"
        case .statistics: "Statistics"
        case .integrations: "Integrations"
        case .troubleshooting: "Troubleshooting"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .breakScreen: "clock"
        case .discipline: "hand.raised"
        case .schedule: "calendar.badge.clock"
        case .newSchedule: "plus"
        case .detection: "eye"
        case .pomodoro: "timer"
        case .permissions: "lock.shield"
        case .statistics: "chart.bar.xaxis"
        case .integrations: "puzzlepiece.extension"
        case .troubleshooting: "lifepreserver"
        case .about: "info.circle"
        }
    }

    /// The palette hue of the sidebar chip. Nil is neutral grey.
    var tone: DisciplineLevel? {
        switch self {
        case .general, .schedule, .newSchedule, .permissions, .integrations, .troubleshooting, .about: nil
        case .detection: .strict
        case .menuBar, .breakScreen, .statistics: .gentle
        case .discipline, .pomodoro: .firm
        }
    }

    /// What search looks in, besides a schedule's name: the page title, its section and row titles.
    /// Literals, so the build extracts them and a term with no catalog entry surfaces on a sync.
    var searchTerms: [LocalizedStringResource] {
        switch self {
        case .general:
            [
                "General", "Startup", "Launch at Startup", "Language and appearance", "Language", "Appearance",
                "Settings File", "Export Settings", "Import Settings", "Reset", "Reset StandLock",
            ]
        case .menuBar:
            ["Menu Bar", "Scene", "Timer", "Show Full Work Timer", "Countdown Start", "Preview"]
        case .breakScreen:
            [
                "Break Screen", "Look", "Custom Break Colors", "Background", "Text", "Preview", "Content",
                "Show Statistics", "Show Pomodoro chip", "Break Message", "During a break", "Pause Media",
                "Sound before a break", "Sound when a break starts", "Sound when a break ends",
                "Play sounds on Mac speakers",
                "Lock your Mac if you walk away during a break",
                "Background Image", "Different Image Each Break", "Remove All Images",
            ]
        case .discipline:
            [
                "Discipline", "Daily skip limits", "Gentle Daily Skip Limit", "Firm Daily Skip Limit", "No limit", "Strict",
                "Skipping a break does not buy extra work time", "Ask before Break now",
            ]
        case .schedule:
            Self.scheduleFormTerms
        case .newSchedule:
            ["Add Schedule", "New Schedule", "Start from"] + Self.scheduleFormTerms
        case .detection:
            [
                "Detection", "Calls", "Camera Detection", "Microphone Detection", "Return after call",
                "Calendar", "Calendar Integration", "Look-ahead", "Calendars",
                "Screen Sharing", "After sharing ends", "Idle", "Idle as Break", "Wait for You After a Break",
            ]
        case .pomodoro:
            ["Pomodoro", "Cover the screen", "Focus length", "Short break", "Long break", "Rounds", "Start Each Day Automatically", "Eye Breaks During Focus"]
        case .permissions:
            ["Permissions", "Accessibility", "Input Monitoring", "Calendar Access"]
        case .statistics:
            [
                "Statistics", "Period", "Break Activity", "Streak", "Best Streak",
                "Completed", "Skipped", "Break Time", "Completion",
                "Pomodoro", "Focus time", "Rounds", "Finished", "Unfinished",
                "Today's Timeline", "Stretches", "Week Over Week", "Skips by Hour",
            ]
        case .integrations:
            [
                "Integrations", "Share Status with Other Apps", "What scripts see", "Current status",
                "Status file", "Try it in Terminal", "Integration guide",
            ]
        case .troubleshooting:
            [
                "Troubleshooting", "Last launch", "The last break did not finish", "Right now",
                "Strict is running as Firm", "If a break won't close", "Gentle", "Firm", "Strict",
                "Daily skip limit reached", "If nothing else works", "Turn Off Strict", "Report a Problem", "Diagnostic Report",
                "Reset", "Reset StandLock",
            ]
        case .about:
            [
                "About", "Updates", "Automatic Updates", "Check for Updates…", "Version",
                "Links", "GitHub", "Website", "Twitter", "Changelog",
            ]
        }
    }

    private static let scheduleFormTerms: [LocalizedStringResource] = [
        "Schedules", "Enabled", "Name", "When", "Hours", "Rhythm", "Break every", "Break lasts",
        "Alternating intervals", "Repetition Cycle", "Eye Breaks", "Short breaks", "Short break", "Long break", "Discipline",
        "Gentle", "Firm", "Strict", "Progressive Enforcement", "Your day",
    ]
}
