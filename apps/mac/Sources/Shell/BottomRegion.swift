import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct BottomRegion: View {
    let facts: WorkspaceFacts
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    let frames: TabDropFrames

    var body: some View {
        // A card (#1501); the tab bar sits above the body, never in a `.safeAreaBar` (#1485: its scroll view lost clicks).
        VStack(spacing: 0) {
            HStack {
                TabBar(facts: facts, region: .bottom, selected: selected, scene: scene, host: host, frames: frames)
                Button("New Terminal", systemImage: "plus") {
                    // The session as it is when clicked.
                    guard let session = host.store.session(facts.sessionID) else { return }
                    Task { await WorkspaceActions(store: host.store, scene: scene).openTerminal(in: session) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.trailing, Spacing.m)
            }
            .tabBarChrome()
            SurfaceBody(surface: selected, sessionID: facts.sessionID, scene: scene, host: host)
        }
        .regionCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottom-region")
    }
}
