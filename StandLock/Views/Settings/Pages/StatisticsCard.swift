import SwiftUI

/// The frame of a Statistics card: title, optional ⓘ and help line (both hidden by Show help),
/// then the content. States such as "collecting" go in the content, so Show help never hides them.
struct StatisticsCard<Content: View>: View {
    private let title: LocalizedStringKey
    private let info: LocalizedStringKey?
    private let note: LocalizedStringKey?
    private let content: Content

    init(_ title: LocalizedStringKey, info: LocalizedStringKey? = nil, note: LocalizedStringKey? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.info = info
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(title).font(.subheadline).fontWeight(.semibold)
                if let info { SettingsInfoButton(info) }
                Spacer()
            }
            if let note { SettingsDescription(note) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }
}

/// A state a card shows instead of figures ("collecting since", "no data yet"). Never a
/// `SettingsDescription`: Show help must not hide it.
struct StatisticsStateLine: View {
    private let text: Text

    init(_ text: Text) {
        self.text = text
    }

    var body: some View {
        text.font(.callout).foregroundStyle(.secondary)
    }
}

/// One labelled number on a card.
struct StatisticsFigure: View {
    let label: LocalizedStringKey
    let value: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            value.font(.title3).fontWeight(.bold)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}
