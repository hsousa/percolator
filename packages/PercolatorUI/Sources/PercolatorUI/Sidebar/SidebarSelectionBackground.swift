import SwiftUI

/// The selected sidebar row's fill: a soft accent wash (`selectionFillOpacity`) while the window is active, a grey
/// wash when it is not, whether or not the List holds focus. Row content keeps its normal colours (no inversion). A
/// row that needs attention (waiting, unread) also gets an accent ring in an active window
/// (`SidebarRowStyle.showsSelectionRing`).
public struct SidebarSelectionBackground: View {
    private let selected: Bool
    private let needsAttention: Bool
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.sidebarGeometry) private var geometry

    public init(selected: Bool, needsAttention: Bool = false) {
        self.selected = selected
        self.needsAttention = needsAttention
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
                .overlay {
                    if SidebarRowStyle.showsSelectionRing(needsAttention: needsAttention, appearsActive: appearsActive) {
                        shape.strokeBorder(
                            Color.accentColor.opacity(SidebarMetrics.selectionRingOpacity), lineWidth: SidebarMetrics.selectionRing
                        )
                    }
                }
                .padding(.horizontal, geometry.selectionInset)
        }
    }
}
