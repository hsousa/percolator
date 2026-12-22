import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A panel tab (#1419, ADR 0050): holds the tab's shared `PanelTabModel` (`HostScope.panelTabs`) while on screen and
/// draws `PanelTabView`. Remove closes the tab through the workspace's close (`layout.apply`); a click's own effects
/// (#1424) act on this window (`hostActions`).
struct PanelTabSurface: View {
    let tabID: PanelTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var model: PanelTabModel?

    private var key: PanelTabKey { PanelTabKey(session: session.id, tab: tabID) }

    var body: some View {
        ZStack {
            Color.clear
            if let model {
                PanelTabView(model: model, onRemove: { [scene, host, session, tabID] in
                    Task { await WorkspaceActions(store: host.store, scene: scene).close(.panel(tabID), in: session) }
                })
                .environment(\.panelHostActions, hostActions)
                .environment(\.surfaceFocusRequest, scene.surfaceFocusRequests[.panel(tabID), default: 0])
            }
        }
        .onAppear { acquire() }
        .onDisappear { release() }
    }

    /// A click's copy goes to this Mac's pasteboard, its session opens in this window, Add Project on the panel's host; a
    /// composer insert goes into this window's draft of the agent, whose tab is selected.
    private var hostActions: PanelHostActions {
        PanelHostActions(
            show: { [weak scene, ref = host.ref] id in scene?.show(HostSession(host: ref, session: id)) },
            addProject: { [weak scene] in scene?.requestAddProject() },
            insert: { [weak scene, store = host.store] insert, id in
                guard let scene, let session = store.session(id) else { return }
                scene.surfaceState(for: insert.agentID).insert(insert)
                scene.select(.agent(insert.agentID), in: session)
            })
    }

    private func acquire() {
        guard model == nil else { return }
        model = host.panelTabs.acquire(key)
    }

    private func release() {
        guard model != nil else { return }
        host.panelTabs.release(key)
        model = nil
    }
}

/// The panel menu of a panel tab's context menu (#1419): Refresh, and Reveal Source for This Mac's panels.
@MainActor
struct PanelTabMenu {
    /// Nil from a daemon that doesn't know `panel.refresh` (older, inside the protocol window).
    let refresh: (() -> Void)?
    let revealSource: (() -> Void)?

    init?(surface: Surface, sessionID: SessionID, host: HostScope, scene: SceneModel) {
        guard case .panel(let tabID) = surface else { return nil }
        let store = host.store
        refresh = store.supports(method: "panel.refresh") ? {
            Task {
                do { try await host.panelRefresher.refresh(PanelTabKey(session: sessionID, tab: tabID)) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
            }
        } : nil
        revealSource = host.ref == .local ? {
            Task {
                do {
                    let view = try await store.panelView(session: sessionID, tab: tabID)
                    guard let folder = view.folder ?? view.approval?.path else {
                        scene.errorMessage = String(localized: "This panel's folder isn't known yet.")
                        return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder, isDirectory: true)])
                } catch {
                    scene.errorMessage = ErrorMessage.text(for: error)
                }
            }
        } : nil
    }
}
