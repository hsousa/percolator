import SwiftUI

/// Scrolled rows fade out under the toolbar (#1560), in the strip the list is lifted by, where nothing is at rest: the
/// chrome has no bar there to scroll under, and they would run through the window's buttons.
struct SidebarFade: View {
    private static let height: CGFloat = 8

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.height)
            Color.black
        }
        .ignoresSafeArea(edges: .bottom)
    }
}
