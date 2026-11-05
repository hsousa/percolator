import PercolatorUI
import SwiftUI

/// Whether the menu row under the pointer is highlighted: rows draw their secondary text and tile in white then.
private struct MenuRowHighlightedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var menuRowHighlighted: Bool {
        get { self[MenuRowHighlightedKey.self] }
        set { self[MenuRowHighlightedKey.self] = newValue }
    }
}

extension View {
    /// The popover's side inset (14 pt). Spelled leading + trailing on purpose: `.padding(.horizontal, _)` was ignored
    /// in the MenuBarExtra window on macOS 27 (rows were offered the full 300 pt), the explicit edges are honored.
    func menuInset() -> some View { padding(.leading, 14).padding(.trailing, 14) }
}

/// The popover's row look (#210): full-width fill on hover (accent; a red wash for a destructive row), darker while
/// pressed, system-menu spacing. The helper's own style: nothing else needs it, so it stays out of PercolatorUI.
struct MenuRowButtonStyle: ButtonStyle {
    var isDestructive = false

    func makeBody(configuration: Configuration) -> some View {
        MenuRowBody(configuration: configuration, isDestructive: isDestructive)
    }
}

private struct MenuRowBody: View {
    let configuration: ButtonStyleConfiguration
    let isDestructive: Bool
    @State private var isHovering = false
    /// False once the popover's window resigns key or goes away: a pointer exit may never arrive then.
    @Environment(\.appearsActive) private var appearsActive

    private var isLit: Bool { appearsActive && (isHovering || configuration.isPressed) }

    var body: some View {
        let highlighted = isLit && !isDestructive
        configuration.label
            .menuInset()
            .padding(.vertical, Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(foreground(highlighted: highlighted))
            .background(fill)
            .environment(\.menuRowHighlighted, highlighted)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .onChange(of: appearsActive) { _, active in
                if !active { isHovering = false }
            }
    }

    private func foreground(highlighted: Bool) -> AnyShapeStyle {
        if isDestructive { return AnyShapeStyle(Color.red) }
        return highlighted ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary)
    }

    private var fill: Color {
        guard isLit else { return .clear }
        if isDestructive { return Color.red.opacity(configuration.isPressed ? 0.24 : 0.14) }
        return configuration.isPressed ? Color.accentColor.mix(with: .black, by: 0.2) : Color.accentColor
    }
}
