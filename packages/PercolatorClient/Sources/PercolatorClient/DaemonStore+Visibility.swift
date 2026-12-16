import Foundation
import PercolatorProtocol

/// The store's `session.visible` state (`DaemonStore.visibility`).
struct VisibilitySync {
    /// The sessions this app shows on this host, sorted.
    var shown: [SessionID] = []
    /// The panel tabs this app shows on this host, sorted (#1418): a hidden one backs off its refreshes.
    var panelTabs: [PanelTabID] = []
    /// The last sets sent, and on which link (`NotificationSync.link`); accepted or refused, not sent again on that link.
    var sent: (link: Int, ids: [SessionID], panelTabs: [PanelTabID])?
    /// The sync in flight; each one waits for the last, so sets reach the daemon in order.
    var tail: Task<Void, Never>?
}

/// Viewed sessions (#728): the daemon refreshes the git summaries of the sessions some app shows first, the rest slowly.
extension DaemonStore {
    /// Stores the sessions this app shows on this host (the selected session of each on-screen window) and brings the
    /// daemon in line: sent after each (re)connect's Welcome and whenever it changes. Unchanged → nothing sent.
    public func setVisibleSessions(_ ids: Set<SessionID>) {
        let shown = ids.sorted { $0.description < $1.description }
        guard shown != visibility.shown else { return }
        visibility.shown = shown
        syncVisibility()
    }

    /// What `setVisibleSessions` last stored.
    public var visibleSessions: Set<SessionID> { Set(visibility.shown) }

    /// Stores the panel tabs this app shows on this host (the selected tab of each on-screen region) and brings the daemon
    /// in line with `session.visible`, like `setVisibleSessions` (#1418). Unchanged → nothing sent.
    public func setVisiblePanelTabs(_ ids: Set<PanelTabID>) {
        let shown = ids.sorted { $0.description < $1.description }
        guard shown != visibility.panelTabs else { return }
        visibility.panelTabs = shown
        syncVisibility()
    }

    /// What `setVisiblePanelTabs` last stored.
    public var visiblePanelTabs: Set<PanelTabID> { Set(visibility.panelTabs) }

    /// Queues one send behind the previous; each reads the newest set when its turn comes.
    func syncVisibility() {
        let previous = visibility.tail
        visibility.tail = Task { [weak self] in
            await previous?.value
            await self?.sendVisibility()
        }
    }

    /// Test seam: returns once every queued send ran.
    func visibilitySettled() async {
        while let tail = visibility.tail {
            await tail.value
            if visibility.tail == tail { return }
        }
    }

    /// A fresh link with nothing shown sends nothing (no report = nothing shown). A refusal (an older daemon) or a lost
    /// link is logged, never retried on its own: the next change or link tries.
    private func sendVisibility() async {
        guard let link else { return }
        let generation = notifications.link
        let shown = visibility.shown
        let panelTabs = visibility.panelTabs
        if let sent = visibility.sent, sent.link == generation {
            guard sent.ids != shown || sent.panelTabs != panelTabs else { return }
        } else if shown.isEmpty, panelTabs.isEmpty {
            return
        }
        visibility.sent = (generation, shown, panelTabs)
        let params = SessionVisibleParams(sessionIDs: shown, panelTabIDs: panelTabs.isEmpty ? nil : panelTabs)
        do {
            if case .failure(let error) = try await link.request(.sessionVisible(params)) { throw error }
        } catch {
            Self.logger.debug("session.visible failed: \(error)")
        }
    }
}
