import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A region's tab strip: reorderable tabs with a close button, the same in every region (main, bottom, side). A drop
/// only sends layout ops; the order changes when the daemon's `session.upserted` arrives.
///
/// Tab drag (#265): every tab drags (`dragContainer`, a `TabDragPayload`: session + surface); the
/// drag session's phases begin and end `SceneModel.tabDrag`. A drop (own tab or another region's, through the reorder
/// container or `dropDestination`, whichever SwiftUI picks) moves it here before the slot it landed on, once
/// (`TabDropRouting` + `SceneModel.claimTabDrop`); another session's tab is ignored.
///
/// Draws from `WorkspaceFacts` only (#634): an upsert that changes no tab (a context-usage tick) doesn't re-run it.
/// Clicks, closes, moves and drops act on the session as the store has it when they run.
struct EditorTabStrip: View {

    let facts: WorkspaceFacts
    let region: LayoutRegion
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    /// The workspace's live frames: a drag over this strip reports the pointer in workspace coordinates.
    let frames: TabDropFrames

    @Environment(\.bodyProbe) private var bodyProbe
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = bodyProbe?.hit(.tabStrip(region))
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = Perf.client.emitEvent(Perf.Name.viewBody, "tabstrip")
        let tabs = facts.tabs(in: region)
        let surfaces = tabs.map(\.surface)
        let bySurface = Dictionary(tabs.map { ($0.surface, $0) }, uniquingKeysWith: { first, _ in first })
        // Tabs are keyed by `TabDragID` (session + surface id) in the reorder, drag and drop containers alike, so a
        // drop from another session's strip never names this session's same-kind tab.
        let payloads = surfaces.map { TabDragPayload(session: facts.sessionID, surface: $0) }
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.xs) {
                // Over the payloads themselves: the reorder container matches its items by `TabDragPayload` identity.
                ForEach(payloads) { payload in
                    // The ZStack is load-bearing (#860): on macOS 27.0 a drag lift traps in SwiftUI ("Unexpected
                    // identifier type. Expected TabDragID, got TabDragID") when a reorderable item's subtree holds a
                    // conditional (`tabIfOpen`'s `if let`, `TabItem`'s favicon and close button). 27.2 is fixed.
                    ZStack { tabIfOpen(bySurface[payload.surface]) }
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
                .reorderable()
            }
            // Tabs opening and closing in this session animate (#186), never a reorder (the drop placed the tab; the
            // daemon's echo would move it again); another session's strip shows at once (the inner transaction wins).
            .transaction(value: facts.sessionID) { $0.animation = nil }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: Set(surfaces))
            // Its own accessibility container, inside the drag/drop/reorder containers below (#174): without it the
            // strip's first reorderable tab took the whole row's frame (every container modifier alone did it), so
            // the tabs after it sat inside it and XCUITest and pointer-driven assistive tools hit the first tab.
            .accessibilityElement(children: .contain)
            .padding(.horizontal, Spacing.m)
            // Every drop (own tab reordered, another region's tab moved here) goes through `TabDrop.drop`: the latch
            // makes it one batch even when the strip's drop destination or the workspace's sees the same drop.
            // A release may run here, on the strip the drag started in (the live hover target picks the zone:
            // `TabDropRouting.reorderRelease`), or on the destination under it (another strip's, the workspace's).
            .reorderContainer(for: TabDragPayload.self) { difference in
                let before: TabDragID? = if case .before(let id) = difference.destination.position { id } else { nil }
                switch TabDropRouting.reorderRelease(in: region, drag: scene.tabDrag, toEnd: before == nil) {
                case .reorder:
                    drop(difference.sources, before: before)
                case .redirect(let target):
                    guard let session = current else { return scene.endTabDrag() }
                    TabDrop.drop(
                        difference.sources, on: target, before: slot(in: target), session: session, scene: scene, actions: actions
                    )
                case .cancel:
                    scene.endTabDrag()
                }
            }
            .dragContainer(for: TabDragPayload.self) { (ids: [TabDragID]) -> [TabDragPayload] in
                let dragged = payloads.filter { ids.contains($0.id) }
                if let first = dragged.first { scene.beginTabDrag(first.surface, from: region) }
                return dragged
            }
            .onDragSessionUpdated { drag in
                switch drag.phase {
                case .initial, .active:
                    let ids = drag.draggedItemIDs(for: TabDragID.self)
                    if let payload = payloads.first(where: { ids.contains($0.id) }) {
                        scene.beginTabDrag(payload.surface, from: region)
                    }
                case .ended, .dataTransferCompleted:
                    scene.endTabDrag()
                @unknown default:
                    break
                }
            }
            .dropDestination(for: TabDragPayload.self) { items, drop in
                let reported: TabDragID? = drop.reorderDestination(for: TabDragPayload.self).flatMap {
                    if case .before(let id) = $0.position { id } else { nil }
                }
                // Lands where the insertion line says, from the drop's own location: the drag has usually ended by now
                // (no live pointer), and SwiftUI reports no slot for a tab from another strip.
                let before = dropSlot(x: stripOrigin.x + drop.location.x, items: items, surfaces: surfaces) ?? reported
                self.drop(items.map(\.id), before: before)
            }
            .onDropSessionUpdated { drop in
                let origin = stripOrigin
                let point = CGPoint(x: origin.x + drop.location.x, y: origin.y + drop.location.y)
                switch drop.phase {
                case .entering, .active:
                    scene.moveTabDrag(to: point, in: frames.geometry(for: current?.effectiveLayout ?? facts.layout))
                case .exiting:
                    // Up into the toolbar or out of the window: nothing under the pointer any more. Onto the workspace
                    // below, its own destination reports the pointer from then on.
                    if TabDropFrames.leavesWorkspace(at: point, row: frames.row) { scene.leaveWorkspaceTabDrag() }
                default:
                    break
                }
            }
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(TabDropFrames.space)).origin } action: { stripOrigin = $0 }
        }
        .frame(height: TabDropFrames.stripHeight)
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { stripFrames.bar = $0 }
        .onAppear { frames.strips[region] = stripFrames }
        .onChange(of: surfaces, initial: true) { _, surfaces in stripFrames.keep(surfaces) }
        // The selected tab scrolls into view like a browser's (a link opened a tab past the strip's edge); anchor nil
        // moves the strip only as far as the tab needs. Next turn: a new tab has no frame yet when it is selected.
        .onChange(of: selected, initial: true) { _, selected in
            guard let selected else { return }
            let id = TabDragID(session: facts.sessionID, surface: selected.id)
            Task { @MainActor in withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { proxy.scrollTo(id) } }
        }
        .onDisappear { if frames.strips[region] === stripFrames { frames.strips[region] = nil } }
        // The insertion line reads the drag itself: pointer updates never re-run this body.
        .overlay { TabInsertionLine(scene: scene, region: region, surfaces: surfaces, frames: stripFrames) }
        }
    }

    /// The bar's and tabs' frames, for the insertion line only.
    @State private var stripFrames = TabStripFrames()

    /// The tab container's origin in workspace coordinates (drop locations are local to it). Only read by the drop
    /// callback, so a change re-renders nothing.
    @State private var stripOrigin: CGPoint = .zero

    /// The slot under the live pointer when `target` is another region's strip: that strip's
    /// `TabStripFrames.insertionSlot`, the rule its insertion line draws; nil: the end.
    private func slot(in target: TabDropTarget) -> TabDragID? {
        guard case .strip(let other) = target, let drag = scene.tabDrag, let pointer = drag.pointer,
              let strip = frames.strips[other] else { return nil }
        let surfaces = (current?.effectiveLayout ?? facts.layout).surfaces(in: other)
        let slot = strip.insertionSlot(pointerX: pointer.x, surfaces: surfaces, source: drag.surface)
        return slot.before.map { TabDragID(session: facts.sessionID, surface: $0.id) }
    }

    /// The slot a drop of `items` at `x` (workspace) lands in on this strip, by `TabStripFrames.insertionSlot`: `.some(nil)`
    /// is the end; nil when no dropped tab is this session's open surface.
    private func dropSlot(x: CGFloat, items: [TabDragPayload], surfaces: [Surface]) -> TabDragID?? {
        guard let source = items.first(where: { $0.session == facts.sessionID })?.surface else { return nil }
        let slot = stripFrames.insertionSlot(pointerX: x, surfaces: surfaces, source: source)
        return .some(slot.before.map { TabDragID(session: facts.sessionID, surface: $0.id) })
    }

    /// Moves dropped tabs here (reordered when already here), before `before` (the drop's slot; nil: at the end).
    private func drop(_ items: [TabDragID], before: TabDragID?) {
        guard let session = current else { return scene.endTabDrag() }
        TabDrop.drop(items, on: .strip(region), before: before, session: session, scene: scene, actions: actions)
    }

    /// `bySurface` and `payloads` come from the same surfaces: an entry is always found (optional for the lookup).
    @ViewBuilder
    private func tabIfOpen(_ entry: WorkspaceFacts.Tab?) -> some View {
        if let entry { tab(entry) }
    }

    private func tab(_ entry: WorkspaceFacts.Tab) -> some View {
        let surface = entry.surface
        return TabItem(
            surface: surface, presentation: entry.presentation,
            isSelected: surface == selected, isCloseable: entry.isCloseable, moveTargets: entry.moveTargets,
            select: { if let session = current { scene.select(surface, in: session) } },
            close: { requestClose(surface) },
            move: { region in move(surface, to: region) },
            panelMenu: PanelTabMenu(surface: surface, sessionID: facts.sessionID, host: host, scene: scene)
        )
        .modifier(TabDragSourceDim(scene: scene, surface: surface))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { [stripFrames] in
            stripFrames.set($0, for: surface)
        }
    }

    /// The session as the store has it now (never read in `body`, which would follow every change to it).
    private var current: Session? { host.store.session(facts.sessionID) }

    private var actions: WorkspaceActions { WorkspaceActions(store: host.store, scene: scene) }

    /// Context menu's Move to <region>: the drop's path (one batch, opens a collapsed target, selects the tab there),
    /// at the end of the target, against the session as the store has it when chosen.
    private func move(_ surface: Surface, to region: LayoutRegion) {
        guard let session = current else { return }
        Task { [actions] in await actions.moveTab(surface, to: region, before: nil, in: session) }
    }

    /// Closes at once, or asks first (the window's alert) when closing would lose an agent's tab.
    private func requestClose(_ surface: Surface) {
        guard let session = current else { return }
        if let confirmation = TabCloseConfirmation(closing: surface, in: session) {
            scene.closeConfirmation = confirmation
        } else {
            Task { await actions.close(surface, in: session) }
        }
    }
}

