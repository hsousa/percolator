import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct BottomPanel: View {
    @Environment(AppModel.self) private var app
    let session: Session
    let surfaces: [Surface]
    let selected: Surface?
    let scene: SceneModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                EditorTabStrip(
                    session: session, region: .bottom, surfaces: surfaces, selected: selected,
                    style: .compact, scene: scene
                )
                Button("New Terminal", systemImage: "plus") {
                    Task { await WorkspaceActions(store: app.store, scene: scene).openTerminal(in: session) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.trailing, Spacing.m)
            }
            Divider()
            SurfaceBody(surface: selected, session: session, scene: scene)
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottom-panel")
    }
}
