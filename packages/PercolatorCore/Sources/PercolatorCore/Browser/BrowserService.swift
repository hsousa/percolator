import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// The daemon's browser (#319): drives the browser host (`BrowserHostClient`) for sessions' tabs and keeps their live
/// state on the store (never saved). Host tabs (id = `BrowserTabID.local`) are made lazily by a tab's first request and
/// destroyed when the tab leaves its session (layout close), its session is archived or removed. Agent requests
/// (`origin: .agent`, tool connections) set `agentActive`; a person's request (not geometry, zoom or a hover) on a tab an agent
/// drives takes it over: the
/// agent's next request fails `browserTaken` once (re-read the page, then retry). No host app: every request is
/// `browserUnavailable`. Native UI (#344): local viewers attach per connection; while one views a tab its host tab sends
/// menus, file choosers and permission requests, which go out as `browser.viewer` events and come back as validated
/// `browser.native.answer`s; anything nobody views is refused at once. Hidden tabs sleep (#1666, `BrowserService+Sleep`):
/// their host tab goes and the next request makes it again.
actor BrowserService {
    static let defaultWidth = 1000
    static let defaultHeight = 700
    static let maxSide = 16384
    static let scales = 1.0...4.0
    static let maxZoom = 10.0
    static let maxScreenCoordinate = 1_000_000.0
    static let maxNativePending = 64
    static let maxPaths = 64
    static let maxPathBytes = 4096

    let store: StateStore
    private let hub: EventHub
    let client: BrowserHostClient?
    private let reap: @Sendable () async -> Void
    private let hubCapacity: Int
    /// Tabs with a host tab, and the session holding each.
    private(set) var hostTabs: [BrowserTabID: SessionID] = [:]
    private var byHostID: [String: BrowserTabID] = [:]
    /// Tabs whose renderer/host crashed or was lost: their viewer events are stale until a new `ctx` (the layer is live again).
    private var viewerBlocked: Set<BrowserTabID> = []
    /// First requests creating a tab's host tab: later ones wait for it.
    private var creating: [BrowserTabID: Task<Void, any Error>] = [:]
    /// Host tabs being destroyed: a create of the same id waits for it (else the host could see create before destroy).
    private var destroying: [BrowserTabID: Task<Void, Never>] = [:]
    /// Tabs an agent's `browser.open` made that have no host tab yet (#873): the viewer's first geometry creates the host tab
    /// as `.agent`, so the URL meets the agent's gate, not the person's. Consumed by the create; in memory only.
    private var agentOpened: Set<BrowserTabID> = []
    /// A person took these over from the agent since its last request.
    var takenOver: Set<BrowserTabID> = []
    /// Each tab's latest takeover (a value from `nextTakeover`): an agent op sets `agentActive` only when no takeover of its
    /// tab happened while it ran (a later agent op clearing `takenOver` with its `browserTaken` doesn't count as none).
    private var takeovers: [BrowserTabID: Int] = [:]
    private var nextTakeover = 0
    /// Each tab's latest hold (#1680; never repeats): an agent op that began before it sends nothing after it.
    var holds: [BrowserTabID: Int] = [:]
    var nextHold = 0
    /// Where each tab's agent last pointed (#1682, `BrowserService+Pointer`).
    var pointers: [BrowserTabID: BrowserAgentPointer] = [:]
    /// Tabs whose current `cdp` call waited for the cursor; that call takes its own entry.
    var waitedForCursor: Set<BrowserTabID> = []
    /// Connections viewing each tab (`browser.viewer.attach`, #344); the host hears the first attach and the last detach.
    private var viewers: [BrowserTabID: Set<UUID>] = [:]
    /// Native requests the host sent per tab that nobody answered and the host didn't cancel.
    private var pendingNative: [BrowserTabID: [Int: NativePrompt]] = [:]
    /// Per tab, the last viewer-state send: each one waits for the previous, then sends the state current at its turn.
    private var viewerSync: [BrowserTabID: (token: Int, task: Task<Void, Never>)] = [:]
    private var nextViewerSync = 0
    /// Viewer-state sends parked behind an earlier one of their tab (test seam `viewerSyncsWaiting`).
    private(set) var viewerSyncsWaiting = 0
    /// The client's `launchCount` of the host whose events are being folded (set at its `ready`, nil after `host.lost`):
    /// refusals and answers go only to that host (`sendToRunningHost`), never launching one (#344).
    private(set) var hostLaunch: Int?
    /// Browser video (#317); nil without a client. Installed by `make` (an actor can't hand `self` out before init ends).
    private(set) var media: BrowserMedia?
    /// Refusal sends, serial (test seam `refusalsSent`).
    private var refusals: Task<Void, Never>?
    private var follows: [Task<Void, Never>] = []
    /// Per tab, the newest queued appearance apply (`BrowserService+Appearance`); each waits for the one before it.
    var appearanceTails: [BrowserTabID: (token: Int, task: Task<Void, Never>)] = [:]
    var nextAppearanceTail = 0
    /// #1707 (`BrowserService+IssueSection`).
    var sections = IssueSections()
    private var started = false
    private(set) var stopped = false
    /// Test seam: hub subscriptions made (1 + one per overflow).
    private(set) var hubSubscriptions = 0
    /// Test seam: requests waiting on another request's create.
    private(set) var createWaiters = 0
    /// Test seam: requests waiting on a destroy of the same id before creating it again.
    private(set) var destroyWaiters = 0
    /// Minimum gap between an agent's CDP calls on one tab (#318), measured from the previous call's end.
    static let defaultAgentPacing: Duration = .milliseconds(150)
    let agentPacing: Duration
    let clock: any Clock<Duration>
    /// Per tab: the call holding its CDP lane (present = busy or cooling down) and the FIFO of calls waiting (#318).
    var cdpLanes: [BrowserTabID: BrowserCdpLane] = [:]
    var nextCdpWaiter = 0
    var nextCdpLane = 0
    var nextCdpCooldown = 0
    /// Test seam: runs in `cdp` after the tab check and before it enters its lane.
    var cdpAfterLiveTab: (@Sendable () async -> Void)?
    /// Inspectors open or opening per tab (#416, `BrowserService+Inspector`).
    var inspectors: [BrowserTabID: InspectorState] = [:]
    var nextInspectorEpoch = 0
    /// Per tab, the newest inspector close still going out; an open waits for it.
    var inspectorCloses: [BrowserTabID: (token: Int, task: Task<Void, Never>)] = [:]
    var nextInspectorClose = 0
    /// Test seam: opens waiting for a close of their tab.
    var inspectorReopenWaiters = 0
    /// Connections showing each tab's inspector surface, and the serial chain of its host `viewer` sends.
    var surfaceViewers: [BrowserTabID: Set<UUID>] = [:]
    var surfaceViewerSync: [BrowserTabID: Task<Void, Never>] = [:]
    /// The host's page crashes that cleared an inspector: the host's `inspector.closed{crashed}` for it is still to come.
    var crashClosesPending: Set<BrowserTabID> = []
    /// #1666 (`BrowserService+Sleep`); nil: no tab sleeps.
    let sleeping: Sleeping?
    var sleep = SleepState()
    let uptime: @Sendable () -> Duration
    /// Test seam: waits until the tab's viewer-state sends so far are done.
    func viewerSynced(_ id: BrowserTabID) async { await viewerSync[id]?.task.value }
    /// Test seam: waits until the refusals queued so far were sent (or skipped: no current host).
    func refusalsSent() async { await refusals?.value }
    /// Test seam: open native requests of a tab.
    func nativePendingCount(_ id: BrowserTabID) -> Int { pendingNative[id]?.count ?? 0 }
    /// Test seam: some connection views the tab.
    func isViewed(_ id: BrowserTabID) -> Bool { viewers[id] != nil }

    init(
        store: StateStore, hub: EventHub, client: BrowserHostClient?, reap: @escaping @Sendable () async -> Void = {},
        hubCapacity: Int = EventHub.defaultCapacity, hostFiles: HostFiles? = nil,
        agentPacing: Duration = BrowserService.defaultAgentPacing, clock: any Clock<Duration> = ContinuousClock(),
        sleeping: Sleeping? = nil
    ) {
        self.sleeping = sleeping
        uptime = clock.stopwatch()
        self.store = store
        self.hub = hub
        self.client = client
        self.reap = reap
        self.hubCapacity = hubCapacity
        self.hostFiles = hostFiles
        self.agentPacing = agentPacing
        self.clock = clock
    }

    /// The daemon's service for the host app at `appURL` (`BrowserHostLocation.locate()`), nil = not installed: launcher
    /// under `home` (the daemon's `paths.root`: socket, profile, log, pid file), build read per decision, orphans reaped
    /// from that pid file at `start`.
    static func make(
        store: StateStore, hub: EventHub, home: URL, appURL: URL?, mediaIDs: VideoStreamIDs = VideoStreamIDs(),
        mediaClock: any Clock<Duration> = ContinuousClock(), sleep: (database: DaemonDatabase?, loader: ConfigLoader?) = (nil, nil)
    ) async -> BrowserService {
        guard let appURL else { return BrowserService(store: store, hub: hub, client: nil) }
        let launcher = UnixSocketHostLauncher.standard(home: home, appURL: appURL)
        let client = BrowserHostClient(launcher: launcher, bundledBuild: launcher.bundledBuild)
        let pidFile = launcher.pidFileURL
        let service = BrowserService(store: store, hub: hub, client: client, reap: { _ = await BrowserHostReaper.reap(pidFile: pidFile) },
                                     hostFiles: HostFiles(socket: launcher.socketURL, pidFile: pidFile),
                                     sleeping: Sleeping(
                                         isOn: { sleep.loader?.load(repositoryRoot: nil).config.browserSleepTabs ?? true },
                                         memoryBudget: { BrowserSleepPolicy.memoryBudget(limitGB: sleep.loader?.load(repositoryRoot: nil).config.browserMemoryLimitGB) },
                                         memory: LiveBrowserMemory(hostPID: { BrowserHostReaper.runningHost(pidFile: pidFile) }),
                                         history: BrowserHistoryStore(database: sleep.database)))
        await service.installMedia(ids: mediaIDs, clock: mediaClock)
        return service
    }

    /// Gives a service with a client its `BrowserMedia` (`make`; tests call it on their rig's service).
    func installMedia(ids: VideoStreamIDs, clock: any Clock<Duration> = ContinuousClock(), stallTimeout: Duration = .seconds(5)) {
        guard client != nil, media == nil else { return }
        media = BrowserMedia(host: ServiceMediaHost(service: self), ids: ids, clock: clock, stallTimeout: stallTimeout,
                             relaunchDelay: client?.restartDelay ?? .seconds(1))
    }

    struct HostFiles: Equatable, Sendable {
        var socket: URL
        var pidFile: URL
    }

    /// What an open native request accepts (#344).
    enum NativePrompt: Equatable, Sendable {
        case menu(items: Int)
        case file(BrowserFileMode)
        case permission

        init?(_ kind: BrowserViewerKind) {
            switch kind {
            case .menu(let menu): self = .menu(items: menu.items.count)
            case .fileChooser(let chooser): self = .file(chooser.mode)
            case .permission: self = .permission
            default: return nil
            }
        }

        /// For a host event too malformed to parse: enough to refuse it.
        init?(hostEvent name: String) {
            switch name {
            case BrowserHostEventName.menu: self = .menu(items: 0)
            case BrowserHostEventName.file: self = .file(.open)
            case BrowserHostEventName.permission: self = .permission
            default: return nil
            }
        }

        /// The answer that refuses it when nobody chose: `dismiss` (menu/chooser cancelled, permission DISMISSED so the
        /// page may ask again; `allow:false` = DENY, which Chromium keeps per origin, is only the person's Deny).
        var refusal: BrowserNativeAnswer { .dismiss }

        /// `invalidRequest` when `answer` doesn't fit: another kind's, an index past the items, relative / NUL / overlong
        /// paths, more than one path unless `multiple` (at most `maxPaths`).
        func check(_ answer: BrowserNativeAnswer) throws {
            let fits: Bool
            switch (self, answer) {
            case let (.menu(items), .index(index)):
                fits = (-1..<items).contains(index)
            case let (.file(mode), .paths(paths)):
                fits = paths.count <= (mode == .multiple ? BrowserService.maxPaths : 1)
                    && paths.allSatisfy { $0.hasPrefix("/") && $0.utf8.count <= BrowserService.maxPathBytes && !$0.contains("\0") }
            case (.permission, .allow), (_, .dismiss):
                fits = true
            default:
                fits = false
            }
            guard fits else { throw ProtocolError(code: .invalidRequest, message: "This answer doesn't fit the page's request") }
        }
    }

    /// Test seam: where `make`'s launcher puts the host's socket and pid file (nil: no host app).
    nonisolated let hostFiles: HostFiles?

    var hostTabCount: Int { hostTabs.count }
    /// Tabs the host holds or is making. A tab just made is briefly both.
    var loadedTabs: Int { Set(hostTabs.keys).union(creating.keys).count }
    /// Test seam: `start` ran and `stop` hasn't.
    var isRunning: Bool { started && !stopped }

    // MARK: Lifecycle

    /// Reaps an orphaned host, then follows host events and the hub. Once, before serving.
    func start() async {
        guard !started, !stopped else { return }
        started = true
        loadHistory()
        await reap()
        guard !stopped else { return }
        // The follows hold the service strongly (a `weak` capture wouldn't help: they run on this actor): `stop()` ends them.
        if let client {
            let events = await client.events
            guard !stopped else { return }
            follows.append(Task {
                for await event in events { await self.fold(event) }
            })
        }
        let hubEvents = subscribeHub()
        follows.append(Task { await self.followHub(hubEvents) })
        startSleepTicker()
    }

    /// Final: host stopped (its tabs with it), follows cancelled; later requests `browserUnavailable`.
    func stop() async {
        guard !stopped else { return }
        // Set before the first await: a second `stop` (or a request) during `media.stop` sees the service stopped.
        stopped = true
        stopSleeping()
        failAllCdpLanes()
        // Viewers get `stopped` while the media connection still runs.
        await media?.stop()
        for task in follows { task.cancel() }
        follows = []
        for task in creating.values { task.cancel() }
        creating = [:]
        destroying = [:]
        hostTabs = [:]
        byHostID = [:]
        takenOver = []
        takeovers = [:]
        holds = [:]
        pointers = [:]
        viewers = [:]
        pendingNative = [:]
        for entry in appearanceTails.values { entry.task.cancel() }
        appearanceTails = [:]
        for entry in viewerSync.values { entry.task.cancel() }
        viewerSync = [:]
        inspectors = [:]
        crashClosesPending = []
        surfaceViewers = [:]
        for task in surfaceViewerSync.values { task.cancel() }
        surfaceViewerSync = [:]
        for entry in inspectorCloses.values { entry.task.cancel() }
        inspectorCloses = [:]
        await client?.stop()
    }

    // MARK: Requests

    /// An agent's `browser.open` made `tab` (#873): until its host tab exists, a viewer or person request creates it as `.agent`.
    func markAgentOpened(_ tab: BrowserTabID) {
        if hostTabs[tab] == nil { agentOpened.insert(tab) }
    }

    func navigate(_ params: BrowserNavigateParams, origin: BrowserNavigationOrigin, agent: AgentID? = nil) async throws {
        try BrowserTabs.validate(url: params.url, allowEmpty: false)
        try await perform(params.tabID, origin: origin, agent: agent, createURL: params.url) { client, created in
            // A tab made by this request already loads `url`.
            if !created { try await client.navigate(tab: params.tabID.local, url: params.url, origin: origin) }
            return nil
        }
    }

    func back(_ target: BrowserTabTarget, origin: BrowserNavigationOrigin, agent: AgentID? = nil) async throws {
        try await history(BrowserHostOp.back, target.tabID, origin: origin, agent: agent)
    }

    func forward(_ target: BrowserTabTarget, origin: BrowserNavigationOrigin, agent: AgentID? = nil) async throws {
        try await history(BrowserHostOp.forward, target.tabID, origin: origin, agent: agent)
    }

    func reload(_ target: BrowserTabTarget, origin: BrowserNavigationOrigin, agent: AgentID? = nil) async throws {
        try await history(BrowserHostOp.reload, target.tabID, origin: origin, agent: agent, more: target.ignoringCache == true ? ["fresh": "true"] : [:])
    }

    /// The pane's size; the host rounds it (`EvenPoints`) and answers what it applied.
    func geometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport {
        guard (1...Self.maxSide).contains(params.w), (1...Self.maxSide).contains(params.h) else {
            throw ProtocolError(code: .invalidRequest, message: "A browser tab is 1 to \(Self.maxSide) points on each side")
        }
        if let scale = params.scale, !(scale.isFinite && Self.scales.contains(scale)) {
            throw ProtocolError(code: .invalidRequest, message: "A browser tab's scale is 1 to 4")
        }
        var args = ["w": String(params.w), "h": String(params.h)]
        if let scale = params.scale { args["scale"] = BrowserHostInput.decimal(scale) }
        switch (params.x, params.y) {
        case (nil, nil):
            break
        case let (x?, y?):
            guard x.isFinite, y.isFinite, abs(x) <= Self.maxScreenCoordinate, abs(y) <= Self.maxScreenCoordinate else {
                throw ProtocolError(code: .invalidRequest, message: "A browser pane's screen origin is within 1000000 points")
            }
            args["x"] = BrowserHostInput.decimal(x)
            args["y"] = BrowserHostInput.decimal(y)
        default:
            throw ProtocolError(code: .invalidRequest, message: "A browser pane's screen origin needs both x and y")
        }
        if let below = params.below {
            guard (1...Int(Int32.max)).contains(below) else {
                throw ProtocolError(code: .invalidRequest, message: "A window number is 1 to \(Int32.max)")
            }
            args["below"] = String(below)
        }
        if params.surface == .inspector {
            // The inspector pane's layout (#416): its own size, never the page's viewport.
            let reply = try await performSurface(params.tabID) { BrowserHostRequest(op: BrowserHostOp.geometry, tab: $0, args: args) }
            return Self.viewport(reply, params)
        }
        let request = BrowserHostRequest(op: BrowserHostOp.geometry, tab: params.tabID.local, args: args)
        // A pane's layout (also its first) is no person driving the page: the agent keeps the tab.
        let reply = try await perform(params.tabID, origin: .person, takesOver: false, size: (params.w, params.h)) { client, _ in
            try await client.send(request)
        }
        let viewport = Self.viewport(reply, params)
        await store.setBrowserLive(params.tabID) { $0.viewport = viewport }
        return viewport
    }

    /// What the host applied (`EvenPoints`), else what was asked.
    private static func viewport(_ reply: BrowserHostReply?, _ params: BrowserGeometryParams) -> BrowserViewport {
        let result = reply?.result ?? [:]
        return BrowserViewport(
            w: result["w"].flatMap(Int.init) ?? params.w, h: result["h"].flatMap(Int.init) ?? params.h,
            scale: result["backing"].flatMap(Double.init) ?? params.scale ?? 1
        )
    }

    /// `origin: .agent` (an unverified local caller, #520): an agent op (no takeover; `browserTaken` after the person's).
    /// The handler refuses such a caller the inspector surface.
    /// `connection`: whose input it is, for a click in Percolator's section (#1707).
    func input(_ params: BrowserInputParams, origin: BrowserNavigationOrigin = .person, connection: UUID? = nil) async throws {
        guard params.remote == nil else {
            throw ProtocolError(code: .invalidRequest, message: "Remote input goes through remoteInput")
        }
        let input: BrowserHostInput
        do { input = try BrowserHostInput(args: params.args) } catch { throw Self.wireError(error) }
        if params.surface == .inspector {
            // The person in DevTools (#416): no takeover, the agent keeps driving the page.
            _ = try await performSurface(params.tabID) { .input(tab: $0, input) }
            return
        }
        let request = BrowserHostRequest.input(tab: params.tabID.local, input)
        if origin == .person, input.isHover, await agentIsWorking(on: params.tabID) { return }
        // Focus follows the viewer's key window (#323), a modifier alone (#373), a hover (#1678): no person driving the
        // page, the agent keeps the tab.
        try await perform(params.tabID, origin: origin, takesOver: input.takesOver, needsHostTab: true) { client, _ in
            try await client.send(origin == .person ? request.named(by: inputName(of: connection, on: params.tabID)) : request)
        }
    }

    func zoom(_ params: BrowserZoomParams) async throws {
        guard params.level.isFinite, abs(params.level) <= Self.maxZoom else {
            throw ProtocolError(code: .invalidRequest, message: "A zoom level is -10 to 10")
        }
        let request = BrowserHostRequest(op: BrowserHostOp.zoom, tab: params.tabID.local,
                                         args: ["level": BrowserHostInput.decimal(params.level)])
        try await perform(params.tabID, origin: .person, takesOver: false, needsHostTab: true) { client, _ in
            try await client.send(request)
        }
    }

    /// Remote viewer input (#317): validated (`BrowserRemoteInput.validated`), sent as `remoteinput` (person origin: the
    /// host never flips the tab's origin); copy/cut return the selection. Takes the tab over like a local person's input,
    /// except copy (reads only) and a hover. Needs the host tab (`invalidRequest` "isn't loaded yet"). To the inspector surface (#416):
    /// never a takeover, needs the open inspector. `origin: .agent` as `input`'s.
    func remoteInput(
        _ tab: BrowserTabID, _ input: BrowserRemoteInput, surface: BrowserSurface? = nil, origin: BrowserNavigationOrigin = .person,
        connection: UUID? = nil
    ) async throws -> BrowserSelection? {
        let checked: BrowserRemoteInput
        do { checked = try input.validated() } catch { throw ProtocolError(code: .invalidRequest, message: error.message) }
        let reply: BrowserHostReply?
        if surface == .inspector {
            reply = try await performSurface(tab) { .remoteInput(tab: $0, checked) }
        } else {
            if origin == .person, checked.isHover, await agentIsWorking(on: tab) { return nil }
            let request = BrowserHostRequest.remoteInput(tab: tab.local, checked)
            reply = try await perform(tab, origin: origin, takesOver: checked.takesOver, needsHostTab: true) { client, _ in
                try await client.send(origin == .person ? request.named(by: inputName(of: connection, on: tab)) : request)
            }
        }
        guard checked.readsSelection else { return nil }
        return BrowserSelection(hostText: reply?.result?["text"] ?? "")
    }

    /// A viewer takes the tab as video (#317): the tab must be live; its host tab is made if needed (`BrowserMedia`). Its
    /// inspector (#418) needs the open inspector.
    func attachMedia(_ params: BrowserMediaAttachParams, connection: UUID) async throws -> BrowserMediaAttached {
        guard !stopped, client != nil, let media else { throw Self.unavailable }
        let (session, _) = try await liveTab(params.tabID)
        return try await media.attach(params, connection: connection, session: session.id)
    }

    func detachMedia(_ params: BrowserMediaDetachParams, connection: UUID) async throws {
        guard !stopped, client != nil, let media else { throw Self.unavailable }
        await media.detach(params, connection: connection)
    }

    /// `BrowserMediaHost.prepare`: the host tab (made if needed, person origin, no takeover), else the request's error.
    /// The inspector (#418; `attachMedia` checked the tab): its surface id and epoch while it is open (never opened for a
    /// viewer), else `noInspector`.
    func prepareMediaTab(_ tab: BrowserTabID, surface: BrowserSurface) async throws -> BrowserMediaTarget {
        guard surface == .inspector else {
            try await perform(tab, origin: .person, takesOver: false) { _, _ in nil }
            return BrowserMediaTarget(hostID: tab.local)
        }
        guard !stopped else { throw Self.unavailable }
        guard let state = inspectors[tab], state.isOpen else { throw Self.noInspector(tab) }
        return BrowserMediaTarget(hostID: BrowserHostSurface.inspector(of: tab.local), inspectorEpoch: state.epoch)
    }

    /// `BrowserMediaHost.openMedia`: the running host's media connection, nil when none runs (never launches).
    func openHostMedia() async throws -> (any BrowserHostMediaConnection)? {
        guard !stopped, let client else { return nil }
        return try await client.openMedia(launch: client.launchCount)
    }

    func hasHostTab(_ tab: BrowserTabID) -> Bool { hostTabs[tab] != nil }

    /// `BrowserMediaHost.relaunch`: the host runs again (relaunch + replay), nothing else sent.
    func relaunchHost() async throws {
        guard !stopped, let client else { throw Self.unavailable }
        try await client.ensureHost()
    }

    /// `BrowserMediaHost.mayRecover`: the client is running or restarting (not fused, stopped or absent).
    func hostMayRecover() async -> Bool {
        guard !stopped, let client else { return false }
        return await client.mayRecover
    }

    /// The person takes the tab over (nothing reaches the host).
    func control(_ target: BrowserTabTarget) async throws {
        guard !stopped, client != nil else { throw Self.unavailable }
        _ = try await liveTab(target.tabID)
        await takeOverIfAgentDrives(target.tabID)
    }

    /// A local connection shows (`attached`) or stops showing a tab (#344). Attach needs the tab (`notFound`/archived
    /// `invalidRequest`); a detach of a gone tab is fine. Never makes a host tab: one made later is told at its create.
    func attachViewer(_ params: BrowserViewerAttachParams, connection: UUID) async throws {
        guard !stopped, client != nil else { throw Self.unavailable }
        if params.surface == .inspector {
            return try await attachSurfaceViewer(params.tabID, connection: connection, attached: params.attached)
        }
        if params.attached { _ = try await liveTab(params.tabID) }
        guard !stopped else { throw Self.unavailable }
        await setViewing(params.tabID, connection: connection, attached: params.attached)
    }

    /// The viewer's answer to the tab's open request `id` (#344): only from a connection viewing the tab, only once, and
    /// only when it fits the request; then forwarded to the host and published `nativeCancelled` (other viewers drop
    /// their UI). Not a takeover (the page asked).
    func answerNative(_ params: BrowserNativeAnswerParams, connection: UUID) async throws {
        guard !stopped, let client else { throw Self.unavailable }
        guard viewers[params.tabID]?.contains(connection) == true else {
            throw ProtocolError(code: .invalidRequest, message: "Only a viewer showing this tab answers its prompts")
        }
        guard let prompt = pendingNative[params.tabID]?[params.id] else {
            throw ProtocolError(code: .invalidRequest, message: "No such prompt \(params.id) (answered, cancelled or timed out)")
        }
        try prompt.check(params.answer)
        // Removed before the send (no await in between): a duplicate or racing answer finds nothing.
        pendingNative[params.tabID]?[params.id] = nil
        let gone = ProtocolError(code: .invalidRequest, message: "Prompt \(params.id) ended with the browser")
        guard let launch = hostLaunch else { throw gone }
        do {
            // Only to the host that asked, never launching one: a crashed host's prompt is gone (`host.lost` cancels it).
            guard try await client.sendToRunningHost(.answer(tab: params.tabID.local, id: params.id, params.answer), launch: launch) != nil else {
                throw gone
            }
        } catch let error as ProtocolError {
            throw error
        } catch {
            if stopped || error is CancellationError { throw Self.unavailable }
            throw Self.wireError(error)
        }
        // Answered: any other local viewer of the tab drops its UI for it (the answering one already has).
        if let session = hostTabs[params.tabID] {
            await publishCancelled([params.id: prompt], tab: params.tabID, session: session)
        }
    }

    /// A connection ended (#344): it views nothing any more.
    func connectionEnded(_ connection: UUID) async {
        sections.names[connection] = nil
        for id in Array(viewers.keys) where viewers[id]?.contains(connection) == true {
            await setViewing(id, connection: connection, attached: false)
        }
        for id in Array(surfaceViewers.keys) where surfaceViewers[id]?.contains(connection) == true {
            setSurfaceViewing(id, connection: connection, attached: false)
        }
    }

    private func setViewing(_ id: BrowserTabID, connection: UUID, attached: Bool) async {
        let before = viewers[id] != nil
        if attached {
            viewers[id, default: []].insert(connection)
        } else {
            viewers[id]?.remove(connection)
            if viewers[id]?.isEmpty == true { viewers[id] = nil }
        }
        let after = viewers[id] != nil
        guard before != after else { return }
        touch(id)
        syncViewer(id)
        // The host cancels the open ones on detach: nobody answers them now, and any UI showing them goes.
        if !after, let prompts = pendingNative.removeValue(forKey: id), let session = hostTabs[id] {
            await publishCancelled(prompts, tab: id, session: session)
        }
    }

    /// Sends the tab's viewer state as it is when this send's turn comes (sends never overtake each other). No host tab
    /// yet: nothing (`createHostTab` calls this once the tab exists).
    private func syncViewer(_ id: BrowserTabID) {
        guard let client else { return }
        let previous = viewerSync[id]?.task
        nextViewerSync += 1
        let token = nextViewerSync
        let task = Task {
            if let previous {
                self.viewerSyncsWaiting += 1
                await previous.value
                self.viewerSyncsWaiting -= 1
            }
            if !self.stopped, self.hostTabs[id] != nil {
                try? await client.setViewer(tab: id.local, attached: self.viewers[id] != nil)
            }
            self.viewerSyncDone(id, token: token)
        }
        viewerSync[id] = (token, task)
    }

    /// The tab's last queued send finished: its entry goes (no entry per tab ever viewed).
    private func viewerSyncDone(_ id: BrowserTabID, token: Int) {
        if viewerSync[id]?.token == token { viewerSync[id] = nil }
    }

    /// Refuses a native request nobody will answer (no viewer, stale, malformed, excess); the host never waits on it.
    /// Only to the host that sent it while it runs (`sendToRunningHost`): a crashed one is never relaunched for this.
    private func refuseNative(_ id: BrowserTabID, nativeID: Int, _ prompt: NativePrompt) {
        guard let client, let launch = hostLaunch else { return }
        let request = BrowserHostRequest.answer(tab: id.local, id: nativeID, prompt.refusal)
        let previous = refusals
        refusals = Task {
            await previous?.value
            _ = try? await client.sendToRunningHost(request, launch: launch)
        }
    }

    private func publishCancelled(_ prompts: [Int: NativePrompt], tab id: BrowserTabID, session: SessionID) async {
        for nativeID in prompts.keys.sorted() {
            await store.publishNotice(.browserViewer(BrowserViewerEvent(sessionID: session, tabID: id, kind: .nativeCancelled(nativeID))))
        }
    }

    // MARK: Request plumbing

    static let unavailable = ProtocolError(code: .browserUnavailable, message: "The browser isn't available")

    private func history(
        _ op: String, _ tab: BrowserTabID, origin: BrowserNavigationOrigin, agent: AgentID?, more: [String: String] = [:]
    ) async throws {
        let args = more.merging(["origin": origin.rawValue]) { $1 }
        let request = BrowserHostRequest(op: op, tab: tab.local, args: args)
        try await perform(tab, origin: origin, agent: agent) { client, _ in try await client.send(request) }
    }

    /// The tab (a session holding it, not archived), else `notFound` / `invalidRequest`.
    func liveTab(_ id: BrowserTabID) async throws -> (session: Session, tab: BrowserTab) {
        guard let session = await store.session(containingBrowserTab: id),
              let tab = session.browserTabs?.first(where: { $0.id == id }) else {
            throw Self.noSuchTab(id)
        }
        guard session.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived") }
        return (session, tab)
    }

    /// Control check, lazy create, `body` (with `created` = this call made the host tab), then `agentActive`.
    /// - Parameters:
    ///   - agent: Whose tool asked (`origin: .agent`); nil: an agent the daemon can't name.
    ///   - takesOver: A person's op on a tab the agent drives takes it over (false: geometry, zoom, a hover).
    ///   - reads: An agent's op that only reads the page: runs while the person holds the tab (#1680), any other is refused.
    ///   - awaitsLoad: Sent once a page this op (or another) just woke (#1666) has its content.
    ///   - pointer: Where an agent's op acts (#1682): shown first, and nothing is sent when the tab went to the person or closed
    ///     meanwhile.
    ///   - needsHostTab: Refused (`invalidRequest`) while the tab has no host tab (input, zoom: nothing to act on yet).
    @discardableResult
    func perform(
        _ id: BrowserTabID, origin: BrowserNavigationOrigin, agent: AgentID? = nil, takesOver: Bool = true, needsHostTab: Bool = false,
        reads: Bool = false, awaitsLoad: Bool = false, pointer: BrowserAgentPointer? = nil,
        createURL: String? = nil, size: (Int, Int)? = nil,
        _ body: (BrowserHostClient, Bool) async throws -> BrowserHostReply?
    ) async throws -> BrowserHostReply? {
        guard !stopped, let client else { throw Self.unavailable }
        beganUse(id)
        defer { endedUse(id, origin: origin) }
        let hold = holds[id]
        let (session, tab) = try await liveTab(id)
        if needsHostTab, hostTabs[id] == nil, creating[id] == nil {
            throw ProtocolError(code: .invalidRequest, message: "This browser tab isn't loaded yet; navigate or reload it first")
        }
        let acts = origin == .agent && !reads
        if acts, tab.held == true { throw Self.held }
        if origin == .agent, takenOver.remove(id) != nil {
            throw Self.taken
        }
        let takeover = takeovers[id]
        if origin == .person, takesOver { await takeOverIfAgentDrives(id) }
        let reply: BrowserHostReply?
        do {
            let created = try await ensureHostTab(tab, in: session.id, client: client, url: createURL, origin: origin, size: size, hold: hold)
            if awaitsLoad { await pageLoaded(id) }
            if let pointer, holds[id] == hold {
                try checkStillAgents(id, since: takeover)
                try await show(pointer, on: id, in: session.id)
                try checkStillAgents(id, since: takeover)
            }
            // Taken while this op waited for its page. No await between this and the send.
            if acts, holds[id] != hold { throw Self.held }
            reply = try await body(client, created)
        } catch {
            throw hostFailure(error)
        }
        // A person may have taken the tab over while this op was in flight (even if a later agent op already got its
        // `browserTaken`): it stays theirs.
        // Nor does an op from before a hold drive after it, or one that only read a held page (#1680).
        if origin == .agent, !stopped, hostTabs[id] != nil, takeovers[id] == takeover, holds[id] == hold, tab.held != true {
            await store.setBrowserDriven(id, by: BrowserDriver(agentID: agent))
        }
        return reply
    }

    /// Before a cursor shows and again once it got there: the tab is open and the person didn't take it over since `takeover`.
    private func checkStillAgents(_ id: BrowserTabID, since takeover: Int?) throws {
        guard hostTabs[id] != nil else { throw Self.noSuchTab(id) }
        guard takeovers[id] != takeover else { return }
        takenOver.remove(id)
        throw Self.taken
    }

    static let taken = ProtocolError(code: .browserTaken, message: "The browser tab was taken over, re-read the page and retry")

    /// The tab's driver (#1679) has its turn running, not waiting on the person: the person's hover is dropped, so it opens
    /// no menu under the agent (#1678). Never by `agentActive`, which outlasts the turn, when hover effects should work.
    private func agentIsWorking(on id: BrowserTabID) async -> Bool {
        guard let session = await store.session(containingBrowserTab: id),
              let driver = session.browserTabs?.first(where: { $0.id == id })?.driver else { return false }
        return session.agents.contains { $0.turn == .running && (driver.agentID == nil || driver.agentID == $0.id) }
    }

    private func takeOverIfAgentDrives(_ id: BrowserTabID) async {
        guard await store.session(containingBrowserTab: id)?.browserTabs?.first(where: { $0.id == id })?.agentActive == true else { return }
        takenOver.insert(id)
        nextTakeover += 1
        takeovers[id] = nextTakeover
        await store.setBrowserLive(id) { ($0.agentActive, $0.driver) = (false, nil) }
    }

    /// True when this call made the host tab. Concurrent first calls share one `createTab`. `hold`: the tab's when the request
    /// began (`holds`): an agent's `url` isn't loaded once the person took the tab.
    private func ensureHostTab(
        _ tab: BrowserTab, in session: SessionID, client: BrowserHostClient, url: String?, origin: BrowserNavigationOrigin, size: (Int, Int)?,
        hold: Int?
    ) async throws -> Bool {
        // A destroy of this id still in flight goes first (the checks below run after it, with no await between).
        if hostTabs[tab.id] == nil, let destroy = destroying[tab.id] {
            destroyWaiters += 1
            await destroy.value
            destroyWaiters -= 1
            // `stop` meanwhile: no create on a stopped client.
            guard !stopped else { throw Self.unavailable }
        }
        if hostTabs[tab.id] != nil { return false }
        if let pending = creating[tab.id] {
            // Registered (or failed) by the time it finishes.
            createWaiters += 1
            defer { createWaiters -= 1 }
            try await pending.value
            return false
        }
        // The agent's URL (no target of its own in this request) loads under the agent's rules whoever's request made the tab.
        let opened = agentOpened.remove(tab.id) != nil
        let page = pageToLoad(tab, target: url, origin: opened && url == nil ? .agent : origin)
        let ifHeld = origin == .agent && url != nil ? (page: pageToLoad(tab, target: nil, origin: origin), since: hold) : nil
        let width = size?.0 ?? tab.viewport?.w ?? Self.defaultWidth
        let height = size?.1 ?? tab.viewport?.h ?? Self.defaultHeight
        // Actor-isolated and unstructured: a cancelled first caller doesn't cancel the create its waiters share.
        let task = Task {
            defer { self.creating[tab.id] = nil }
            try await self.createHostTab(tab.id, in: session, client: client, page: page, ifHeld: ifHeld, width: width, height: height)
        }
        creating[tab.id] = task
        try await task.value
        return true
    }

    /// Makes the host tab and lists it; fails (destroying it) when the tab left the store or the service stopped meanwhile.
    private func createHostTab(
        _ id: BrowserTabID, in session: SessionID, client: BrowserHostClient, page: BrowserPageHistory,
        ifHeld: (page: BrowserPageHistory, since: Int?)?, width: Int, height: Int
    ) async throws {
        // At the host's limit, room first (#1666); below it a create never waits for a tab to fall asleep.
        if sleeping != nil, loadedTabs + destroying.count > BrowserHostClient.maxTabs { await scheduleSleepPass().value }
        // Listed for events first: the host reports the new tab (ctx, loading) as soon as it answers.
        byHostID[id.local] = id
        let wakes = sleep.asleep.contains(id)
        if wakes { beganWaking(id) }
        var page = page
        do {
            if let ifHeld {
                // The launch is the long wait: the check comes after it.
                try await client.ensureHost()
                if holds[id] != ifHeld.since { page = ifHeld.page }
            }
            try await client.createTab(id: id.local, page: page, width: width, height: height)
        } catch {
            if hostTabs[id] == nil { byHostID[id.local] = nil }
            endedWaking(id)
            throw error
        }
        guard !stopped else { throw Self.unavailable } // `stop` stopped the host, this tab with it
        hostTabs[id] = session
        sleep.asleep.remove(id)
        touch(id)
        if loadedTabs > BrowserSleepPolicy.loadedTabs { scheduleSleepPass() }
        // Its `ctx` may have been folded before it was listed (skipped then): apply the stored override now.
        enqueueAppearance(id, onlyWhenSet: true)
        await syncIssueSections()
        // Closed or archived while the host made it: the hub follow may have seen that before `hostTabs` listed it.
        do {
            _ = try await liveTab(id)
            // Loading from the start: a viewer keeps the last picture until a `loading` says it is done.
            let loads = !page.url.isEmpty
            if wakes { await store.setBrowserLive(id) { $0.asleep = nil; $0.loading = $0.loading ?? (loads ? true : nil) } }
            if viewers[id] != nil { syncViewer(id) }
        } catch {
            await forget(id, destroy: true)
            throw error
        }
    }

    // MARK: Errors

    /// A failed host request as the caller sees it: `stop` cancels in-flight creates and requests, so then (or on a
    /// cancellation) the browser is gone, not cancelled; else `wireError`.
    func hostFailure(_ error: any Error) -> any Error {
        if stopped || error is CancellationError { return Self.unavailable }
        return Self.wireError(error)
    }

    /// Wire error for a host-layer error (`BrowserHostError`, `BrowserHostInputError`); anything else unchanged.
    static func wireError(_ error: any Error) -> any Error {
        switch error {
        case let error as BrowserHostError:
            switch error {
            case .unavailable(let reason): return ProtocolError(code: .browserUnavailable, message: "The browser isn't available (\(reason))")
            case .fused: return ProtocolError(code: .browserUnavailable, message: "The browser stopped after crashing twice")
            case .peerRefused:
                return ProtocolError(code: .browserUnavailable,
                                     message: "The browser refused this copy of Percolator's background service: restart Percolator")
            case .tabLimit:
                return ProtocolError(code: .browserUnavailable, message: "At most \(BrowserHostClient.maxTabs) browser tabs can be in use at once; close one or stop showing one")
            case .unknownTab(let id): return ProtocolError(code: .notFound, message: "No such browser tab \(id)")
            case .blocked(let reason): return ProtocolError(code: .invalidRequest, message: "The browser blocked this: \(reason)")
            case .host(let code, let message) where code == "unknownTab": return ProtocolError(code: .notFound, message: message)
            case .host(let code, let message): return ProtocolError(code: .invalidRequest, message: "\(code): \(message)")
            }
        case let error as BrowserHostInputError:
            return ProtocolError(code: .invalidRequest, message: "Invalid browser input: \(error)")
        default:
            return error
        }
    }

    // MARK: Host events

    private func fold(_ event: BrowserHostEvent) async {
        guard !stopped else { return }
        if event.event == BrowserHostEventName.ready || event.event == BrowserHostEventName.hostLost {
            await foldHostChange(event)
            return
        }
        // An inspector surface's event (#416) is never the page's.
        if let hostID = event.tab, let owner = BrowserHostSurface.inspectorOwner(hostID) {
            if let id = byHostID[owner] { await foldSurface(event, tab: id) }
            return
        }
        guard let hostID = event.tab, let id = byHostID[hostID] else { return }
        await foldTab(event, tab: id)
    }

    /// `ready` (a new host) or `host.lost`.
    private func foldHostChange(_ event: BrowserHostEvent) async {
        // The host is gone (crashed: no `ready` until a relaunch, maybe never when fused) or a new one replaces it:
        // context ids and loading state are the old host's.
        viewerBlocked.formUnion(hostTabs.keys)
        // Events folded from here on are the new host's (after `ready`) or nobody's (after `host.lost`).
        // Inspectors (#416) end with their host, never reopened: `host.lost` those of the lost host (the last ready one)
        // and older, `ready` those before it.
        let lost = hostLaunch
        if event.event == BrowserHostEventName.ready { hostLaunch = await client?.launchCount } else { hostLaunch = nil }
        crashClosesPending = []
        if event.event == BrowserHostEventName.ready {
            await clearInspectors(through: hostLaunch.map { $0 - 1 })
        } else {
            await clearInspectors(through: lost)
        }
        for id in Array(hostTabs.keys) { await store.setBrowserLive(id) { $0.contextID = nil; $0.loading = nil } }
        // Every open native request died with the old host (#344): viewers dismiss their UI.
        let open = pendingNative
        pendingNative = [:]
        for (id, prompts) in open { if let session = hostTabs[id] { await publishCancelled(prompts, tab: id, session: session) } }
        // Media (#317): a new host = new media connection and every session restarted; a lost one = media closed,
        // sessions kept for the next `ready` (`restarting`) or ended `hostUnavailable` (`fused`: no `ready` until
        // `recover()`).
        if event.event == BrowserHostEventName.ready {
            await media?.hostRestarted()
            await syncIssueSections()
        } else {
            await media?.hostLost(fused: event.data["status"] == "fused")
        }
    }

    /// An event of page tab `id`.
    private func foldTab(_ event: BrowserHostEvent, tab id: BrowserTabID) async {
        switch event.event {
        case BrowserHostEventName.url:
            guard let url = event.data["url"] else { return }
            // non-http(s) refused: ignored
            if (try? await store.updateBrowserTab(BrowserTabs.Update(tabID: id, url: url))) != nil { foldHistory(id, url: url, event: event) }
        case BrowserHostEventName.history:
            guard let url = await store.session(containingBrowserTab: id)?.browserTabs?.first(where: { $0.id == id })?.url else { return }
            foldHistory(id, url: url, event: event)
        case BrowserHostEventName.title:
            guard let current = await store.session(containingBrowserTab: id)?.browserTabs?.first(where: { $0.id == id }),
                  !current.url.isEmpty else { return }
            _ = try? await store.updateBrowserTab(BrowserTabs.Update(tabID: id, url: current.url, title: event.data["title"] ?? ""))
        case BrowserHostEventName.favicon:
            // "" = none; anything not base64 or not a valid PNG is ignored (the store refuses it), as is another origin's page.
            guard let page = event.data["url"], let encoded = event.data["png"] else { return }
            let favicon: Data?
            if encoded.isEmpty {
                favicon = nil
            } else {
                guard let data = Data(base64Encoded: encoded) else { return }
                favicon = data
            }
            _ = try? await store.setBrowserFavicon(favicon, pageURL: page, of: id)
        case BrowserHostEventName.loading:
            let loading = event.data["loading"] == "true", back = event.data["back"] == "true", forward = event.data["forward"] == "true"
            await store.setBrowserLive(id) { $0.loading = loading; $0.canGoBack = back; $0.canGoForward = forward }
            if !loading {
                endedWaking(id)
                dropPicture(id)
            }
        case BrowserHostEventName.ctx:
            let context = event.data["id"].flatMap(UInt32.init)
            if context != nil { viewerBlocked.remove(id) }
            // The page is back (after a renderer crash): parked video sessions restart (#317).
            if context != nil { await media?.pageReady(id) }
            // A new or recreated page (first load, renderer crash, host restart) has no media override: restore the tab's.
            if context != nil, hostTabs[id] != nil { enqueueAppearance(id, onlyWhenSet: true) }
            // The layer's backing scale (screen change): a known viewport follows it; a bad one is ignored.
            let scale = event.data["scale"].flatMap(Double.init).flatMap { $0.isFinite && Self.scales.contains($0) ? $0 : nil }
            await store.setBrowserLive(id) { live in
                live.contextID = context
                if let scale { live.viewport?.scale = scale }
            }
            // A section sent before the tab had a page was refused.
            if context != nil { await syncIssueSections() }
        case BrowserHostEventName.tabCrashed:
            viewerBlocked.insert(id)
            // The host ends the inspector with the page (#416); its `inspector.closed{crashed}` follows (swallowed).
            if inspectors[id] != nil { crashClosesPending.insert(id) }
            await clearInspector(id)
            // Its video's `tabClosed` may come before or after the page's next `ctx` (#317).
            await media?.pageCrashed(id)
            endedWaking(id)
            await store.setBrowserLive(id) { $0.contextID = nil; $0.loading = nil }
        case BrowserHostEventName.tabDropped:
            // The client forgot it already (replay refused it): the next request makes it again.
            await forget(id, destroy: false)
        case BrowserHostEventName.popup:
            await openPopup(event, from: id)
        case BrowserHostEventName.cursor, BrowserHostEventName.text, BrowserHostEventName.keyUnhandled, BrowserHostEventName.status,
             BrowserHostEventName.swipe:
            // Viewer-only (#323): published, never stored; `DaemonServer` keeps it from remote and tool connections. A tab
            // still being made (not in `hostTabs`) has no viewer yet.
            guard let session = hostTabs[id], !viewerBlocked.contains(id), let kind = BrowserViewerKind(hostEvent: event) else { return }
            await store.publishNotice(.browserViewer(BrowserViewerEvent(sessionID: session, tabID: id, kind: kind)))
        case BrowserHostEventName.menu, BrowserHostEventName.file, BrowserHostEventName.permission:
            await foldNative(event, tab: id)
        case BrowserHostEventName.nativeCancelled:
            guard let nativeID = BrowserViewerKind.nativeID(event.data["id"]), pendingNative[id]?.removeValue(forKey: nativeID) != nil,
                  let session = hostTabs[id] else { return }
            await publishCancelled([nativeID: .permission], tab: id, session: session)
        case BrowserHostEventName.sectionClick:
            await foldSectionClick(event, tab: id)
        default:
            break
        }
    }

    /// A window the page asked for (`target=_blank`, `window.open` after a gesture; the host always cancels it) or a link
    /// the person opens in a new tab (middle/Cmd-click, the menu's Open Link; #1228): a new tab of the opener's session right
    /// after it, shown unless `background` (the opener stays selected). No `window.opener`. Refused: policy-blocked, no gesture, not a tab URL, a
    /// local file from a web page.
    private func openPopup(_ event: BrowserHostEvent, from opener: BrowserTabID) async {
        guard event.data["blocked"] == nil, event.data["gesture"] == "true", let url = event.data["url"],
              (try? BrowserTabs.validate(url: url, allowEmpty: false)) != nil,
              let session = hostTabs[opener], let source = await store.session(containingBrowserTab: opener),
              !BrowserTabs.isLocalFile(url) || source.browserTabs?.first(where: { $0.id == opener }).map({ BrowserTabs.isLocalFile($0.url) }) == true
        else { return }
        let id = BrowserTabID(host: session.host)
        // An agent-driven opener's popup loads under the agent's rules (#873). Marked before the tab is published.
        let byAgent = event.data["origin"] != "person"
        if byAgent { markAgentOpened(id) }
        let agent = byAgent ? source.browserTabs?.first { $0.id == opener }?.openedBy : nil
        do {
            _ = try await store.openBrowserTab(url: url, region: nil, in: session, newID: id, reusing: false, after: opener, openedBy: agent)
            if event.data["background"] != "true" { try await store.revealTab(.browser(id), in: session) }
        } catch {
            agentOpened.remove(id)
        }
    }

    /// A host native request (#344): to the tab's viewers, else refused at once (nobody views it, its page crashed, malformed,
    /// more than `maxNativePending` open).
    private func foldNative(_ event: BrowserHostEvent, tab id: BrowserTabID) async {
        // An id already open (any tab: host ids are host-global) repeated: dropped, the open prompt is neither refused nor
        // replaced (a refusal would answer it).
        if let repeated = BrowserViewerKind.nativeID(event.data["id"]), pendingNative.values.contains(where: { $0[repeated] != nil }) { return }
        guard let kind = BrowserViewerKind(hostEvent: event), let prompt = NativePrompt(kind), let nativeID = kind.nativeID else {
            if let nativeID = BrowserViewerKind.nativeID(event.data["id"]), let prompt = NativePrompt(hostEvent: event.event) {
                refuseNative(id, nativeID: nativeID, prompt)
            }
            return
        }
        guard let session = hostTabs[id], !viewerBlocked.contains(id), viewers[id] != nil,
              (pendingNative[id]?.count ?? 0) < Self.maxNativePending else {
            refuseNative(id, nativeID: nativeID, prompt)
            return
        }
        pendingNative[id, default: [:]][nativeID] = prompt
        await store.publishNotice(.browserViewer(BrowserViewerEvent(sessionID: session, tabID: id, kind: kind)))
    }

    // MARK: Cleanup

    private func subscribeHub() -> AsyncStream<SequencedEvent> {
        hubSubscriptions += 1
        return hub.subscribe(capacity: hubCapacity)
    }

    /// Follows the hub: a tab gone from its session, an archived session or a removed project ends its host tabs. A
    /// subscription the hub cut off (overflow) is replaced and everything reconciled against the store.
    private func followHub(_ first: AsyncStream<SequencedEvent>) async {
        var events = first
        while !Task.isCancelled, !stopped {
            await reconcile()
            await syncIssueSections()
            for await event in events {
                switch event.event {
                case .sessionUpserted(let session):
                    await upserted(session)
                    await syncIssueSections()
                case .hostSettingsUpdated: await syncIssueSections()
                case .projectRemoved:
                    await reconcile()
                    await syncIssueSections()
                case .sessionRemoved:
                    // #667: a `.creating` session whose checkout failed; a tab opened meanwhile goes with it.
                    await reconcile()
                    await syncIssueSections()
                default: break
                }
            }
            guard !Task.isCancelled, !stopped else { return }
            events = subscribeHub()
        }
    }

    /// The event is only a trigger: the follow can lag (a `forget` waits on its destroy), so its session may be stale (a
    /// tab made again since, an archive undone since). What to drop is read from the store, as `reconcile` does.
    private func upserted(_ session: Session) async {
        // Cleared before the destroys: after them (they wait on the host) it could wipe a tab already made again.
        if await store.session(session.id)?.status == .archived {
            await store.clearBrowserLive(in: session.id)
        }
        for id in hostTabs.filter({ $0.value == session.id }).map(\.key) where hostTabs[id] != nil {
            if (try? await liveTab(id)) == nil { await forget(id, destroy: true) }
        }
        await dropGoneViewers()
        await dropGoneCdpLanes()
        await dropGonePages(in: session.id)
    }

    private func reconcile() async {
        // `await` can't sit in a `where` clause; a copy of the keys, since `forget` mutates `hostTabs`.
        for id in Array(hostTabs.keys) where hostTabs[id] != nil {
            if (try? await liveTab(id)) == nil { await forget(id, destroy: true) }
        }
        await dropGoneViewers()
        await dropGoneCdpLanes()
        await dropGonePages()
    }

    /// Viewers of tabs without a host tab that left their session (#344; `forget` drops those with one), and what a hold left.
    private func dropGoneViewers() async {
        for id in Set(holds.keys).union(takenOver) where hostTabs[id] == nil && creating[id] == nil {
            if (try? await liveTab(id)) == nil, hostTabs[id] == nil { (holds[id], _) = (nil, takenOver.remove(id)) }
        }
        for id in Array(viewers.keys) where hostTabs[id] == nil && creating[id] == nil {
            if (try? await liveTab(id)) == nil, hostTabs[id] == nil { viewers[id] = nil }
        }
    }

    /// Queued CDP calls of tabs without a host tab that left their session or were archived (#318; `forget` fails those
    /// with one): `notFound` now, not at their turn.
    private func dropGoneCdpLanes() async {
        for id in Array(cdpLanes.keys) where hostTabs[id] == nil {
            if (try? await liveTab(id)) == nil { failCdpLane(id, with: Self.noSuchTab(id)) }
        }
    }

    /// Drops the host tab (destroying it on the host when `destroy`), its control state and its live state. Live state is
    /// cleared before the destroy finishes: a request making the host tab again waits for the destroy (`destroying`), so
    /// the clear never hits the new host tab's state. `asleep` (#1666): the tab stays, its host tab made again on use; what a
    /// person's takeover left for the agent stays too.
    func forget(_ id: BrowserTabID, destroy: Bool, asleep page: BrowserPageHistory? = nil) async {
        agentOpened.remove(id)
        guard let session = hostTabs.removeValue(forKey: id) else { return }
        if destroy { failCdpLane(id, with: Self.noSuchTab(id)) }
        // Open prompts died with the host tab (#344); published below, after the synchronous cleanup (no await before
        // `destroying` is set: a create of the same id must wait for the destroy).
        let prompts = pendingNative.removeValue(forKey: id)
        // A tab that left its session (destroy) has no viewers left; a replay-dropped one keeps them for its next host tab.
        if destroy { viewers[id] = nil }
        byHostID[id.local] = nil
        viewerBlocked.remove(id)
        sections.sent[id] = nil
        if page == nil { takenOver.remove(id) } else { sleep.asleep.insert(id) }
        endedWaking(id)
        (sleep.seen[id], sleep.agentUsed[id]) = (nil, nil)
        dropInspector(id)
        crashClosesPending.remove(id)
        // Values never repeat (`nextTakeover`): dropping the entry can't make an older capture match a later takeover.
        takeovers[id] = nil
        pointers[id] = nil
        var pending: Task<Void, Never>?
        if destroy, let client {
            let task = Task {
                // Before `destroying` ends: a wake waits for it, so this never lands on the new host tab.
                if let page { await self.store.setBrowserLive(id) { $0 = $0.asleep(on: page) } }
                try? await client.destroyTab(id: id.local)
                self.destroying[id] = nil
            }
            destroying[id] = task
            pending = task
        }
        // Its video ends `tabGone` (#317; after `destroying` is set: no await before it). A host `tabClosed` racing this
        // finds the host tab gone (`isLive` false) and ends the same way.
        await media?.tabGone(id)
        if let prompts { await publishCancelled(prompts, tab: id, session: session) }
        if page == nil { await store.setBrowserLive(id) { $0 = .none } }
        await pending?.value
    }
}

/// `BrowserMedia`'s view of the service (#317). Weak: the service owns its media (no cycle); a gone service = no host.
struct ServiceMediaHost: BrowserMediaHost {
    weak let service: BrowserService?

    func prepare(tab: BrowserTabID, surface: BrowserSurface) async throws -> BrowserMediaTarget {
        guard let service else { throw ProtocolError(code: .browserUnavailable, message: "The browser isn't available") }
        return try await service.prepareMediaTab(tab, surface: surface)
    }

    func openMedia() async throws -> (any BrowserHostMediaConnection)? { try await service?.openHostMedia() }
    func isLive(tab: BrowserTabID) async -> Bool { await service?.hasHostTab(tab) ?? false }

    func relaunch() async throws {
        guard let service else { throw ProtocolError(code: .browserUnavailable, message: "The browser isn't available") }
        try await service.relaunchHost()
    }

    func mayRecover() async -> Bool { await service?.hostMayRecover() ?? false }
    func inspectorGone(tab: BrowserTabID, epoch: Int) async { await service?.inspectorSurfaceGone(tab, epoch: epoch) }
}
