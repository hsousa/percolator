import Foundation
import Network
import Observation

/// The network as a mobile client cares about it: reachable over which interfaces.
public enum NetworkPath: Equatable, Sendable {
    case unsatisfied
    /// Usable, over these interfaces (names, e.g. `en0`, `pdp_ip0`).
    case satisfied(interfaces: Set<String>)
}

/// Drives a mobile client's host connections (#428, ADR 0002):
/// - background: every link closed cleanly; foreground: those hosts start again (each store resyncs from its new hello
///   snapshot). A host refused for good (`.blocked`: changed key, denied pairing) is left as it is, so coming back
///   never asks it again: it waits for the person.
/// - network: an interface the links may be bound to went away -> every remote reconnects at once (skipping backoff);
///   the network back after an outage -> every remote not connected reconnects at once. A host that is blocked or
///   showing a pairing code is never torn down by either. The first path seen is only the baseline.
/// - silent links (#842): a link can look connected long after the network under it changed (a Wi-Fi switch, sleep, a
///   NAT timeout). Any other path change (an interface appearing), the network back, and a wake check every connected
///   remote's link (`DaemonStore.checkLink`: a dead one is redialled at once); a wake also cuts the backoff of every
///   remote waiting to redial (`reconnectNow`).
@MainActor @Observable
public final class HostsLifecycle {
    public private(set) var inBackground = false
    /// Paths received so far (lets tests wait for one).
    private(set) var handledPaths = 0

    private enum Seen {
        case nothing
        case unsatisfied
        case satisfied(Set<String>)
    }

    @ObservationIgnored private weak var hosts: HostsStore?
    @ObservationIgnored private var seen = Seen.nothing
    /// The hosts `enterBackground` stopped (the ones `enterForeground` starts).
    @ObservationIgnored private var parked: [HostRef] = []
    /// Background answers under way per host (`holdLink`).
    @ObservationIgnored private var holds: [HostRef: Int] = [:]
    @ObservationIgnored private var pathTask: Task<Void, Never>?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?

    /// `wakes`: one element each time the machine woke from sleep (the Mac app; iOS has none, its foreground
    /// reconnects instead).
    public init(hosts: HostsStore, paths: AsyncStream<NetworkPath>, wakes: AsyncStream<Void> = AsyncStream { $0.finish() }) {
        self.hosts = hosts
        wakeTask = Task { [weak self] in
            for await _ in wakes {
                guard let self, !Task.isCancelled else { return }
                self.handleWake()
            }
        }
        pathTask = Task { [weak self] in
            for await path in paths {
                guard let self, !Task.isCancelled else { return }
                self.handle(path)
            }
        }
    }

    isolated deinit {
        pathTask?.cancel()
        wakeTask?.cancel()
    }

    /// Starts every host (launch). Launched in the background (#1130: iOS woke the app for a notification action or a
    /// silent push, no scene) it starts none: every host is parked as `enterBackground` leaves them, so the foreground
    /// starts them and a background answer holds only its own host's link (`holdLink`).
    public func start(inBackground: Bool = false) {
        guard inBackground else {
            hosts?.startAll()
            return
        }
        self.inBackground = true
        parked = hosts?.hosts.map(\.ref) ?? []
    }

    /// One notification answer's use of `ref`'s link (#1130). In the background the link is started for it and closed
    /// again by the last release (the daemon then never holds a half-open phone link, which would count the phone as
    /// in the foreground and hold back its pushes); the foreground starts it as usual. In the foreground, or once the
    /// app came back meanwhile, a hold changes nothing. nil: no such host, or one that is blocked or awaiting pairing
    /// (never dialled unasked).
    public func holdLink(_ ref: HostRef) -> HostLinkHold? {
        guard let connection = hosts?.connection(for: ref), !Self.isBlocked(connection) else { return nil }
        if case .awaitingPairing = connection.status { return nil }
        holds[ref, default: 0] += 1
        if inBackground { connection.start() }
        return HostLinkHold { [weak self] in await self?.release(ref) }
    }

    private func release(_ ref: HostRef) async {
        let left = (holds[ref] ?? 1) - 1
        holds[ref] = left > 0 ? left : nil
        guard left <= 0, inBackground, let connection = hosts?.connection(for: ref) else { return }
        await connection.stop().value
    }

