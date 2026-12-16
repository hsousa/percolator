import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A panel tab (#1422, ADR 0050; the Mac's `PanelTabSurface`): holds the tab's shared `PanelTabModel`
/// (`HostScope.panelTabs`) while in a window and draws `PanelTabView` with touch sizes, its menu (and on iPhone its
/// toolbar's search, primary button and other controls) in the pane's navigation bar. Remove closes the tab. Keyed by
/// the caller on scope + tab.
struct PanelTab: View {
    let tabID: PanelTabID
    let session: Session
    let scope: HostScope
    let close: () async -> Void
    @State private var model: PanelTabModel?

    private var key: PanelTabKey { PanelTabKey(session: session.id, tab: tabID) }

    var body: some View {
        // A stable container: the lifecycle modifier must sit on a view that exists while `model` is still nil.
        ZStack {
            Color.clear
            if let model {
                PanelTabView(model: model, onRemove: { Task { await close() } }, chrome: .navigationBar)
                    .environment(\.panelGeometry, .touch)
            }
        }
        // In a window, never `onAppear`/`onDisappear` (#1280: the stray disappear left the tab blank on screen).
        .whileInWindow { attached in
            if attached {
                guard model == nil else { return }
                model = scope.panelTabs.acquire(key)
            } else {
                guard model != nil else { return }
                model = nil
                scope.panelTabs.release(key)
            }
        }
    }
}
