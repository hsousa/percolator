import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What every region without tabs shows, the same in each: Open… aimed at that region, so whatever is chosen lands here.
struct EmptyRegion: View {
    let region: LayoutRegion
    /// An archived session's layout can't change: nothing to open.
    let isArchived: Bool
    @Environment(\.openTabPalette) private var openTabPalette

    var body: some View {
        let destination = PaletteDestination(region: region)
        ContentUnavailableView {
            Label("No Open Tabs", systemImage: destination.symbol)
        } description: {
            Text(isArchived ? "Restore this session to open tabs." : "Open an agent, a terminal, a browser or any other tab here, or drag one in.")
        } actions: {
            if !isArchived {
                Button("Open Tab…") { openTabPalette?(destination) }
                    .help("Open a tab or panel here (⌘T for the focused region)")
                    .accessibilityIdentifier("region-empty-open-\(region.rawValue)")
            }
        }
        .emptyStateFill()
    }
}
