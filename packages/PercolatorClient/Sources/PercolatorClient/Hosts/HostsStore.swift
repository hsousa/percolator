import Foundation
import Observation
import PercolatorProtocol

public enum HostsStoreError: Error, Equatable {
    /// `retrust` on a host whose key didn't change: there is nothing to accept.
    case noChangedHostKey
}

/// Sessions on a host that want the person: the data behind the host popover's badges.
public struct HostActivity: Equatable, Sendable {
    /// Live sessions waiting on the person (`SidebarModel`'s `.waiting` badge, or work to approve for landing).
    public var waiting: Int
    /// Live sessions whose last turn finished unseen (`SidebarModel`'s `.unread` badge).
    public var unread: Int

    public init(waiting: Int = 0, unread: Int = 0) {
        self.waiting = waiting
        self.unread = unread
    }

    init(_ badges: some Sequence<SessionBadgeFacts>, now: Date) {
        self.init()
        for facts in badges {
            if facts.awaitsLandingApproval {
                waiting += 1
                continue
            }
            // The same badge the sidebar shows: a limited idle session is a wait, not unread.
            switch facts.badge(at: now) {
            case .waiting: waiting += 1
            case .unread: unread += 1
            default: break
            }
        }
    }

    /// The same counts for each of `layout`'s spaces with any (#1579); a project the layout doesn't have yet counts in the
    /// first, where it will show.
    static func bySpace(_ badges: some Sequence<SessionBadgeFacts>, in layout: SidebarLayout, now: Date) -> [SpaceID: HostActivity] {
        guard let first = layout.spaces.first?.id else { return [:] }
        var spaces: [ProjectID: SpaceID] = [:]
        for entry in layout.entries {
            let projects = if case .group(let group) = entry { group.projectIDs } else if case .project(let id) = entry { [id] } else { [ProjectID]() }
            for id in projects { spaces[id] = layout.space(of: entry) }
        }
        return Dictionary(grouping: badges) { spaces[$0.projectID] ?? first }
            .mapValues { HostActivity($0, now: now) }
            .filter { $0.value != HostActivity() }
    }

    static func + (lhs: HostActivity, rhs: HostActivity) -> HostActivity {
        HostActivity(waiting: lhs.waiting + rhs.waiting, unread: lhs.unread + rhs.unread)
    }
}

/// One host as the app sees it: its `DaemonStore` (the only mirror of that daemon's state) and, for a remote host,
/// where its connection attempt stands (reported by its `RemoteConnector`).
///
/// Lifecycle changes (start, stop, reconnect, a new connector, close) run one at a time, in call order, on one chain:
/// none of them sees another half done. `close()` takes effect at once for the ones still queued or in flight.
@MainActor @Observable
public final class HostConnection {
    public typealias StatusSink = @Sendable (RemoteHostStatus) -> Void

    public let ref: HostRef
    public private(set) var name: String
    /// The registry's entry; nil for This Mac.
    public private(set) var remote: RemoteHost?
    /// The demo host (#485): a stand-in daemon in this process, not in the registry.
    public var isDemo: Bool { ref == HostsStore.demoRef }
    /// Replaced (stopped, then a new one) only when the host's URL changes.
    public private(set) var store: DaemonStore {
        didSet { store.logName = ref.rawValue }
    }
    /// The current connector's last report, in order. Meaningless for This Mac (it has no connector status).
    private var reported: RemoteHostStatus = .connecting
    /// Reports received so far, including dropped ones from replaced connectors (lets tests wait for one).
    private(set) var handledReports = 0

    @ObservationIgnored private let makeStore: @MainActor (any DaemonConnecting) -> DaemonStore
    @ObservationIgnored private let lookUp: @MainActor () -> RemoteHost?
    /// A connector for the host's current registry entry (nil once it's gone), pairing from the given invitation (if
    /// any) and reporting to the given sink.
    @ObservationIgnored private let makeReplacement: @MainActor (PairingInvitationBox?, @escaping StatusSink) -> (any DaemonConnecting)?
    /// Reports tagged with their connector's generation.
    @ObservationIgnored private let statusContinuation: AsyncStream<(Int, RemoteHostStatus)>.Continuation
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    /// The current store's connector; a report from an older one is dropped.
    @ObservationIgnored private var generation = 0
    /// Bumped by each requested replacement: only the latest one makes a connector.
    @ObservationIgnored private var latestReplacement = 0
    @ObservationIgnored private var tail: Task<Void, Never>?
    /// The store this host belongs to (for checks across hosts).
    @ObservationIgnored weak var owner: HostsStore?
    /// Started (and not stopped since): a replaced store starts too.
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var closed = false
    /// The invitation the current connector pairs from (in memory only; the discard rules are on
    /// `PairingInvitationBox`). Set at creation or by `reinvite`.
    @ObservationIgnored private(set) var invitation: PairingInvitationBox?

