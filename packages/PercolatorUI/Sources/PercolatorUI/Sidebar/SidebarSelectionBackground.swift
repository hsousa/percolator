import SwiftUI

/// The selected sidebar row's fill: accent while the window is active, whether or not the List holds focus.
/// The List's own highlight turns grey once the composer takes first responder, but the rows' white diff
/// counts and glyphs assume an accent fill (`SidebarRowText.diffTone`).
public struct SidebarSelectionBackground: View {
    private let selected: Bool
    @Environment(\.appearsActive) private var appearsActive

    public init(selected: Bool) { self.selected = selected }

    public var body: some View {
        if selected {
            RoundedRectangle(cornerRadius: SidebarMetrics.selectionCornerRadius, style: .continuous)
                .fill(appearsActive ? Color.accentColor : Color.secondary.opacity(0.25))
                .padding(.horizontal, SidebarMetrics.selectionInset)
        }
    }
}
