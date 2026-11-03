import AppKit
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import WebKit

/// Everything the app keeps per host: that host's `DaemonStore` and what follows it (trust, the shared agent, diff, files and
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
    /// One `FilesSession` per session, shared by every window showing its Files tab.
    let filesSessions: FilesSessionRegistry
    /// One `TerminalSession` per terminal, shared by every window showing it.
    let terminalSessions: TerminalSessionRegistry
    /// Posts notifications for this host's sessions that need you, and clears unread for what a window is showing.
    let notifications: NotificationController
    /// This host's link previews (asked of its daemon, kept for the client TTLs).
    let linkPreviews: LinkPreviewCache
    /// The link card's "via <name>" host for `linkPreviewer(scene:session:)`: nil on This Mac, else the connection's
    /// name when the scope was built.
    let previewHostName: String?
    /// This host's project icon images (#133), fetched on demand and kept per project token.
    let projectIcons: ProjectIconCache
    /// The host's machine-wide build/test queue (#192), followed from `start()` while the host is connected (it
    /// resubscribes after a reconnect on its own).
    let slots: SlotQueue
    @ObservationIgnored private var connectionWatch: Task<Void, Never>?

    /// Under UI tests no link opens a real browser (`AccountLoginFlow.opensInBrowser`).
    let isUITesting: Bool
    @ObservationIgnored private var dataStore: WKWebsiteDataStore?

    var ref: HostRef { connection.ref }

    /// This host's website data (cookies, storage, caches) for browser tabs (#255): one persistent store per host
    /// (`BrowserStoreIdentifier`), made on first use; an ephemeral one under UI tests. Debug and Release apps never share
    /// it (WebKit keeps it per bundle id).
    var browserDataStore: WKWebsiteDataStore {
        if let dataStore { return dataStore }
        let made = isUITesting ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore(forIdentifier: BrowserStoreIdentifier.uuid(for: ref))
        dataStore = made
        return made
    }

    /// `viewing` is the sessions windows are showing on this host (read by the notification controller; never
    /// another host's, whose session ids may be equal). Notifications stay unposted until the app gives the
    /// controller a centre (`notifications.useCenter`). `isUITesting`: a clicked link never opens a real browser.
    init(connection: HostConnection, isUITesting: Bool, viewing: @escaping @MainActor () -> Set<SessionID>) {
        self.connection = connection
        self.isUITesting = isUITesting
        let store = connection.store
        self.store = store
        trust = TrustCenter(store: store)
        agentSessions = AgentSessionRegistry(store: store, warmCapacity: AppModel.warmSessions)
        diffSessions = DiffSessionRegistry(store: store)
        filesSessions = FilesSessionRegistry(store: store)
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
        let linkPreviews = LinkPreviewCache(fetch: { [store] url in try await store.linkPreview(url) })
        self.linkPreviews = linkPreviews
        previewHostName = ref == .local ? nil : builtName
        projectIcons = ProjectIconCache(
            fetch: { [store] id, pixels in try await store.projectIconImage(id, pixels: pixels) },
            preview: { [store] id, path, pixels in try await store.projectIconImage(id, path: path, pixels: pixels) })
        slots = SlotQueue(source: { store.client })
    }

    /// Follows the host: its sessions for notifications and its build/test queue. Once the app has started.
    func start() {
        notifications.observe(store)
        slots.start()
        notifications.observe(slots: slots)
        guard connectionWatch == nil else { return }
        // A daemon that is back is followed at once, not after the queue's back-off. Weak: a scope dropped without
        // `stop()` must not be kept alive (its queue still following) by this loop.
        let connections = Observations { [weak store = self.store] in store?.connection }
        connectionWatch = Task { [weak slots = self.slots] in
            for await connection in connections {
                guard let slots, connection != nil else { return }
                if case .connected? = connection { slots.retryNow() }
            }
        }
    }

    /// Stops following (the host was removed, or its store replaced).
    func stop() {
        notifications.stop()
        connectionWatch?.cancel()
        connectionWatch = nil
        let slots = slots
        Task { await slots.stop() }
    }

    /// Whether this scope still follows its connection's current store (false once the host's URL changed).
    var isCurrent: Bool { store === connection.store }
}