    /// Closes every host's link but a blocked one's (the state stays visible) or one a notification answer holds (closed
    /// by its release). Returns once they are closed.
    public func enterBackground() async {
        guard !inBackground, let hosts else { return }
        inBackground = true
        let unblocked = hosts.hosts.filter { !Self.isBlocked($0) }
        parked = unblocked.map(\.ref)
        // A link a notification answer holds stays until its last release closes it (#1130).
        let stopping = unblocked.filter { holds[$0.ref] == nil }
        // Every stop asked for before any is awaited: an `enterForeground` meanwhile comes after all of them.
        let stops = stopping.map { $0.stop() }
        for stop in stops { await stop.value }
    }

    /// `enterBackground` from a synchronous caller (a scene phase handler). Runs at once up to its first suspension, so
    /// `inBackground` is set before this returns: an `enterForeground` right after starts the hosts again (a plain `Task`
    /// would run later and stop every host while in the foreground). The task ends once the links are closed.
    @discardableResult
    public func sceneEnteredBackground() -> Task<Void, Never> {
        Task.immediate { await self.enterBackground() }
    }

    /// Starts the hosts `enterBackground` stopped; otherwise nothing changes.
    public func enterForeground() {
        guard inBackground else { return }
        inBackground = false
        let refs = parked
        parked = []
        for ref in refs { hosts?.connection(for: ref)?.start() }
    }

    /// Stops listening to path changes.
    public func close() {
        pathTask?.cancel()
        pathTask = nil
        wakeTask?.cancel()
        wakeTask = nil
    }

    /// The machine woke: every link may have died under the sleep.
    private func handleWake() {
        guard !inBackground else { return }
        for connection in hosts?.remotes ?? [] {
            if Self.isBlocked(connection) { continue }
            if case .awaitingPairing = connection.status { continue }
            if case .connected = connection.store.connection {
                Self.check(connection)
            } else {
                connection.store.reconnectNow()
            }
        }
    }

    /// Asks every connected remote's link whether it still answers.
    private func checkConnectedRemotes() {
        for connection in hosts?.remotes ?? [] {
            if Self.isBlocked(connection) { continue }
            if case .awaitingPairing = connection.status { continue }
            if case .connected = connection.store.connection { Self.check(connection) }
        }
    }

    private static func check(_ connection: HostConnection) {
        let store = connection.store
        Task { await store.checkLink() }
    }

    private func handle(_ path: NetworkPath) {
        handledPaths += 1
        guard case .satisfied(let interfaces) = path else {
            seen = .unsatisfied
            return
        }
        let previous = seen
        seen = .satisfied(interfaces)
        guard !inBackground else { return }
        switch previous {
        case .nothing: return
        // Back after an outage: links that survived it stay; the rest skip their backoff.
        case .unsatisfied:
            reconnectRemotes(includingConnected: false)
            checkConnectedRemotes()
        // An interface going away strands the links bound to it; one appearing (cellular, a VPN) only makes them worth a check.
        case .satisfied(let before):
            if !before.isSubset(of: interfaces) {
                reconnectRemotes(includingConnected: true)
            } else if before != interfaces {
                checkConnectedRemotes()
            }
        }
    }

    private func reconnectRemotes(includingConnected: Bool) {
        for connection in hosts?.remotes ?? [] {
            if Self.isBlocked(connection) { continue }
            if case .awaitingPairing = connection.status { continue }
            if !includingConnected, case .connected = connection.store.connection { continue }
            connection.reconnect()
        }
    }

    private static func isBlocked(_ connection: HostConnection) -> Bool {
        if case .blocked = connection.store.connection { true } else { false }
    }
}

/// A notification answer's hold on a host's link (`HostsLifecycle.holdLink`); `release()` once done (a second call does
/// nothing).
@MainActor
public final class HostLinkHold {
    private var onRelease: (@MainActor () async -> Void)?

    public init(release: @escaping @MainActor () async -> Void) {
        onRelease = release
    }

    public func release() async {
        guard let onRelease else { return }
        self.onRelease = nil
        await onRelease()
    }
}

/// `NWPathMonitor` as a stream of `NetworkPath`s (the current path first). Ends when the consumer stops iterating.
public enum NetworkPathMonitor {
    public static func paths() -> AsyncStream<NetworkPath> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied ? .satisfied(interfaces: Set(path.availableInterfaces.map(\.name))) : .unsatisfied)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.butitworks.percolator.network-path"))
        }
    }
}
