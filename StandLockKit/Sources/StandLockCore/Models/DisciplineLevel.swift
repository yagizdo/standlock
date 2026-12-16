public enum DisciplineLevel: String, Codable, Sendable, CaseIterable {
    case gentle
    case firm
    case strict

    /// A Pomodoro session's level: the strictest of the enabled schedules, Gentle with none (S87).
    public static func strictest(of levels: [DisciplineLevel]) -> DisciplineLevel {
        levels.max { allCases.firstIndex(of: $0)! < allCases.firstIndex(of: $1)! } ?? .gentle
    }

    public var displayName: String {
        switch self {
        case .gentle: "Gentle"
        case .firm: "Firm"
        case .strict: "Strict"
        }
    }

    /// The stepper's top number. A stored Gentle value above it means no limit. Firm is capped
    /// here, where it is read, so a settings file or an edited preference cannot lift it.
    public static let maximumDailySkipLimit = 20

    public func dailySkipLimit(preferences: AppPreferences) -> Int? {
        switch self {
        case .gentle:
            preferences.gentleDailySkipLimit > Self.maximumDailySkipLimit ? nil : preferences.gentleDailySkipLimit
        case .firm: min(preferences.firmDailySkipLimit, Self.maximumDailySkipLimit)
        case .strict: nil
        }
    }

    /// Whether the overlay swaps its skip for the emergency exit. A focus cover's skips are not
    /// counted, so the break skips of the day cannot take its way out.
    public func dailySkipLimitReached(preferences: AppPreferences, skipsToday: Int, isFocusCover: Bool) -> Bool {
        guard !isFocusCover, let limit = dailySkipLimit(preferences: preferences) else { return false }
        return skipsToday >= limit
    }

    public var description: String {
        switch self {
        case .gentle: "Full-screen overlay with immediate skip button"
        case .firm: "Overlay with delayed skip and phrase-to-escape"
        case .strict: "Full input blocking with emergency escape combo"
        }
    }
}

extension DisciplineLevel {
    public func enforcementPolicy(preferences: AppPreferences, isFocusCover: Bool = false) -> EnforcementPolicy {
        switch self {
        case .gentle:
            return EnforcementPolicy(tiers: [
                EnforcementTier(skipDelay: 0, dismissMechanism: .button),
                EnforcementTier(skipDelay: 5, dismissMechanism: .button),
                EnforcementTier(skipDelay: 10, dismissMechanism: .findButton(count: 8, attempts: 3)),
                EnforcementTier(skipDelay: 12, dismissMechanism: .crateOpening(slotCount: 12, maxAttempts: 3)),
                EnforcementTier(skipDelay: 14, dismissMechanism: .slotMachine(reelCount: 3, maxAttempts: 3)),
                EnforcementTier(skipDelay: 16, dismissMechanism: .typePhrase(phrase: "My legs are decorative", requiresConfirmation: false)),
            ])
        case .firm:
            // A cover swaps only the shipped default, so an untypeable phrase still falls back to
            // a phrase that can be typed. A phrase the user set is the same on breaks and covers.
            let typed = BreakSafety.escapePhrase(preferences.firmEscapePhrase)
            let phrase = isFocusCover && typed == AppPreferences.defaultFirmEscapePhrase
                ? AppPreferences.defaultFocusCoverEscapePhrase : typed
            let base = preferences.firmSkipDelay
            return EnforcementPolicy(tiers: [
                EnforcementTier(skipDelay: BreakSafety.skipDelay(base), dismissMechanism: .typePhrase(phrase: phrase, requiresConfirmation: false)),
                EnforcementTier(skipDelay: BreakSafety.skipDelay(base + 5), dismissMechanism: .typePhrase(phrase: phrase, requiresConfirmation: false)),
                EnforcementTier(skipDelay: BreakSafety.skipDelay(base + 10), dismissMechanism: .slotMachine(reelCount: 3, maxAttempts: 3)),
                EnforcementTier(skipDelay: BreakSafety.skipDelay(base + 15), dismissMechanism: .typePhrase(phrase: phrase, requiresConfirmation: true)),
                EnforcementTier(skipDelay: BreakSafety.skipDelay(base + 20), dismissMechanism: .roastChallenge(sentenceCount: 3)),
            ])
        case .strict:
            let hold = preferences.strictEscapeHoldDuration
            return EnforcementPolicy(tiers: [
                EnforcementTier(skipDelay: 0, dismissMechanism: .keyCombo(duration: BreakSafety.escapeHoldDuration(hold))),
                EnforcementTier(skipDelay: 0, dismissMechanism: .keyCombo(duration: BreakSafety.escapeHoldDuration(hold + 5))),
                EnforcementTier(skipDelay: 0, dismissMechanism: .keyCombo(duration: BreakSafety.escapeHoldDuration(hold + 10))),
                EnforcementTier(skipDelay: 0, dismissMechanism: .keyCombo(duration: BreakSafety.escapeHoldDuration(hold + 15))),
            ])
        }
    }
}
