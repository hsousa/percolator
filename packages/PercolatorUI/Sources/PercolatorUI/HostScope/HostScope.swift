import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Everything the app keeps per host: that host's `DaemonStore` and what follows it (trust, the shared agent, diff, files and
/// terminal sessions, the notification controller). Views get the scope of the host their window shows as an explicit
/// `host:` parameter.
///
/// Built for one store: `store` is the connection's store when the scope was made. A host whose URL changes gets a new
/// store, and the app (Mac `AppModel.reconcileScopes()`) then builds a new scope, so nothing here follows a stopped store.
@MainActor @Observable
public final class HostScope {
    /// Agent and terminal sessions kept running after their last release: a tab moved between regions (#265)
    /// re-acquires the same one. Never 0 without deferring release in the agent and terminal tabs.
    public static let warmSessions = 8

    public let connection: HostConnection
    /// The store the registries and the controller follow (the connection's store when this scope was built).
    public let store: DaemonStore
    public let trust: TrustCenter
    /// One `AgentSession` per agent, shared by every window showing it.
    public let agentSessions: AgentSessionRegistry
    /// One `DiffSession` per session and scope (#1154), shared by every window showing it.
    public let diffSessions: DiffSessionRegistry
    /// One commit's diff per session and commit (#1154), shared by every window showing it.
    public let commitDiffs: CommitDiffRegistry
    /// One `FilesSession` per session, shared by every window showing its Files tab.
    public let filesSessions: FilesSessionRegistry
    public let portsSessions: PortsSessionRegistry
    /// One per previewed file (#476): two windows on one preview share its watch.
    public let filePreviews: FilePreviewRegistry
    /// One editor buffer per edited file (#1170, ADR 0038): two windows on one file share its edits; no warm capacity (the
    /// last release closes the buffer, the daemon saves on it).
    public let editorSessions: EditorSessionRegistry
    /// One `SimulatorSession` per (session, device), shared by every window showing it; no warm capacity: the last
    /// release detaches the device at once.
    public let simulatorSessions: SimulatorSessionRegistry
    /// Local browser host tabs' models (#323), one per tab while shown.
    public let browserTabs: BrowserTabModelRegistry
    /// Panel tabs' models (#1419), one per tab while shown plus a few warm.
    public let panelTabs: PanelTabModelRegistry
    /// Which panel tabs show the spinner in place of their icon (#1539), told by `panelTabs`' models.
    public let panelLoading = PanelLoadingTabs()
    /// The panel tab menu's Refresh (#1539).
    public let panelRefresher: PanelTabRefresher
    /// Each tab's docked inspector split (#417), in memory: per-client view state, never the daemon's.
    public let browserInspectorSplits = BrowserInspectorSplits()
    /// Remote tabs' media views (#317, iOS #444), one session per tab while shown (no warm capacity); each session's
    /// decoder and pixel budget come from `browserMediaDecoders`.
    public let browserMedia: BrowserMediaSessionRegistry
    public let browserMediaDecoders: BrowserMediaDecoders
    /// One `TerminalSession` per terminal, shared by every window showing it.
    public let terminalSessions: TerminalSessionRegistry
    /// Posts notifications for this host's sessions that need you, and clears unread for what a window is showing.
    public let notifications: NotificationController
    /// This host's link previews (asked of its daemon, kept for the client TTLs).
    public let linkPreviews: LinkPreviewCache
    /// The link card's "via <name>" host for `linkPreviewer(scene:session:)`: nil on This Mac, else the connection's
    /// name now (a host can be renamed, #974).
    public var previewHostName: String? { ref == .local ? nil : connection.name }
    /// This host's project icon images (#133), fetched on demand and kept per project token.
    public let projectIcons: ProjectIconCache
    /// The host's machine-wide build/test queue (#192), followed from `start()` while the host is connected (it
    /// resubscribes after a reconnect on its own).
    public let slots: SlotQueue
    /// One followed timeline per xcslot job while a job window (#707) or a queue row's popover (#746) shows it, none
    /// kept warm: each holds a daemon follow (16 per connection). Leases are released by the windows and popovers,
    /// which let go when they close or the scope is replaced or removed (`SlotJobWindow`); `stop()` has nothing more
    /// to close.
    public let slotTimelines: SlotTimelineRegistry
    /// The footer's queue rows (#746), one per host for every window: follows `slots` from `start()` and keeps a
    /// just-finished job listed with its exit.
    public let slotLinger: SlotQueueLinger
    /// Stored attachments' bytes (composer and transcript thumbnails, Quick Look), asked of this host's daemon (#130).
    public let attachmentPreviews: AttachmentPreviews
    /// Inline transcript images' decoded thumbnails (#477), per (session, row, path); memory only, nothing to close.
    public let transcriptThumbnails = TranscriptThumbnails()
    /// Auto-renamed titles typing in (#233): follows the store's session names from `start()` to `stop()`.
    public let titleReveals = TitleRevealCenter()
    /// One `AttachmentUploads` per agent, outliving the composer; an agent's go when it leaves the host's sessions.
    public let attachmentUploads: AttachmentUploadsRegistry
    /// Each agent's transcript layouts (#732, ADR 0014): made on first use, closed when the agent's `AgentSession` stops
    /// (an archived agent's once its tab closes and its warm session is evicted past `warmSessions`), the agent leaves the
    /// host (while connected), or on `stop()`.
    let transcriptLayouts = TranscriptLayoutStores()
    @ObservationIgnored private var connectionWatch: Task<Void, Never>?
    @ObservationIgnored private var attachmentPruneWatch: Task<Void, Never>?
    @ObservationIgnored private var providersWatch: Task<Void, Never>?
    /// Told every provider list the store reports, with its projects and sessions at that moment (the app diffs them
    /// for losses, #235). Set before `start()`.
    @ObservationIgnored public var onProviders: (@MainActor (HostRef, [ProviderInfo], [Project], [Session]) -> Void)?
    /// Told before each connection's first `onProviders` (the scope's first included): that list is a new baseline, not
    /// a change (the app forgets the host's last list). Set before `start()`.
    @ObservationIgnored public var onProvidersReset: (@MainActor (HostRef) -> Void)?

