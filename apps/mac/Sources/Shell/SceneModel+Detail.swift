import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What the detail column shows, a pure rule.
extension SceneModel {
    enum Detail: Equatable {
        case session, none, notFound, connecting
        /// A selected project's page (#892).
        case project
        /// The selected remote host isn't connected: `HostStateView` instead of any session.
        case hostUnavailable
    }

    /// What the detail column shows. A remote host that isn't connected shows its state whatever is selected (no stale
    /// sessions). "Not found" only once connected: before that (or while reconnecting, or against a mismatched
    /// daemon) the store simply has no sessions yet. D1 (#259): a reconnecting host keeps showing the selected session
    /// while one of its browser pages is on screen (`keepsBrowserPage`, `holdsShownBrowserPage`): the page shows the reconnecting state itself.
    static func detail(
        selected: SessionID?, found: Bool, connection: DaemonStore.Connection, hostState: HostStateModel = .none,
        keepsBrowserPage: Bool = false, project: ProjectID? = nil, projectFound: Bool = false
    ) -> Detail {
        if hostState.isReconnecting, keepsBrowserPage, found, selected != nil { return .session }
        if hostState.replacesContent { return .hostUnavailable }
        // A project page needs the project listed; a gone one is dropped by `reconcile(withProjects:)` once connected.
        if project != nil {
            if projectFound { return .project }
            if case .connected = connection { return .none }
            return .connecting
        }
        guard selected != nil else { return .none }
        if found { return .session }
        if case .connected = connection { return .notFound }
        return .connecting
    }
}
