#if os(macOS)
import AppKit
import PercolatorClient
import SwiftUI

/// A menu item running what its node does (it is its own target).
@MainActor final class SettingsMenuItem: NSMenuItem {
    private var perform: (@MainActor () -> Void)?

    convenience init(title: String, perform: (@MainActor () -> Void)?) {
        self.init(title: title, action: perform == nil ? nil : #selector(run), keyEquivalent: "")
        self.perform = perform
        target = self
    }

    @objc func run() { perform?() }
}

/// The settings menu as a native `NSMenu` (#1072): submenus show their value as plain secondary text, right-aligned in
/// one column clear of the submenu chevron (never a badge capsule); rows their check, description, symbol or provider
/// mark (in its brand colour), and the node's id as the item's accessibility identifier.
@MainActor enum SettingsNSMenu {
    /// Between the longest title and the value column.
    static let valueGap: CGFloat = 24
    /// After a value, so it never meets the submenu chevron.
    static let valueTrailing: CGFloat = 8

    static func make(_ nodes: [SettingsMenuNode], perform: @escaping @MainActor (SettingsMenuNode.Action) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let column = valueColumn(nodes)
        for node in nodes { menu.addItem(menuItem(node, valueColumn: column, perform: perform)) }
        return menu
    }

    /// Where this menu's values end (a right tab stop): past its longest titled row's title, the gap and its longest value.
    /// Nil without values.
    static func valueColumn(_ nodes: [SettingsMenuNode]) -> CGFloat? {
        let font = NSFont.menuFont(ofSize: 0)
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        let rows = nodes.filter { $0.kind == .item || $0.kind == .submenu || $0.kind == .note }
        let values = rows.compactMap(\.badge)
        guard !values.isEmpty else { return nil }
        return (rows.map { width($0.title) }.max() ?? 0) + valueGap + (values.map(width).max() ?? 0)
    }

    /// The title, a tab and the value in secondary colour, ending at `column` with `valueTrailing` after it.
    static func title(_ title: String, value: String, column: CGFloat) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: column)]
        let text = NSMutableAttributedString(string: "\(title)\t", attributes: [.font: font, .paragraphStyle: paragraph])
        text.append(NSAttributedString(string: value, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        // Space after the value without moving the tab: kerning on its last character.
        if !value.isEmpty { text.addAttribute(.kern, value: valueTrailing, range: NSRange(location: text.length - 1, length: 1)) }
        return text
    }

    private static func menuItem(
        _ node: SettingsMenuNode, valueColumn: CGFloat?, perform: @escaping @MainActor (SettingsMenuNode.Action) -> Void
    ) -> NSMenuItem {
        switch node.kind {
        case .separator: return .separator()
        case .header:
            let header = NSMenuItem.sectionHeader(title: node.title)
            header.toolTip = node.help
            return header
        case .item, .submenu, .note: break
        }
        var run: (@MainActor () -> Void)?
        if let action = node.action { run = { perform(action) } }
        let item = SettingsMenuItem(title: node.title, perform: run)
        if let id = node.id {
            item.identifier = NSUserInterfaceItemIdentifier(id)
            item.setAccessibilityIdentifier(id)
        }
        if let value = node.badge, let valueColumn {
            item.attributedTitle = title(node.title, value: value, column: valueColumn)
        }
        item.subtitle = node.subtitle
        if let symbol = node.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        } else if let icon = node.icon {
            item.image = ProviderMark.menuNSImage(for: icon, tinted: true)
        }
        item.state = node.isChecked ? .on : .off
        item.isEnabled = node.isEnabled
        item.toolTip = node.help
        if node.kind == .submenu { item.submenu = make(node.children, perform: perform) }
        return item
    }
}

/// Pops the settings menu over its own spot each time `request` goes up for the same agent's `state` (a click on the chip,
/// ⌘⇧M). Draws nothing and takes no click.
struct SettingsMenuPresenter: NSViewRepresentable {
    let state: StatusBarState
    let request: Int
    let nodes: @MainActor () -> [SettingsMenuNode]
    let perform: @MainActor (SettingsMenuNode.Action) -> Void

    final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    /// What was last seen: another agent's count is a new baseline, never a request.
    @MainActor final class Coordinator {
        private weak var state: StatusBarState?
        private var seen = 0

        init(state: StatusBarState) {
            self.state = state
            seen = state.menuRequests
        }

        /// True once per new request of the same state.
        func takes(_ request: Int, of state: StatusBarState) -> Bool {
            defer {
                self.state = state
                seen = request
            }
            return self.state === state && request > seen
        }
    }

    /// The menu's top left, so that its bottom sits just above the anchor (AppKit keeps it on screen).
    nonisolated static func origin(bounds: CGRect, flipped: Bool, menuHeight: CGFloat) -> CGPoint {
        let gap = menuHeight + Spacing.xs
        return CGPoint(x: bounds.minX, y: flipped ? bounds.minY - gap : bounds.maxY + gap)
    }

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        guard context.coordinator.takes(request, of: state) else { return }
        let nodes = nodes
        let perform = perform
        // From a run-loop callout, never inside this update (a menu's nested run loop).
        RunLoop.main.perform(inModes: [.common]) { [weak view] in
            MainActor.assumeIsolated {
                guard let view, view.window != nil else { return }
                let menu = SettingsNSMenu.make(nodes(), perform: perform)
                let origin = Self.origin(bounds: view.bounds, flipped: view.isFlipped, menuHeight: menu.size.height)
                menu.popUp(positioning: nil, at: origin, in: view)
            }
        }
    }
}
#endif
