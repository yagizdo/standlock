import Foundation

/// The break screen images: copies the app made, in a folder it owns. Their names are generated
/// here, so a name from a file or from preferences is only compared, never joined into a path
/// unless it has this form.
public enum BreakImageLibrary {
    /// One path component with no space, so the reset shell can check it (`RelaunchScript`).
    public static let folderName = "BreakImages"
    static let releaseBundleIdentifier = "com.yagizdokumaci.standlock"

    /// The release build keeps its images in `~/Library/Application Support/StandLock`, which
    /// the Homebrew cask removes on zap. Any other build uses a folder named after its bundle
    /// identifier, so a Debug or test build never reads or deletes the installed app's images.
    public static func folder(applicationSupport: URL, bundleIdentifier: String?) -> URL {
        ownerFolder(applicationSupport: applicationSupport, bundleIdentifier: bundleIdentifier)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// The app's own folder in Application Support, by the rule above. Files that Reset must not
    /// delete (the local state file) sit here, outside `folderName`.
    public static func ownerFolder(applicationSupport: URL, bundleIdentifier: String?) -> URL {
        let owner = bundleIdentifier == releaseBundleIdentifier ? "StandLock" : (bundleIdentifier ?? "StandLock.unbundled")
        return applicationSupport.appendingPathComponent(owner, isDirectory: true)
    }

    /// `<13 digit milliseconds>-<8 hex>.jpg`. The fixed width sorts by the time it was added.
    public static func isImageName(_ name: String) -> Bool {
        let parts = name.utf8.split(separator: UInt8(ascii: "-"), omittingEmptySubsequences: false)
        guard name.hasSuffix(".jpg"), parts.count == 2 else { return false }
        let time = parts[0], rest = parts[1].dropLast(4)
        return time.count == 13 && time.allSatisfy { (0x30...0x39).contains($0) }
            && rest.count == 8 && rest.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    public static func newImageName(now: Date = Date()) -> String {
        let milliseconds = min(max(Int64(now.timeIntervalSince1970 * 1000), 0), 9_999_999_999_999)
        let time = String(milliseconds)
        let suffix = String(UInt32.random(in: .min ... .max), radix: 16)
        return String(repeating: "0", count: 13 - time.count) + time + "-"
            + String(repeating: "0", count: 8 - suffix.count) + suffix + ".jpg"
    }

    /// The images in the order they were added. Anything else in the folder is ignored, and the
    /// list is cut at `limit`, so a folder filled by another route stays bounded.
    public static func images(in fileNames: [String], limit: Int = BreakSafety.maximumBreakImageCount) -> [String] {
        Array(fileNames.filter(isImageName).sorted().prefix(max(limit, 0)))
    }

    /// The fixed image: the selected name when it is in the list, else the first image.
    public static func selectedImage(_ name: String?, in images: [String]) -> String? {
        if let name, images.contains(name) { return name }
        return images.first
    }
}
