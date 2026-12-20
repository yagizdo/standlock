import SwiftUI
import StandLockCore

struct QuickActionsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var languageStore: LanguageStore
    @Environment(\.openWindow) private var openWindow
    @State private var isConfirmingQuit = false
    @State private var isConfirmingSkip = false

    var body: some View {
        // Tight spacing leaves the two equal pills room for the longest title, Turkish "Duraklat".
        HStack(spacing: 5) {
            if coordinator.isPaused {
                Button {
                    coordinator.resumeSchedule()
                } label: {
                    MenuBarPillLabel("Resume", symbol: "play.fill")
                }
                .buttonStyle(MenuBarPillStyle())
            } else {
                // Asks first: one click next to Pause would count a skipped break.
                Button {
                    isConfirmingSkip = true
                } label: {
                    MenuBarPillLabel("Skip", symbol: "forward.end")
                }
                .buttonStyle(MenuBarPillStyle())
                // Kit ignores both while a session runs: Stop ends it.
                .disabled(!coordinator.schedules.contains(where: \.isEnabled) || coordinator.isBreakActive || inSession)
                .popover(isPresented: $isConfirmingSkip, arrowEdge: .bottom) {
                    LocalizedRoot(store: languageStore) {
                        PanelConfirmationView(
                            title: "Skip the next break?",
                            message: "It counts as a skipped break today, and your breaks in a row go back to zero.",
                            confirmTitle: "Skip",
                            cancel: { isConfirmingSkip = false },
                            confirm: {
                                isConfirmingSkip = false
                                coordinator.skipNextBreak()
                            }
                        )
                    }
                }
                // A break that starts under the question is not the one it asked about.
                .onChange(of: coordinator.isBreakActive) { active in
                    if active { isConfirmingSkip = false }
                }

                Button {
                    showPauseMenu()
                } label: {
                    MenuBarPillLabel("Pause", symbol: "pause.circle")
                }
                .buttonStyle(MenuBarPillStyle())
                .disabled(coordinator.schedules.isEmpty || inSession)
            }

            iconButton("About StandLock", symbol: "info.circle") {
                coordinator.settingsNavigation.open(.about, using: openWindow)
            }

            iconButton("Settings", symbol: "gearshape") {
                coordinator.settingsNavigation.open(.general, using: openWindow)
            }

            iconButton("Quit StandLock", symbol: "power") {
                isConfirmingQuit = true
            }
            .disabled(coordinator.isBreakActive)
            .popover(isPresented: $isConfirmingQuit, arrowEdge: .bottom) {
                // A popover is a new hosting root, so the language does not reach it otherwise.
                LocalizedRoot(store: languageStore) {
                    PanelConfirmationView(
                        title: "Quit StandLock?",
                        message: "You won't get break reminders until you open StandLock again.",
                        confirmTitle: "Quit",
                        cancel: { isConfirmingQuit = false },
                        confirm: { NSApp.terminate(nil) }
                    )
                }
            }
        }
    }

    private var inSession: Bool { coordinator.pomodoroStatus != nil }

    private func iconButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(MenuBarPillStyle())
        .frame(width: 28)
        .help(title)
        .accessibilityLabel(title)
    }

    private func showPauseMenu() {
        let handler = PauseMenuHandler(coordinator: coordinator)
        let menu = NSMenu()

        let item30 = NSMenuItem(title: languageStore.string("30 minutes"), action: #selector(PauseMenuHandler.pause30), keyEquivalent: "")
        item30.target = handler
        menu.addItem(item30)

        let item60 = NSMenuItem(title: languageStore.string("1 hour"), action: #selector(PauseMenuHandler.pause60), keyEquivalent: "")
        item60.target = handler
        menu.addItem(item60)

        let item120 = NSMenuItem(title: languageStore.string("2 hours"), action: #selector(PauseMenuHandler.pause120), keyEquivalent: "")
        item120.target = handler
        menu.addItem(item120)

        menu.addItem(.separator())
        let itemTomorrow = NSMenuItem(title: languageStore.string("Until tomorrow"), action: #selector(PauseMenuHandler.pauseUntilTomorrow), keyEquivalent: "")
        itemTomorrow.target = handler
        menu.addItem(itemTomorrow)

        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

@MainActor
private final class PauseMenuHandler: NSObject {
    let coordinator: AppCoordinator

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    @objc func pause30() { coordinator.pauseSchedule(for: 30 * 60) }
    @objc func pause60() { coordinator.pauseSchedule(for: 60 * 60) }
    @objc func pause120() { coordinator.pauseSchedule(for: 2 * 60 * 60) }
    @objc func pauseUntilTomorrow() {
        let now = Date()
        let calendar = Calendar.current
        // Next local midnight by calendar, not 24 h: a DST day is 23 or 25 h long.
        guard let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return }
        coordinator.pauseSchedule(for: midnight.timeIntervalSince(now))
    }
}
