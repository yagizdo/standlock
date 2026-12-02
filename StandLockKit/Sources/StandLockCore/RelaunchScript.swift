import Foundation

/// The `/bin/sh` arguments that reopen the app once the current process has exited.
///
/// The new process starts only after the old one is gone, so it reads what the old one wrote
/// on `willTerminate`. A reset deletes the defaults domain and the break images in that same
/// gap: nothing of the old process can write after it, so no key or image comes back.
public enum RelaunchScript {
    public static func arguments(
        bundlePath: String, pid: Int32, wipingDefaultsDomain domain: String?, deletingImageFolder folder: URL? = nil
    ) -> [String] {
        [
            "-c",
            #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; "#
                + #"if [ -n "$2" ]; then /usr/bin/defaults delete "$2"; fi; "#
                + #"case "$3" in */\#(BreakImageLibrary.folderName)) /bin/rm -rf -- "$3";; esac; "#
                + #"/usr/bin/open -n "$0""#,
            bundlePath,
            String(pid),
            domain ?? "",
            folder.flatMap(deletableImageFolder) ?? "",
        ]
    }

    /// Only a folder named like the image folder, two levels below the root at least, so a
    /// wrong path can never delete its parent or a home folder.
    static func deletableImageFolder(_ folder: URL) -> String? {
        let standardized = folder.standardizedFileURL
        guard standardized.isFileURL, standardized.lastPathComponent == BreakImageLibrary.folderName,
              standardized.pathComponents.count > 3
        else { return nil }
        return standardized.path
    }
}
