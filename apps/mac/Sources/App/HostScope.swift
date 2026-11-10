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
    let portsSessions: PortsSessionRegistry
    /// One `SimulatorSession` per (session, device), shared by every window showing it; no warm capacity: the last
    /// release detaches the device at once.
    let simulatorSessions: SimulatorSessionRegistry
    /// Local browser host tabs' models (#323), one per tab while shown.
    let browserTabs: BrowserTabModelRegistry
    /// Remote tabs' media views (#317), one session per tab while shown (no warm capacity); each session's decoder and
    /// pixel budget come from `browserMediaDecoders`.
    let browserMedia: BrowserMediaSessionRegistry
    let browserMediaDecoders: BrowserMediaDecoders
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
    /// Stored attachments' bytes (composer and transcript thumbnails, Quick Look), asked of this host's daemon (#130).
    let attachmentPreviews: AttachmentPreviews
    /// One `AttachmentUploads` per agent, outliving the composer; an agent's go when it leaves the host's sessions.
    let attachmentUploads: AttachmentUploadsRegistry
    /// A remote host's local forwards to its loopback ports (#259), shared by its browser tabs; nil on This Mac (its
    /// localhost is this Mac's). Closed by `stop()`.
    let portForwards: PortForwards?
    /// A remote host's auto-forwards (#278): a session's discovered ports, forwarded while one of its browser pages is
    /// open (`BrowserTabView.makePage` passes the hold). nil on This Mac. Closed by `stop()` before `portForwards`.
    let autoForwarders: AutoForwarders?
    @ObservationIgnored private var connectionWatch: Task<Void, Never>?
    @ObservationIgnored private var attachmentPruneWatch: Task<Void, Never>?
    @ObservationIgnored private var providersWatch: Task<Void, Never>?
    /// Told every provider list the store reports, with its projects and sessions at that moment (`AppModel` diffs them
    /// for losses, #235). Set before `start()`.
    @ObservationIgnored var onProviders: (@MainActor (HostRef, [ProviderInfo], [Project], [Session]) -> Void)?
    /// Told before each connection's first `onProviders` (the scope's first included): that list is a new baseline, not
    /// a change (`AppModel` forgets the host's last list). Set before `start()`.
    @ObservationIgnored var onProvidersReset: (@MainActor (HostRef) -> Void)?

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
    /// another host's, whose session ids may be equal) and `kinds` the notification kinds the person wants
    /// (`NotificationSettings`); both are observed: a change re-sends the store's notification filter. Notifications
    /// stay unposted until the app gives the controller a centre (`notifications.useCenter`). `isUITesting`: a clicked
    /// link never opens a real browser.
    init(
        connection: HostConnection, isUITesting: Bool,
        portForwardSettings: @escaping @Sendable () -> PortForwardSettings = { .load() },
        viewing: @escaping @MainActor () -> Set<SessionID>,
        kinds: @escaping @MainActor () -> Set<NotificationKind> = { Set(NotificationKind.allCases) }
    ) {
        self.connection = connection
        self.isUITesting = isUITesting
        let store = connection.store
        self.store = store
        trust = TrustCenter(store: store)
        agentSessions = AgentSessionRegistry(store: store, warmCapacity: AppModel.warmSessions)
        diffSessions = DiffSessionRegistry(store: store)
        filesSessions = FilesSessionRegistry(store: store)
        let portsSessions = PortsSessionRegistry(store: store)
        self.portsSessions = portsSessions
        simulatorSessions = SimulatorSessionRegistry(store: store)
        browserTabs = BrowserTabModelRegistry(store: store)
        let decoders = BrowserMediaDecoders()
        browserMediaDecoders = decoders
        browserMedia = BrowserMediaSessionRegistry(store: store, decoders: decoders)
        terminalSessions = TerminalSessionRegistry(store: store, warmCapacity: AppModel.warmSessions)
        let ref = connection.ref
        // The name when the scope was built: a remote's title never reads as This Mac's, even without its connection.
        let builtName = connection.name
        notifications = NotificationController(
            host: ref,
            // This Mac's notifications keep their wording; a remote's name their host (its current name).
            hostName: { [weak connection] in ref == .local ? nil : (connection?.name ?? builtName) },
            projects: { store.projects },
            sessions: { store.sessionsByID },
            viewing: viewing,
            kinds: kinds,
            markSeen: { id in _ = try? await store.markSeen(id) },
            siteSessions: { Set(store.pendingBrowserApprovals.map(\.sessionID)) }
        )
        let linkPreviews = LinkPreviewCache(fetch: { [store] url in try await store.linkPreview(url) })
        self.linkPreviews = linkPreviews
        previewHostName = ref == .local ? nil : builtName
        projectIcons = ProjectIconCache(
            fetch: { [store] id, pixels in try await store.projectIconImage(id, pixels: pixels) },
            preview: { [store] id, path, pixels in try await store.projectIconImage(id, path: path, pixels: pixels) })
        slots = SlotQueue(source: { store.client })
        let previews = AttachmentPreviews(store: store)
        attachmentPreviews = previews
        // With the previews: an upload becoming ready clears a cached `.missing` for it.
        attachmentUploads = AttachmentUploadsRegistry(store: store, previews: previews)
        // Asked per accepted connection: a reconnected host's new client serves the same listeners.
        let forwards = ref == .local
            ? nil : PortForwards(source: { await MainActor.run { store.client } }, settings: portForwardSettings)
        portForwards = forwards
        autoForwarders = forwards.map {
            AutoForwarders(forwards: $0, ports: PortsAutoForwardSource(registry: portsSessions), settings: portForwardSettings)
        }
    }

    /// Follows the host: its notifications (events, filter, reads) and its build/test queue. Once the app has started.
    func start() {
        notifications.observe(store)
        slots.start()
        notifications.observe(slots: slots)
        if attachmentPruneWatch == nil {
            // Uploads of agents gone from the host (session or agent removed) are cancelled and dropped. Only while
            // connected: a dropped link empties nothing, and a failed upload keeps its source for a retry.
            let agents = Observations { [weak store = self.store] in store.map { Self.agentsToKeep(sessions: $0.sessions, connection: $0.connection) } }
            attachmentPruneWatch = Task { [weak uploads = self.attachmentUploads] in
                for await kept in agents {
                    guard let uploads, let kept else { return }
                    if let kept { uploads.retain(kept) }
                }
            }
        }
        if providersWatch == nil {
            // Only the list and the connection are observed: projects and sessions are read as they are when it changes.
            // Each connection's first list is a fresh baseline (`onProvidersReset` first): a (re)started daemon's Welcome
            // may report a provider unavailable until its shell environment is captured, which is no loss.
            let states = Observations { [weak store = self.store] in
                store.map { ProvidersState(connected: Self.isConnected($0.connection), providers: $0.providers) }
            }
            let ref = self.ref
            providersWatch = Task { [weak self] in
                var baselined = false
                for await state in states {
                    guard let self, let state else { return }
                    guard state.connected else {
                        baselined = false
                        continue
                    }
                    if !baselined { onProvidersReset?(ref) }
                    baselined = true
                    onProviders?(ref, state.providers, store.projects, store.sessions)
                }
            }
        }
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
        attachmentPruneWatch?.cancel()
        attachmentPruneWatch = nil
        providersWatch?.cancel()
        providersWatch = nil
        let slots = slots
        Task { await slots.stop() }
        // Leases hold the registry weakly: without this its listeners would outlive the scope. Auto-forwards first, in
        // the same task: their leases and ports follows go back before the listeners close.
        let auto = autoForwarders
        if let forwards = portForwards {
            Task {
                await auto?.closeAll()
                await forwards.closeAll()
            }
        }
    }

    /// The agents whose uploads stay: every agent of the host's sessions while connected; nil (keep everything) otherwise.
    static func agentsToKeep(sessions: [Session], connection: DaemonStore.Connection) -> Set<AgentID>? {
        guard case .connected = connection else { return nil }
        return Set(sessions.flatMap(\.agents).map(\.id))
    }

    /// Whether this scope still follows its connection's current store (false once the host's URL changed).
    var isCurrent: Bool { store === connection.store }

    static func isConnected(_ connection: DaemonStore.Connection) -> Bool {
        if case .connected = connection { true } else { false }
    }
}

/// What the providers watch observes: a list counts only while connected.
private struct ProvidersState: Sendable {
    let connected: Bool
    let providers: [ProviderInfo]
}
