import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The side region: a tab bar over the selected surface, beside the main column. Our own view rather than the
/// native `.inspector`, whose column width is the window's (one width across every session, capped) and whose
/// material differs from the other regions.
struct SideRegion: View {
    let facts: WorkspaceFacts
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    let frames: TabDropFrames

    var body: some View {
        // A card (#1501); the tab bar sits above the body, never in a `.safeAreaBar` (#1485: its scroll view lost clicks).
        VStack(spacing: 0) {
            TabBar(facts: facts, region: .side, selected: selected, scene: scene, host: host, frames: frames)
                .tabBarChrome()
            sideBody
        }
        .regionCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("side-region")
    }

    @ViewBuilder
    private var sideBody: some View {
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
                .accessibilityIdentifier("side-region-open-browser")
            }
            .emptyStateFill()
        } else {
            SurfaceBody(surface: selected, sessionID: facts.sessionID, scene: scene, host: host)
        }
    }
}
