import Foundation
import Network
import Observation
import PercolatorProtocol

/// The network as a mobile client cares about it: reachable over which interfaces.
public enum NetworkPath: Equatable, Sendable {
    case unsatisfied
    /// Usable, over these interfaces (names, e.g. `en0`, `pdp_ip0`).
    case satisfied(interfaces: Set<String>)
}

/// Drives a mobile client's host connections (#428, ADR 0002):
/// - background (#1196): a connected link stays open (iOS suspends it) and its host hears `background` (it pushes again
///   and tolerates the silence, closing the link after its limit); every other host is stopped (parked). A kept link
///   lost in the background is parked too: nothing dials there. Foreground: every kept link is checked (a dead one is
///   redialled at once), the parked hosts start again, and every host hears `active`. A host refused for good
///   (`.blocked`: changed key, denied pairing) is left as it is, so coming back never asks it again: it waits for the
///   person. Presence is reported only with `reportsPresence` (iOS; the Mac's reporter owns it there).
/// - network: an interface the links may be bound to went away -> every remote reconnects at once (skipping backoff);
///   the network back after an outage -> every remote not connected reconnects at once. A host that is blocked or
///   showing a pairing code is never torn down by either. The first path seen is only the baseline.
/// - silent links (#842): a link can look connected long after the network under it changed (a Wi-Fi switch, sleep, a
///   NAT timeout). Any other path change (an interface appearing), the network back, and a wake check every connected
///   remote's link (`DaemonStore.checkLink`: a dead one is redialled at once); a wake also cuts the backoff of every
///   remote waiting to redial (`reconnectNow`).
@MainActor @Observable
public final class HostsLifecycle {
    /// How long `enterBackground` waits for the kept hosts to take the `background` report.
    public static let reportWait: Duration = .seconds(2)
    public private(set) var inBackground = false
    /// Paths received so far (lets tests wait for one).
    private(set) var handledPaths = 0

    private enum Seen: Equatable {
        case nothing
        case unsatisfied
        case satisfied(Set<String>)
    }

    @ObservationIgnored private weak var hosts: HostsStore?
    @ObservationIgnored private var seen = Seen.nothing
    /// The hosts stopped for the background (the ones `enterForeground` starts).
    @ObservationIgnored private var parked: [HostRef] = []
    /// Each kept link's watch for its loss in the background.
    @ObservationIgnored private var keptWatches: [HostRef: Task<Void, Never>] = [:]
    @ObservationIgnored private let reportsPresence: Bool
    @ObservationIgnored private let clock: any Clock<Duration>
    /// Background answers under way per host (`holdLink`).
    @ObservationIgnored private var holds: [HostRef: Int] = [:]
    @ObservationIgnored private var pathTask: Task<Void, Never>?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?

    /// `wakes`: one element each time the machine woke from sleep (the Mac app; iOS has none, its foreground
    /// reconnects instead).
    public init(
        hosts: HostsStore, paths: AsyncStream<NetworkPath>, wakes: AsyncStream<Void> = AsyncStream { $0.finish() },
        reportsPresence: Bool = false, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.clock = clock
        self.hosts = hosts
        self.reportsPresence = reportsPresence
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
        for watch in keptWatches.values { watch.cancel() }
    }

    /// Starts every host (launch). Launched in the background (#1130: iOS woke the app for a notification action or a
    /// silent push, no scene) it starts none: every host is parked as `enterBackground` leaves them, so the foreground
    /// starts them and a background answer holds only its own host's link (`holdLink`).
    public func start(inBackground: Bool = false) {
        report(inBackground ? .background : .active)
        guard inBackground else {
            hosts?.startAll()
            return
        }
        self.inBackground = true
        parked = hosts?.hosts.map(\.ref) ?? []
    }

    private func report(_ state: ClientActivityState) {
        guard reportsPresence else { return }
        hosts?.presence = ClientActivityParams(state: state)
    }

    /// One notification answer's use of `ref`'s link (#1130). In the background a parked host's link is started for it
    /// (reporting `background`) and closed again by the last release; a kept link is just used. The foreground starts
    /// it as usual. In the foreground, or once the
    /// app came back meanwhile, a hold changes nothing. nil: no such host, or one that is blocked or awaiting pairing
    /// (never dialled unasked).
    public func holdLink(_ ref: HostRef) -> HostLinkHold? {
        guard let connection = hosts?.connection(for: ref), !Self.isBlocked(connection) else { return nil }
        if case .awaitingPairing = connection.status { return nil }
        holds[ref, default: 0] += 1
        if inBackground, parked.contains(ref) { connection.start() }
        return HostLinkHold { [weak self] in await self?.release(ref) }
    }

