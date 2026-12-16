import SwiftUI
import StandLockCore

struct DetectionSettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var permissionChecker: PermissionChecker
    @State private var showCalendarPermissionAlert = false

    var body: some View {
        SettingsPageLayout("Detection") {
            SettingsSection("Calls") {
                behaviorRow(
                    "Camera Detection",
                    symbol: "video",
                    description: "What to do when a break is due during a video call.",
                    detail: "What happens when a break is due while your camera is on, as in a video call: wait until the camera is off, show a Gentle break you can skip right away, or take the break as usual.",
                    behavior: $coordinator.preferences.cameraDetection
                )

                SettingsRowDivider()

                behaviorRow(
                    "Microphone Detection",
                    symbol: "mic",
                    description: "What to do when a break is due during a call.",
                    detail: "What happens when a break is due while your microphone is on, as in a call: wait until the microphone is off, show a Gentle break you can skip right away, or take the break as usual.",
                    behavior: $coordinator.preferences.microphoneDetection
                )

                SettingsRowDivider()

                minutesRow(
                    "Return after call",
                    description: "How many minutes after a call the waiting break comes.",
                    detail: "A break that waited for a call comes this many minutes after both the microphone and the camera are off.",
                    value: postponeReturnMinutes,
                    in: 1...10
                )
            }

            SettingsSection("Calendar") {
                SettingsToggleRow(
                    "Calendar Integration",
                    symbol: "calendar",
                    description: "Breaks wait until a calendar event ends.",
                    detail: "No break during an event in your calendar; it waits until the event ends. All-day events do not count.",
                    isOn: permissionChecker.gatedToggle(
                        for: $coordinator.preferences.calendarDetectionEnabled,
                        available: permissionChecker.calendarIntegrationAvailable,
                        onDenied: { showCalendarPermissionAlert = true }
                    )
                )

                if permissionChecker.calendarIntegrationAvailable
                    && coordinator.preferences.calendarDetectionEnabled {
                    SettingsRowDivider()

                    minutesRow(
                        "Look-ahead",
                        description: "Breaks also wait when an event is about to start.",
                        detail: "A break also waits when an event starts within this many minutes, so it does not land just before a meeting.",
                        value: $coordinator.preferences.calendarLookAheadMinutes,
                        in: 1...15
                    )

                    SettingsRowDivider()

                    SettingsRow("Calendars", symbol: "arrow.turn.down.right") {
                        Picker("Calendars", selection: $coordinator.preferences.calendarSelectionMode) {
                            Text("All calendars").tag(CalendarSelectionMode.all)
                            Text("Specific calendars").tag(CalendarSelectionMode.selected)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    if coordinator.preferences.calendarSelectionMode == .selected {
                        Divider()
                        calendarSelection
                    }
                }
            }

            SettingsSection("Screen sharing") {
                SettingsToggleRow(
                    "Screen Sharing",
                    symbol: "rectangle.on.rectangle",
                    description: "No break while you share or record your screen.",
                    detail: "No break while you share or record your screen, so the break screen does not open in front of others.",
                    isOn: $coordinator.preferences.screenSharingDetectionEnabled
                )

                if coordinator.preferences.screenSharingDetectionEnabled {
                    SettingsRowDivider()

                    SettingsRow("After sharing ends", symbol: "arrow.turn.down.right") {
                        Picker("After sharing ends", selection: $coordinator.preferences.screenSharingPostDeferral) {
                            Text("Start break").tag(PostDeferralBehavior.triggerBreak)
                            Text("Skip break").tag(PostDeferralBehavior.skipBreak)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }

            SettingsSection("Idle") {
                SettingsToggleRow(
                    "Idle as Break",
                    symbol: "moon.zzz",
                    description: "If you were away long enough, the break counts as taken.",
                    detail: "If you have been away from the keyboard and mouse for at least as long as the break (and at least a minute) when it is due, the break counts as taken and the break screen does not open.",
                    isOn: $coordinator.preferences.idleDetectionEnabled
                )
                SettingsRowDivider()
                SettingsToggleRow(
                    "Wait for You After a Break",
                    symbol: "figure.walk.arrival",
                    description: "If you're away when a break ends, the countdown starts when you're back.",
                    detail: "If nobody touches the keyboard or mouse in the last 30 seconds of a break, the countdown to the next break waits until you use your Mac again. For example, with a break every 55 minutes: the break ends at 10:05, you come back at 10:12, and the next break comes at 11:07 instead of 11:00. Reading or watching a video without touching anything still counts as away.",
                    isOn: $coordinator.preferences.waitForUserAfterBreak
                )
            }
        }
        .onChange(of: coordinator.preferences.calendarSelectionMode) { _ in
            // Pre-check every calendar when the choice flips to a specific selection, so it
            // starts as a no-op the user then narrows down. Leaving this in the list's task
            // would re-tick everything each time the page is reopened.
            guard coordinator.preferences.needsCalendarPreCheck else { return }
            coordinator.refreshAvailableCalendars()
            coordinator.preferences.selectedCalendarIdentifiers =
                coordinator.availableCalendars.map(\.id)
        }
        .alert("Calendar Permission Required", isPresented: $showCalendarPermissionAlert) {
            Button("Open System Settings") {
                permissionChecker.openSystemSettings(for: .calendar)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Calendar Integration requires calendar access. Grant it in System Settings to enable this feature.")
        }
    }

    private func behaviorRow(
        _ title: LocalizedStringKey,
        symbol: String,
        description: LocalizedStringKey,
        detail: LocalizedStringKey,
        behavior: Binding<DetectionBehavior>
    ) -> some View {
        SettingsRow(title, symbol: symbol, description: description, detail: detail) {
            Picker(title, selection: behavior) {
                Text("Defer break").tag(DetectionBehavior.deferBreak)
                Text("Reduce to Gentle").tag(DetectionBehavior.reduceToGentle)
                Text("Ignore").tag(DetectionBehavior.ignore)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    /// The value sits beside the stepper because Show help can hide the description.
    private func minutesRow(
        _ title: LocalizedStringKey,
        description: LocalizedStringKey? = nil,
        detail: LocalizedStringKey? = nil,
        value: Binding<Int>,
        in range: ClosedRange<Int>
    ) -> some View {
        SettingsRow(title, symbol: "arrow.turn.down.right", description: description, detail: detail) {
            HStack(spacing: SettingsTokens.rowSpacing) {
                Text("\(value.wrappedValue) min")
                    .monospacedDigit()
                    .accessibilityHidden(true)
                Stepper(title, value: value, in: range)
                    .labelsHidden()
                    .accessibilityValue(Text("\(value.wrappedValue) min"))
            }
        }
    }

    private var calendarSelection: some View {
        VStack(alignment: .leading, spacing: SettingsTokens.listItemSpacing) {
            SettingsDescription("Only checked calendars defer breaks")

            if coordinator.availableCalendars.isEmpty {
                // A state, not help text: Show help must leave it visible.
                Text("No calendars found")
                    .font(SettingsTokens.descriptionFont)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(coordinator.availableCalendars) { calendar in
                    Toggle(isOn: calendarBinding(for: calendar)) {
                        VStack(alignment: .leading, spacing: SettingsTokens.rowTextSpacing) {
                            Text(verbatim: calendar.title)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if !calendar.source.isEmpty {
                                Text(verbatim: calendar.source)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SettingsTokens.rowInsets)
        .task { coordinator.refreshAvailableCalendars() }
    }

    private var postponeReturnMinutes: Binding<Int> {
        Binding(
            get: { Int(coordinator.preferences.postponeReturnDelay / 60) },
            set: { coordinator.preferences.postponeReturnDelay = TimeInterval($0 * 60) }
        )
    }

    private func calendarBinding(for calendar: CalendarInfo) -> Binding<Bool> {
        Binding(
            get: { coordinator.preferences.selectedCalendarIdentifiers.contains(calendar.id) },
            set: { coordinator.preferences.setCalendar(calendar.id, isSelected: $0) }
        )
    }
}
