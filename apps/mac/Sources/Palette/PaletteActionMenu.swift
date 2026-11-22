import PercolatorUI
import SwiftUI

/// The ⌘K action list as a child glass menu (#904): floats at the palette's bottom-right over the list, which stays visible
/// behind it. Header = the row's title, the actions with keycaps (↵, ⌘↵), its own field at the bottom. Keys are the panel's
/// (`PaletteKeys` -> `PaletteModel.actionList`); clicks run rows.
struct PaletteActionMenu: View {
    @Bindable var model: PaletteModel
    let list: PaletteActionList
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    static let width: CGFloat = 300
    static let maxListHeight: CGFloat = 220

    var body: some View {
        let motion = PalettePanelMotion(reduceMotion: reduceMotion)
        VStack(spacing: 0) {
            Text(list.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.s)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(list.title)
                .accessibilityIdentifier("palette-action-menu-title")
            Divider()
            actions
            Divider()
            TextField("Search for actions…", text: $model.fieldText)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.s)
                .accessibilityIdentifier("palette-action-field")
        }
        .frame(width: Self.width)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .scaleEffect(shown ? 1 : motion.hiddenScale, anchor: .bottomTrailing)
        .opacity(shown ? 1 : 0)
        .padding(Spacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("palette-action-menu")
        .onAppear {
            withAnimation(.easeOut(duration: motion.appear)) { shown = true }
            Task { @MainActor in fieldFocused = true }
        }
    }

    private var actions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(list.actions.enumerated()), id: \.element.id) { index, action in
                    if index == 2 { Divider().padding(.vertical, Spacing.xs) }
                    HStack(spacing: Spacing.m) {
                        if let symbol = action.symbol { Image(systemName: symbol).frame(width: 18) }
                        Text(action.title).lineLimit(1)
                        Spacer()
                        if let chord = Self.chord(at: index) { PaletteKeycaps(keys: chord) }
                    }
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.s)
                    .background(index == list.selected ? Color.accentColor.opacity(0.2) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture { model.performAction(at: index) }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("palette-action-\(action.id)")
                    .accessibilityAddTraits(index == list.selected ? .isSelected : [])
                }
            }
            .padding(Spacing.xs)
        }
        .frame(maxHeight: Self.maxListHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The chord an action at `index` runs on from the row: the footer's ↵ and ⌘↵.
    static func chord(at index: Int) -> String? {
        switch index {
        case 0: "↵"
        case 1: "⌘↵"
        default: nil
        }
    }

}
