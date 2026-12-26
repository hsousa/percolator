import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The host's spaces above the sidebar's list (#1580): an icon each, the shown one in its colour, then a New Space
/// button. Hidden with one space. Rules: PercolatorUI `Sidebar/Spaces`.
struct SpaceStrip: View {
    let scene: SceneModel
    let host: HostScope
    /// The sidebar row being dragged; the drop itself reads the payload.
    let draggedRow: SidebarRowID?
    /// Sends a drop's ops.
    let apply: ([SidebarOp]) -> Void
    @State private var tracking = SpaceStripTracking()
    @State private var target: SpaceStripDrop.Target?
    @State private var draggedSpace: SpaceID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let store = host.store, layout = store.sidebar
        if store.supportsSpaces, let model = SpaceStripModel(
            spaces: layout.spaces, shown: scene.landingSpace ?? scene.shownSpace(in: layout), activity: host.connection.spaceActivity) {
            HStack(spacing: Spacing.xs) {
                icons(model)
                Button("New Space", systemImage: "plus") { scene.spaceForm = SpaceFormRequest(mode: .create) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: SpaceIconButton.size.height)
                    .contentShape(Rectangle())
                    .help("New Space")
                    .accessibilityIdentifier("space-add")
            }
            .padding(.horizontal, Spacing.l)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tracking.strip = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("space-strip")
            .onDragSessionUpdated { drag in
                switch drag.phase {
                case .initial, .active: if draggedSpace != tracking.source { draggedSpace = tracking.source }
                case .ended, .dataTransferCompleted: endDrag()
                default: break
                }
            }
            // One destination for the rows and the icons: a drop destination per icon would take their clicks.
            .dropDestination(for: SpaceStripItem.self) { items, session in
                let x = tracking.strip.minX + session.location.x
                endDrag()
                guard let item = items.first else { return }
                if let clicked = SpaceStripDrop.slippedClick(item, at: x, frames: tracking.frames, visible: tracking.icons) {
                    return scene.showSpace(clicked, in: host.store)
                }
                guard let target = target(item, at: x) else { return }
                apply(SpaceStripDrop.ops(item, to: target, in: host.store.sidebar))
            }
            .onDropSessionUpdated { session in
                switch session.phase {
                case .entering, .active: hover(at: tracking.strip.minX + session.location.x)
                default: hover(at: nil)
                }
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: target)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.items.map(\.id))
        }
    }

    private func icons(_ model: SpaceStripModel) -> some View {
        let current = model.items.first(where: \.isCurrent)?.id
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: Spacing.xs) {
                    ForEach(model.items) { item in
                        SpaceIconButton(item: item, dropEdge: edge(item, in: model), isTarget: target == .into(item.id), tracking: tracking) {
                            scene.showSpace(item.id, in: host.store)
                        }
                        .opacity(draggedSpace == item.id ? 0.45 : 1)
                        .contextMenu { menu(item.space) }
                        .background {
                            Color.clear
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tracking.frames[item.id] = $0 }
                                .onDisappear { tracking.frames[item.id] = nil }
                                .accessibilityHidden(true)
                        }
                        .id(item.id)
                    }
                }
                // Room for the badges, which stand out of the icons' corners.
                .padding(.top, Spacing.xs)
                .padding(.trailing, Spacing.xs)
                .padding(.bottom, Spacing.xxs)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { if let current { proxy.scrollTo(current) } }
            // Nil anchor: the least scroll, none when it is in view.
            .onChange(of: current) { reveal(current, proxy) }
            .onChange(of: model.items.map(\.id)) { reveal(current, proxy) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in if let current { proxy.scrollTo(current) } }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tracking.icons = $0 }
        }
    }

    private func reveal(_ id: SpaceID?, _ proxy: ScrollViewProxy) {
        guard let id else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { proxy.scrollTo(id) }
    }

    @ViewBuilder
    private func menu(_ space: SidebarSpace) -> some View {
        Button("Edit Space…") { scene.spaceForm = SpaceFormRequest(mode: .edit(space)) }
            .accessibilityIdentifier("space-menu-edit")
        Divider()
        Button("Remove Space…", role: .destructive) { scene.requestRemoveSpace(space.id, in: host.store) }
            .disabled(host.store.sidebar.spaces.count < 2)
            .accessibilityIdentifier("space-menu-remove")
    }

    /// Where a dragged icon would land, on the icon beside it.
    private func edge(_ item: SpaceStripModel.Item, in model: SpaceStripModel) -> HorizontalEdge? {
        guard case .before(let next) = target else { return nil }
        if let next { return next == item.id ? .leading : nil }
        return item.id == model.items.last?.id ? .trailing : nil
    }

    private func hover(at x: CGFloat?) {
        let item = draggedRow.map(SpaceStripItem.row) ?? (draggedSpace ?? tracking.source).map(SpaceStripItem.space)
        let new = x.flatMap { x in item.flatMap { target($0, at: x) } }
        if new != target { target = new }
    }

    private func target(_ item: SpaceStripItem, at x: CGFloat) -> SpaceStripDrop.Target? {
        SpaceStripDrop.target(item, at: x, frames: tracking.frames, visible: tracking.icons, in: host.store.sidebar)
    }

    private func endDrag() {
        tracking.source = nil
        if draggedSpace != nil { draggedSpace = nil }
        if target != nil { target = nil }
    }
}