    private func release(_ ref: HostRef) async {
        let left = (holds[ref] ?? 1) - 1
        holds[ref] = left > 0 ? left : nil
        guard left <= 0, inBackground, parked.contains(ref), let connection = hosts?.connection(for: ref) else { return }
        await connection.stop().value
    }

    /// Keeps every connected link (its host hears `background`) and stops every other host but a blocked one (the state
    /// stays visible) or one a notification answer holds (stopped by its release). Returns once the kept hosts took the
    /// report (at most `reportWait`: a half-dead link must not hold the app's background time) and the stops are done.
    public func enterBackground() async {
        guard !inBackground, let hosts else { return }
        inBackground = true
        report(.background)
        let unblocked = hosts.hosts.filter { !Self.isBlocked($0) }
        let kept = unblocked.filter { Self.isConnected($0) }
        parked = unblocked.filter { !Self.isConnected($0) }.map(\.ref)
        LinkLog.logger.notice(
            "background: keeping \(kept.map(\.ref.rawValue).joined(separator: " "), privacy: .public); parking \(self.parked.map(\.rawValue).joined(separator: " "), privacy: .public)"
        )
        for connection in kept { watch(connection) }
        // A link a notification answer holds stays until its last release stops it (#1130).
        let stopping = unblocked.filter { !Self.isConnected($0) && holds[$0.ref] == nil }
        // Every stop asked for before any is awaited: an `enterForeground` meanwhile comes after all of them.
        let stops = stopping.map { $0.stop() }
        await reportsSettled(kept.map(\.store))
        for stop in stops { await stop.value }
    }

    /// Returns once every store's queued reports ran, or after `reportWait`.
    private func reportsSettled(_ stores: [DaemonStore]) async {
        guard !stores.isEmpty else { return }
        let (done, continuation) = AsyncStream.makeStream(of: Void.self)
        let settling = Task {
            for store in stores { await store.activitySettled() }
            continuation.yield()
        }
        let timer = Task { [clock] in
            try? await clock.sleep(for: Self.reportWait)
            continuation.yield()
        }
        for await _ in done { break }
        timer.cancel()
        settling.cancel()
    }

    /// Parks a kept link's host once its link is lost in the background (the host's limit closed it, the network
    /// changed): the store would otherwise redial while suspended.
    private func watch(_ connection: HostConnection) {
        let ref = connection.ref
        keptWatches[ref]?.cancel()
        keptWatches[ref] = Task { [weak self] in
            for await connected in Observations({ Self.isConnected(connection) || Self.isBlocked(connection) }) {
                guard let self, !Task.isCancelled, self.inBackground else { return }
                guard !connected else { continue }
                self.keptWatches[ref] = nil
                LinkLog.logger.notice("background: \(ref.rawValue, privacy: .public) lost its kept link, parked")
                if !self.parked.contains(ref) { self.parked.append(ref) }
                if self.holds[ref] == nil { connection.stop() }
                return
            }
        }
    }

    /// `enterBackground` from a synchronous caller (a scene phase handler). Runs at once up to its first suspension, so
    /// `inBackground` is set before this returns: an `enterForeground` right after starts the hosts again (a plain `Task`
    /// would run later and stop every host while in the foreground). The task ends once the reports went out and the
    /// parked hosts stopped.
    @discardableResult
    public func sceneEnteredBackground() -> Task<Void, Never> {
        Task.immediate { await self.enterBackground() }
    }

    /// Tells every host the app is in use, checks every kept link (a dead one is redialled at once) and starts the parked
    /// hosts; otherwise nothing changes.
    public func enterForeground() {
        guard inBackground else { return }
        inBackground = false
        report(.active)
        for watch in keptWatches.values { watch.cancel() }
        keptWatches = [:]
        let refs = parked
        parked = []
        LinkLog.logger.notice("foreground: checking kept links, starting \(refs.map(\.rawValue).joined(separator: " "), privacy: .public)")
        for connection in hosts?.remotes ?? [] where !refs.contains(connection.ref) && !Self.isBlocked(connection) {
            if Self.isConnected(connection) {
                Self.check(connection)
            } else if connection.store.isRunning {
                // A kept link lost just before the return, its watch not run yet: redial now, not after the backoff.
                connection.store.reconnectNow()
            }
        }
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
        LinkLog.logger.notice("wake: checking links")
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
            if seen != .unsatisfied { LinkLog.logger.notice("network path: unsatisfied") }
            seen = .unsatisfied
            return
        }
        let previous = seen
        seen = .satisfied(interfaces)
        if previous != seen { LinkLog.logger.notice("network path: \(interfaces.sorted().joined(separator: " "), privacy: .public)") }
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

    private static func isConnected(_ connection: HostConnection) -> Bool {
        if case .connected = connection.store.connection { true } else { false }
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