    /// - Parameters:
    ///   - lookUp: the host's current registry entry (pins land there behind the connection's back).
    ///   - connector: makes the first connector, given the sink its status reports go to.
    ///   - replacement: makes a connector from the current registry entry, after the URL changed (no invitation) or
    ///     for a fresh invitation (`reinvite`).
    ///   - invitation: what the first connector pairs from, if anything (a URL change's replacement never gets it).
    init(
        ref: HostRef, name: String, remote: RemoteHost?, lookUp: @escaping @MainActor () -> RemoteHost?,
        makeStore: @escaping @MainActor (any DaemonConnecting) -> DaemonStore,
        invitation: PairingInvitationBox? = nil,
        connector: @MainActor (_ statusSink: @escaping StatusSink) -> any DaemonConnecting,
        replacement: @escaping @MainActor (_ invitation: PairingInvitationBox?, _ statusSink: @escaping StatusSink) -> (any DaemonConnecting)? = { _, _ in nil }
    ) {
        self.ref = ref
        self.name = name
        self.remote = remote
        self.lookUp = lookUp
        self.makeStore = makeStore
        self.makeReplacement = replacement
        self.invitation = invitation
        let (statuses, continuation) = AsyncStream.makeStream(of: (Int, RemoteHostStatus).self)
        statusContinuation = continuation
        store = makeStore(connector(Self.sink(continuation, generation: 0)))
        store.logName = ref.rawValue
        // A stream keeps the connector's reports in order (they come from off the main actor).
        statusTask = Task { [weak self] in
            for await (generation, status) in statuses {
                guard let self else { return }
                self.handledReports += 1
                guard generation == self.generation else { continue }
                self.reported = status
                if Self.spendsInvitation(status) { self.invitation?.discard() }
                if let current = self.lookUp() { self.remote = current }
            }
        }
    }

    deinit {
        statusContinuation.finish()
    }

    nonisolated private static func sink(_ continuation: AsyncStream<(Int, RemoteHostStatus)>.Continuation, generation: Int) -> StatusSink {
        { continuation.yield((generation, $0)) }
    }

    /// Where the host stands. Connected only while its store is; a store that stopped trying says why from its own
    /// error; otherwise the connector's last report, where a `.connected` whose link was lost reads as connecting
    /// (the store is reconnecting). This Mac is connected or connecting: blocked (e.g. `SocketPathTooLongError`) it reads
    /// connecting, never a remote's refusal; the banner says why.
    public var status: RemoteHostStatus {
        switch store.connection {
        case .connected: return .connected
        case .blocked: if ref != .local, let error = store.blockingError { return Self.status(for: error) }
        // The store keeps this through its retries (each attempt's "connecting" report doesn't undo it) until a
        // connect succeeds. It keeps retrying with backoff: updating that host is then picked up without a Retry.
        case .versionMismatch: if ref != .local { return store.mismatch?.outdated(app: store.appWindow) == .this ? .appOutdated : .versionMismatch }
        // A remote host never gets the local-only quit notice; for This Mac the banner says more.
        case .connecting, .reconnecting, .stopped: break
        }
        guard ref != .local else { return .connecting }
        return reported == .connected ? .connecting : reported
    }

    /// A welcome or the host's verdict on the invitation: either way it is spent.
    private static func spendsInvitation(_ status: RemoteHostStatus) -> Bool {
        switch status {
        case .connected, .invitationExpired, .invitationUsed, .invitationInvalid: true
        default: false
        }
    }

