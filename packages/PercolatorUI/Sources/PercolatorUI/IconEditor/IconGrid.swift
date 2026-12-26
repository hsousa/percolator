import SwiftUI

/// The icon editor's searchable grid (symbols, emoji): a search field over buttons, the current one washed in `tint`.
struct IconGrid<Cell: View>: View {
    let items: [String]
    let current: String?
    let tint: Color
    let prompt: Text
    /// A button's id is this plus its item.
    let idPrefix: String
    /// An item in words (tooltip, accessibility).
    let label: (String) -> String
    /// What an empty search says, and its id.
    var empty: (text: Text, id: String)?
    @Binding var query: String
    let onPick: (String) -> Void
    @ViewBuilder let cell: (String) -> Cell
    #if os(iOS)
    /// A finger-sized cell that grows with the text size.
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44
    #else
    private let size: CGFloat = 32
    #endif

    var body: some View {
        VStack(spacing: Spacing.m) {
            TextField(text: $query, prompt: prompt) { prompt }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                // Symbol names are lowercase, and no words.
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("icon-picker-search")
            #if os(iOS)
            // No scroll view of its own: the form around it scrolls.
            if items.isEmpty, let empty { nothing(empty).frame(minHeight: size) } else { grid }
            #else
            if items.isEmpty, let empty { nothing(empty).frame(height: 164) } else { ScrollView { grid }.frame(height: 164) }
            #endif
        }
    }

    private func nothing(_ empty: (text: Text, id: String)) -> some View {
        empty.text.foregroundStyle(.secondary).frame(maxWidth: .infinity).accessibilityIdentifier(empty.id)
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: Spacing.xs)], spacing: Spacing.xs) {
            ForEach(items, id: \.self) { item in
                Button { onPick(item) } label: {
                    cell(item)
                        .frame(width: size, height: size)
                        .background(item == current ? AnyShapeStyle(tint.opacity(0.25)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(label(item))
                .accessibilityLabel(Text(verbatim: label(item)))
                .accessibilityAddTraits(item == current ? .isSelected : [])
                .accessibilityIdentifier(idPrefix + item)
            }
        }
    }
}
