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

    /// Whether a dragged size still overrides the daemon's: until the daemon's value catches up with it.
    static func localFraction(drag: Double?, daemon: Double) -> Double? {
        guard let drag, abs(drag - daemon) > 0.001 else { return nil }
        return drag
    }

    var body: some View {
        let layout = session.effectiveLayout
        let selection = scene.state.selection(in: session)
        GeometryReader { proxy in
            VStack(spacing: 0) {
                EditorTabStrip(
                    session: session, region: .main, surfaces: layout.main, selected: selection.main,
                    style: .editor, scene: scene, host: host
                )
                Divider()
                SurfaceBody(surface: selection.main, session: session, scene: scene, host: host)
                if !layout.bottomCollapsed {
                    divider(height: proxy.size.height)
                    BottomPanel(
                        session: session, surfaces: layout.bottom, selected: selection.bottom, scene: scene, host: host
                    )
                        .frame(height: bottomHeight(layout: layout, total: proxy.size.height))
                }
            }
            .coordinateSpace(.named("workspace"))
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TrustBanner(projectID: session.projectID, scene: scene, host: host)
        }
        .onChange(of: session.id) { dragFraction = nil } // the view is reused across sessions: a drag is per session
        .onChange(of: layout.bottomFraction) { _, daemon in
            dragFraction = Self.localFraction(drag: dragFraction, daemon: daemon)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace")
        .modifier(
            InspectorHost(
                session: session, surfaces: layout.side, sideCollapsed: layout.sideCollapsed, sideFraction: layout.sideFraction,
                selected: selection.side, scene: scene, host: host
            )
        )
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
                    if tasksSupported {
                        Button(tasksTitle, systemImage: "list.bullet.rectangle") {
                            guard let agent = tasksAgent else { return }
                            Task { await actions.openTasks(agent: agent, in: session) }
                        }
                        .disabled(tasksAgent == nil)
                        .accessibilityIdentifier("add-tasks")
                    }
                }
                .help("Add a tab (⌘T for a terminal, ⌘D for the diff)")
                .accessibilityIdentifier("toolbar-add")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Settings", systemImage: "gearshape") {
                    Task { await actions.openSettings(in: session) }
                }
                .help("Show the session's settings")
                .accessibilityIdentifier("toolbar-settings")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Bottom Panel", systemImage: "rectangle.bottomhalf.inset.filled") {
                    Task { await actions.setCollapsed(.bottom, !layout.bottomCollapsed, in: session) }
                }
                .help("Show or hide the bottom panel (⌘J)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Inspector", systemImage: "sidebar.trailing") {
                    Task { await actions.setCollapsed(.side, !layout.sideCollapsed, in: session) }
                }
                .help("Show or hide the inspector (⌥⌘S)")
            }
        }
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
        return max(80, total * (Self.localFraction(drag: dragFraction, daemon: daemon) ?? daemon))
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

    private func fraction(forDragY offset: CGFloat, height: CGFloat) -> Double {
        guard height > 0 else { return SessionLayout.defaultBottomFraction }
        let range = SessionLayout.fractionRange
        return min(max(Double((height - offset) / height), range.lowerBound), range.upperBound)
    }
}
