import SwiftUI
import StandLockCore

/// A one-line banner after an update. It copies the update banner's shape, so the panel keeps
/// the same height with either one showing.
struct WhatsNewBanner: View {
    @EnvironmentObject private var store: WhatsNewStore
    @EnvironmentObject private var languageStore: LanguageStore
    @State private var isShowingNotes = false
    /// Visible, by occlusion like `MenuBarStatusView`: `onAppear` does not fire for a reopened panel.
    @State private var isOpen = true

    private let tint = Color.accentColor

    var body: some View {
        if let newest = store.pending.first {
            HStack(spacing: 8) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text("New in StandLock \(newest.version)")
                    .font(.caption)
                    .foregroundStyle(tint)
                    .lineLimit(1)
                Spacer()
                Button("See") { isShowingNotes = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $isShowingNotes, arrowEdge: .bottom) {
                        // A popover is a new hosting root, so the language does not reach it otherwise.
                        LocalizedRoot(store: languageStore) { notes(newest: newest.version) }
                    }
                Button {
                    store.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(10)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.25)))
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                guard let window = note.object as? NSWindow, window.isMenuBarPanel else { return }
                let visible = window.occlusionState.contains(.visible)
                if isOpen && !visible { store.panelClosed() }
                isOpen = visible
            }
        }
    }

    private func notes(newest: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(store.pending, id: \.version) { release in
                VStack(alignment: .leading, spacing: 4) {
                    Text("Version \(release.version)")
                        .font(.headline)
                    ForEach(release.items, id: \.self) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•")
                            Text(languageStore.string(key: item))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout)
                    }
                }
            }
            HStack {
                Button("All changes") {
                    NSWorkspace.shared.open(
                        WhatsNew.changelogURL(languageIdentifier: languageStore.locale.identifier, version: newest)
                    )
                    isShowingNotes = false
                    // The panel stays above the browser and does not hide on its own.
                    // `orderOut`, not `close`: see `SettingsNavigation.dismissMenuBarPanel`.
                    NSApp.windows.first(where: \.isMenuBarPanel)?.orderOut(nil)
                }
                Spacer()
                Button("Done") {
                    isShowingNotes = false
                    store.dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
    }
}
