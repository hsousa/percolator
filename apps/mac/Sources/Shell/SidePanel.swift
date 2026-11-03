import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The side region: a tab strip over the selected surface, beside the main column. Our own view rather than the
/// native `.inspector`, whose column width is the window's (one width across every session, capped) and whose
/// material differs from the other regions.
struct SidePanel: View {
    let session: Session
    let surfaces: [Surface]
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    let frames: TabDropFrames

    var body: some View {
        VStack(spacing: 0) {
            EditorTabStrip(
                session: session, region: .side, surfaces: surfaces, selected: selected, scene: scene, host: host, frames: frames
            )
            Divider()
            if surfaces.isEmpty {
                ContentUnavailableView {
                    Label("Nothing Here Yet", systemImage: "sidebar.trailing")
                } description: {
                    Text("Open a browser to preview a dev server or a mock next to the conversation.")
                } actions: {
                    Button("New Browser Tab") {
                        Task { await WorkspaceActions(store: host.store, scene: scene).openBrowser(region: .side, in: session) }
                    }
                    .accessibilityIdentifier("inspector-open-browser")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SurfaceBody(surface: selected, session: session, scene: scene, host: host)
            }
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector-panel")
    }
}
