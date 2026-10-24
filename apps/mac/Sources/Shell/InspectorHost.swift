import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Presents the side region as the native inspector. Visibility follows the daemon's `sideCollapsed`; a local copy
/// keeps the toggle responsive and is written back to the daemon only when it differs, so an echo never loops.
struct InspectorHost: ViewModifier {
    let session: Session
    let surfaces: [Surface]
    let sideCollapsed: Bool
    let sideFraction: Double
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    @State private var shown = false
    /// Measured widths: the content beside the inspector and the inspector itself; their sum is the window's.
    @State private var contentWidth: CGFloat = 0
    @State private var panelWidth: CGFloat = 0

    private var windowWidth: CGFloat { contentWidth + (shown ? panelWidth : 0) }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            .inspector(isPresented: $shown) {
                VStack(spacing: 0) {
                    EditorTabStrip(
                        session: session, region: .side, surfaces: surfaces, selected: selected,
                        style: .compact, scene: scene, host: host
                    )
                    Divider()
                    if surfaces.isEmpty {
                        ContentUnavailableView(
                            "Nothing Here Yet", systemImage: "sidebar.trailing",
                            description: Text("Simulator and browser tabs will appear here.")
                        )
                    } else {
                        SurfaceBody(surface: selected, session: session, scene: scene, host: host)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("inspector-panel")
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
                .inspectorColumnWidth(
                    min: InspectorWidth.minimum,
                    ideal: InspectorWidth.ideal(fraction: sideFraction, total: windowWidth),
                    max: InspectorWidth.maximum
                )
            }
            .onAppear { shown = !sideCollapsed }
            .onChange(of: sideCollapsed) { _, collapsed in shown = !collapsed }
            .onChange(of: shown) { _, isShown in
                // Only a change the person made (it disagrees with the daemon) is sent; the daemon's echo agrees.
                guard isShown == sideCollapsed else { return }
                let actions = WorkspaceActions(store: host.store, scene: scene)
                Task { if await !actions.setCollapsed(.side, !isShown, in: session) { shown = !isShown } }
            }
            // A person's drag settles into a width the layout didn't give; send it once it has stopped moving.
            .task(id: panelWidth) {
                guard shown else { return }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, shown,
                      let fraction = InspectorWidth.resizedFraction(
                          measured: panelWidth, daemonFraction: sideFraction, total: windowWidth
                      )
                else { return }
                let actions = WorkspaceActions(store: host.store, scene: scene)
                _ = await actions.setFraction(.side, fraction, in: session)
            }
    }
}
