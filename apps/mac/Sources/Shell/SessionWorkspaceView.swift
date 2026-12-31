import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A session's workspace, or a project's (#1635): tab bar and main surface on top, a resizable bottom region, a side region, all driven
/// by the daemon's layout. Takes only what it shows (`WorkspaceFacts`, #634): an upsert that changes none of it (a
/// context-usage tick) re-runs neither this body nor the tab bars; actions read the session from the store when they run.
struct SessionWorkspaceView: View {
    let facts: WorkspaceFacts
    let scene: SceneModel
    let host: HostScope
    /// Set by tests only, to drag without a pointer. Not `ownDrag` itself: a new one per init would run `body` per upsert.
    var testDrag: RegionDrag?
    /// The dragged sizes. Never read in `body` (#1676): each step of a drag would run it again, toolbar and tab bars with
    /// it; only `DraggedHeight` and `DraggedWidth` follow them.
    @State private var ownDrag = RegionDrag()
    /// The side divider is being dragged: the regions it resizes rewrap as a live resize's (`\.panesResizing`).
    @GestureState private var draggingSide = false
    /// Live region frames for the tab drag (#265); only drag callbacks, `TabDropOverlay` and `PaletteLandingOverlay` read them.
    @State private var frames = TabDropFrames()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.bodyProbe) private var bodyProbe
    @Environment(\.openTabPalette) private var openTabPalette

    private var drag: RegionDrag { testDrag ?? ownDrag }

    /// Whether a dragged size still overrides the daemon's: until the daemon's value catches up with it.
    static func localFraction(drag: Double?, daemon: Double) -> Double? {
        guard let drag, abs(drag - daemon) > 0.001 else { return nil }
        return drag
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = bodyProbe?.hit(.workspace)
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = Perf.client.emitEvent(Perf.Name.viewBody, "workspace")
        let layout = facts.layout
        let selection = scene.selection(in: facts.sessionID, layout: layout)
        GeometryReader { row in
            HStack(spacing: 0) {
                GeometryReader { proxy in
                    VStack(spacing: 0) {
                        // A card (#1501); the tab bar sits above the body, never in a `.safeAreaBar` (#1485: its scroll
                        // view lost clicks).
                        VStack(spacing: 0) {
                            RegionTabBar(
                                facts: facts, region: .main, selected: selection.main, scene: scene, host: host, frames: frames
                            )
                            SurfaceBody(surface: selection.main, region: .main, sessionID: facts.sessionID, scene: scene, host: host)
                        }
                        .regionCard()
                        if !layout.bottomCollapsed {
                            // One view, so divider and panel slide up and down together (#186).
                            VStack(spacing: 0) {
                                divider(height: proxy.size.height)
                                BottomRegion(facts: facts, selected: selection.bottom, scene: scene, host: host, frames: frames)
                                    .modifier(DraggedHeight(drag: drag, daemon: layout.bottomFraction, total: proxy.size.height))
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: {
                                        frames.bottom = $0
                                    }
                            }
                            .transition(.move(edge: .bottom))
                        }
                    }
                    .coordinateSpace(.named("workspace"))
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { frames.column = $0 }
                if !layout.sideCollapsed {
                    sideDivider(width: row.size.width, daemon: layout.sideFraction)
                    SideRegion(facts: facts, selected: selection.side, scene: scene, host: host, frames: frames)
                        .modifier(DraggedWidth(drag: drag, daemon: layout.sideFraction, total: row.size.width))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { frames.side = $0 }
                        .transition(.move(edge: .trailing))
                }
            }
            .coordinateSpace(.named(TabDropFrames.space))
            // Zero-size, at the row's origin: it converts views and clicks to the row's space (#1502).
            .background(alignment: .topLeading) {
                RegionFocusAnchor(sessionID: facts.sessionID, layout: layout, scene: scene, store: host.store, frames: frames)
                    .frame(width: 0, height: 0)
            }
            // The row's own bounds: the space above is defined on it, drop locations are local to it.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .local) } action: { frames.row = $0 }
            // Its own accessibility container (#299): a drop destination over the workspace answered the accessibility
            // hit test, so the surfaces' elements (Tasks list, tasks chip) were "not hittable" for XCUITest.
            .accessibilityElement(children: .contain)
            // Above every region, in the row's space; draws only during a tab drag and never takes clicks or drops.
            .overlay { TabDropOverlay(scene: scene, frames: frames, layout: layout) }
            .overlay { PaletteLandingOverlay(scene: scene, sessionID: facts.sessionID, frames: frames, layout: layout) }
            // The workspace's tab drop destination exists only while this window drags a tab (#450): SwiftUI registers
            // any drop destination for `public.data` and `public.item`, AppKit matches by conformance, and SwiftUI may
            // order it in front of the composer's drop target, so one that exists takes Finder file drags and declines
            // them (`isEnabled: false` keeps the registration). Behind the regions, row-sized: locations are the row's.
            .background { if scene.draggedTab != nil { tabDropDestination } }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: layout.sideCollapsed)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: layout.bottomCollapsed)
            .environment(\.panesResizing, draggingSide)
        }
        // The gutters around the cards (#1501), the window chrome showing through: outside the row, so every frame, drag
        // and drop zone above is measured on the cards' area alone.
        .regionGutters()
        // The view is reused across sessions: showing another session's layout (panels shown or collapsed, sizes) is
        // instant; only toggling them within a session animates.
        .transaction(value: facts.sessionID) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onChange(of: facts.sessionID) { // the view is reused across sessions: a drag is per session
            drag.bottom = nil
            drag.side = nil
            scene.endTabDrag() // a tab drag of the session left behind must not drop into this one
        }
        .onChange(of: layout.bottomFraction) { _, daemon in
            drag.bottom = Self.localFraction(drag: drag.bottom, daemon: daemon)
        }
        .onChange(of: layout.sideFraction) { _, daemon in
            drag.side = Self.localFraction(drag: drag.side, daemon: daemon)
        }
        .accessibilityElement(children: .contain)
        // The element's frame is this view's own bounds: left to its content it also took in the area under the
        // sidebar, covering the whole window (#784).
        .contentShape(.accessibility, Rectangle())
        .accessibilityIdentifier("workspace")
        .modifier(TypingWindowTitle(facts: facts, titles: host.titleReveals))
        .navigationSubtitle(facts.subtitle)
        // The toolbar sits on the window chrome (#1501): its own background would draw a separator above the cards.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // The slim toolbar row (#1501): title and subtitle on one line, drawn by the item below; the window keeps them
        // (`navigationTitle`/`navigationSubtitle`: Window menu, accessibility) without drawing them stacked.
        .toolbar(removing: .title)
        // Not `toolbar(id:)`: a customizable toolbar crashes AppKit on macOS 27 when a session is selected (#173).
        .toolbar {
            // Not `.navigation`: the detail's items there come before the sidebar's, whatever the tree's order (#1560).
            ToolbarItem(placement: .automatic) {
                ToolbarTitle(facts: facts, titles: host.titleReveals, icons: host.projectIcons)
            }
            .sharedBackgroundVisibility(.hidden)
            // The controls stay at the trailing edge, the title at the leading one.
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                // Everything openable, panels too, with where it goes (#1428).
                Button("Add", systemImage: "plus") { openTabPalette?() }
                .help("Open a tab or panel (⌘T for the focused region; ⌘D for the diff; ⇧⌘E for files)")
                .accessibilityIdentifier("toolbar-add")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Bottom Region", systemImage: "rectangle.bottomhalf.inset.filled") {
                    withSession { await actions.setCollapsed(.bottom, !layout.bottomCollapsed, in: $0) }
                }
                .help("Show or hide the bottom region (⌘J)")
                .modifier(ToggleDropTarget(region: .bottom, isEnabled: layout.bottomCollapsed, drop: dropOnToggle, scene: scene))
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Side Region", systemImage: "sidebar.trailing") {
                    withSession { await actions.setCollapsed(.side, !layout.sideCollapsed, in: $0) }
                }
                .help("Show or hide the side region (⌥⌘S)")
                .modifier(ToggleDropTarget(region: .side, isEnabled: layout.sideCollapsed, drop: dropOnToggle, scene: scene))
            }
        }
    }

    /// The workspace-wide tab drop destination: reports the pointer (the live target), drops outside any tab bar.
    private var tabDropDestination: some View {
        Color.clear
            .contentShape(Rectangle())
            .dropDestination(for: TabDragPayload.self) { items, drop in dropOnWorkspace(items, at: drop.location) }
            .onDropSessionUpdated { drop in
                switch drop.phase {
                case .entering, .active:
                    scene.moveTabDrag(to: drop.location, in: frames.geometry(for: currentLayout))
                case .exiting:
                    // Onto a tab bar (whose own destination reports the pointer next) or out of the workspace.
                    if TabDropFrames.leavesWorkspace(at: drop.location, row: frames.row) { scene.leaveWorkspaceTabDrag() }
                default:
                    break
                }
            }
            .accessibilityHidden(true)
    }

    /// A tab dropped on the workspace outside any tab bar: the zone under the drop (a collapsed region's drop area, a
    /// region's body or empty state) decides where it goes, appended there; its own region's body does nothing.
    private func dropOnWorkspace(_ items: [TabDragPayload], at location: CGPoint) {
        guard let session = current,
              let target = TabDropZone.target(at: location, in: frames.geometry(for: session.effectiveLayout)) else {
            scene.endTabDrag()
            return
        }
        TabDrop.drop(items.map(\.id), on: target, before: nil, session: session, scene: scene, actions: actions)
    }

    /// A tab dropped on a collapsed region's toolbar toggle: appended there, the region opens in the same batch.
    private func dropOnToggle(_ items: [TabDragPayload], region: LayoutRegion) {
        guard let session = current else { return scene.endTabDrag() }
        TabDrop.drop(items.map(\.id), on: .toggle(region), before: nil, session: session, scene: scene, actions: actions)
    }

    /// The session as the store has it now: what an action, a drop or a drag report acts on (never read in `body`,
    /// which would follow every change to the session).
    private var current: Session? { host.store.session(facts.sessionID) }

    /// The layout a drag report measures against: the store's, else the one shown.
    private var currentLayout: SessionLayout { current?.effectiveLayout ?? facts.layout }

    /// Runs `action` on the session as it is when invoked; nothing once it is gone.
    private func withSession(_ action: @escaping @MainActor (Session) async -> Void) {
        guard let session = current else { return }
        Task { await action(session) }
    }

    private var actions: WorkspaceActions { WorkspaceActions(store: host.store, scene: scene) }

    /// The drag handle between the main card and the bottom region's. The size follows the drag locally and is
    /// sent to the daemon once, when the drag ends.
    private func divider(height: CGFloat) -> some View {
        // The gutter between the cards (#1501), its drag area a little taller.
        Color.clear
            .frame(height: RegionCard.gutter)
            .overlay {
                Rectangle()
                    .fill(.clear)
                    .frame(height: RegionCard.handle)
                    .contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .gesture(
                        DragGesture(coordinateSpace: .named("workspace"))
                            .onChanged { value in drag.bottom = fraction(forDragY: cardTop(value.location.y), height: height) }
                            .onEnded { value in
                                let fraction = fraction(forDragY: cardTop(value.location.y), height: height)
                                drag.bottom = fraction
                                guard let session = current else { return }
                                Task {
                                    let updated = await actions.setFraction(.bottom, fraction, in: session)
                                    guard scene.shows(session) else { return } // switched away meanwhile
                                    // Keep the dragged size until the daemon's agrees; drop it if the change failed.
                                    drag.bottom = Self.localFraction(
                                        drag: updated == nil ? nil : fraction,
                                        daemon: updated?.effectiveLayout.bottomFraction ?? fraction
                                    )
                                }
                            }
                    )
                    .accessibilityIdentifier("bottom-divider")
            }
    }

    /// The drag handle between the main column and the side region; as `divider(height:)`, sent once the drag ends.
    /// The drag snaps onto the default share near it (with an alignment haptic on the way in); a double-click animates
    /// back to it (#820).
    private func sideDivider(width: CGFloat, daemon: Double) -> some View {
        Color.clear
            .frame(width: RegionCard.gutter)
            .overlay {
                Rectangle()
                    .fill(.clear)
                    .frame(width: RegionCard.handle)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .highPriorityGesture(TapGesture(count: 2).onEnded {
                        sendSideFraction(SessionLayout.defaultSideFraction, animation: Motion.toggle(reduceMotion: reduceMotion))
                    })
                    .gesture(
                        DragGesture(coordinateSpace: .named("workspace-row"))
                            .updating($draggingSide) { _, dragging, _ in dragging = true }
                            .onChanged { value in
                                dragSide(to: sideFraction(forDragX: value.location.x, total: width), shown: drag.side ?? daemon)
                            }
                            .onEnded { value in
                                sendSideFraction(sideFraction(forDragX: value.location.x, total: width))
                            }
                    )
                    .accessibilityIdentifier("side-divider")
            }
    }

    private func sideFraction(forDragX x: CGFloat, total: CGFloat) -> Double {
        let edge = RegionCard.cardEdge(forHandleAt: x)
        return SideRegionWidth.snapped(SideRegionWidth.fraction(forDragX: edge, total: total), total: total)
    }

    /// The bottom card's top for a pointer holding its gutter (#1501).
    private func cardTop(_ y: CGFloat) -> CGFloat { RegionCard.cardEdge(forHandleAt: y) }

    /// Follows the drag; moving onto or off the snap point animates the jump, landing on it taps the trackpad.
    private func dragSide(to fraction: Double, shown: Double) {
        let snap = SessionLayout.defaultSideFraction
        guard (fraction == snap) != (shown == snap) else {
            drag.side = fraction
            return
        }
        if fraction == snap { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        withAnimation(Motion.dropSlide(reduceMotion: reduceMotion)) { drag.side = fraction }
    }

    /// Shows `fraction` at once (animated by `animation`) and sends it; keeps it until the daemon's agrees, drops it if
    /// the change failed.
    private func sendSideFraction(_ fraction: Double, animation: Animation? = nil) {
        withAnimation(animation) { drag.side = fraction }
        guard let session = current else { return }
        Task {
            let updated = await actions.setFraction(.side, fraction, in: session)
            guard scene.shows(session) else { return }
            drag.side = Self.localFraction(
                drag: updated == nil ? nil : fraction,
                daemon: updated?.effectiveLayout.sideFraction ?? fraction
            )
        }
    }

    private func fraction(forDragY offset: CGFloat, height: CGFloat) -> Double {
        guard height > 0 else { return SessionLayout.defaultBottomFraction }
        let range = SessionLayout.fractionRange
        return min(max(Double((height - offset) / height), range.lowerBound), range.upperBound)
    }
}

