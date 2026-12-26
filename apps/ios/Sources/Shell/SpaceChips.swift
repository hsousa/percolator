import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The host's spaces above the sessions list (#1582): a chip each, only the shown one with its name, then New Space.
/// Long press: edit, reorder, remove. Rules: PercolatorUI `Sidebar/Spaces`.
struct SpaceChips: View {
    let host: HostConnection
    let shown: SpaceID?
    let layout: SidebarLayout
    /// Its landing space is marked already. Read here, not by the list: that would re-run the Lists mid-slide.
    let spaces: SpacePrompts
    let show: (SpaceID) -> Void
    let create: () -> Void
    let edit: (SidebarSpace) -> Void
    let remove: (SpaceID) -> Void
    let apply: ([SidebarOp]) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let model = SpaceStripModel(spaces: layout.spaces, shown: spaces.landing ?? shown, activity: host.spaceActivity) { chips(model) }
    }

    private func chips(_ model: SpaceStripModel) -> some View {
        let current = model.items.first(where: \.isCurrent)?.id
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: Spacing.m) {
                    ForEach(model.items) { item in
                        SpaceChip(item: item, show: { show(item.id) }, options: { menu(item.space) })
                            .id(item.id)
                    }
                    Button(action: create) {
                        Image(systemName: "plus")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New Space")
                    .accessibilityIdentifier("space-add")
                }
                .padding(.horizontal, Spacing.l)
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.items.map(\.id))
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: current)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { if let current { proxy.scrollTo(current) } }
            // Nil anchor: the least scroll, none when it is in view.
            .onChange(of: current) { reveal(current, proxy) }
            .onChange(of: model.items.map(\.id)) { reveal(current, proxy) }
        }
        .padding(.vertical, Spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-chips")
    }

    private func reveal(_ id: SpaceID?, _ proxy: ScrollViewProxy) {
        guard let id else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { proxy.scrollTo(id) }
    }

    @ViewBuilder
    private func menu(_ space: SidebarSpace) -> some View {
        Button("Edit Space…", systemImage: "pencil") { edit(space) }
            .accessibilityIdentifier("space-menu-edit")
        let left = SpaceOrder.ops(moving: space.id, .left, in: layout), right = SpaceOrder.ops(moving: space.id, .right, in: layout)
        if !left.isEmpty {
            Button("Move Left", systemImage: "arrow.left") { apply(left) }
                .accessibilityIdentifier("space-menu-move-left")
        }
        if !right.isEmpty {
            Button("Move Right", systemImage: "arrow.right") { apply(right) }
                .accessibilityIdentifier("space-menu-move-right")
        }
        Divider()
        Button("Remove Space…", systemImage: "trash", role: .destructive) { remove(space.id) }
            .accessibilityIdentifier("space-menu-remove")
    }
}

/// Tap shows, long press asks. A `Menu`, not a `Button` with a `contextMenu`: that one stopped opening on a chip that had
/// been tapped before (`SpacesUITests`).
private struct SpaceChip<Options: View>: View {
    let item: SpaceStripModel.Item
    let show: () -> Void
    @ViewBuilder let options: () -> Options

    var body: some View {
        Menu(content: options) {
            HStack(spacing: Spacing.s) {
                SpaceMarkView(mark: item.mark)
                    // The colour marks the current space's icon only: the name stays readable on any of them.
                    .foregroundStyle(item.isCurrent ? AnyShapeStyle(item.space.color.color) : AnyShapeStyle(.secondary))
                    .opacity(item.mark.opacity(isCurrent: item.isCurrent))
                if item.isCurrent { Text(verbatim: item.space.name).lineLimit(1) }
                badge
            }
            .font(.subheadline.weight(item.isCurrent ? .semibold : .regular))
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            .frame(minWidth: 44, minHeight: 44)
            .background(item.isCurrent ? item.space.color.color.opacity(0.17) : Color.primary.opacity(0.055), in: .capsule)
            // An emoji doesn't take the colour, so the wash alone would be a weak mark (#1583).
            .overlay { if item.isCurrent { Capsule().strokeBorder(item.space.color.color, lineWidth: 1.5) } }
            .contentShape(.capsule)
        } primaryAction: {
            show()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuOrder(.fixed)
        .accessibilityLabel(Text(verbatim: item.label))
        .accessibilityAddTraits(item.isCurrent ? .isSelected : [])
        .accessibilityIdentifier("space-chip-\(item.space.name)")
    }

    @ViewBuilder
    private var badge: some View {
        switch item.badge {
        case .waiting(let count):
            Text(count, format: .number)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, Spacing.s)
                .background(.statusWaiting, in: Capsule())
        case .unread:
            Circle().fill(Color.accentColor).frame(width: 9, height: 9)
        case nil:
            EmptyView()
        }
    }
}

/// A space's symbol or letter in the font around it, uncoloured, or its emoji.
struct SpaceMarkView: View {
    let mark: SpaceMark

    var body: some View {
        switch mark {
        case .symbol(let name): Image(systemName: name)
        case .emoji(let emoji): Text(verbatim: emoji)
        case .letter(let letter): Text(verbatim: letter).fontWeight(.semibold)
        }
    }
}
