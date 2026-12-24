import SwiftUI

struct IntegrationsSettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    let navigation: SettingsNavigation

    private static let command = "plutil -extract state raw -o - "
        + SharedStateRows.displayPath.replacingOccurrences(of: " ", with: "\\ ")

    var body: some View {
        SettingsPageLayout("Integrations") {
            SettingsSection {
                SettingsToggleRow(
                    "Share Status with Other Apps",
                    symbol: "dot.radiowaves.left.and.right",
                    description: "Scripts and tools on this Mac can follow your breaks",
                    detail: "While this is on, StandLock writes its current state to a small file on your Mac and deletes the file when it quits. A script can read it, for example to turn a keyboard light red during a break. The file only reports: nothing can change StandLock through it.",
                    isOn: $coordinator.preferences.sharesLocalState
                )
            }

            SettingsSection("What scripts see") {
                SharedStateRows(isSharing: coordinator.preferences.sharesLocalState, navigation: navigation)
                SettingsRowDivider()
                commandRow
            }

            SettingsSection {
                SettingsLinkRow(
                    "Integration guide",
                    symbol: "book",
                    description: "Examples for Shortcuts and Terminal scripts, in English",
                    url: "https://standlock.app/integrations"
                )
            }
        }
    }

    private var commandRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow("Try it in Terminal", symbol: "terminal", description: "Prints the current status, such as working or break") {
                EmptyView()
            }

            HStack {
                Text(verbatim: Self.command)
                    .font(SettingsTokens.descriptionFont.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.command, forType: .string)
                }
                .controlSize(.small)
            }
            .padding(.leading, SettingsTokens.rowTextInset)
            .padding(.trailing, SettingsTokens.rowInsets.trailing)
            .padding(.bottom, SettingsTokens.rowInsets.bottom)
        }
    }
}
