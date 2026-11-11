import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A session's workspace: tab strip and main surface on top, a resizable bottom panel, a native inspector, all driven
/// by the daemon's layout.
struct SessionWorkspaceView: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var dragFraction: Double?
    @State private var sideDragFraction: Double?
    /// Live region frames for the tab drag (#265); only drag callbacks and `TabDropOverlay` read them.
    @State private var frames = TabDropFrames()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether a dragged size still overrides the daemon's: until the daemon's value catches up with it.
    static func localFraction(drag: Double?, daemon: Double) -> Double? {
        guard let drag, abs(drag - daemon) > 0.001 else { return nil }
        return drag
    }

    var body: some View {
        let layout = session.effectiveLayout
        let selection = scene.state.selection(in: session)
        GeometryReader { row in
            HStack(spacing: 0) {
                GeometryReader { proxy in
                    VStack(spacing: 0) {
                        EditorTabStrip(
                            session: session, region: .main, surfaces: layout.main, selected: selection.main,
                            scene: scene, host: host, frames: frames
                        )
                        Divider()
                        SurfaceBody(surface: selection.main, session: session, scene: scene, host: host)
                        if !layout.bottomCollapsed {
                            divider(height: proxy.size.height)
                            BottomPanel(
                                session: session, surfaces: layout.bottom, selected: selection.bottom, scene: scene, host: host,
                                frames: frames
                            )
                                .frame(height: bottomHeight(layout: layout, total: proxy.size.height))
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: {
                                    frames.bottom = $0
                                }
                        }
                    }
                    .coordinateSpace(.named("workspace"))
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDropFrames.space)) } action: { frames.column = $0 }
                if !layout.sideCollapsed {
                    sideDivider(width: row.size.width)
                    SidePanel(
                        session: session, surfaces: layout.side, selected: selection.side, scene: scene, host: host, frames: frames
                    )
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
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TrustBanner(projectID: session.projectID, scene: scene, host: host)
        }
        .onChange(of: session.id) { // the view is reused across sessions: a drag is per session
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
        .accessibilityIdentifier("workspace")
        .navigationTitle(titles.title)
        .navigationSubtitle(titles.subtitle)
        // Not `toolbar(id:)`: a customizable toolbar crashes AppKit on macOS 27 when a session is selected (#173).
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Add", systemImage: "plus") {
                    Button("New Terminal Tab", systemImage: "terminal") {
                        Task { await actions.openTerminal(in: session) }
                    }
                    .accessibilityIdentifier("add-terminal")
                    Button("Diff", systemImage: "plusminus") {
                        Task { await actions.openDiff(in: session) }
                    }
                    .accessibilityIdentifier("add-diff")
                    Button("Files", systemImage: "folder") {
                        Task { await actions.openFiles(in: session) }
                    }
                    .accessibilityIdentifier("add-files")
                    Button("New Browser Tab", systemImage: "globe") {
                        Task { await actions.openBrowser(in: session) }
                    }
                    .accessibilityIdentifier("add-browser")
                    Button("Simulator", systemImage: "iphone") {
                        Task { await actions.openSimulator(in: session) }
                    }
                    .accessibilityIdentifier("add-simulator")
                    if tasksSupported {
                        Button(tasksTitle, systemImage: "list.bullet.rectangle") {
                            guard let agent = tasksAgent else { return }
                            Task { await actions.openTasks(agent: agent, in: session) }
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
                    Task { await actions.setCollapsed(.bottom, !layout.bottomCollapsed, in: session) }
                }
                .help("Show or hide the bottom panel (⌘J)")
                .modifier(ToggleDropTarget(region: .bottom, isEnabled: layout.bottomCollapsed, drop: dropOnToggle, scene: scene))
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Inspector", systemImage: "sidebar.trailing") {
                    Task { await actions.setCollapsed(.side, !layout.sideCollapsed, in: session) }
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
                    scene.moveTabDrag(to: drop.location, in: frames.geometry(for: session.effectiveLayout))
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
        guard let target = TabDropZone.target(at: location, in: frames.geometry(for: session.effectiveLayout)) else {
            scene.endTabDrag()
            return
        }
        TabDrop.drop(items.map(\.id), on: target, before: nil, session: session, scene: scene, actions: actions)
    }

    /// A tab dropped on a collapsed region's toolbar toggle: appended there, the region opens in the same batch.
    private func dropOnToggle(_ items: [TabDragPayload], region: LayoutRegion) {
        TabDrop.drop(items.map(\.id), on: .toggle(region), before: nil, session: session, scene: scene, actions: actions)
    }

    private var tasksAgent: AgentID? { session.tasksAgent(selection: scene.state.selection(in: session)) }

    /// The Tasks entry is offered only when the tasks agent's provider has background tasks (no agent: as before, a
    /// disabled entry).
    private var tasksSupported: Bool {
        guard let agent = tasksAgent,
              let provider = ProviderDisplay.provider(ofAgent: agent, in: [session]) else { return true }
        return TasksGating.isEnabled(provider: host.store.providerInfo(for: provider))
    }

    private var tasksTitle: String {
        let running = tasksAgent.flatMap { host.agentSessions.existing($0) }?.tasks.filter(\.isRunning).count ?? 0
        return TasksOpening.menuTitle(running: running)
    }

    private var actions: WorkspaceActions { WorkspaceActions(store: host.store, scene: scene) }

    /// The window's title and subtitle: the home reads `<project> – Home`, another session `<session> – <project>`.
    private var titles: (title: String, subtitle: String) {
        guard let project = host.store.projects.first(where: { $0.id == session.projectID }) else {
            return (session.name, "")
        }
        let model = SettingsModel(session: session, project: project)
        return (model.title, model.subtitle)
    }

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
    private func sideDivider(width: CGFloat) -> some View {
        Divider()
            .overlay {
                Rectangle()
                    .fill(.clear)
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(coordinateSpace: .named("workspace-row"))
                            .onChanged { value in
                                sideDragFraction = SidePanelWidth.fraction(forDragX: value.location.x, total: width)
                            }
                            .onEnded { value in
                                let fraction = SidePanelWidth.fraction(forDragX: value.location.x, total: width)
                                sideDragFraction = fraction
                                Task { [id = session.id] in
                                    let updated = await actions.setFraction(.side, fraction, in: session)
                                    guard id == scene.selectedSessionID else { return }
                                    sideDragFraction = Self.localFraction(
                                        drag: updated == nil ? nil : fraction,
                                        daemon: updated?.effectiveLayout.sideFraction ?? fraction
                                    )
                                }
                            }
                    )
                    .accessibilityIdentifier("side-divider")
            }
    }

    private func fraction(forDragY offset: CGFloat, height: CGFloat) -> Double {
        guard height > 0 else { return SessionLayout.defaultBottomFraction }
        let range = SessionLayout.fractionRange
        return min(max(Double((height - offset) / height), range.lowerBound), range.upperBound)
    }
}
