import SwiftUI

/// A tab's icon (#1539), the sidebar's spinner in its place while the tab loads (still under Reduce Motion): in the icon's
/// colour and room, so nothing moves. Decorative: the host says `spoken` beside the tab's title.
public struct TabLoadingIcon<Icon: View>: View {
    private let isLoading: Bool
    private let color: Color
    private let icon: Icon

    public init(isLoading: Bool, color: Color, @ViewBuilder icon: () -> Icon) {
        self.isLoading = isLoading
        self.color = color
        self.icon = icon()
    }

    public var body: some View {
        icon
            .foregroundStyle(color)
            .opacity(isLoading ? 0 : 1)
            .overlay {
                if isLoading {
                    GlyphSpinner(color: color)
                        .frame(width: SidebarMetrics.glyph, height: SidebarMetrics.glyph)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// What VoiceOver says of a tab that loads (#1539).
public enum TabLoadingText {
    public static var updating: String { String(localized: "Updating", bundle: #bundle) }

    /// `parts` and, while loading, "Updating", as one phrase.
    public static func spoken(_ parts: String?..., isLoading: Bool) -> String {
        (parts.compactMap(\.self) + (isLoading ? [updating] : [])).joined(separator: ", ")
    }
}
