import SwiftUI
import StandLockCore

@main
struct StandLockApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @StateObject private var appCoordinator = AppCoordinator()

    var body: some Scene {
        MenuBarExtra {
            LocalizedRoot(store: appCoordinator.languageStore) {
                MenuBarView(updater: appDelegate.updaterController.updater)
                    .environmentObject(appCoordinator)
                    .environmentObject(appCoordinator.permissionChecker)
                    .environmentObject(appDelegate.updateObserver)
                    .environmentObject(appDelegate.whatsNewStore)
            }
        } label: {
            let state = appCoordinator.nextBreakState
            Image(nsImage: MenuBarIcon.make(
                // The blank beat of the pause-end blink: the ring without its bars.
                appCoordinator.pauseBlinkOff ? .idle : MenuBarIconGlyph(state: state, progress: appCoordinator.breakProgress),
                accessibilityDescription: appCoordinator.languageStore.string(
                    MenuBarIcon.accessibilityTitle(for: state, pomodoroPhase: appCoordinator.pomodoroStatus?.phase)
                )
            ))
            if let timerText = appCoordinator.menuBarTimerText {
                Text(timerText)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)

        Window("Settings", id: SettingsNavigation.windowID) {
            LocalizedRoot(store: appCoordinator.languageStore) {
                SettingsView(
                    navigation: appCoordinator.settingsNavigation,
                    coordinator: appCoordinator,
                    updater: appDelegate.updaterController.updater
                )
                    .environmentObject(appCoordinator)
                    .environmentObject(appCoordinator.permissionChecker)
                    .environmentObject(appCoordinator.themeStore)
                    .environmentObject(appCoordinator.breakImages)
                    .environmentObject(appDelegate.updateObserver)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 620)
        .windowResizability(.contentMinSize)
        // Before `.commands`: the other order removes those commands too.
        .commandsRemoved()
        .commands {
            CommandGroup(replacing: .appSettings) {
                OpenSettingsCommand(navigation: appCoordinator.settingsNavigation)
            }
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(
                    updater: appDelegate.updaterController.updater,
                    observer: appDelegate.updateObserver
                )
            }
        }
    }
}