    static func status(for error: any PermanentConnectError) -> RemoteHostStatus {
        switch error {
        case let error as RemoteTrustError:
            switch error {
            case .hostKeyMismatch(let expected, let actual): .hostKeyChanged(expected: expected, actual: actual)
            case .pairingDenied: .pairingDenied
            case .pairingExpired: .pairingExpired
            case .pairingCodeMismatch: .pairingCodeMismatch
            }
        case let error as RemoteInvitationError:
            switch error {
            case .expired: .invitationExpired
            case .used: .invitationUsed
            case .invalid: .invitationInvalid
            }
        case is DeviceIdentityError: .deviceKeyUnusable
        default: .notAuthorized
        }
    }

    /// This remote, connected, says it is the same `HostID` as This Mac or another connected remote. Ids are qualified
    /// by that `HostID` (derived from the host name, not unique across Macs), so the UI must warn: an id alone can't
    /// tell those hosts apart.
    public var hostIDConflict: Bool { owner?.hasHostIDConflict(self) ?? false }

    /// The key the host presented instead of the pinned one (base64), while that blocks the connection.
    public var changedHostKey: String? {
        if case .hostKeyChanged(_, let actual) = status { return actual }
        return nil
    }

    /// Waiting and unread sessions; zero while not connected (a disconnected host shows no stale sessions). Reads
    /// `sessionBadges` (#636): woken by a badge input changing, not by every session update.
    public var activity: HostActivity {
        guard case .connected = store.connection else { return HostActivity() }
        return HostActivity(store.badgesWithLandings, now: Date())
    }

    /// `activity` per space (#1579), only spaces with something to say; also woken by a layout change.
    public var spaceActivity: [SpaceID: HostActivity] {
        guard case .connected = store.connection else { return [:] }
        return HostActivity.bySpace(store.badgesWithLandings, in: store.sidebar, now: Date())
    }

    // MARK: Lifecycle (driven by `HostsStore`; each returns its place on the chain)

    @discardableResult
    func start() -> Task<Void, Never> {
        enqueue { [self] in
            guard !closed else { return }
            wanted = true
            store.start()
        }
    }

    @discardableResult
    func stop() -> Task<Void, Never> {
        enqueue { [self] in
            wanted = false
            await store.stop()
        }
    }

    /// Connects again from the first attempt (after the person fixed what blocked it, or a Retry).
    @discardableResult
    func reconnect() -> Task<Void, Never> {
        enqueue { [self] in
            guard !closed else { return }
            wanted = true
            let current = store
            statusContinuation.yield((generation, .connecting))
            await current.stop()
            guard !closed, wanted, store === current else { return }
            current.start()
        }
    }

    /// The URL changed: the old store stops and a new one, with a connector for the registry's current entry, takes
    /// over (started if this host was). Of overlapping requests only the latest makes a connector.
    @discardableResult
    func replaceConnector() -> Task<Void, Never> {
        latestReplacement += 1
        let request = latestReplacement
        return enqueue { [self] in
            guard !closed, request == latestReplacement else { return }
            let old = store
            await old.stop()
            guard !closed, request == latestReplacement, store === old,
                  let connector = makeReplacement(nil, Self.sink(statusContinuation, generation: generation + 1)) else { return }
            // The new connector pairs the ordinary way: the invitation was for the old one.
            invitation?.discard()
            invitation = nil
            generation += 1
            store = makeStore(connector)
            statusContinuation.yield((generation, .connecting))
            if wanted { store.start() }
            await old.close() // stopped already; ends its notification stream
        }
    }

    /// A fresh invitation for this host (re-added from a new link): the old store stops and a new one, whose connector
    /// pairs from `box`, takes over and starts. It is a replacement like `replaceConnector` (of overlapping ones only
    /// the latest makes a connector); the previous invitation is discarded, and `box` too if this one is superseded.
    @discardableResult
    func reinvite(with box: PairingInvitationBox) -> Task<Void, Never> {
        latestReplacement += 1
        let request = latestReplacement
        return enqueue { [self] in
            guard !closed, request == latestReplacement else { return box.discard() }
            wanted = true
            let old = store
            await old.stop()
            guard !closed, request == latestReplacement, store === old,
                  let connector = makeReplacement(box, Self.sink(statusContinuation, generation: generation + 1)) else { return box.discard() }
            invitation?.discard()
            invitation = box
            generation += 1
            store = makeStore(connector)
            statusContinuation.yield((generation, .connecting))
            store.start()
            await old.close() // stopped already; ends its notification stream
        }
    }

