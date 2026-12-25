import PercolatorClient
import SwiftUI

/// How the glyph of work being landed looks (#1592): a merge symbol like a waiting one's, in green, or with a ring around it.
enum LandingGlyph {
    static let symbol = "arrow.triangle.merge"
    /// THE choice: true draws the ring always. False draws it only while the system's Differentiate Without Color is on,
    /// where green alone wouldn't tell it from a waiting one.
    static let alwaysRinged = false

    static func isRinged(differentiateWithoutColor: Bool) -> Bool { alwaysRinged || differentiateWithoutColor }
}

/// The merge symbol inside a ring, both in the current foreground style.
struct RingedSymbol: View {
    let name: String
    let side: CGFloat

    var body: some View {
        Circle()
            .strokeBorder(lineWidth: max(1, side / 12))
            .overlay {
                Image(systemName: name).resizable().scaledToFit().fontWeight(.semibold)
                    .frame(width: side * 0.54, height: side * 0.54)
            }
            .frame(width: side, height: side)
    }
}

extension SessionLanding {
    /// The sidebar's glyph for it; work waiting for the approval looks like every other request (#1604).
    var glyph: SidebarModel.GlyphState { phase == .needsApproval ? .waitingApproval : isRunning ? .merging : .mergeQueued }
}
