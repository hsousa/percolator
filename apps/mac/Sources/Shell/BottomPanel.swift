import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct BottomPanel: View {
    let session: Session
    let surfaces: [Surface]
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    let frames: TabDropFrames

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                EditorTabStrip(
                    session: session, region: .bottom, surfaces: surfaces, selected: selected,
                    scene: scene, host: host, frames: frames
                )
                Button("New Terminal", systemImage: "plus") {
                    Task { await WorkspaceActions(store: host.store, scene: scene).openTerminal(in: session) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.trailing, Spacing.m)
            }
            Divider()
            SurfaceBody(surface: selected, session: session, scene: scene, host: host)
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottom-panel")
    }
}