    /// Drops the invitation the current connector pairs from, if any (it then connects as if it had none): the person
    /// accepted another host key (`HostsStore.retrust`), or gave up on a re-invite (Add Host cancelled).
    public func discardInvitation() {
        invitation?.discard()
    }

    /// For good: nothing queued or in flight starts the store again; it stops (closing its link) with the reports.
    @discardableResult
    func close() -> Task<Void, Never> {
        closed = true
        invitation?.discard()
        return enqueue { [self] in
            wanted = false
            statusTask?.cancel()
            statusContinuation.finish()
            await store.close()
        }
    }

    func refresh() {
        guard let current = lookUp() else { return }
        remote = current
        name = current.name
    }

    /// Returns once every lifecycle change asked for so far has finished.
    func idle() async {
        while let current = tail {
            await current.value
            if tail == current { return }
        }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        tail = task
        return task
    }
}

/// Every host this client knows: This Mac (first, when this client has a local daemon) and the registry's remote hosts, each with its own
/// `DaemonStore` and connection loop, so one host's events, failures or silence never reach another.
@MainActor @Observable
public final class HostsStore {
    /// Makes a remote host's connector; its status reports go to the given sink.
    public typealias ConnectorFactory = @MainActor (RemoteHost, @escaping @Sendable (RemoteHostStatus) -> Void) -> any DaemonConnecting
    /// Like `ConnectorFactory`, with the invitation the connector pairs from (only for the first connector of a host
    /// added from a link, or the one a fresh link re-invites it with; nil otherwise).
    public typealias InvitingConnectorFactory = @MainActor (
        RemoteHost, PairingInvitationBox?, @escaping @Sendable (RemoteHostStatus) -> Void
    ) -> any DaemonConnecting

    /// This Mac; nil for a client without a local daemon (iOS, ADR 0002): no This Mac row, `.local` resolves to nothing.
    public let local: HostConnection?
    public private(set) var remotes: [HostConnection] = []
    @ObservationIgnored public let registry: HostRegistry
    @ObservationIgnored private let connectorFactory: InvitingConnectorFactory
    @ObservationIgnored private let makeRemoteStore: @MainActor (any DaemonConnecting) -> DaemonStore
    @ObservationIgnored private var deviceNameHolder: DeviceNameHolder?

