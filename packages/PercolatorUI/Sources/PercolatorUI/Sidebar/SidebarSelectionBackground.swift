import SwiftUI

/// The selected sidebar row's fill: a soft accent wash (`selectionFillOpacity`) while the window is active, a grey
/// wash when it is not, whether or not the List holds focus. Row content keeps its normal colours (no inversion). The
/// same for every row: a session's state is its glyph's to show.
public struct SidebarSelectionBackground: View {
    private let selected: Bool
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.sidebarGeometry) private var geometry

    public init(selected: Bool) {
        self.selected = selected
    }

    public var body: some View {
        if selected {
            let shape = RoundedRectangle(cornerRadius: geometry.selectionCornerRadius, style: .continuous)
            shape
                .fill(
                    appearsActive
                        ? Color.accentColor.opacity(SidebarMetrics.selectionFillOpacity)
                        : Color.secondary.opacity(SidebarMetrics.inactiveSelectionOpacity)
                )
                .padding(.horizontal, geometry.selectionInset)
        }
    }
}
