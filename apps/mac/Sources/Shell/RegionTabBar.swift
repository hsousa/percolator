import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A region's tab bar with its trailing + (#1509): the + opens this window's Open… aimed at the region (Main / Side /
/// Bottom), so the item chosen lands here.
struct RegionTabBar: View {
    let facts: WorkspaceFacts
    let region: LayoutRegion
    let selected: Surface?
    let scene: SceneModel
    let host: HostScope
    let frames: TabDropFrames
    @Environment(\.openTabPalette) private var openTabPalette

    var body: some View {
        HStack(spacing: Spacing.xs) {
            TabBar(facts: facts, region: region, selected: selected, scene: scene, host: host, frames: frames)
            Button("Open in \(PaletteDestination(region: region).title)…", systemImage: "plus") {
                openTabPalette?(PaletteDestination(region: region))
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Open a tab or panel here")
            .padding(.trailing, Spacing.m)
            .padding(.bottom, RegionCard.hairline)
            .accessibilityIdentifier("region-add-\(region.rawValue)")
        }
        .tabBarChrome()
    }
}
