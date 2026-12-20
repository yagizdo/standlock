import Testing
@testable import StandLockCore

@Suite("What's New Tests")
struct WhatsNewTests {
    private static func release(_ version: String) -> WhatsNewRelease {
        WhatsNewRelease(version: version, items: ["Something new"])
    }

    private static let catalog = ["0.21.0", "0.23.0", "0.24.0", "0.10.0", "0.9.0"].map(release)

    /// A wrong version bound shows old notes again, skips a version's notes, or shows notes to a new user.
    @Test(arguments: [
        (nil as String?, "0.24.0", false, [String]()),
        ("0.22.0", "0.24.0", true, ["0.24.0", "0.23.0"]),
        (nil, "0.24.0", true, ["0.24.0", "0.23.0", "0.21.0", "0.10.0", "0.9.0"]),
        ("0.24.0", "0.23.0", true, []),
        ("0.9.0", "0.10.0", true, ["0.10.0"]),
    ])
    func unseenReleases(lastSeen: String?, current: String, onboarded: Bool, expected: [String]) {
        let shown = WhatsNew.unseen(
            lastSeen: lastSeen, current: current, hasCompletedOnboarding: onboarded, releases: Self.catalog
        )
        #expect(shown.map(\.version) == expected)
    }

    @Test(arguments: [("0.24.0", "0.23.0", "0.24.0"), ("0.9.0", "0.10.0", "0.10.0"), (nil as String?, "0.5.0", "0.5.0")])
    func storedVersionNeverGoesDown(lastSeen: String?, current: String, expected: String) {
        #expect(WhatsNew.versionToStore(lastSeen: lastSeen, current: current) == expected)
    }
}