    /// - Parameters:
    ///   - local: this Mac's daemon (host 0), nil for a client without one; `onLocalVersionMismatch` decides whether to
    ///     replace it and answers whether it did (`DaemonStore.awaitingReplace` when not). A remote daemon can't be
    ///     replaced: its stores get no hook.
    ///   - backoff, sleep: every host's reconnect delays (each host backs off on its own).
    ///   - localAppVersion: this app's `CFBundleShortVersionString` for This Mac's store (`DaemonStore.appVersion`, #1259).
    public init(
        local: (any DaemonConnecting)?, onLocalVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)? = nil, localAppVersion: String? = nil,
        registry: HostRegistry,
        backoff: Backoff = .standard, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        connectorFactory: @escaping InvitingConnectorFactory
    ) {
        self.registry = registry
        self.connectorFactory = connectorFactory
        let makeRemoteStore: @MainActor (any DaemonConnecting) -> DaemonStore = { DaemonStore(connector: $0, backoff: backoff, sleep: sleep, cleansNames: true) }
        self.makeRemoteStore = makeRemoteStore
        self.local = local.map { local in
            HostConnection(
                ref: .local, name: String(localized: "This Mac"), remote: nil, lookUp: { nil },
                // This Mac's daemon gates no stream on a session topic: its store sends no `sub`/`unsub` (#226).
                makeStore: {
                    let store = DaemonStore(connector: $0, backoff: backoff, sleep: sleep, onVersionMismatch: onLocalVersionMismatch, joinsTopics: false)
                    store.appVersion = localAppVersion
                    return store
                },
                connector: { _ in local }
            )
        }
        remotes = registry.hosts.map { makeConnection($0) }
        self.local?.owner = self
        // Changes made behind a connection's back (advertised routes, a link taking a route, a pin) show at once, so
        // what the UI shows and edits is the registry's current entry.
        registry.hostChanged = { [weak self] id in self?.connection(for: .remote(id))?.refresh() }
    }

    /// A factory that ignores invitations (a host added from a link then pairs the ordinary way).
    public convenience init(
        local: (any DaemonConnecting)?, onLocalVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)? = nil, localAppVersion: String? = nil,
        registry: HostRegistry,
        backoff: Backoff = .standard, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        connectorFactory: @escaping ConnectorFactory
    ) {
        self.init(
            local: local, onLocalVersionMismatch: onLocalVersionMismatch, localAppVersion: localAppVersion, registry: registry, backoff: backoff,
            sleep: sleep
        ) { host, _, status in
            connectorFactory(host, status)
        }
    }

    /// Remote hosts connect with `RemoteConnector` (this device's identity, the registry's pins and header secrets).
    public convenience init(
        local: (any DaemonConnecting)?, onLocalVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)? = nil, localAppVersion: String? = nil,
        registry: HostRegistry,
        identity: DeviceIdentity, deviceName: String, clientKind: ClientKind = .mac, backoff: Backoff = .standard,
        dialer: @escaping RemoteConnector.Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) }
    ) {
        let name = DeviceNameHolder(DeviceName.sanitized(deviceName))
        self.init(
            local: local, onLocalVersionMismatch: onLocalVersionMismatch, localAppVersion: localAppVersion, registry: registry, backoff: backoff
        ) { [registry] host, invitation, status in
            RemoteConnector(
                host: host.id, registry: registry, identity: identity, deviceName: name.value, clientKind: clientKind,
                dialer: dialer, invitation: invitation, status: status
            )
        }
        deviceNameHolder = name
    }

    /// The name remote connectors made from now on say hello with (the daemon lists a device it pairs under it), cleaned
    /// like the daemon cleans it. Connectors made earlier keep theirs. Nil for a store built with its own factory
    /// (setting it then changes nothing).
    public var deviceName: String? {
        get { deviceNameHolder?.value }
        set {
            guard let newValue else { return }
            deviceNameHolder?.value = DeviceName.sanitized(newValue)
        }
    }

    /// What every remote host hears about this client's presence (`client.activity`, #1196): applied to each remote
    /// store, and to every store made from now on. Nil: nothing is reported from here (the Mac's reporter owns it).
    public var presence: ClientActivityParams? {
        didSet {
            guard let presence, presence != oldValue else { return }
            for connection in remotes { connection.store.setActivity(presence) }
        }
    }

    /// A client without a local daemon (iOS): only the registry's remotes, saying hello as `clientKind` under the
    /// person's chosen `deviceName`.
    public convenience init(
        registry: HostRegistry, identity: DeviceIdentity, deviceName: String, clientKind: ClientKind = .ios, backoff: Backoff = .standard,
        dialer: @escaping RemoteConnector.Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) }
    ) {
        self.init(local: nil, registry: registry, identity: identity, deviceName: deviceName, clientKind: clientKind, backoff: backoff, dialer: dialer)
    }

    /// This Mac first (when there is one), then the registry's order.
    public var hosts: [HostConnection] { (local.map { [$0] } ?? []) + remotes }

    public func connection(for ref: HostRef) -> HostConnection? {
        ref == .local ? local : remotes.first { $0.ref == ref }
    }

    public func store(for ref: HostRef) -> DaemonStore? { connection(for: ref)?.store }

    /// See `HostConnection.hostIDConflict`. This Mac is never the one flagged.
    func hasHostIDConflict(_ connection: HostConnection) -> Bool {
        func isConnected(_ store: DaemonStore) -> Bool {
            if case .connected = store.connection { true } else { false }
        }
        guard connection.ref != .local, isConnected(connection.store), let id = connection.store.hostID else { return false }
        if let local, local.store.hostID == id { return true }
        return remotes.contains { $0 !== connection && isConnected($0.store) && $0.store.hostID == id }
    }

    /// Waiting and unread sessions on every connected host but `ref` (the one the sidebar shows).
    public func activity(excluding ref: HostRef) -> HostActivity {
        hosts.filter { $0.ref != ref }.reduce(HostActivity()) { $0 + $1.activity }
    }

    // MARK: Connections

    /// Starts every host's connection loop; hosts already running are left alone.
    public func startAll() {
        for connection in hosts { connection.start() }
    }

    /// Stops every host's loop and closes its link (the state stays visible). Safe to repeat. Every stop is asked for
    /// before any is awaited, so a `startAll()` meanwhile comes after all of them and wins.
    public func stopAll() async {
        let stops = hosts.map { $0.stop() }
        for stop in stops { await stop.value }
    }

    /// Connects `ref` again from the first attempt (the Retry of an offline or refused host).
    public func reconnect(_ ref: HostRef) async {
        await connection(for: ref)?.reconnect().value
    }

    // MARK: Changes

    /// Registers the host and starts connecting (pairing begins on the host's first answer).
    @discardableResult
    public func addHost(name: String, url: URL, headers: [String: String] = [:]) throws -> HostConnection {
        let host = try registry.add(name: name, url: url, headers: headers)
        let connection = makeConnection(host)
        remotes.append(connection)
        connection.start()
        return connection
    }

    /// Registers the host from an invitation link (every route, its key pinned) and starts pairing from the
    /// invitation, which only this host's first connector holds, in memory. `name` defaults to the link's host name,
    /// else the first route's host; left as that default (or nil) it follows what the host calls itself (#974). A route another host typed (or holds as its only route) throws `duplicateURL` and
    /// adds nothing; one another host holds only as host-origin is taken from it.
    ///
    /// A host already registered with the link's key (pinned) is re-invited instead: no new host, the link's routes
    /// replace its host-origin ones (`HostRegistry.mergeRoutes`, saved before connecting), its name is kept (`name` is
    /// ignored), and its connection pairs again from the fresh invitation (`HostConnection.reinvite`). That invitation
    /// is `forKnownHost`: if the host refuses it in the handshake (the link was used or expired), the token is dropped
    /// and the connect goes on the ordinary way, so a device already paired just connects. A link whose token or key
    /// has the wrong length throws `PairingLink.Failure` and changes nothing.
    @discardableResult
    public func addHost(link: PairingLink, name: String? = nil) throws -> HostConnection {
        let urls = try link.urls.map { text in
            guard let url = URL(string: text) else { throw HostRegistryError.invalidURL }
            return url
        }
        let key = link.hostKey.base64EncodedString()
        guard let invited = PairingInvitation(link: link) else {
            throw link.hostKey.count == 32 ? PairingLink.Failure.invalidToken : PairingLink.Failure.invalidHostKey
        }
        if let known = registry.hosts.first(where: { $0.pinnedHostKey == key }), let connection = connection(for: known.ref) {
            try registry.mergeRoutes(known.id, urls: urls, hostOrigin: true)
            if !link.lanSubnets.isEmpty { try registry.setLANSubnets(known.id, link.lanSubnets) }
            connection.refresh()
            // A stale link for a host this device already knows still connects (the ordinary way).
            connection.reinvite(with: PairingInvitationBox(invited, forKnownHost: true))
            return connection
        }
        let invitation = PairingInvitationBox(invited)
        let named = link.hostName.flatMap { DeviceName.cleaned($0).trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let offered = named ?? urls.first?.host() ?? String(localized: "Host")
        // A name left as offered follows the host's (#974); another one was typed.
        let follows = name.map { DeviceName.cleaned($0) == DeviceName.cleaned(offered) } ?? true
        var host = try registry.add(
            name: name ?? offered, urls: urls, pinnedKey: key, hostOrigin: true, followsHostName: follows, reportedName: named
        )
        // An older host's link names none: not known, every route tried.
        if !link.lanSubnets.isEmpty {
            try registry.setLANSubnets(host.id, link.lanSubnets)
            host = registry.host(host.id) ?? host
        }
        let connection = makeConnection(host, invitation: invitation)
        remotes.append(connection)
        connection.start()
        return connection
    }

    /// Renames, moves and/or sets the header secrets of the host (nil leaves a field alone; `headers: [:]` clears
    /// them), all validated before anything is saved; `followHostName` as in `HostRegistry.update`. A new URL reconnects with a new connector (the pin is kept); new
    /// headers reconnect so the next handshake carries them.
    public func updateHost(_ id: String, name: String? = nil, url: URL? = nil, headers: [String: String]? = nil,
                           followHostName: Bool = false) async throws {
        guard let connection = connection(for: .remote(id)) else { throw HostRegistryError.unknownHost }
        // Whatever happens, show what the registry holds (another writer may have changed it).
        defer { connection.refresh() }
        let moved = url.map { $0 != registry.host(id)?.url } ?? false
        try registry.update(id, name: name, url: moved ? url : nil, headers: headers, followHostName: followHostName)
        connection.refresh()
        if moved {
            await connection.replaceConnector().value
        } else if headers != nil {
            await connection.reconnect().value
        }
    }

    /// Forgets the host (registry entry, then its header secrets) and stops its connection, so nothing it sends
    /// afterwards lands anywhere. If the secrets couldn't be deleted the host is still gone and the error is thrown.
    public func removeHost(_ id: String) async throws {
        guard let index = remotes.firstIndex(where: { $0.ref == .remote(id) }) else { throw HostRegistryError.unknownHost }
        var leftover: (any Error)?
        do { try registry.remove(id) } catch {
            // Still registered (a read-only or unwritable file): nothing changed.
            if registry.host(id) != nil { throw error }
            leftover = error
        }
        let connection = remotes.remove(at: index)
        await connection.close().value
        if let leftover { throw leftover }
    }

    /// The person accepts the host's changed key: it becomes the pin and the host connects again. An invitation the
    /// host was added from is discarded first (it was issued for the old key): the host then pairs the ordinary way.
    public func retrust(_ id: String) async throws {
        guard let connection = connection(for: .remote(id)) else { throw HostRegistryError.unknownHost }
        guard let key = connection.changedHostKey else { throw HostsStoreError.noChangedHostKey }
        try registry.trust(id, newKey: key)
        connection.discardInvitation()
        connection.refresh()
        await connection.reconnect().value
    }

    // MARK: Demo (#485)

    /// The demo host's ref: one at a time, never in the registry.
    public static let demoRef = HostRef.remote("demo")

    /// The demo host (a stand-in daemon behind `connector`, no network), if one is up.
    public var demo: HostConnection? { remotes.first { $0.ref == Self.demoRef } }

    /// Adds the demo host beside the registry's and starts it. Nothing is stored: the registry, keychain and pins are
    /// untouched, so a relaunch is unpaired again. Already up: that one is returned.
    @discardableResult
    public func startDemo(connector: any DaemonConnecting, name: String) -> HostConnection {
        if let demo { return demo }
        let makeRemoteStore = makeRemoteStore
        let connection = HostConnection(
            ref: Self.demoRef, name: name, remote: nil, lookUp: { nil }, makeStore: { makeRemoteStore($0) }, connector: { _ in connector }
        )
        connection.owner = self
        remotes.append(connection)
        connection.start()
        return connection
    }

    /// Stops and forgets the demo host (the person pairs a real one, or leaves the demo).
    public func endDemo() async {
        guard let index = remotes.firstIndex(where: { $0.ref == Self.demoRef }) else { return }
        let connection = remotes.remove(at: index)
        await connection.close().value
    }

    /// Ends the demo once a real host is connected (pairing is what the demo leads to). Not at `addHost`: the person may
    /// still cancel, or the host be unreachable, and the demo stays until one really connects.
    public func endDemoIfPaired() async {
        func isConnected(_ host: HostConnection) -> Bool {
            if case .connected = host.store.connection { true } else { false }
        }
        guard demo != nil, remotes.contains(where: { !$0.isDemo && isConnected($0) }) else { return }
        await endDemo()
    }

    // MARK: Private

    private func makeConnection(_ host: RemoteHost, invitation: PairingInvitationBox? = nil) -> HostConnection {
        let id = host.id
        let connection = HostConnection(
            ref: host.ref, name: host.name, remote: host, lookUp: { [registry] in registry.host(id) },
            makeStore: { [registry, makeRemoteStore, weak self] connector in
                let store = makeRemoteStore(connector)
                if let presence = self?.presence { store.setActivity(presence) }
                // A removed host or a read-only file keeps the old name.
                store.hostNameReported = { [weak registry] name in try? registry?.reportName(id, name) }
                return store
            }, invitation: invitation, connector: { connectorFactory(host, invitation, $0) },
            replacement: { [registry, connectorFactory] invitation, sink in registry.host(id).map { connectorFactory($0, invitation, sink) } }
        )
        connection.owner = self
        return connection
    }
}
