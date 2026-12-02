import AppKit
import SwiftUI
import StandLockCore
import Locking

@MainActor
final class OverlayWindowController: LockPresenting {
    private var overlayWindows: [BreakOverlayWindow] = []
    private var eventTapController: EventTapController?
    private var screenObserver: NSObjectProtocol?
    private var focusTimer: Timer?
    private var screenLockTimeout: Task<Void, Never>?
    /// Held while a Pomodoro focus cover is up: the user works away from the Mac, and an idle
    /// display sleep would lock the session, take the cover down and lose its end cue.
    private var keepAwake: NSObjectProtocol?
    private let mediaController = MediaController()
    private let languageStore: LanguageStore
    private let themeStore: ThemeStore
    private let breakImages: BreakImageStore
    private(set) var isShowing: Bool = false

    private var currentLevel: DisciplineLevel?
    private var currentDuration: TimeInterval = 0
    private var currentExercise: Exercise?
    private var currentPreferences: AppPreferences?
    private var currentStatistics: BreakStatistics?
    private var currentEscalationTier: Int = 0
    private var currentNextIntervalLabel: String?
    private var currentCanPostpone = false
    private var currentPomodoroChip: PomodoroChip?
    /// Taken from `breakImages` once per break; a screen change reuses it and reloads nothing.
    private var currentImage: CGImage?
    private var breakStartDate: Date?
    private var lastScreenChangeHandled: Date = .distantPast
    private var policyBeforeOverlay: NSApplication.ActivationPolicy = .accessory

    var onSkip: (() -> Void)?
    var onComplete: (() -> Void)?
    var onEscape: (() -> Void)?
    var onPostpone: (() -> Void)?

    nonisolated init(languageStore: LanguageStore, themeStore: ThemeStore, breakImages: BreakImageStore) {
        self.languageStore = languageStore
        self.themeStore = themeStore
        self.breakImages = breakImages
    }

    func showOverlay(
        level: DisciplineLevel, duration: TimeInterval,
        exercise: Exercise?, preferences: AppPreferences,
        statistics: BreakStatistics, escalationTier: Int = 0,
        nextIntervalLabel: String? = nil, canPostpone: Bool = false,
        pomodoroChip: PomodoroChip? = nil
    ) {
        // Memory only: the image was decoded ahead, off the main thread. Nothing here reads a
        // file, decodes or waits, so a bad image can never delay or block a break.
        let image = preferences.breakScreen.showsImage ? breakImages.ready : nil
        present(
            level: level, duration: duration, exercise: exercise, preferences: preferences,
            statistics: statistics, escalationTier: escalationTier, nextIntervalLabel: nextIntervalLabel,
            canPostpone: canPostpone, pomodoroChip: pomodoroChip, image: image
        )
    }

