import SwiftUI

/// THE look of an icon-only button in a bar (pane bars, glass capsules, the browser toolbar), matching a window
/// toolbar's items: `font` with `.buttonStyle(.plain)` for the label colour (`.borderless` greys it on macOS and tints
/// it on iOS). Buttons inside rows and notices stay `.borderless`.
public enum BarSymbol {
    #if os(macOS)
    public static let font = Font.title3.weight(.medium)
    #else
    public static let font = Font.body.weight(.medium)
    #endif
}
