import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A session's workspace: tab strip and main surface on top, a resizable bottom panel, a native inspector, all driven
/// by the daemon's layout. Takes only what it shows (`WorkspaceFacts`, #634): an upsert that changes none of it (a
/// context-usage tick) re-runs neither this body nor the strips; actions read the session from the store when they run.
struct SessionWorkspaceView: View {
    let facts: WorkspaceFacts
    let scene: SceneModel
    let host: HostScope
    @State private var dragFraction: Double?
    @State private var sideDragFraction: Double?
    /// The side divider is being dragged: the regions it resizes rewrap as a live resize's (`\.panesResizing`).
    @GestureState private var draggingSide = false
    /// Live region frames for the tab drag (#265); only drag callbacks and `TabDropOverlay` read them.
    @State private var frames = TabDropFrames()
    /// How far the toolbar's frost fades out over the strips' top edge: inside their padding above the tabs.
    private static let toolbarFrostFade = 4.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.bodyProbe) private var bodyProbe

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
                        // The strip is a bar over the body (#886): scroll views run under it (and the toolbar) and show
                        // through its frost; everything else lays out below it.
                        SurfaceBody(surface: selection.main, sessionID: facts.sessionID, scene: scene, host: host)
                            .safeAreaBar(edge: .top, spacing: 0) {
                                EditorTabStrip(
                                    facts: facts, region: .main, selected: selection.main, scene: scene, host: host, frames: frames
                                )
                                .tabStripBar()
                            }
                        if !layout.bottomCollapsed {
                            // One view, so divider and panel slide up and down together (#186).
                            VStack(spacing: 0) {
                                divider(height: proxy.size.height)
                                BottomPanel(facts: facts, selected: selection.bottom, scene: scene, host: host, frames: frames)
                                    .frame(height: bottomHeight(layout: layout, total: proxy.size.height))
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
                    SidePanel(facts: facts, selected: selection.side, scene: scene, host: host, frames: frames)
                        .frame(width: sideWidth(layout: layout, total: row.size.width))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { frames.side = $0 }
                        .transition(.move(edge: .trailing))
                }
            }
            .coordinateSpace(.named(TabDropFrames.space))
            // The row's own bounds: the space above is defined on it, drop locations are local to it.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .local) } action: { frames.row = $0 }
            // Its own accessibility container (#299): a drop destination over the workspace answered the accessibility
            // hit test, so the surfaces' elements (Tasks list, tasks chip) were "not hittable" for XCUITest.
            .accessibilityElement(children: .contain)
            // Above every region, in the row's space; draws only during a tab drag and never takes clicks or drops.
            .overlay { TabDropOverlay(scene: scene, frames: frames, layout: layout) }
            // The workspace's tab drop destination exists only while this window drags a tab (#450): SwiftUI registers
            // any drop destination for `public.data` and `public.item`, AppKit matches by conformance, and SwiftUI may
            // order it in front of the composer's drop target, so one that exists takes Finder file drags and declines
            // them (`isEnabled: false` keeps the registration). Behind the regions, row-sized: locations are the row's.
            .background { if scene.draggedTab != nil { tabDropDestination } }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: layout.sideCollapsed)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: layout.bottomCollapsed)
            .environment(\.panesResizing, draggingSide)
        }
        // The view is reused across sessions: showing another session's layout (panels shown or collapsed, sizes) is
        // instant; only toggling them within a session animates.
        .transaction(value: facts.sessionID) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TrustBanner(projectID: facts.projectID, sessionID: facts.sessionID, scene: scene, host: host)
        }
        // One frosted layer behind the whole toolbar (#886), over every region's content: one layer blurs across the
        // regions' edges, where a layer per region stopped hard at the divider (a seam when the regions' content
        // differs). Its bottom fades out over the strips' top edge, whose own frost starts there: two frosts meeting
        // hard drew a line.
        .overlay(alignment: .top) {
            // Fade-high at the content's top, grown into the top safe area: the toolbar plus the fade.
            FrostedBar()
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.toolbarFrostFade)
                    }
                }
                .ignoresSafeArea(.container, edges: .top)
                .frame(height: Self.toolbarFrostFade, alignment: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: facts.sessionID) { // the view is reused across sessions: a drag is per session
            dragFraction = nil
            sideDragFraction = nil
            scene.endTabDrag() // a tab drag of the session left behind must not drop into this one
        }
        .onChange(of: layout.bottomFraction) { _, daemon in
            dragFraction = Self.localFraction(drag: dragFraction, daemon: daemon)
        }
        .onChange(of: layout.sideFraction) { _, daemon in
            sideDragFraction = Self.localFraction(drag: sideDragFraction, daemon: daemon)
        }
        .accessibilityElement(children: .contain)
        // The element's frame is this view's own bounds: left to its content it also took in the area under the
        // sidebar, covering the whole window (#784).
        .contentShape(.accessibility, Rectangle())
        .accessibilityIdentifier("workspace")
        .modifier(TypingWindowTitle(facts: facts, titles: host.titleReveals))
        .navigationSubtitle(facts.subtitle)
        // The workspace's frost covers the toolbar (#886): the toolbar's own background would draw its separator above
        // the main strip whenever no scroll view runs under it (an agent's empty state).
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // Not `toolbar(id:)`: a customizable toolbar crashes AppKit on macOS 27 when a session is selected (#173).
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Add", systemImage: "plus") {
                    Button("New Terminal Tab", systemImage: "terminal") {
                        withSession { await actions.openTerminal(in: $0) }
                    }
                    .accessibilityIdentifier("add-terminal")
                    Button("Diff", systemImage: "plusminus") {
                        withSession { await actions.openDiff(in: $0) }
                    }
                    .accessibilityIdentifier("add-diff")
                    Button("Files", systemImage: "folder") {
                        withSession { await actions.openFiles(in: $0) }
                    }
                    .accessibilityIdentifier("add-files")
                    Button("New Browser Tab", systemImage: "globe") {
                        withSession { await actions.openBrowser(in: $0) }
                    }
                    .accessibilityIdentifier("add-browser")
                    Button("Simulator", systemImage: "iphone") {
                        withSession { await actions.openSimulator(in: $0) }
                    }
                    .accessibilityIdentifier("add-simulator")
                    if tasksSupported {
                        Button(tasksTitle, systemImage: "list.bullet.rectangle") {
                            guard let agent = tasksAgent else { return }
                            withSession { await actions.openTasks(agent: agent, in: $0) }
                        }
                        .disabled(tasksAgent == nil)
                        .accessibilityIdentifier("add-tasks")
                    }
                }
                .help("Add a tab (⌘T for a terminal, or a browser tab while one has focus; ⌘D for the diff; ⇧⌘E for files)")
                .accessibilityIdentifier("toolbar-add")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Bottom Panel", systemImage: "rectangle.bottomhalf.inset.filled") {
                    withSession { await actions.setCollapsed(.bottom, !layout.bottomCollapsed, in: $0) }
                }
                .help("Show or hide the bottom panel (⌘J)")
                .modifier(ToggleDropTarget(region: .bottom, isEnabled: layout.bottomCollapsed, drop: dropOnToggle, scene: scene))
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Inspector", systemImage: "sidebar.trailing") {
                    withSession { await actions.setCollapsed(.side, !layout.sideCollapsed, in: $0) }
                }
                .help("Show or hide the inspector (⌥⌘S)")
                .modifier(ToggleDropTarget(region: .side, isEnabled: layout.sideCollapsed, drop: dropOnToggle, scene: scene))
            }
        }
    }

    /// The workspace-wide tab drop destination: reports the pointer (the live target), drops outside any strip.
    private var tabDropDestination: some View {
        Color.clear
            .contentShape(Rectangle())
            .dropDestination(for: TabDragPayload.self) { items, drop in dropOnWorkspace(items, at: drop.location) }
            .onDropSessionUpdated { drop in
                switch drop.phase {
                case .entering, .active:
                    scene.moveTabDrag(to: drop.location, in: frames.geometry(for: currentLayout))
                case .exiting:
                    // Onto a strip (whose own destination reports the pointer next) or out of the workspace.
                    if TabDropFrames.leavesWorkspace(at: drop.location, row: frames.row) { scene.leaveWorkspaceTabDrag() }
                default:
                    break
                }
            }
            .accessibilityHidden(true)
    }

    /// A tab dropped on the workspace outside any strip: the zone under the drop (a collapsed region's drop area, a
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

    private var tasksAgent: AgentID? {
        facts.tasksAgent(selection: scene.selection(in: facts.sessionID, layout: facts.layout))
    }

    /// The Tasks entry is offered only when the tasks agent's provider has background tasks (no agent: as before, a
    /// disabled entry).
    private var tasksSupported: Bool {
        guard let agent = tasksAgent else { return true }
        return host.store.offersTasks(for: agent)
    }

    private var tasksTitle: String {
        let running = tasksAgent.flatMap { host.agentSessions.existing($0) }?.tasks.filter(\.isRunning).count ?? 0
        return TasksOpening.menuTitle(running: running)
    }

    private var actions: WorkspaceActions { WorkspaceActions(store: host.store, scene: scene) }

    private func bottomHeight(layout: SessionLayout, total: CGFloat) -> CGFloat {
        let daemon = layout.bottomFraction
        return TabDropFrames.panelHeight(fraction: Self.localFraction(drag: dragFraction, daemon: daemon) ?? daemon, total: total)
    }

    /// A thin drag handle between the main surface and the bottom panel. The size follows the drag locally and is
    /// sent to the daemon once, when the drag ends.
    private func divider(height: CGFloat) -> some View {
        Divider()
            .overlay {
                Rectangle()
                    .fill(.clear)
                    .frame(height: 8)
                    .contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .gesture(
                        DragGesture(coordinateSpace: .named("workspace"))
                            .onChanged { value in dragFraction = fraction(forDragY: value.location.y, height: height) }
                            .onEnded { value in
                                let fraction = fraction(forDragY: value.location.y, height: height)
                                dragFraction = fraction
                                guard let session = current else { return }
                                Task { [id = session.id] in
                                    let updated = await actions.setFraction(.bottom, fraction, in: session)
                                    guard id == scene.selectedSessionID else { return } // switched away meanwhile
                                    // Keep the dragged size until the daemon's agrees; drop it if the change failed.
                                    dragFraction = Self.localFraction(
                                        drag: updated == nil ? nil : fraction,
                                        daemon: updated?.effectiveLayout.bottomFraction ?? fraction
                                    )
                                }
                            }
                    )
                    .accessibilityIdentifier("bottom-divider")
            }
    }

    private func sideWidth(layout: SessionLayout, total: CGFloat) -> CGFloat {
        let daemon = layout.sideFraction
        return SidePanelWidth.width(fraction: Self.localFraction(drag: sideDragFraction, daemon: daemon) ?? daemon, total: total)
    }

    /// The drag handle between the main column and the side panel; as `divider(height:)`, sent once the drag ends.
    /// The drag snaps onto the default share near it (with an alignment haptic on the way in); a double-click animates
    /// back to it (#820).
    private func sideDivider(width: CGFloat, daemon: Double) -> some View {
        Divider()
            .overlay {
                Rectangle()
                    .fill(.clear)
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .highPriorityGesture(TapGesture(count: 2).onEnded {
                        sendSideFraction(SessionLayout.defaultSideFraction, animation: Motion.toggle(reduceMotion: reduceMotion))
                    })
                    .gesture(
                        DragGesture(coordinateSpace: .named("workspace-row"))
                            .updating($draggingSide) { _, dragging, _ in dragging = true }
                            .onChanged { value in
                                dragSide(to: sideFraction(forDragX: value.location.x, total: width), shown: sideDragFraction ?? daemon)
                            }
                            .onEnded { value in
                                sendSideFraction(sideFraction(forDragX: value.location.x, total: width))
                            }
                    )
                    .accessibilityIdentifier("side-divider")
            }
    }

    private func sideFraction(forDragX x: CGFloat, total: CGFloat) -> Double {
        SidePanelWidth.snapped(SidePanelWidth.fraction(forDragX: x, total: total), total: total)
    }

    /// Follows the drag; moving onto or off the snap point animates the jump, landing on it taps the trackpad.
    private func dragSide(to fraction: Double, shown: Double) {
        let snap = SessionLayout.defaultSideFraction
        guard (fraction == snap) != (shown == snap) else {
            sideDragFraction = fraction
            return
        }
        if fraction == snap { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        withAnimation(Motion.dropSlide(reduceMotion: reduceMotion)) { sideDragFraction = fraction }
    }

    /// Shows `fraction` at once (animated by `animation`) and sends it; keeps it until the daemon's agrees, drops it if
    /// the change failed.
    private func sendSideFraction(_ fraction: Double, animation: Animation? = nil) {
        withAnimation(animation) { sideDragFraction = fraction }
        guard let session = current else { return }
        Task { [id = session.id] in
            let updated = await actions.setFraction(.side, fraction, in: session)
            guard id == scene.selectedSessionID else { return }
            sideDragFraction = Self.localFraction(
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
