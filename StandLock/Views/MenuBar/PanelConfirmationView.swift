import SwiftUI

/// Asks before a panel button does something that cannot be taken back: Quit, Skip and Break now. A popover,
/// not a modal alert: a break that starts while a modal alert is up would cover the alert and
/// leave the overlay unable to take clicks.
struct PanelConfirmationView: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let confirmTitle: LocalizedStringKey
    /// False leaves Return unbound, so a stray key press cannot start a break (HIG: no default
    /// button when people must read first). Esc still cancels.
    var confirmIsDefault = true
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: confirm)
                    .keyboardShortcut(confirmIsDefault ? .defaultAction : nil)
            }
            .controlSize(.regular)
        }
        .padding(14)
        .frame(width: 240)
    }
}
