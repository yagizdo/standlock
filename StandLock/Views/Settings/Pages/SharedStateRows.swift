import SwiftUI
import StandLockCore

/// What a script would read from the local state file right now, and where the file is. A leaf that
/// reads the file itself, not the coordinator, so a missing file shows.
struct SharedStateRows: View {
    static let displayPath = (LocalStateFile.sharedURL.path as NSString).abbreviatingWithTildeInPath

    private struct SharedState: Decodable {
        let state: String
        let until: Date?
    }

    let isSharing: Bool
    let navigation: SettingsNavigation
    @State private var shared: SharedState?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TroubleshootingRow("Current status", symbol: "eye", text: statusText) {
                if isSharing, let shared {
                    // Never translated: it is the word a script compares against.
                    Text(verbatim: shared.state)
                        .font(SettingsTokens.descriptionFont.monospaced())
                        .textSelection(.enabled)
                        // A selectable text that changes in place keeps its old word for VoiceOver.
                        .id(shared.state)
                }
            }

            SettingsRowDivider()

            TroubleshootingRow("Status file", symbol: "doc.text", text: Text(verbatim: Self.displayPath)) {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([LocalStateFile.sharedURL])
                }
                .controlSize(.small)
                .disabled(!isSharing || shared == nil)
            }
        }
        .onAppear(perform: read)
        // The scene keeps a closed window, so `onAppear` does not run on a reopen, and a file
        // deleted by hand posts nothing.
        .onReceive(navigation.opened, perform: read)
        .onReceive(DistributedNotificationCenter.default().publisher(for: LocalStateFile.changed)) { _ in read() }
    }

    private var statusText: Text? {
        guard isSharing else { return Text("Sharing is off") }
        guard let shared else { return Text("The file is not there yet") }
        guard let until = shared.until else { return nil }
        return Calendar.current.isDateInToday(until)
            ? Text("Until \(Text(until, style: .time))")
            : Text("Until \(Text(until, format: .dateTime.weekday(.wide).hour().minute()))")
    }

    private func read() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        shared = (try? Data(contentsOf: LocalStateFile.sharedURL)).flatMap { try? decoder.decode(SharedState.self, from: $0) }
    }
}
