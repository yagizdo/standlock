import Foundation
import StandLockCore

/// Which release notes the menu bar panel still shows, and when the banner goes away.
///
/// The three keys sit outside `preferences`, like `hasCompletedOnboarding`, so an older build
/// ignores them. Owned by `AppDelegate`, not `AppCoordinator`: this is panel state only.
@MainActor
final class WhatsNewStore: ObservableObject {
    static let lastSeenKey = "whatsNewLastSeenVersion"
    static let closesKey = "whatsNewPanelCloses"
    /// The newest version the close count belongs to: a newer update starts its own count.
    static let countedVersionKey = "whatsNewCountedVersion"

    @Published private(set) var pending: [WhatsNewRelease]

    private let defaults: UserDefaults
    private let currentVersion: String

    /// `hasCompletedOnboarding` is read once, here. A fresh install writes the version at once,
    /// so onboarding finishing later shows nothing and the first real update shows its notes.
    init(
        defaults: UserDefaults = .standard,
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
        hasCompletedOnboarding: Bool = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
    ) {
        self.defaults = defaults
        self.currentVersion = currentVersion

        let lastSeen = defaults.string(forKey: Self.lastSeenKey)
        pending = WhatsNew.unseen(
            lastSeen: lastSeen, current: currentVersion, hasCompletedOnboarding: hasCompletedOnboarding
        )
        guard let newest = pending.first?.version else {
            // Nothing to show: a version with no notes moves the key forward too.
            defaults.set(WhatsNew.versionToStore(lastSeen: lastSeen, current: currentVersion), forKey: Self.lastSeenKey)
            return
        }
        if defaults.string(forKey: Self.countedVersionKey) != newest {
            defaults.set(0, forKey: Self.closesKey)
            defaults.set(newest, forKey: Self.countedVersionKey)
        }
    }

    func dismiss() {
        defaults.set(
            WhatsNew.versionToStore(lastSeen: defaults.string(forKey: Self.lastSeenKey), current: currentVersion),
            forKey: Self.lastSeenKey
        )
        defaults.set(0, forKey: Self.closesKey)
        pending = []
    }

    /// Called by the visible banner only, when the panel closes, so the banner never vanishes
    /// while the user looks at it and a banner hidden behind the update banner never counts.
    func panelClosed() {
        let closes = defaults.integer(forKey: Self.closesKey) + 1
        defaults.set(closes, forKey: Self.closesKey)
        if closes >= WhatsNew.autoDismissCloses { dismiss() }
    }
}
