import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A session's workspace: tab strip and main surface on top, a resizable bottom panel, a native inspector, all driven
/// by the daemon's layout.
struct SessionWorkspaceView: View {
    @Environment(AppModel.self) private var app
    let session: Session
    let scene: SceneModel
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
                    style: .editor, scene: scene
                )
                Divider()
                SurfaceBody(surface: selection.main, session: session, scene: scene)
                if !layout.bottomCollapsed {
                    divider(height: proxy.size.height)
                    BottomPanel(session: session, surfaces: layout.bottom, selected: selection.bottom, scene: scene)
                        .frame(height: bottomHeight(layout: layout, total: proxy.size.height))
                }
            }
            .coordinateSpace(.named("workspace"))
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TrustBanner(projectID: session.projectID, scene: scene)
        }
        .onChange(of: layout.bottomFraction) { _, daemon in
            dragFraction = Self.localFraction(drag: dragFraction, daemon: daemon)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace")
        .modifier(
            InspectorHost(
                session: session, surfaces: layout.side, sideCollapsed: layout.sideCollapsed,
                selected: selection.side, scene: scene
            )
        )
        .navigationTitle(session.name)
        .navigationSubtitle(subtitle)
        .tint(projectColor)
        .environment(\.projectTint, projectColor)
        .toolbar(id: "session") {
            if AccountDisplay.showsBadge(for: session.accountID, in: app.store.accounts) {
                ToolbarItem(id: "account", placement: .primaryAction) {
                    SessionAccountPin(session: session, scene: scene)
                }
            }
            ToolbarItem(id: "new-terminal", placement: .primaryAction) {
                Button("New Terminal", systemImage: "plus.rectangle.on.rectangle") {
                    Task { await actions.openTerminal(in: session) }
                }
                .help("New terminal (⌘T)")
            }
            ToolbarItem(id: "toggle-bottom", placement: .primaryAction) {
                Button("Toggle Bottom Panel", systemImage: "rectangle.bottomhalf.inset.filled") {
                    Task { await actions.setCollapsed(.bottom, !layout.bottomCollapsed, in: session) }
                }
                .help("Show or hide the bottom panel (⌘J)")
            }
            ToolbarItem(id: "toggle-inspector", placement: .primaryAction) {
                Button("Toggle Inspector", systemImage: "sidebar.trailing") {
                    Task { await actions.setCollapsed(.side, !layout.sideCollapsed, in: session) }
                }
                .help("Show or hide the inspector (⌥⌘S)")
            }
        }
    }

    private var actions: WorkspaceActions { WorkspaceActions(store: app.store, scene: scene) }

    private var projectColor: Color {
        ProjectTint.color(hex: app.store.projects.first { $0.id == session.projectID }?.tint)
    }

    private var subtitle: String {
        let project = app.store.projects.first { $0.id == session.projectID }?.name ?? ""
        if case .worktree(_, let branch?, _, _) = session.workspace { return "\(project) · \(branch)" }
        return project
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
                                Task {
                                    let updated = await actions.setFraction(.bottom, fraction, in: session)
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