struct TabItem: View {
    /// The widest a tab gets (#355): a longer title truncates at the tail, its full text in the tooltip.
    static let maxWidth: CGFloat = 200

    let surface: Surface
    let presentation: TabPresentation
    let isSelected: Bool
    let isCloseable: Bool
    /// The regions the context menu offers (`TabMoveMenu.items`); empty: no Move items.
    let moveTargets: [LayoutRegion]
    let select: () -> Void
    let close: () -> Void
    let move: (LayoutRegion) -> Void
    /// A panel tab's Refresh and Reveal Source (#1419); nil for other tabs.
    var panelMenu: PanelTabMenu?

    var body: some View {
        CappedWidth(limit: Self.maxWidth - 2 * Spacing.m) {
            content
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .background(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .help(presentation.title)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onMiddleClick { if isCloseable { close() } }
        .contextMenu {
            if let panelMenu, panelMenu.refresh != nil || panelMenu.revealSource != nil {
                if let refresh = panelMenu.refresh { Button("Refresh", action: refresh) }
                if let reveal = panelMenu.revealSource { Button("Reveal Source in Finder", action: reveal) }
                Divider()
            }
            ForEach(moveTargets, id: \.self) { region in
                Button(Self.moveTitle(region)) { move(region) }
                    .accessibilityIdentifier("tab-move-\(region.rawValue)")
            }
            if isCloseable {
                if !moveTargets.isEmpty { Divider() }
                Button("Close Tab", action: close)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tab-\(surface.id)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Select Tab", select)
    }

    private var content: some View {
        HStack(spacing: Spacing.s) {
            if let favicon = presentation.favicon.flatMap(TabFavicon.image) {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: presentation.symbol)
                    .foregroundStyle(presentation.isExited ? .secondary : .primary)
            }
            Text(presentation.title)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            if let badge = presentation.badge {
                PanelTabBadgeView(badge: badge)
            }
            if isCloseable {
                Button("Close Tab", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .accessibilityIdentifier("tab-close-\(surface.id)")
            }
        }
    }

    private static func moveTitle(_ region: LayoutRegion) -> LocalizedStringKey {
        switch region {
        case .main: "Move to Main"
        case .bottom: "Move to Bottom"
        case .side: "Move to Side"
        }
    }
}

/// Sizes its one child to the child's ideal width, at most `limit` (#355). A `.frame(maxWidth:)` would only clamp its own
/// frame under the strip's scroll view (no width proposed), leaving the title overflowing untruncated; this proposes
/// the capped width, so the title's `Text` truncates.
private struct CappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        return child.sizeThatFits(capped(proposal, child))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, proposal: capped(ProposedViewSize(bounds.size), child))
    }

    private func capped(_ proposal: ProposedViewSize, _ child: LayoutSubview) -> ProposedViewSize {
        let ideal = child.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)).width
        return ProposedViewSize(width: min(ideal, proposal.width ?? ideal, limit), height: proposal.height)
    }
}

extension View {
    /// A region's top bar over its surface (#886): scrolling content runs under it and shows through frosted. Its own
    /// material, not the system scroll edge effect: that one never reaches AppKit scroll views (the transcript) and
    /// isn't drawn for every SwiftUI one either, which left the strip bare over the content.
    func tabStripBar() -> some View {
        // `background { }` stops at the toolbar: the workspace frosts that in one layer across the regions, fading out
        // over the strips' top edge (two frosts meeting hard drew a line there; stacked, the toolbar went opaque).
        background { FrostedBar() }
            .overlay(alignment: .bottom) { Divider() }
    }
}

/// Frosted content background, as Xcode's and Safari's toolbars: the blur alone tints the content grey; the panels'
/// own background over it keeps the bar the content's colour with the content faint behind it.
struct FrostedBar: View {
    var body: some View {
        Rectangle().fill(.background.opacity(0.7)).background(.ultraThinMaterial)
    }
}