/// The strip's unobserved bookkeeping: where it, its scroll view and its icons (unclipped) are in the window, and the icon SwiftUI asked a payload of.
@MainActor final class SpaceStripTracking {
    var strip: CGRect = .zero
    var icons: CGRect = .zero
    var frames: [SpaceID: CGRect] = [:]
    var source: SpaceID?
}

private struct SpaceIconButton: View {
    static let size = CGSize(width: 32, height: 28)

    let item: SpaceStripModel.Item
    let dropEdge: HorizontalEdge?
    let isTarget: Bool
    let tracking: SpaceStripTracking
    let show: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: show) {
            SpaceMarkView(mark: item.mark)
                .foregroundStyle(item.isCurrent ? AnyShapeStyle(item.space.color.color) : AnyShapeStyle(.secondary))
                .opacity(item.mark.opacity(isCurrent: item.isCurrent))
                .frame(width: Self.size.width, height: Self.size.height)
                .background(wash, in: .rect(cornerRadius: 8))
                // The colour also around it: an emoji doesn't take the colour, so the wash alone would be a weak mark (#1583).
                .overlay { if item.isCurrent, !isTarget { RoundedRectangle(cornerRadius: 8).strokeBorder(item.space.color.color, lineWidth: 1.5) } }
                .overlay { if isTarget { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) } }
                .overlay(alignment: .topTrailing) { badge }
                .overlay(alignment: dropEdge == .trailing ? .trailing : .leading) {
                    if let dropEdge {
                        Capsule().fill(Color.accentColor).frame(width: 2).offset(x: dropEdge == .leading ? -3 : 3)
                    }
                }
                .contentShape(Rectangle())
                // Inside the button's label: a plain button takes the mouse-down, so one around it never drags.
                .draggable(payload())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(item.space.name)
        .accessibilityLabel(Text(verbatim: item.label))
        .accessibilityValue(item.isCurrent ? "selected" : "")
        .accessibilityIdentifier("space-icon-\(item.space.name)")
    }

    private func payload() -> SpaceStripItem {
        tracking.source = item.id
        return .space(item.id)
    }

    private var wash: AnyShapeStyle {
        if isTarget { return AnyShapeStyle(Color.accentColor.opacity(0.15)) }
        if item.isCurrent { return AnyShapeStyle(item.space.color.color.opacity(0.18)) }
        return AnyShapeStyle(Color.primary.opacity(hovering ? 0.055 : 0))
    }

    @ViewBuilder
    private var badge: some View {
        switch item.badge {
        case .waiting(let count):
            Text(count, format: .number)
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 14, minHeight: 14)
                .background(Color.statusWaiting, in: .capsule)
                .offset(x: 4, y: -4)
        case .unread:
            Circle().fill(Color.accentColor).frame(width: 8, height: 8).offset(x: 1, y: -1)
        case nil:
            EmptyView()
        }
    }
}

/// A space's symbol or letter, uncoloured, or its emoji.
struct SpaceMarkView: View {
    let mark: SpaceMark

    var body: some View {
        switch mark {
        case .symbol(let name): Image(systemName: name).font(.system(size: 15))
        case .emoji(let emoji): Text(verbatim: emoji).font(.system(size: 15))
        case .letter(let letter): Text(verbatim: letter).font(.system(size: 14, weight: .semibold))
        }
    }
}
