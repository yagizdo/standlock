import SwiftUI
import StandLockCore

struct ManuscriptBreakView: View {
    let level: DisciplineLevel
    let look: BreakScreenLook
    let totalDuration: TimeInterval
    let exercise: Exercise?
    let preferences: AppPreferences
    let statistics: BreakStatistics
    let enforcementTier: EnforcementTier
    let escalationTierIndex: Int
    let nextIntervalLabel: String?
    let pomodoroChip: PomodoroChip?
    let canPostpone: Bool
    /// Already decoded; nil means the colour background.
    let backgroundImage: CGImage?
    let onSkip: () -> Void
    let onPostpone: () -> Void
    let onEscape: () -> Void
    let onComplete: () -> Void

    @State private var remainingSeconds: TimeInterval
    @State private var isVisible = false
    @State private var splashTexts: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(level: DisciplineLevel, look: BreakScreenLook,
         totalDuration: TimeInterval, exercise: Exercise?,
         preferences: AppPreferences, statistics: BreakStatistics,
         escalationTier: Int = 0,
         nextIntervalLabel: String? = nil,
         pomodoroChip: PomodoroChip? = nil,
         canPostpone: Bool,
         backgroundImage: CGImage? = nil,
         onSkip: @escaping () -> Void,
         onPostpone: @escaping () -> Void,
         onEscape: @escaping () -> Void,
         onComplete: @escaping () -> Void) {
        self.level = level
        self.look = look
        self.totalDuration = totalDuration
        self.exercise = exercise
        self.preferences = preferences
        self.statistics = statistics
        let policy = level.enforcementPolicy(preferences: preferences, isFocusCover: pomodoroChip?.isFocus == true)
        self.enforcementTier = policy.tier(at: escalationTier)
        self.escalationTierIndex = escalationTier
        self.nextIntervalLabel = nextIntervalLabel
        self.pomodoroChip = pomodoroChip
        self.canPostpone = canPostpone
        self.backgroundImage = backgroundImage
        self.onSkip = onSkip
        self.onPostpone = onPostpone
        self.onEscape = onEscape
        self.onComplete = onComplete
        self._remainingSeconds = State(initialValue: totalDuration)
    }

    private var palette: BreakPalette { look.palette }

    /// A focus cover is work time away from the Mac: no break message, and its exits say so.
    private var isFocusCover: Bool { pomodoroChip?.isFocus == true }

