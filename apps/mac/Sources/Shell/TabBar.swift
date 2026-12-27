import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A region's tab bar: reorderable tabs that share its width as in Safari (`TabWidth`), the same in every region (main,
/// bottom, side). A drop only sends layout ops; the order changes when the daemon's `session.upserted` arrives.
///
/// Tab drag (#265): every tab drags (`dragContainer`, a `TabDragPayload`: session + surface); the
/// drag session's phases begin and end `SceneModel.tabDrag`. A drop (own tab or another region's, through the reorder
/// container or `dropDestination`, whichever SwiftUI picks) moves it here before the slot it landed on, once
/// (`TabDropRouting` + `SceneModel.claimTabDrop`); another session's tab is ignored.
///
/// Draws from `WorkspaceFacts` only (#634): an upsert that changes no tab (a context-usage tick) doesn't re-run it.
/// Clicks, closes, moves and drops act on the session as the store has it when they run.
struct TabBar: View {

    let facts: WorkspaceFacts
    let region: LayoutRegion
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    /// The workspace's live frames: a drag over this tab bar reports the pointer in workspace coordinates.
    let frames: TabDropFrames

    @Environment(\.bodyProbe) private var bodyProbe
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = bodyProbe?.hit(.tabBar(region))
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = Perf.client.emitEvent(Perf.Name.viewBody, "tabbar")
        let isFocused = scene.focusedRegion(in: facts.sessionID, layout: facts.layout) == region
        let tabs = facts.tabs(in: region)
        let surfaces = tabs.map(\.surface)
        let bySurface = Dictionary(tabs.map { ($0.surface, $0) }, uniquingKeysWith: { first, _ in first })
        // Tabs are keyed by `TabDragID` (session + surface id) in the reorder, drag and drop containers alike, so a
        // drop from another session's tab bar never names this session's same-kind tab.
        // A workspace's Overview (#1635) takes no part in any of them: it stays first.
        let payloads = surfaces.filter { $0 != .overview }.map { TabDragPayload(session: facts.sessionID, surface: $0) }
        GeometryReader { geometry in
        let tabWidth = TabWidth.width(bar: geometry.size.width, count: surfaces.count, held: heldTabWidth)
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                if let overview = bySurface[.overview] {
                    tab(overview, isRegionFocused: isFocused, width: tabWidth)
                        .id(TabDragID(session: facts.sessionID, surface: Surface.overview.id))
                }
                // Over the payloads themselves: the reorder container matches its items by `TabDragPayload` identity.
                ForEach(payloads) { payload in
                    // The ZStack is load-bearing (#860): on macOS 27.0 a drag lift traps in SwiftUI ("Unexpected
                    // identifier type. Expected TabDragID, got TabDragID") when a reorderable item's subtree holds a
                    // conditional (`tabIfOpen`'s `if let`, `TabItem`'s favicon and close button). 27.2 is fixed.
                    ZStack { tabIfOpen(bySurface[payload.surface], isRegionFocused: isFocused, width: tabWidth) }
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
                .reorderable()
            }
            // Tabs opening and closing in this session animate (#186), never a reorder (the drop placed the tab; the
            // daemon's echo would move it again); another session's tab bar shows at once (the inner transaction wins).
            .transaction(value: facts.sessionID) { $0.animation = nil }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: Set(surfaces))
            // Its own accessibility container, inside the drag/drop/reorder containers below (#174): without it the
            // tab bar's first reorderable tab took the whole row's frame (every container modifier alone did it), so
            // the tabs after it sat inside it and XCUITest and pointer-driven assistive tools hit the first tab.
            .accessibilityElement(children: .contain)
            .padding(.horizontal, TabWidth.barInset)
            // Every drop (own tab reordered, another region's tab moved here) goes through `TabDrop.drop`: the latch
            // makes it one batch even when the tab bar's drop destination or the workspace's sees the same drop.
            // A release may run here, on the tab bar the drag started in (the live hover target picks the zone:
            // `TabDropRouting.reorderRelease`), or on the destination under it (another tab bar's, the workspace's).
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
                // (no live pointer), and SwiftUI reports no slot for a tab from another tab bar.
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { barFrames.bar = $0 }
        .onAppear { frames.tabBars[region] = barFrames }
        .onChange(of: surfaces, initial: true) { _, surfaces in barFrames.keep(surfaces) }
        // The selected tab scrolls into view like a browser's (a link opened a tab past the tab bar's edge); anchor nil
        // moves the tab bar only as far as the tab needs. Next turn: a new tab has no frame yet when it is selected.
        .onChange(of: selected, initial: true) { _, selected in
            guard let selected else { return }
            let id = TabDragID(session: facts.sessionID, surface: selected.id)
            Task { @MainActor in withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { proxy.scrollTo(id) } }
        }
        .onDisappear { if frames.tabBars[region] === barFrames { frames.tabBars[region] = nil } }
        // The insertion line reads the drag itself: pointer updates never re-run this body.
        .overlay { TabInsertionLine(scene: scene, region: region, surfaces: surfaces, frames: barFrames) }
        }
        }
        .frame(height: TabDropFrames.stripHeight)
        .onHover { if !$0 { releaseTabWidth() } }
        .onChange(of: facts.sessionID) { heldTabWidth = nil }
    }

    /// The tabs' width when one was closed by a click, kept until the pointer leaves the bar: the next tab's close button
    /// lands under the pointer.
    @State private var heldTabWidth: CGFloat?

    private func releaseTabWidth() {
        guard heldTabWidth != nil else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { heldTabWidth = nil }
    }

    /// The bar's and tabs' frames, for the insertion line only.
    @State private var barFrames = TabBarFrames()

    /// The tab container's origin in workspace coordinates (drop locations are local to it). Only read by the drop
    /// callback, so a change re-renders nothing.
    @State private var stripOrigin: CGPoint = .zero

    /// The slot under the live pointer when `target` is another region's tab bar: that tab bar's
    /// `TabBarFrames.insertionSlot`, the rule its insertion line draws; nil: the end.
    private func slot(in target: TabDropTarget) -> TabDragID? {
        guard case .tabBar(let other) = target, let drag = scene.tabDrag, let pointer = drag.pointer,
              let bar = frames.tabBars[other] else { return nil }
        let surfaces = (current?.effectiveLayout ?? facts.layout).surfaces(in: other)
        let slot = bar.insertionSlot(pointerX: pointer.x, surfaces: surfaces, source: drag.surface)
        return slot.before.map { TabDragID(session: facts.sessionID, surface: $0.id) }
    }

    /// The slot a drop of `items` at `x` (workspace) lands in on this tab bar, by `TabBarFrames.insertionSlot`: `.some(nil)`
    /// is the end; nil when no dropped tab is this session's open surface.
    private func dropSlot(x: CGFloat, items: [TabDragPayload], surfaces: [Surface]) -> TabDragID?? {
        guard let source = items.first(where: { $0.session == facts.sessionID })?.surface else { return nil }
        let slot = barFrames.insertionSlot(pointerX: x, surfaces: surfaces, source: source)
        return .some(slot.before.map { TabDragID(session: facts.sessionID, surface: $0.id) })
    }

    /// Moves dropped tabs here (reordered when already here), before `before` (the drop's slot; nil: at the end).
    private func drop(_ items: [TabDragID], before: TabDragID?) {
        guard let session = current else { return scene.endTabDrag() }
        TabDrop.drop(items, on: .tabBar(region), before: before, session: session, scene: scene, actions: actions)
    }

    /// `bySurface` and `payloads` come from the same surfaces: an entry is always found (optional for the lookup).
    @ViewBuilder
    private func tabIfOpen(_ entry: WorkspaceFacts.Tab?, isRegionFocused: Bool, width: CGFloat) -> some View {
        if let entry { tab(entry, isRegionFocused: isRegionFocused, width: width) }
    }

    private func tab(_ entry: WorkspaceFacts.Tab, isRegionFocused: Bool, width: CGFloat) -> some View {
        let surface = entry.surface
        return TabItem(
            surface: surface, presentation: entry.presentation,
            width: width, isSelected: surface == selected, isAlone: facts.tabs(in: region).count == 1,
            isRegionFocused: isRegionFocused, moveTargets: entry.moveTargets,
            select: { if let session = current { scene.select(surface, in: session) } },
            close: { requestClose(surface) },
            clickClose: {
                // The last tab has no next one to bring under the pointer.
                heldTabWidth = facts.tabs(in: region).last?.surface == surface ? nil : width
                requestClose(surface)
            },
            move: { region in move(surface, to: region) },
            rename: rename(surface),
            panelMenu: PanelTabMenu(surface: surface, sessionID: facts.sessionID, host: host, scene: scene),
            isLoading: isLoading(surface), isFixed: surface == .overview
        )
        .modifier(TabDragSourceDim(scene: scene, surface: surface))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { [barFrames] in
            barFrames.set($0, for: surface)
        }
    }

    /// Whether a panel tab loads (#1539): its icon spins. Read here, so a load starting or ending re-runs the bar.
    private func isLoading(_ surface: Surface) -> Bool {
        guard case .panel(let tab) = surface else { return false }
        return host.panelLoading[PanelTabKey(session: facts.sessionID, tab: tab)]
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

    /// An agent tab's Rename… (#1454).
    private func rename(_ surface: Surface) -> (() -> Void)? {
        guard case .agent(let id) = surface else { return nil }
        return { [scene] in scene.agentRenameRequest = id }
    }

    private func requestClose(_ surface: Surface) {
        guard let session = current else { return }
        actions.requestClose(surface, in: session)
    }
}

