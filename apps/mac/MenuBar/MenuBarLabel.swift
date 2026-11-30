import PercolatorClient
import SwiftUI

/// The menu bar item: the Percolator glyph (P; D in Debug); while sessions wait on the person, the badge variant of the
/// glyph and how many. Running sessions are never counted. A menu bar label is a template image, so it draws in the
/// menu bar's own color (not orange).
struct MenuBarLabel: View {
    let attention: AttentionCounts

    var body: some View {
        let waiting = attention.waiting
        HStack(spacing: 2) {
            Image(MenuBarGlyph.assetName(waiting: waiting > 0))
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
            if waiting > 0 {
                Text("\(waiting)").monospacedDigit()
            }
        }
    }
}