    /// An eye break shows only its look-away text.
    private var message: String {
        isFocusCover || pomodoroChip?.isEyeBreak == true ? "" : preferences.breakScreen.displayMessage
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 720
            ZStack {
                backgroundGradient(size: geometry.size)
                if let backgroundImage {
                    BreakBackgroundImage(image: backgroundImage, size: geometry.size)
                }
                vignetteOverlays(size: geometry.size)

                VStack(spacing: 0) {
                    WordmarkView(palette: palette)
                        .padding(.top, 40)

                    Spacer()

                    VStack(spacing: compact ? 16 : 24) {
                        HStack(spacing: 10) {
                            LevelPill(level: level, palette: palette)
                            if let pomodoroChip {
                                PomodoroChipView(chip: pomodoroChip, palette: palette)
                            }
                        }
                        if let nextIntervalLabel, !nextIntervalLabel.isEmpty {
                            NextIntervalLabel(text: nextIntervalLabel, palette: palette)
                        }
                        TimerNumerals(
                            remainingSeconds: remainingSeconds,
                            totalDuration: totalDuration,
                            palette: palette,
                            viewportHeight: geometry.size.height,
                            reduceMotion: reduceMotion
                        )
                        if !message.isEmpty {
                            // Verbatim: user input must not become a string catalog lookup.
                            Text(verbatim: message)
                                .font(BreakTypography.exerciseBody())
                                .foregroundStyle(palette.inkSoft)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .frame(maxWidth: 560)
                        }
                        if let exercise {
                            ExerciseBlock(exercise: exercise, palette: palette)
                        }
                        ActionArea(
                            tier: enforcementTier, palette: palette,
                            preferences: preferences, statistics: statistics,
                            disciplineLevel: level,
                            escalationTier: escalationTierIndex,
                            isFocusCover: isFocusCover,
                            onDismiss: onSkip,
                            onEscape: onEscape
                        )
                        if canPostpone {
                            PostponeButton(palette: palette, isFocusCover: isFocusCover, onPostpone: onPostpone)
                        }
                    }
                    .padding(.horizontal, 40)

                    Spacer()

                    if preferences.breakScreen.showsStatistics {
                        StatsFooter(statistics: statistics, palette: palette)
                            .padding(.bottom, 44)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(isVisible ? 1 : 0)

                if escalationTierIndex >= 2, !splashTexts.isEmpty {
                    Group {
                        SplashLabel(text: splashTexts[0], palette: palette, rotation: -15)
                            .position(x: geometry.size.width * 0.15, y: geometry.size.height * 0.25)
                        if splashTexts.count > 1 {
                            SplashLabel(text: splashTexts[1], palette: palette, rotation: 12)
                                .position(x: geometry.size.width * 0.83, y: geometry.size.height * 0.35)
                        }
                        if splashTexts.count > 2 {
                            SplashLabel(text: splashTexts[2], palette: palette, rotation: -8)
                                .position(x: geometry.size.width * 0.20, y: geometry.size.height * 0.72)
                        }
                    }
                    .allowsHitTesting(false)
                    .opacity(isVisible ? 1 : 0)
                }
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(look.colorScheme)
        .onAppear {
            if escalationTierIndex >= 2 {
                splashTexts = Array([
                    "Ctrl+Z won't fix your posture",
                    "Two minutes. You'll survive.",
                    "Even CPUs need cooling breaks",
                    "Stretch now, debug later",
                    "Consecutive skip detected",
                    "Screen time: hours. Break time: refused.",
                    "Standing: surprisingly not fatal",
                    "Brief pause. Big difference.",
                    "The chair isn't going anywhere",
                    "You're still here?",
                    "Never gonna give you up",
                    "This is fine.",
                    "One does not simply skip breaks",
                    "I'm in this picture and I don't like it",
                    "Go touch some grass",
                    "git commit -m \"touched grass\"",
                    "sudo stand up",
                    "Have you tried turning yourself off and on?",
                    "It works on my spine",
                    "LGTM. Now stand up.",
                ].shuffled().prefix(3))
            }
            if reduceMotion {
                isVisible = true
            } else {
                withAnimation(.easeOut(duration: 0.25)) {
                    isVisible = true
                }
            }
        }
        .task { await startCountdown() }
    }

    @ViewBuilder
    private func backgroundGradient(size: CGSize) -> some View {
        RadialGradient(
            colors: [palette.paper, palette.paperEdge],
            center: .center,
            startRadius: 0,
            endRadius: max(size.width, size.height)
        )
    }

    @ViewBuilder
    private func vignetteOverlays(size: CGSize) -> some View {
        RadialGradient(
            colors: [palette.wash.opacity(0.05), Color.clear],
            center: .topLeading,
            startRadius: 0,
            endRadius: size.width * 0.7
        )
        .allowsHitTesting(false)

        RadialGradient(
            colors: [palette.wash.opacity(0.05), Color.clear],
            center: .bottomTrailing,
            startRadius: 0,
            endRadius: size.width * 0.7
        )
        .allowsHitTesting(false)
    }

    private func startCountdown() async {
        let end = Date().addingTimeInterval(remainingSeconds)
        while remainingSeconds > 0 {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            remainingSeconds = breakSecondsRemaining(until: end)
        }
        if !reduceMotion {
            withAnimation(.easeOut(duration: 0.3)) {
                isVisible = false
            }
            try? await Task.sleep(for: .milliseconds(300))
        } else {
            isVisible = false
        }
        guard !Task.isCancelled else { return }
        onComplete()
    }
}

// MARK: - Postpone Button

private struct PostponeButton: View {
    let palette: BreakPalette
    let isFocusCover: Bool
    let onPostpone: () -> Void

    @State private var isPressed = false

    var body: some View {
        Button(action: onPostpone) {
            VStack(spacing: 4) {
                Text("Postpone")
                    .font(BreakTypography.label(size: 14, weight: .medium))
                    .foregroundStyle(palette.ink.opacity(isPressed ? 0.7 : 1))
                Rectangle()
                    .fill(palette.ink.opacity(isPressed ? 0.7 : 1))
                    .frame(height: 1)
            }
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityHint(isFocusCover ? Text("Focus comes back after your call") : Text("The break comes back after your call"))
        .onLongPressGesture(minimumDuration: .infinity, pressing: { pressing in
            isPressed = pressing
        }, perform: {})
    }
}

// MARK: - Splash Label

private struct SplashLabel: View {
    let text: String
    let palette: BreakPalette
    var rotation: Double = -12

    @State private var isPulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(LocalizedStringKey(text))
            .font(BreakTypography.label(size: 16, weight: .bold))
            .foregroundStyle(palette.accent)
            .rotationEffect(.degrees(rotation))
            .scaleEffect(isPulsing ? 1.06 : 1.0)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}
