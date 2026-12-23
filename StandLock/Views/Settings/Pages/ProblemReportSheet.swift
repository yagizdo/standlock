import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The whole report, readable before anything leaves the app. The app sends nothing: Copy and
/// Save are local, and the GitHub button opens a new issue whose URL holds fixed text only.
struct ProblemReportSheet: View {
    let text: String
    let onClose: () -> Void

    @EnvironmentObject private var languageStore: LanguageStore
    @State private var isCopied = false
    @State private var copies = 0
    @State private var saveError: String?

    private static let issueURL: URL? = {
        var components = URLComponents(string: "https://github.com/yagizdo/StandLock/issues/new")
        components?.queryItems = [
            URLQueryItem(name: "title", value: "Problem report: "),
            URLQueryItem(name: "body", value: """
                What happened?


                What did you expect?


                <details>
                <summary>Diagnostic report</summary>

                ```text
                Replace this line with the report. StandLock copied it to your clipboard.
                ```

                </details>
                """),
        ]
        return components?.url
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsTokens.rowSpacing) {
            Text("Diagnostic Report")
                .font(.headline)
            Text("This is the whole report. Names, anything you typed and file paths are left out. It does show when you took breaks and were away in the last 24 hours. GitHub issues are public, so read it before you post it.")
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                Text(verbatim: text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .border(Color(nsColor: .separatorColor))

            Text("Open GitHub Issue copies the report and opens a new issue in your browser. Paste the report there.")
                .font(SettingsTokens.descriptionFont)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Open GitHub Issue", action: openIssue)
                Spacer()
                Button("Save…", action: save)
                Button(isCopied ? "Copied" : "Copy", action: copy)
                // No default button: Return must not publish anything.
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
        .task(id: copies) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
        .alert(
            Text("Could Not Save the Report"),
            isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } }),
            presenting: saveError
        ) { _ in
            Button("OK") {}
        } message: { message in
            Text(verbatim: message)
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        isCopied = true
        copies += 1
        NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested, userInfo: [
            .announcement: languageStore.string("Copied"),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func openIssue() {
        copy()
        if let url = Self.issueURL { NSWorkspace.shared.open(url) }
    }

    private func save() {
        // The sheet's own window: the click made it key. Never `runModal`: a break can start under it.
        guard let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "StandLock Report.txt"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
            } catch {
                // The panel's sheet must be gone before the alert attaches.
                let message = error.localizedDescription
                DispatchQueue.main.async { saveError = message }
            }
        }
    }
}