/// The region sizes a divider's drag shows (nil: the daemon's), until the daemon has them.
@Observable @MainActor final class RegionDrag {
    var bottom: Double?
    var side: Double?
}

/// The bottom region's height, following its divider's drag.
private struct DraggedHeight: ViewModifier {
    let drag: RegionDrag
    let daemon: Double
    let total: CGFloat

    func body(content: Content) -> some View {
        let fraction = SessionWorkspaceView.localFraction(drag: drag.bottom, daemon: daemon) ?? daemon
        content.frame(height: TabDropFrames.panelHeight(fraction: fraction, total: total))
    }
}

/// The side region's width, following its divider's drag.
private struct DraggedWidth: ViewModifier {
    let drag: RegionDrag
    let daemon: Double
    let total: CGFloat

    func body(content: Content) -> some View {
        let fraction = SessionWorkspaceView.localFraction(drag: drag.side, daemon: daemon) ?? daemon
        content.frame(width: SideRegionWidth.width(fraction: fraction, total: total))
    }
}

/// The toolbar's title (#1501): the project's tile (#1511), then the session's name, typing in as the window title does,
/// over its branch. The tile stands for the project; its name is only in the window's own subtitle.
private struct ToolbarTitle: View {
    let facts: WorkspaceFacts
    let titles: TitleRevealCenter
    let icons: ProjectIconCache
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.textMotion) private var textMotion
    @Environment(\.shellSidebar) private var sidebar

    var body: some View {
        let animated = Motion.animatesText(reduceMotion: reduceMotion, textMotion: textMotion)
        HStack(spacing: Spacing.s) {
            mark
                .background { if let sidebar { ToolbarAlignmentProbe(alignment: sidebar.alignment, role: .tile) } }
            VStack(alignment: .leading, spacing: 0) {
                Text(titles.title(for: facts.sessionID, name: facts.title, animated: animated))
                    .font(.headline)
                if let branch = facts.branch {
                    Text(branch)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        // Truncates before the region toggles would go into the overflow (they are tab drop targets too).
        .modifier(CappedTitle())
        .padding(.horizontal, Spacing.xs)
        // The window's own title already says it (accessibility reads that).
        .accessibilityHidden(true)
    }

    /// The sidebar row's tile, at its size.
    private var mark: some View {
        let icon = facts.projectIcon
        let data: Data? = if case .image(let token) = icon { icons.image(for: facts.projectID, token: token) } else { nil }
        return ProjectTile(icon: icon, tint: facts.projectTint, image: data.map { ProjectTileImage(project: facts.projectID, data: $0) })
            .environment(\.sidebarGeometry, .macTile(side: SidebarMetrics.tile))
    }
}

/// The toolbar title's widest: a session's long name and branch truncate rather than push the toggles out.
/// Whole points wide, so the tile's position doesn't depend on the title's width.
private struct CappedTitle: ViewModifier {
    func body(content: Content) -> some View {
        CappedWidth(limit: 420, wholePoints: true) { content }
    }
}

/// The window title, an auto-renamed session's typing in with its sidebar row (#233); a home's is its project's name.
/// A modifier of its own: a typed character re-runs this, never the workspace body (#634).
private struct TypingWindowTitle: ViewModifier {
    let facts: WorkspaceFacts
    let titles: TitleRevealCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.textMotion) private var textMotion

    func body(content: Content) -> some View {
        let animated = Motion.animatesText(reduceMotion: reduceMotion, textMotion: textMotion)
        content.navigationTitle(titles.title(for: facts.sessionID, name: facts.title, animated: animated))
    }
}
