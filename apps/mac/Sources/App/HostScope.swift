import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Everything the app keeps per host: that host's `DaemonStore` and what follows it (trust, the shared agent, diff and
/// terminal sessions, the notification controller). Views get the scope of the host their window shows as an explicit
/// `host:` parameter.
///
/// Built for one store: `store` is the connection's store when the scope was made. A host whose URL changes gets a new
/// store, and `AppModel.reconcileScopes()` then builds a new scope, so nothing here follows a stopped store.
@MainActor @Observable
final class HostScope {
    let connection: HostConnection
    /// The store the registries and the controller follow (the connection's store when this scope was built).
    let store: DaemonStore
    let trust: TrustCenter
    /// One `AgentSession` per agent, shared by every window showing it.
    let agentSessions: AgentSessionRegistry
    let diffSessions: DiffSessionRegistry
    /// One `TerminalSession` per terminal, shared by every window showing it.
    let terminalSessions: TerminalSessionRegistry
    /// Posts notifications for this host's sessions that need you, and clears unread for what a window is showing.
    let notifications: NotificationController

    var ref: HostRef { connection.ref }

    /// `viewing` is the sessions windows are showing on this host (read by the notification controller; never
    /// another host's, whose session ids may be equal). Notifications stay unposted until the app gives the
    /// controller a centre (`notifications.useCenter`).
    init(connection: HostConnection, viewing: @escaping @MainActor () -> Set<SessionID>) {
        self.connection = connection
        let store = connection.store
        self.store = store
        trust = TrustCenter(store: store)
        agentSessions = AgentSessionRegistry(store: store, warmCapacity: AppModel.warmSessions)
        diffSessions = DiffSessionRegistry(store: store)
        terminalSessions = TerminalSessionRegistry(store: store, warmCapacity: AppModel.warmSessions)
        let ref = connection.ref
        // The name when the scope was built: a remote's title never reads as This Mac's, even without its connection.
        let builtName = connection.name
        notifications = NotificationController(
            host: ref,
            // This Mac's notifications keep their wording; a remote's name their host (its current name).
            hostName: { [weak connection] in ref == .local ? nil : (connection?.name ?? builtName) },
            projects: { store.projects },
            viewing: viewing,
            markSeen: { id in _ = try? await store.markSeen(id) }
        )
    }

    /// Whether this scope still follows its connection's current store (false once the host's URL changed).
    var isCurrent: Bool { store === connection.store }
}
