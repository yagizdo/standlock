import SwiftUI

/// Title and optional description on the left, control on the right. Warnings and errors do not
/// go in `description`: Show help hides it. `symbol` is required so a new row cannot forget its
/// chip; nil is for a row that draws its own status mark. `detail` is the longer explanation behind
/// the ⓘ beside the title; `description` stays one short line.
struct SettingsRow<Control: View>: View {
    @Environment(\.settingsRowTone) private var tone

    private let title: LocalizedStringKey
    private let symbol: String?
    private let description: LocalizedStringKey?
    private let detail: LocalizedStringKey?
    private let control: Control

    init(
        _ title: LocalizedStringKey,
        symbol: String?,
        description: LocalizedStringKey? = nil,
        detail: LocalizedStringKey? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.symbol = symbol
        self.description = description
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: SettingsTokens.rowSpacing) {
            if let symbol {
                SettingsIconChip(symbol: symbol, tone: tone, size: SettingsTokens.rowChipSize)
            }

            VStack(alignment: .leading, spacing: SettingsTokens.rowTextSpacing) {
                HStack(spacing: SettingsTokens.stripItemSpacing) {
                    Text(title)
                    if let detail {
                        SettingsInfoButton(detail)
                    }
                }
                if let description {
                    SettingsDescription(description)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            control
        }
        .padding(SettingsTokens.rowInsets)
        .frame(minHeight: SettingsTokens.rowMinHeight)
    }
}
