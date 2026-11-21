import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The side region: a tab strip over the selected surface, beside the main column. Our own view rather than the
/// native `.inspector`, whose column width is the window's (one width across every session, capped) and whose
/// material differs from the other regions.
struct SidePanel: View {
    let facts: WorkspaceFacts
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    let frames: TabDropFrames

    var body: some View {
        // The strip is a bar over the body (#886): scroll views run under it (and the toolbar) and show through its frost.
        Group {
            if facts.layout.side.isEmpty {
                ContentUnavailableView {
                    Label("Nothing Here Yet", systemImage: "sidebar.trailing")
                } description: {
                    Text("Open a browser to preview a dev server or a mock next to the conversation.")
                } actions: {
                    Button("New Browser Tab") {
                        guard let session = host.store.session(facts.sessionID) else { return }
                        Task { await WorkspaceActions(store: host.store, scene: scene).openBrowser(region: .side, in: session) }
                    }
                    .accessibilityIdentifier("inspector-open-browser")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SurfaceBody(surface: selected, sessionID: facts.sessionID, scene: scene, host: host)
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            EditorTabStrip(facts: facts, region: .side, selected: selected, scene: scene, host: host, frames: frames)
                .tabStripBar()
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector-panel")
    }
}
