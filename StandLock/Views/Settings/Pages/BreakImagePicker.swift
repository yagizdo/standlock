import AppKit
import SwiftUI
import StandLockCore

/// The user's break screen images as small cards, built like `MenuScenePicker`: a click picks
/// the fixed image, the "+" card adds pictures, and every card has a remove button that keyboard
/// and VoiceOver reach, plus Remove in its context menu. Files and folders dragged from Finder
/// go through the same import as the "+" card.
struct BreakImagePicker: View {
    @ObservedObject var store: BreakImageStore
    @EnvironmentObject private var languageStore: LanguageStore
    /// The fixed image's name; nil means the first image.
    @Binding var selection: String?
    /// False while a different image shows each break: no card is the fixed one then.
    let marksSelection: Bool
    @State private var isDropTargeted = false

    private enum Card: Hashable {
        case image(String)
        case add
    }

    private static let columns = 3
    private static let width: CGFloat = 128
    private static let height: CGFloat = 72

    private var selected: String? {
        BreakImageLibrary.selectedImage(selection, in: store.images)
    }

    private var rows: [[Card]] {
        let cards = store.images.map(Card.image) + (store.images.count < BreakSafety.maximumBreakImageCount ? [.add] : [])
        return stride(from: 0, to: cards.count, by: Self.columns).map {
            Array(cards[$0..<min($0 + Self.columns, cards.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsTokens.rowTextSpacing) {
            // Not a `LazyVGrid`: on macOS 15 Tab reached only the first card in one.
            Grid(horizontalSpacing: SettingsTokens.cardSpacing, verticalSpacing: SettingsTokens.cardSpacing) {
                ForEach(rows, id: \.self) { row in
                    GridRow {
                        ForEach(row, id: \.self) { card in
                            switch card {
                            case .image(let name): imageCard(name)
                            case .add: addCard
                            }
                        }
                    }
                }
            }
            status
        }
        // Starts where the row titles start, so the cards line up with the text above and below.
        .padding(SettingsTokens.rowInsets)
        .padding(.leading, SettingsTokens.rowTextInset - SettingsTokens.rowInsets.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            // Dashed, so the drop target does not rest on colour alone.
            if isDropTargeted && !store.isImporting {
                RoundedRectangle(cornerRadius: SettingsTokens.chipRadius)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: drop)
        .onAppear { store.loadThumbnails() }
        .onChange(of: store.images) { _ in store.loadThumbnails() }
    }

    private func imageCard(_ name: String) -> some View {
        let index = (store.images.firstIndex(of: name) ?? 0) + 1
        let isSelected = marksSelection && selected == name
        return ZStack(alignment: .topTrailing) {
            Button {
                selection = name
            } label: {
                thumbnail(name)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: SettingsTokens.previewRadius)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .padding(SettingsTokens.chipRadius - SettingsTokens.previewRadius)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Image \(index) of \(store.images.count)"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .contextMenu {
                Button("Remove", role: .destructive) { remove(name) }
            }
            .onDeleteCommand { remove(name) }
            // VoiceOver reads the card before its remove button, as Tab reaches them.
            .accessibilitySortPriority(1)

            Button {
                remove(name)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .padding(3)
            .accessibilityLabel(Text("Remove image \(index)"))
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func thumbnail(_ name: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: SettingsTokens.chipRadius)
        if let image = store.thumbnails[name] {
            Image(decorative: image, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: Self.width, height: Self.height)
                .clipShape(shape)
        } else {
            shape
                .fill(Color.secondary.opacity(0.12))
                .frame(width: Self.width, height: Self.height)
        }
    }

    private var addCard: some View {
        Button(action: openPanel) {
            RoundedRectangle(cornerRadius: SettingsTokens.chipRadius)
                .fill(Color.secondary.opacity(0.12))
                .overlay {
                    if store.isImporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "plus").font(.title2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: Self.width, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.isImporting)
        .accessibilityLabel(Text("Add Images"))
    }

    /// Status lines, never hidden by Show help.
    @ViewBuilder
    private var status: some View {
        switch store.importStatus {
        case .running(let done, let total):
            statusLine(Text("Adding images: \(done) of \(total)"))
        case .finished(let summary):
            VStack(alignment: .leading, spacing: 2) {
                if !summary.added.isEmpty {
                    statusLine(Text("Added \(summary.added.count) images."))
                } else if summary.refusedCount == 0 {
                    statusLine(Text("No pictures found."))
                }
                ForEach(summary.refused.keys.sorted(), id: \.self) { reason in
                    statusLine(refusalText(reason, count: summary.refused[reason] ?? 0))
                }
            }
        case nil:
            EmptyView()
        }
    }

    private func statusLine(_ text: Text) -> some View {
        text.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func refusalText(_ reason: BreakImageFile.Refusal, count: Int) -> Text {
        switch reason {
        case .notImage: Text("\(count) not added: not a picture StandLock can open")
        case .tooLarge: Text("\(count) not added: larger than \(BreakSafety.maximumBreakImageSourceBytes / 1_000_000) MB")
        case .tooManyPixels: Text("\(count) not added: more than \(BreakSafety.maximumBreakImageSourcePixels / 1_000_000) megapixels")
        case .unreadable: Text("\(count) not added: could not be read")
        case .notSaved: Text("\(count) not added: could not be saved. Check that your disk has free space.")
        case .listFull: Text("\(count) not added: you can keep up to \(BreakSafety.maximumBreakImageCount) images")
        }
    }

    /// The next image becomes the fixed one, so removing the selected card does not jump to the first.
    private func remove(_ name: String) {
        if selected == name, let index = store.images.firstIndex(of: name) {
            let rest = store.images.filter { $0 != name }
            selection = rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
        }
        store.remove(name)
    }

    /// Finder file URLs only: Photos and browsers send file promises, which SwiftUI does not
    /// receive. Refused while an import runs; the status line already says why.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !store.isImporting else { return false }
        // Every load starts before this returns, as `onDrop` requires; the stream's build closure
        // runs now. The handlers run off the main thread and only yield into the stream.
        let loaded = AsyncStream<(Int, URL?)> { continuation in
            for (index, provider) in providers.enumerated() {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.yield((index, url)) }
            }
        }
        let count = providers.count
        Task {
            var urls = [URL?](repeating: nil, count: count)
            for await (index, url) in loaded.prefix(count) { urls[index] = url }
            // One call for the whole drop, in the order dropped: `add` refuses while an import runs.
            store.add(urls.compactMap { $0 })
        }
        return true
    }

    /// A sheet on the Settings window, never `runModal`: a break must be able to open under it.
    private func openPanel() {
        guard let window = NSApp.windows.first(where: { $0.delegate is SettingsWindowDelegate }) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = languageStore.string("Choose pictures, or a folder that holds them.")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            store.add(panel.urls)
        }
    }
}
