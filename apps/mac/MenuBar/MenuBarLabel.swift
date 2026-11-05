import PercolatorClient
import SwiftUI

/// The menu bar item: the Percolator glyph (P; D in Debug) with a count; while something waits, the badge variant of the
/// glyph. A menu bar label is a template image, so it draws in the menu bar's own color (not orange).
struct MenuBarLabel: View {
    let attention: AttentionCounts

    var body: some View {
        let waiting = attention.waiting
        let count = waiting > 0 ? waiting : attention.running
        HStack(spacing: 2) {
            Image(MenuBarGlyph.assetName(waiting: waiting > 0))
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
            if count > 0 {
                Text("\(count)").monospacedDigit()
            }
        }
    }
}
