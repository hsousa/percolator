import SwiftUI
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct PopoverMenuTests {
    private func look(hovering: Bool = false, pressed: Bool = false, enabled: Bool = true, active: Bool = true,
                      destructive: Bool = false) -> MenuRowAppearance {
        MenuRowAppearance(isHovering: hovering, isPressed: pressed, isEnabled: enabled, isActive: active, isDestructive: destructive)
    }

    @Test func aRowLightsUnderThePointerOrPressed() {
        #expect(!look().isLit)
        #expect(look(hovering: true).isLit)
        #expect(look(pressed: true).isLit)
    }

    @Test func aDisabledRowOrAnInactiveWindowNeverLights() {
        #expect(!look(hovering: true, enabled: false).isLit)
        #expect(!look(hovering: true, pressed: true, active: false).isLit)
    }

    @Test func aDestructiveRowLightsButKeepsItsColour() {
        #expect(look(hovering: true, destructive: true).isLit)
        #expect(!look(hovering: true, destructive: true).isHighlighted)
    }

    @Test func aTintTurnsWhiteInAHighlightedRow() {
        var environment = EnvironmentValues()
        #expect(MenuTint.menuTint(.orange).resolve(in: environment) == .orange)
        environment.menuRowHighlighted = true
        #expect(MenuTint.menuTint(.orange).resolve(in: environment) == .white)
    }

    #if os(macOS)
    private func height(_ items: [NSMenuItem]) -> CGFloat {
        let menu = NSMenu()
        items.forEach(menu.addItem)
        return menu.size.height - 2 * 5 // its own edges
    }

    private func height(@ViewBuilder _ content: () -> some View) -> CGFloat {
        NSHostingView(rootView: PopoverMenu(content: content).frame(width: 240)).fittingSize.height
            - 2 * MenuMetrics.edge
    }

    private func item(_ detail: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: "Item", action: nil, keyEquivalent: "")
        item.subtitle = detail
        return item
    }

    private func row(_ detail: String? = nil) -> some View {
        Button {} label: { MenuRowLabel(Text(verbatim: "Item"), detail: detail.map { Text(verbatim: $0) }) }.buttonStyle(.menuRow)
    }

    @Test func itsRowsAreAsTallAsTheSystemsMenus() {
        #expect(height { row() } == height([item()]))
        #expect(height { row(); row() } == height([item(), item()]))
        #expect(height { row("Detail") } == height([item("Detail")]))
        #expect(height { row(); MenuSeparator(); row() } == height([item(), .separator(), item()]))
        #expect(height { MenuHeader(Text(verbatim: "Title")); row() } == height([.sectionHeader(title: "Title"), item()]))
    }
    #endif
}
