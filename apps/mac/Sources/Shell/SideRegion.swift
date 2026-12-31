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
            RegionTabBar(facts: facts, region: .side, selected: selected, scene: scene, host: host, frames: frames)
            SurfaceBody(surface: selected, region: .side, sessionID: facts.sessionID, scene: scene, host: host)
        }
        .regionCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("side-region")
    }
}
