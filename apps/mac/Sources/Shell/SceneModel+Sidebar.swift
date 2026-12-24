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

    /// Asks the footer's build queue to open on a simulator of This Mac's (#1573): it shows This Mac and the sidebar, and
    /// the footer answers `queueRequest`.
    func showInBuildQueue(simulator udid: String) {
        if selectedHost != .local { selectHost(.local) }
        setSidebarCollapsed(false)
        queueRequest = BuildQueueRequest(simulator: udid, now: .now)
    }

    /// The width the sidebar's divider was dragged to.
    func setSidebarWidth(_ width: CGFloat) {
        guard sidebarWidth != width else { return }
        state.sidebarWidth = width
    }
}
