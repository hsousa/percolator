import AppKit
import PercolatorClient
import PercolatorUI
import SwiftUI

extension SceneModel {
    /// The toolbar button and View ▸ Show/Hide Sidebar (#1560).
    func toggleSidebar() { setSidebarCollapsed(!sidebarCollapsed) }

    func setSidebarCollapsed(_ collapsed: Bool) {
        guard sidebarCollapsed != collapsed else { return }
        withAnimation(Motion.toggle(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
            state.sidebarCollapsed = collapsed
        }
    }

    /// The width the sidebar's divider was dragged to.
    func setSidebarWidth(_ width: CGFloat) {
        guard sidebarWidth != width else { return }
        state.sidebarWidth = width
    }
}
