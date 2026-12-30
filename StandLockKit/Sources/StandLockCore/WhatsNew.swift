import Foundation

/// The short notes of one release, shown in the menu bar panel after an update.
public struct WhatsNewRelease: Equatable, Sendable {
    public let version: String
    /// English sentences. Each is also a key in the app's string catalog.
    public let items: [String]

    public init(version: String, items: [String]) {
        self.version = version
        self.items = items
    }
}

/// Which release notes a user has not seen yet, and where the full changelog lives.
public enum WhatsNew {
    /// `/release` appends an entry per release.
    public static let releases: [WhatsNewRelease] = [
        WhatsNewRelease(version: "0.23.0", items: [
            "The menu bar icon now shows when breaks are paused, when a break is waiting, and when you have no schedules.",
        ]),
        WhatsNewRelease(version: "0.24.0", items: [
            "You can now pause breaks until tomorrow from the Pause button in the menu bar panel.",
            "Scripts and tools on your Mac can now see when a break starts and ends. Turn it on in Settings › Integrations › Share Status with Other Apps.",
        ]),
        WhatsNewRelease(version: "0.25.0", items: [
            "Breaks can now play a sound when they start. Turn it on in Settings › Break Screen › Sound when a break starts.",
        ]),
        WhatsNewRelease(version: "0.26.0", items: [
            "Settings › Statistics now shows a timeline of your day, your longest stretch between breaks, a weekly comparison and the hours when you skip breaks.",
            "Break sounds can now play on your Mac's speakers even when you wear headphones. Turn it on in Settings › Break Screen › Play sounds on Mac speakers.",
            "If something goes wrong, you can now view a diagnostic report in Settings › Troubleshooting and add it to a bug report. StandLock never sends it.",
        ]),
        WhatsNewRelease(version: "0.27.0", items: [
            "Settings has a new Integrations page. It shows the status your scripts see, a command to try in Terminal and a link to a guide with examples.",
        ]),
    ]

    /// Panel closes with the banner showing, after which it goes away on its own.
    public static let autoDismissCloses = 5

    /// Releases newer than `lastSeen` and not newer than `current`, newest first.
    /// A fresh install sees none. `lastSeen == nil` on an existing install (the first build that
    /// ships this) has no lower bound.
    public static func unseen(
        lastSeen: String?,
        current: String,
        hasCompletedOnboarding: Bool,
        releases: [WhatsNewRelease] = WhatsNew.releases
    ) -> [WhatsNewRelease] {
        if lastSeen == nil && !hasCompletedOnboarding { return [] }
        return releases
            .filter { release in
                !release.items.isEmpty
                    && compare(release.version, current) != .orderedDescending
                    && lastSeen.map { compare($0, release.version) == .orderedAscending } ?? true
            }
            .sorted { compare($0.version, $1.version) == .orderedDescending }
    }

    /// The higher of the two, so a downgrade never lowers the stored version and going back up
    /// does not replay notes.
    public static func versionToStore(lastSeen: String?, current: String) -> String {
        guard let lastSeen, compare(lastSeen, current) == .orderedDescending else { return current }
        return lastSeen
    }

    /// The site changelog in the reader's language; with a version, the page scrolls to that release.
    public static func changelogURL(languageIdentifier: String, version: String?) -> URL {
        let path: String
        switch languageIdentifier {
        case "tr": path = "/tr/changelog"
        case "zh-Hans": path = "/zh/changelog"
        default: path = "/changelog"
        }
        let fragment = version.map { "#v\($0)" } ?? ""
        return URL(string: "https://standlock.app\(path)\(fragment)")!
    }

    private static func compare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: .numeric)
    }
}
