import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct BottomPanel: View {
    let facts: WorkspaceFacts
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    let frames: TabDropFrames

    var body: some View {
        // The strip is a bar over the body (#886): scroll views run under it and show through its frost.
        SurfaceBody(surface: selected, sessionID: facts.sessionID, scene: scene, host: host)
            .safeAreaBar(edge: .top, spacing: 0) {
                HStack {
                    EditorTabStrip(facts: facts, region: .bottom, selected: selected, scene: scene, host: host, frames: frames)
                    Button("New Terminal", systemImage: "plus") {
                        // The session as it is when clicked.
                        guard let session = host.store.session(facts.sessionID) else { return }
                        Task { await WorkspaceActions(store: host.store, scene: scene).openTerminal(in: session) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .padding(.trailing, Spacing.m)
                }
                .tabStripBar()
            }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottom-panel")
    }
}
