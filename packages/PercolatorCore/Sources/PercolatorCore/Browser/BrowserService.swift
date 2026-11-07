import Foundation
import PercolatorProtocol

/// The daemon's browser (#319): drives the browser host (`BrowserHostClient`) for sessions' tabs and keeps their live
/// state on the store (never saved). Host tabs (id = `BrowserTabID.local`) are made lazily by a tab's first request and
/// destroyed when the tab leaves its session (layout close), its session is archived or removed. Agent requests
/// (`origin: .agent`, tool connections) set `agentActive`; a person's request (not geometry or zoom) on a tab an agent
/// drives takes it over: the
/// agent's next request fails `browserTaken` once (re-read the page, then retry). No host app: every request is
/// `browserUnavailable`.
actor BrowserService {
    static let defaultWidth = 1000
    static let defaultHeight = 700
    static let maxSide = 16384
    static let scales = 1.0...4.0
    static let maxZoom = 10.0
    static let maxScreenCoordinate = 1_000_000.0

    private let store: StateStore
    private let hub: EventHub
    private let client: BrowserHostClient?
    private let reap: @Sendable () async -> Void
    private let hubCapacity: Int
    /// Tabs with a host tab, and the session holding each.
    private var hostTabs: [BrowserTabID: SessionID] = [:]
    private var byHostID: [String: BrowserTabID] = [:]
    /// Tabs whose renderer/host crashed or was lost: their viewer events are stale until a new `ctx` (the layer is live again).
    private var viewerBlocked: Set<BrowserTabID> = []
    /// First requests creating a tab's host tab: later ones wait for it.
    private var creating: [BrowserTabID: Task<Void, any Error>] = [:]
    /// Host tabs being destroyed: a create of the same id waits for it (else the host could see create before destroy).
    private var destroying: [BrowserTabID: Task<Void, Never>] = [:]
    /// A person took these over from the agent since its last request.
    private var takenOver: Set<BrowserTabID> = []
    /// Each tab's latest takeover (a value from `nextTakeover`): an agent op sets `agentActive` only when no takeover of its
    /// tab happened while it ran (a later agent op clearing `takenOver` with its `browserTaken` doesn't count as none).
    private var takeovers: [BrowserTabID: Int] = [:]
    private var nextTakeover = 0
    private var follows: [Task<Void, Never>] = []
    private var started = false
    private var stopped = false
    /// Test seam: hub subscriptions made (1 + one per overflow).
    private(set) var hubSubscriptions = 0
    /// Test seam: requests waiting on another request's create.
    private(set) var createWaiters = 0
    /// Test seam: requests waiting on a destroy of the same id before creating it again.
    private(set) var destroyWaiters = 0

    init(
        store: StateStore, hub: EventHub, client: BrowserHostClient?, reap: @escaping @Sendable () async -> Void = {},
        hubCapacity: Int = EventHub.defaultCapacity, hostFiles: HostFiles? = nil
    ) {
        self.store = store
        self.hub = hub
        self.client = client
        self.reap = reap
        self.hubCapacity = hubCapacity
        self.hostFiles = hostFiles
    }

    /// The daemon's service for the host app at `appURL` (`BrowserHostLocation.locate()`), nil = not installed: launcher
    /// under `home` (the daemon's `paths.root`: socket, profile, log, pid file), build read per decision, orphans reaped
    /// from that pid file at `start`.
    static func make(store: StateStore, hub: EventHub, home: URL, appURL: URL?) -> BrowserService {
        guard let appURL else { return BrowserService(store: store, hub: hub, client: nil) }
        let launcher = UnixSocketHostLauncher.standard(home: home, appURL: appURL)
        let client = BrowserHostClient(launcher: launcher, bundledBuild: launcher.bundledBuild)
        let pidFile = launcher.pidFileURL
        return BrowserService(store: store, hub: hub, client: client, reap: { _ = await BrowserHostReaper.reap(pidFile: pidFile) },
                              hostFiles: HostFiles(socket: launcher.socketURL, pidFile: pidFile))
    }

    struct HostFiles: Equatable, Sendable {
        var socket: URL
        var pidFile: URL
    }

    /// Test seam: where `make`'s launcher puts the host's socket and pid file (nil: no host app).
    nonisolated let hostFiles: HostFiles?

    var hostTabCount: Int { hostTabs.count }
    /// Test seam: `start` ran and `stop` hasn't.
    var isRunning: Bool { started && !stopped }

    // MARK: Lifecycle

    /// Reaps an orphaned host, then follows host events and the hub. Once, before serving.
    func start() async {
        guard !started, !stopped else { return }
        started = true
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
    }

    /// Final: host stopped (its tabs with it), follows cancelled; later requests `browserUnavailable`.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        for task in follows { task.cancel() }
        follows = []
        for task in creating.values { task.cancel() }
        creating = [:]
        destroying = [:]
        hostTabs = [:]
        byHostID = [:]
        takenOver = []
        takeovers = [:]
        await client?.stop()
    }

    // MARK: Requests

    func navigate(_ params: BrowserNavigateParams, origin: BrowserNavigationOrigin) async throws {
        try BrowserTabs.validate(url: params.url, allowEmpty: false)
        try await perform(params.tabID, origin: origin, createURL: params.url) { client, created in
            // A tab made by this request already loads `url`.
            if !created { try await client.navigate(tab: params.tabID.local, url: params.url, origin: origin) }
            return nil
        }
    }

    func back(_ target: BrowserTabTarget, origin: BrowserNavigationOrigin) async throws {
        try await history(BrowserHostOp.back, target.tabID, origin: origin)
    }

    func forward(_ target: BrowserTabTarget, origin: BrowserNavigationOrigin) async throws {
        try await history(BrowserHostOp.forward, target.tabID, origin: origin)
    }

    func reload(_ target: BrowserTabTarget, origin: BrowserNavigationOrigin) async throws {
        try await history(BrowserHostOp.reload, target.tabID, origin: origin)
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
        let request = BrowserHostRequest(op: BrowserHostOp.geometry, tab: params.tabID.local, args: args)
        // A pane's layout (also its first) is no person driving the page: the agent keeps the tab.
        let reply = try await perform(params.tabID, origin: .person, takesOver: false, size: (params.w, params.h)) { client, _ in
            try await client.send(request)
        }
        let result = reply?.result ?? [:]
        let viewport = BrowserViewport(
            w: result["w"].flatMap(Int.init) ?? params.w, h: result["h"].flatMap(Int.init) ?? params.h,
            scale: result["backing"].flatMap(Double.init) ?? params.scale ?? 1
        )
        await store.setBrowserLive(params.tabID) { $0.viewport = viewport }
        return viewport
    }

    func input(_ params: BrowserInputParams) async throws {
        let input: BrowserHostInput
        do { input = try BrowserHostInput(args: params.args) } catch { throw Self.wireError(error) }
        let request = BrowserHostRequest.input(tab: params.tabID.local, input)
        // Focus follows the viewer's key window (#323), no person driving the page: the agent keeps the tab.
        try await perform(params.tabID, origin: .person, takesOver: !input.isFocus, needsHostTab: true) { client, _ in
            try await client.send(request)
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

    /// The person takes the tab over (nothing reaches the host).
    func control(_ target: BrowserTabTarget) async throws {
        guard !stopped, client != nil else { throw Self.unavailable }
        _ = try await liveTab(target.tabID)
        await takeOverIfAgentDrives(target.tabID)
    }

    // MARK: Request plumbing

    private static let unavailable = ProtocolError(code: .browserUnavailable, message: "The browser isn't available")

    private func history(_ op: String, _ tab: BrowserTabID, origin: BrowserNavigationOrigin) async throws {
        let request = BrowserHostRequest(op: op, tab: tab.local, args: ["origin": origin.rawValue])
        try await perform(tab, origin: origin) { client, _ in try await client.send(request) }
    }

    /// The tab (a session holding it, not archived), else `notFound` / `invalidRequest`.
    private func liveTab(_ id: BrowserTabID) async throws -> (session: Session, tab: BrowserTab) {
        guard let session = await store.session(containingBrowserTab: id),
              let tab = session.browserTabs?.first(where: { $0.id == id }) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab \(id)")
        }
        guard session.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived") }
        return (session, tab)
    }

    /// Control check, lazy create, `body` (with `created` = this call made the host tab), then `agentActive`.
    /// - Parameters:
    ///   - takesOver: A person's op on a tab the agent drives takes it over (false: geometry, zoom).
    ///   - needsHostTab: Refused (`invalidRequest`) while the tab has no host tab (input, zoom: nothing to act on yet).
    @discardableResult
    private func perform(
        _ id: BrowserTabID, origin: BrowserNavigationOrigin, takesOver: Bool = true, needsHostTab: Bool = false,
        createURL: String? = nil, size: (Int, Int)? = nil,
        _ body: (BrowserHostClient, Bool) async throws -> BrowserHostReply?
    ) async throws -> BrowserHostReply? {
        guard !stopped, let client else { throw Self.unavailable }
        let (session, tab) = try await liveTab(id)
        if needsHostTab, hostTabs[id] == nil, creating[id] == nil {
            throw ProtocolError(code: .invalidRequest, message: "This browser tab isn't loaded yet; navigate or reload it first")
        }
        if origin == .agent, takenOver.remove(id) != nil {
            throw ProtocolError(code: .browserTaken, message: "The person took this tab over; read the page again, then retry")
        }
        let takeover = takeovers[id]
        if origin == .person, takesOver { await takeOverIfAgentDrives(id) }
        let reply: BrowserHostReply?
        do {
            let created = try await ensureHostTab(tab, in: session.id, client: client, url: createURL, origin: origin, size: size)
            reply = try await body(client, created)
        } catch {
            // `stop` cancels in-flight creates and host requests: the caller sees the browser gone, not a cancellation.
            if stopped || error is CancellationError { throw Self.unavailable }
            throw Self.wireError(error)
        }
        // A person may have taken the tab over while this op was in flight (even if a later agent op already got its
        // `browserTaken`): it stays theirs.
        if origin == .agent, !stopped, hostTabs[id] != nil, takeovers[id] == takeover {
            await store.setBrowserLive(id) { $0.agentActive = true }
        }
        return reply
    }

    private func takeOverIfAgentDrives(_ id: BrowserTabID) async {
        guard await store.session(containingBrowserTab: id)?.browserTabs?.first(where: { $0.id == id })?.agentActive == true else { return }
        takenOver.insert(id)
        nextTakeover += 1
        takeovers[id] = nextTakeover
        await store.setBrowserLive(id) { $0.agentActive = false }
    }

    /// True when this call made the host tab. Concurrent first calls share one `createTab`.
    private func ensureHostTab(
        _ tab: BrowserTab, in session: SessionID, client: BrowserHostClient, url: String?, origin: BrowserNavigationOrigin, size: (Int, Int)?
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
        let width = size?.0 ?? tab.viewport?.w ?? Self.defaultWidth
        let height = size?.1 ?? tab.viewport?.h ?? Self.defaultHeight
        let createURL = url ?? tab.url
        // Actor-isolated and unstructured: a cancelled first caller doesn't cancel the create its waiters share.
        let task = Task {
            defer { self.creating[tab.id] = nil }
            try await self.createHostTab(tab.id, in: session, client: client, url: createURL, width: width, height: height, origin: origin)
        }
        creating[tab.id] = task
        try await task.value
        return true
    }

    /// Makes the host tab and lists it; fails (destroying it) when the tab left the store or the service stopped meanwhile.
    private func createHostTab(
        _ id: BrowserTabID, in session: SessionID, client: BrowserHostClient, url: String, width: Int, height: Int,
        origin: BrowserNavigationOrigin
    ) async throws {
        // Listed for events first: the host reports the new tab (ctx, loading) as soon as it answers.
        byHostID[id.local] = id
        do {
            try await client.createTab(id: id.local, url: url, width: width, height: height, origin: origin)
        } catch {
            if hostTabs[id] == nil { byHostID[id.local] = nil }
            throw error
        }
        guard !stopped else { throw Self.unavailable } // `stop` stopped the host, this tab with it
        hostTabs[id] = session
        // Closed or archived while the host made it: the hub follow may have seen that before `hostTabs` listed it.
        do {
            _ = try await liveTab(id)
        } catch {
            await forget(id, destroy: true)
            throw error
        }
    }

    // MARK: Errors

    /// Wire error for a host-layer error (`BrowserHostError`, `BrowserHostInputError`); anything else unchanged.
    static func wireError(_ error: any Error) -> any Error {
        switch error {
        case let error as BrowserHostError:
            switch error {
            case .unavailable(let reason): return ProtocolError(code: .browserUnavailable, message: "The browser isn't available (\(reason))")
            case .fused: return ProtocolError(code: .browserUnavailable, message: "The browser stopped after crashing twice")
            case .tabLimit:
                return ProtocolError(code: .browserUnavailable, message: "At most \(BrowserHostClient.maxTabs) browser tabs can be open at once")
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
            // The host is gone (crashed: no `ready` until a relaunch, maybe never when fused) or a new one replaces it:
            // context ids and loading state are the old host's.
            viewerBlocked.formUnion(hostTabs.keys)
            for id in Array(hostTabs.keys) { await store.setBrowserLive(id) { $0.contextID = nil; $0.loading = nil } }
            return
        }
        guard let hostID = event.tab, let id = byHostID[hostID] else { return }
        switch event.event {
        case BrowserHostEventName.url:
            guard let url = event.data["url"] else { return }
            _ = try? await store.updateBrowserTab(BrowserUpdateParams(tabID: id, url: url)) // non-http(s) refused: ignored
        case BrowserHostEventName.title:
            guard let current = await store.session(containingBrowserTab: id)?.browserTabs?.first(where: { $0.id == id }),
                  !current.url.isEmpty else { return }
            _ = try? await store.updateBrowserTab(BrowserUpdateParams(tabID: id, url: current.url, title: event.data["title"] ?? ""))
        case BrowserHostEventName.loading:
            let loading = event.data["loading"] == "true", back = event.data["back"] == "true", forward = event.data["forward"] == "true"
            await store.setBrowserLive(id) { $0.loading = loading; $0.canGoBack = back; $0.canGoForward = forward }
        case BrowserHostEventName.ctx:
            let context = event.data["id"].flatMap(UInt32.init)
            if context != nil { viewerBlocked.remove(id) }
            // The layer's backing scale (screen change): a known viewport follows it; a bad one is ignored.
            let scale = event.data["scale"].flatMap(Double.init).flatMap { $0.isFinite && Self.scales.contains($0) ? $0 : nil }
            await store.setBrowserLive(id) { live in
                live.contextID = context
                if let scale { live.viewport?.scale = scale }
            }
        case BrowserHostEventName.tabCrashed:
            viewerBlocked.insert(id)
            await store.setBrowserLive(id) { $0.contextID = nil; $0.loading = nil }
        case BrowserHostEventName.tabDropped:
            // The client forgot it already (replay refused it): the next request makes it again.
            await forget(id, destroy: false)
        case BrowserHostEventName.cursor, BrowserHostEventName.text, BrowserHostEventName.keyUnhandled:
            // Viewer-only (#323): published, never stored; `DaemonServer` keeps it from remote and tool connections. A tab
            // still being made (not in `hostTabs`) has no viewer yet.
            guard let session = hostTabs[id], !viewerBlocked.contains(id), let kind = BrowserViewerKind(hostEvent: event) else { return }
            await store.publishNotice(.browserViewer(BrowserViewerEvent(sessionID: session, tabID: id, kind: kind)))
        default:
            break
        }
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
            for await event in events {
                switch event.event {
                case .sessionUpserted(let session): await upserted(session)
                case .projectRemoved: await reconcile()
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
        if await store.session(session.id)?.status == .archived { await store.clearBrowserLive(in: session.id) }
        for id in hostTabs.filter({ $0.value == session.id }).map(\.key) where hostTabs[id] != nil {
            if (try? await liveTab(id)) == nil { await forget(id, destroy: true) }
        }
    }

    private func reconcile() async {
        // `await` can't sit in a `where` clause; a copy of the keys, since `forget` mutates `hostTabs`.
        for id in Array(hostTabs.keys) where hostTabs[id] != nil {
            if (try? await liveTab(id)) == nil { await forget(id, destroy: true) }
        }
    }

    /// Drops the host tab (destroying it on the host when `destroy`), its control state and its live state. Live state is
    /// cleared before the destroy finishes: a request making the host tab again waits for the destroy (`destroying`), so
    /// the clear never hits the new host tab's state.
    private func forget(_ id: BrowserTabID, destroy: Bool) async {
        guard hostTabs.removeValue(forKey: id) != nil else { return }
        byHostID[id.local] = nil
        viewerBlocked.remove(id)
        takenOver.remove(id)
        // Values never repeat (`nextTakeover`): dropping the entry can't make an older capture match a later takeover.
        takeovers[id] = nil
        var pending: Task<Void, Never>?
        if destroy, let client {
            let task = Task {
                try? await client.destroyTab(id: id.local)
                self.destroying[id] = nil
            }
            destroying[id] = task
            pending = task
        }
        await store.setBrowserLive(id) { $0 = .none }
        await pending?.value
    }
}
