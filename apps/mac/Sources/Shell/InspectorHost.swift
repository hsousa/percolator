import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Presents the side region as the native inspector. Visibility follows the daemon's `sideCollapsed`; a local copy
/// keeps the toggle responsive and is written back to the daemon only when it differs, so an echo never loops.
struct InspectorHost: ViewModifier {
    let session: Session
    let surfaces: [Surface]
    let sideCollapsed: Bool
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    @State private var shown = false

    func body(content: Content) -> some View {
        content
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
                .inspectorColumnWidth(min: 220, ideal: 300, max: 520)
            }
            .onAppear { shown = !sideCollapsed }
            .onChange(of: sideCollapsed) { _, collapsed in shown = !collapsed }
            .onChange(of: shown) { _, isShown in
                // Only a change the person made (it disagrees with the daemon) is sent; the daemon's echo agrees.
                guard isShown == sideCollapsed else { return }
                let actions = WorkspaceActions(store: host.store, scene: scene)
                Task { if await !actions.setCollapsed(.side, !isShown, in: session) { shown = !isShown } }
            }
    }
}