/// How wide a bar's tabs are: they share it equally, never under `minimum` (the bar scrolls then).
enum TabWidth {
    static let minimum: CGFloat = 100
    /// Before the first tab and after the last: with a capsule's own inset, the same gap as above and under it.
    static let barInset: CGFloat = Spacing.xxs

    /// `held`: the width before a click closed a tab, which the others don't grow past yet.
    static func width(bar: CGFloat, count: Int, held: CGFloat? = nil) -> CGFloat {
        let share = ((bar - 2 * barInset) / CGFloat(max(count, 1))).rounded(.down)
        return max(minimum, min(share, held ?? share))
    }
}

/// A tab as in Safari: a capsule with its icon and title centred, and a close button at its leading edge under the pointer.
/// The button takes no room: it covers the icon when the title needs the whole width.
struct TabItem: View {
    /// The capsule's insets in the tab: neighbours' capsules are twice the horizontal one apart.
    private nonisolated static let capsuleInset = CGSize(width: 2, height: 4)
    private nonisolated static let closeSide: CGFloat = 18
    /// Concentric with the capsule's rounded end: the same gap before the close button as above and under it.
    private nonisolated static let closeInset: CGFloat = capsuleInset.width
        + (TabDropFrames.stripHeight - RegionCard.hairline - 2 * capsuleInset.height - closeSide) / 2
    /// A terminal's program icon (#1393), about as tall as the terminal glyph it covers.
    private static let programIconSide: CGFloat = 16
    private nonisolated static let space = "tab"
    @State private var isHovered = false
    @State private var isOverClose = false
    /// The icon is where the close button shows.
    @State private var isIconUnderClose = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    let surface: Surface
    let presentation: TabPresentation
    let width: CGFloat
    let isSelected: Bool
    /// The only tab in its region: nothing to tell it from, so it draws no selection.
    let isAlone: Bool
    /// Its region has keyboard focus (#1502).
    let isRegionFocused: Bool
    /// The regions the context menu offers (`TabMoveMenu.items`); empty: no Move items.
    let moveTargets: [LayoutRegion]
    let select: () -> Void
    let close: () -> Void
    /// Closes from a click on the tab, with the pointer over the bar.
    let clickClose: () -> Void
    let move: (LayoutRegion) -> Void
    /// An agent tab's Rename… item; nil for other tabs.
    var rename: (() -> Void)?
    /// A panel tab's Refresh, Settings (#1568), Reveal Source (#1419) and Customize items (#1430); nil for other tabs.
    var panelMenu: PanelTabMenu?
    /// The spinner takes the icon's place (#1539).
    var isLoading = false
    /// A workspace's Overview (#1635): never closes or moves.
    var isFixed = false

