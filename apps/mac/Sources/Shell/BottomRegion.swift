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
            RegionTabBar(facts: facts, region: .bottom, selected: selected, scene: scene, host: host, frames: frames)
            SurfaceBody(surface: selected, region: .bottom, sessionID: facts.sessionID, scene: scene, host: host)
        }
        .regionCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottom-region")
    }
}
