import SwiftUI

/// The ⓘ beside a row title: opens the row's longer explanation, with its example, in a popover.
/// Show help hides it with the description, so help has one switch.
struct SettingsInfoButton: View {
    @AppStorage(SettingsDescription.showHelpKey) private var showHelp = true
    @EnvironmentObject private var languageStore: LanguageStore
    @State private var isShowing = false

    private let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        if showHelp {
            Button {
                isShowing.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("More information"))
            .popover(isPresented: $isShowing, arrowEdge: .bottom) {
                // A popover is a new hosting root, so the language does not reach it otherwise.
                LocalizedRoot(store: languageStore) {
                    Text(text)
                        .lineSpacing(SettingsTokens.descriptionLineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: SettingsTokens.infoPopoverWidth, alignment: .leading)
                        .padding(SettingsTokens.infoPopoverInset)
                }
            }
        }
    }
}
