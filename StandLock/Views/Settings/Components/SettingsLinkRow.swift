import SwiftUI

/// A row that opens a web page.
struct SettingsLinkRow: View {
    private let title: LocalizedStringKey
    private let symbol: String
    private let description: LocalizedStringKey?
    private let url: String

    init(_ title: LocalizedStringKey, symbol: String = "link", description: LocalizedStringKey? = nil, url: String) {
        self.title = title
        self.symbol = symbol
        self.description = description
        self.url = url
    }

    var body: some View {
        Link(destination: URL(string: url)!) {
            SettingsRow(title, symbol: symbol, description: description) {
                Image(systemName: "arrow.up.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
