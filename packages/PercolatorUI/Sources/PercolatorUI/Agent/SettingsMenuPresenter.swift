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

/// The settings menu as a native `NSMenu` (#1072): submenus show their value as a trailing badge, rows their check,
/// description, symbol or provider mark, and the node's id as the item's accessibility identifier.
@MainActor enum SettingsNSMenu {
    static func make(_ nodes: [SettingsMenuNode], perform: @escaping @MainActor (SettingsMenuNode.Action) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for node in nodes { menu.addItem(menuItem(node, perform: perform)) }
        return menu
    }

    private static func menuItem(_ node: SettingsMenuNode, perform: @escaping @MainActor (SettingsMenuNode.Action) -> Void) -> NSMenuItem {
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
        item.badge = node.badge.map { NSMenuItemBadge(string: $0) }
        item.subtitle = node.subtitle
        if let symbol = node.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        } else if let icon = node.icon {
            item.image = ProviderMark.menuNSImage(for: icon)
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
#else
import SwiftUI

/// The settings menu as nested SwiftUI menus (iOS, until its sheet).
struct SettingsMenuContent: View {
    let nodes: [SettingsMenuNode]
    let perform: @MainActor (SettingsMenuNode.Action) -> Void

    var body: some View {
        ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in row(node) }
    }

    @ViewBuilder private func row(_ node: SettingsMenuNode) -> some View {
        switch node.kind {
        case .separator: Divider()
        case .header, .note: Text(verbatim: node.title).accessibilityIdentifier(node.id ?? "")
        case .submenu:
            Menu {
                // Erased: a view can't hold itself by type.
                AnyView(SettingsMenuContent(nodes: node.children, perform: perform))
            } label: {
                text(node)
            }
            .accessibilityIdentifier(node.id ?? "")
        case .item:
            if case .setUp = node.action {
                Button { node.action.map(perform) } label: { text(node) }.accessibilityIdentifier(node.id ?? "")
            } else {
                Toggle(isOn: Binding(get: { node.isChecked }, set: { _ in node.action.map(perform) })) { text(node) }
                    .disabled(!node.isEnabled)
                    .accessibilityIdentifier(node.id ?? "")
            }
        }
    }

    @ViewBuilder private func text(_ node: SettingsMenuNode) -> some View {
        Text(verbatim: node.title)
        if let detail = (node.isEnabled ? nil : node.help) ?? node.subtitle ?? node.badge { Text(verbatim: detail) }
        if let symbol = node.symbol { Image(systemName: symbol) }
    }
}
#endif