    var body: some View {
        content
        .padding(.horizontal, Spacing.m + Self.capsuleInset.width)
        .frame(width: width, height: TabDropFrames.stripHeight - RegionCard.hairline)
        .background { look }
        .overlay(alignment: .leading) { if !isFixed { closeButton.padding(.leading, Self.closeInset) } }
        .padding(.bottom, RegionCard.hairline)
        .coordinateSpace(.named(Self.space))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: isHovered)
        .onHover { isHovered = $0 }
        .help(help)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onMiddleClick { if !isFixed { clickClose() } }
        .contextMenu {
            if let panelMenu, !panelMenu.isEmpty {
                if let refresh = panelMenu.refresh { Button("Refresh", action: refresh) }
                if let settings = panelMenu.settings { Button("Settings…", action: settings) }
                if let reveal = panelMenu.revealSource { Button("Reveal Source in Finder", action: reveal) }
                if !panelMenu.bundledActions.isEmpty { Divider() }
                if panelMenu.bundledActions.contains(.compare) { Text(verbatim: PanelSettingsPresentation.outdatedTitle) }
                ForEach(panelMenu.bundledActions, id: \.self) { action in
                    Button(PanelTabMenu.title(action)) { panelMenu.performBundled(action) }
                }
                Divider()
            }
            if let rename {
                Button("Rename…", action: rename)
                Divider()
            }
            ForEach(moveTargets, id: \.self) { region in
                Button(Self.moveTitle(region)) { move(region) }
                    .accessibilityIdentifier("tab-move-\(region.rawValue)")
            }
            if !moveTargets.isEmpty { Divider() }
            if !isFixed { Button("Close Tab", action: close) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: presentation.programTitle ?? ""), isEnabled: presentation.programTitle != nil)
        .accessibilityIdentifier("tab-\(surface.id)")
        // The look's and the spinner's words: which region has keyboard focus is otherwise contrast alone.
        .accessibilityValue(Text(verbatim: TabLoadingText.spoken(
            isSelected && isRegionFocused ? String(localized: "Focused") : nil, presentation.stateText, isLoading: isLoading)))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Select Tab", select)
        .accessibilityActions { if !isFixed { Button("Close Tab", action: close) } }
    }

    /// The full title, with a terminal's program or an agent's state.
    private var help: String {
        let title = presentation.programTitle ?? presentation.title
        return presentation.stateText.map { String(localized: "\(title): \($0)") } ?? title
    }

    /// The region with keyboard focus, in the active window (#1502): elsewhere titles are grey and the capsule fainter.
    /// Icons never change with it.
    private var isLit: Bool { isRegionFocused && appearsActive }

    /// The selected tab's capsule among several, never the accent: stronger in the focused region. A tab under the pointer
    /// has the faint one, also when it is alone.
    private var look: some View {
        Capsule().fill(capsuleStyle)
            .padding(.horizontal, Self.capsuleInset.width)
            .padding(.vertical, Self.capsuleInset.height)
    }

    private var capsuleStyle: AnyShapeStyle {
        if isSelected, !isAlone { return isLit ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary) }
        return isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear)
    }

    private func title(_ weight: Font.Weight) -> some View {
        Text(presentation.title)
            .font(.callout)
            .fontWeight(weight)
            .foregroundStyle(isLit ? .primary : .secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var symbolColor: Color {
        presentation.isExited ? .secondary : .primary
    }

    private var content: some View {
        HStack(spacing: Spacing.s) {
            icon
                .opacity(isHovered && isIconUnderClose && !isFixed ? 0 : 1)
                .onGeometryChange(for: Bool.self) {
                    $0.frame(in: .named(Self.space)).minX < Self.closeInset + Self.closeSide
                } action: { isIconUnderClose = $0 }
            // Sized by its semibold (selected) form either way, so selecting a tab never shifts its icon.
            title(.semibold)
                .hidden()
                .overlay(alignment: .leading) { title(isSelected ? .semibold : .regular) }
                .layoutPriority(-1)
            if let state = presentation.state {
                // After the title, never over the provider's mark (#1621). Its own colour in every region: state never dims
                // with focus.
                StatusGlyph(state)
            }
            if let badge = presentation.badge {
                PanelTabBadgeView(badge: badge)
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let favicon = presentation.favicon.flatMap(TabFavicon.image) {
            Image(nsImage: favicon)
                .resizable()
                .interpolation(.high)
                .frame(width: 14, height: 14)
        } else {
            TabLoadingIcon(isLoading: isLoading, color: symbolColor) {
                // Over the glyph's room, so a program starting or ending never shifts the title.
                Image(systemName: presentation.symbol)
                    .opacity(presentation.programIcon == nil && presentation.providerIcon == nil ? 1 : 0)
                    .overlay {
                        if let icon = presentation.programIcon {
                            ProgramIconView(icon: icon, size: Self.programIconSide)
                        } else if let icon = presentation.providerIcon {
                            ProviderMark(icon: icon, size: Self.programIconSide, tinted: true)
                        }
                    }
            }
        }
    }

    /// Always there for VoiceOver; only its look waits for the pointer.
    /// A tap gesture, not a `Button`: a button takes the press, and the tab must still drag from here.
    private var closeButton: some View {
        ZStack {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(isLit ? .primary : .secondary)
                .frame(width: Self.closeSide, height: Self.closeSide)
                .background(.quaternary.opacity(isOverClose ? 1 : 0), in: .circle)
                .opacity(isHovered ? 1 : 0)
        }
        .contentShape(.circle)
        .onTapGesture(perform: clickClose)
        .onHover { isOverClose = $0 }
        .help("Close Tab")
        .accessibilityElement()
        .accessibilityLabel("Close Tab")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, close)
        .accessibilityIdentifier("tab-close-\(surface.id)")
    }

    private static func moveTitle(_ region: LayoutRegion) -> LocalizedStringKey {
        switch region {
        case .main: "Move to Main"
        case .bottom: "Move to Bottom"
        case .side: "Move to Side"
        }
    }
}

/// Sizes its one child to the child's ideal width, at most `limit`. A `.frame(maxWidth:)` would only clamp its own frame
/// where no width is proposed, leaving a title overflowing untruncated; this proposes the capped width, so its `Text`
/// truncates.
struct CappedWidth: Layout {
    let limit: CGFloat
    /// Takes a whole number of points, the child at the leading edge: a toolbar item centers content of a fractional
    /// width in its rounded frame, half a point off the leading edge.
    var wholePoints = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        var size = child.sizeThatFits(capped(proposal, child))
        if wholePoints { size.width = size.width.rounded(.up) }
        return size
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