    private func present(
        level: DisciplineLevel, duration: TimeInterval,
        exercise: Exercise?, preferences: AppPreferences,
        statistics: BreakStatistics, escalationTier: Int,
        nextIntervalLabel: String?, canPostpone: Bool,
        pomodoroChip: PomodoroChip?, image: CGImage?
    ) {
        // An app-modal alert (a permission restart, Sparkle) sits below the overlay and takes
        // every click from it, Skip included, until the break ends. Closing it returns `.abort`.
        if NSApp.modalWindow != nil { NSApp.abortModal() }
        let isRecreation = isShowing
        tearDown()
        if !isRecreation {
            breakStartDate = Date()
        }

        currentLevel = level
        currentDuration = duration
        currentExercise = exercise
        currentPreferences = preferences
        currentStatistics = statistics
        currentEscalationTier = escalationTier
        currentNextIntervalLabel = nextIntervalLabel
        currentCanPostpone = canPostpone
        currentPomodoroChip = pomodoroChip
        currentImage = image

        // Read once per overlay. That is what makes each break pick up the current
        // appearance without this controller subscribing to the store.
        let look = BreakScreenLook.resolve(
            theme: themeStore.current, level: level, breakScreen: preferences.breakScreen, hasImage: image != nil
        )
        for screen in NSScreen.screens {
            let window = BreakOverlayWindow(screen: screen, palette: look.palette, appearance: look.appearance)
            let contentView = ManuscriptBreakView(
                level: level, look: look, totalDuration: duration,
                exercise: exercise, preferences: preferences,
                statistics: statistics, escalationTier: escalationTier,
                nextIntervalLabel: nextIntervalLabel,
                pomodoroChip: pomodoroChip,
                canPostpone: canPostpone,
                backgroundImage: image,
                onSkip: { [weak self] in self?.handleSkip() },
                onPostpone: { [weak self] in self?.handlePostpone() },
                onEscape: { [weak self] in self?.handleEscape() },
                onComplete: { [weak self] in self?.handleComplete() }
            )
            window.setContent(LocalizedRoot(store: languageStore) { contentView })
            window.orderFrontRegardless()
            overlayWindows.append(window)
        }
        isShowing = true

        // Activate the app, not just the window. A menu bar app stays .accessory and
        // inactive, and an inactive app gets no input method: the escape phrase field
        // then receives raw keystrokes, so Pinyin types `nihao` instead of 你好 and no
        // Chinese, Japanese or Korean phrase can ever be entered. `dismissOverlay`
        // restores the policy saved here; the `dismissOverlay` call above has already
        // put back any earlier one, so this is the policy from before the break.
        policyBeforeOverlay = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if level == .strict {
            startEventTap(preferences: preferences)
        }

        forceFocus()
        startFocusEnforcer()

        observeScreenChanges()

        if preferences.pauseMediaDuringBreak {
            mediaController.pause()
        }

        if pomodoroChip?.isFocus == true {
            keepAwake = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "Pomodoro focus cover"
            )
        }
    }

    func dismissOverlay() {
        guard isShowing else { return }
        tearDown()
        breakImages.overlayDidClose()
    }

    /// Takes the overlay down without ending the break for the image store: `present` and a
    /// screen change put it straight back up.
    private func tearDown() {
        guard isShowing else { return }
        screenLockTimeout?.cancel()
        screenLockTimeout = nil
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        focusTimer?.invalidate()
        focusTimer = nil
        if let keepAwake {
            ProcessInfo.processInfo.endActivity(keepAwake)
            self.keepAwake = nil
        }
        eventTapController?.stop()
        eventTapController = nil

        let windows = overlayWindows
        overlayWindows.removeAll()
        isShowing = false
        currentImage = nil

        for window in windows {
            window.contentView = nil
            window.orderOut(nil)
        }

        // Put back what `showOverlay` saved instead of looking for other visible windows:
        // `NSApp.windows` always holds the menu bar item's visible NSStatusBarWindow, so
        // that check kept the app .regular, with a Dock icon and focus, after every break.
        NSApp.setActivationPolicy(policyBeforeOverlay)
    }

    func completeOverlay(lockScreen: Bool) {
        guard lockScreen, SystemScreenLock.request() else {
            dismissOverlay()
            return
        }

        // The coordinator's screen-lock observer dismisses the overlay once macOS locks.
        // Keep covering the desktop during the transition, with a fallback if lock is disabled.
        focusTimer?.invalidate()
        eventTapController?.stop()
        screenLockTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.dismissOverlay()
        }
    }

    private func startEventTap(preferences: AppPreferences) {
        let level = currentLevel ?? .strict
        let policy = level.enforcementPolicy(preferences: preferences)
        let enforcementTier = policy.tier(at: currentEscalationTier)
        let effectiveHold: TimeInterval
        if case .keyCombo(let duration) = enforcementTier.dismissMechanism {
            effectiveHold = duration
        } else {
            effectiveHold = preferences.strictEscapeHoldDuration
        }
        eventTapController = EventTapController(
            escapeHoldDuration: effectiveHold,
            onEscapeTriggered: { [weak self] in
                Task { @MainActor in self?.handleEscape() }
            }
        )
        eventTapController?.startBlocking()
    }

    private func handleSkip() {
        guard screenLockTimeout == nil else { return }
        breakStartDate = nil
        dismissOverlay()
        onSkip?()
    }

    private func handlePostpone() {
        guard screenLockTimeout == nil else { return }
        breakStartDate = nil
        dismissOverlay()
        onPostpone?()
    }

    private func handleComplete() {
        guard isShowing, screenLockTimeout == nil else { return }
        breakStartDate = nil
        onComplete?()
        if isShowing, screenLockTimeout == nil { dismissOverlay() }
    }

    private func handleEscape() {
        guard screenLockTimeout == nil else { return }
        breakStartDate = nil
        dismissOverlay()
        onEscape?()
    }

    private func forceFocus() {
        for window in overlayWindows {
            window.orderFrontRegardless()
        }
        overlayWindows.first?.makeKey()
    }

    private func startFocusEnforcer() {
        focusTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShowing else { return }
                self.forceFocus()
            }
        }
    }

    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenChange()
            }
        }
    }

    private func handleScreenChange() {
        let now = Date()
        guard now.timeIntervalSince(lastScreenChangeHandled) > 2.0 else { return }
        lastScreenChangeHandled = now

        guard isShowing,
              screenLockTimeout == nil,
              let level = currentLevel,
              let prefs = currentPreferences,
              let stats = currentStatistics else { return }

        let elapsed = breakStartDate.map { now.timeIntervalSince($0) } ?? 0
        guard elapsed < currentDuration else {
            handleComplete()
            return
        }

        let remaining = currentDuration - elapsed
        let tier = currentEscalationTier
        let exercise = currentExercise
        let nextLabel = currentNextIntervalLabel
        let canPostpone = currentCanPostpone
        let chip = currentPomodoroChip
        let image = currentImage
        tearDown()
        present(
            level: level, duration: remaining,
            exercise: exercise, preferences: prefs,
            statistics: stats, escalationTier: tier,
            nextIntervalLabel: nextLabel, canPostpone: canPostpone,
            pomodoroChip: chip, image: image
        )
    }
}