    /// Under UI tests no link opens a real browser (`AccountLoginFlow.opensInBrowser`).
    public let isUITesting: Bool

    public var ref: HostRef { connection.ref }

    /// `viewing` is the sessions and agents windows are showing on this host (read by the notification controller; never
    /// another host's, whose session ids may be equal) and `kinds` the notification kinds the person wants (the app's
    /// notification settings); both are observed: a change re-sends the store's notification filter. Notifications stay
    /// unposted until the app gives the controller a centre (`notifications.useCenter`). `isUITesting`: a clicked link
    /// never opens a real browser.
    public init(
        connection: HostConnection, isUITesting: Bool,
        viewing: @escaping @MainActor () -> ViewedAgents,
        kinds: @escaping @MainActor () -> Set<NotificationKind> = { Set(NotificationKind.allCases) }
    ) {
        self.connection = connection
        self.isUITesting = isUITesting
        let store = connection.store
        self.store = store
        trust = TrustCenter(store: store)
        agentSessions = AgentSessionRegistry(store: store, warmCapacity: Self.warmSessions)
        diffSessions = DiffSessionRegistry(store: store)
        commitDiffs = CommitDiffRegistry(store: store)
        filesSessions = FilesSessionRegistry(store: store)
        portsSessions = PortsSessionRegistry(store: store)
        filePreviews = FilePreviewRegistry(store: store)
        editorSessions = EditorSessionRegistry(store: store)
        simulatorSessions = SimulatorSessionRegistry(store: store)
        browserTabs = BrowserTabModelRegistry(store: store)
        panelTabs = PanelTabModelRegistry(store: store, loading: panelLoading)
        panelRefresher = PanelTabRefresher(tabs: panelTabs)
        let decoders = BrowserMediaDecoders()
        browserMediaDecoders = decoders
        browserMedia = BrowserMediaSessionRegistry(store: store, decoders: decoders)
        terminalSessions = TerminalSessionRegistry(store: store, warmCapacity: Self.warmSessions)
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
            markSeen: { id, agent in _ = try? await store.markSeen(id, agent: agent) }
        )
        let linkPreviews = LinkPreviewCache(fetch: { [store] url in try await store.linkPreview(url) })
        self.linkPreviews = linkPreviews
        projectIcons = ProjectIconCache(
            fetch: { [store] id, pixels in try await store.projectIconImage(id, pixels: pixels) },
            preview: { [store] id, path, pixels in try await store.projectIconImage(id, path: path, pixels: pixels) })
        slots = SlotQueue(source: { store.client })
        slotTimelines = SlotTimelineRegistry(store: store)
        slotLinger = SlotQueueLinger(runs: { [weak store] in try? await store?.client?.slotTimelines() })
        let previews = AttachmentPreviews(store: store)
        attachmentPreviews = previews
        // With the previews: an upload becoming ready clears a cached `.missing` for it.
        attachmentUploads = AttachmentUploadsRegistry(store: store, previews: previews)
        agentSessions.onStopped = { [weak layouts = transcriptLayouts] in layouts?.drop($0) }
    }

    /// Follows the host: its notifications (events, filter, reads) and its build/test queue. Once the app has started.
    public func start() {
        notifications.observe(store)
        titleReveals.start(store: store)
        slots.start()
        slotLinger.observe(slots: slots)
        if attachmentPruneWatch == nil {
            // Uploads and transcript layouts of agents gone from the host (session or agent removed) are cancelled and
            // dropped. Only while connected: a dropped link empties nothing, and a failed upload keeps its source for a retry.
            let agents = Observations { [weak store = self.store] in store.map { Self.agentsToKeep(agents: $0.agentIDs, connection: $0.connection) } }
            attachmentPruneWatch = Task { [weak uploads = self.attachmentUploads, weak layouts = self.transcriptLayouts] in
                for await kept in agents {
                    guard let uploads, let kept else { return }
                    if let kept {
                        uploads.retain(kept)
                        layouts?.retain(kept)
                    }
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
    public func stop() {
        notifications.stop()
        titleReveals.stop()
        connectionWatch?.cancel()
        connectionWatch = nil
        attachmentPruneWatch?.cancel()
        attachmentPruneWatch = nil
        providersWatch?.cancel()
        providersWatch = nil
        slotLinger.stop()
        commitDiffs.stopWarm()
        panelRefresher.stop()
        panelTabs.stopWarm()
        transcriptLayouts.removeAll()
        let slots = slots
        Task { await slots.stop() }
    }

    /// The agents whose uploads stay: every agent of the host's sessions while connected; nil (keep everything) otherwise.
    /// `agents` = `DaemonStore.agentIDs` (#636): the watch wakes only when an agent comes or goes.
    public static func agentsToKeep(agents: Set<AgentID>, connection: DaemonStore.Connection) -> Set<AgentID>? {
        guard case .connected = connection else { return nil }
        return agents
    }

    /// Whether this scope still follows its connection's current store (false once the host's URL changed).
    public var isCurrent: Bool { store === connection.store }

    public static func isConnected(_ connection: DaemonStore.Connection) -> Bool {
        if case .connected = connection { true } else { false }
    }
}

/// What the providers watch observes: a list counts only while connected.
private struct ProvidersState: Sendable {
    let connected: Bool
    let providers: [ProviderInfo]
}
