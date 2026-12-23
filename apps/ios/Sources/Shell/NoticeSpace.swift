import SwiftUI

extension View {
    /// The space a notice card takes in a top inset (#1541), in the page's own background: rows scrolling up end below
    /// it instead of showing cut in the gaps around the card.
    func noticeSpace() -> some View {
        frame(maxWidth: .infinity).background(.background, ignoresSafeAreaEdges: .horizontal)
    }
}
