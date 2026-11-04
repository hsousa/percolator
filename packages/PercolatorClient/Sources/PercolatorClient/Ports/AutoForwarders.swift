import Foundation
import PercolatorProtocol

/// Where `AutoForwarders` gets a session's discovered ports (#278). The app adapts `PortsSessionRegistry` to it; tests fake it.
@MainActor
public protocol AutoForwardPortSource: AnyObject {
    /// Starts following the session's ports. Balance with the follow's `release()`.
    func follow(_ session: SessionID) -> AutoForwardFollow
}

/// One follow of a session's ports: `ports` yields each snapshot (the ports discovered now, in 1...65535); `release()`
/// stops following (the last follow of a session stops the daemon's polling).
public struct AutoForwardFollow {
    public let ports: AsyncStream<Set<UInt16>>
    public let release: @MainActor () -> Void

    public init(ports: AsyncStream<Set<UInt16>>, release: @escaping @MainActor () -> Void) {
        self.ports = ports
        self.release = release
    }
}

/// A browser tab's claim on its session's auto-forwards. Release it when the tab's page closes; releasing twice is
/// harmless. A hold dropped without `release()` keeps its session followed and forwarded until `closeAll()`.
@MainActor
public final class AutoForwardHold {
    private var onRelease: (@MainActor () async -> Void)?

    init(onRelease: (@MainActor () async -> Void)?) {
        self.onRelease = onRelease
    }

    public func release() async {
        guard let onRelease else { return }
        self.onRelease = nil
        await onRelease()
    }
}

/// A remote host's auto-forwards (#278): while a session has a browser tab (a hold), every port the daemon discovers in it
/// is leased from `PortForwards`, so `localhost:<port>` on this Mac reaches it (same port when free). One per remote host
/// (`HostScope`); the owner calls `closeAll()` before `PortForwards.closeAll()`.
@MainActor
public final class AutoForwarders {
    private final class Entry {
        var holds = 1
        let follow: AutoForwardFollow
        var task: Task<Void, Never>?
        var leases: [UInt16: PortForwardLease] = [:]

        init(follow: AutoForwardFollow) { self.follow = follow }
    }

    /// What a session's task acts on: a new snapshot, or a re-apply of the last one (retry timer).
    private enum Event: Sendable {
        case snapshot(Set<UInt16>)
        case retry
    }

    /// An apply's result: `dirty` = a wanted port is unleased or a lease's listener stopped.
    private enum Outcome {
        case clean(holding: Bool)
        case dirty
    }

    private let forwards: PortForwards
    private let ports: any AutoForwardPortSource
    private let settings: @Sendable () -> PortForwardSettings
    /// First retry delay after a dirty apply; doubles per dirty re-apply up to `maxRetryDelay`.
    private let retryDelay: Duration
    private var entries: [SessionID: Entry] = [:]
    /// `closeAll()` ran: every later hold is inert.
    public private(set) var isClosed = false

    /// `retryDelay`: see `run` (tests pass a few ms).
    public init(
        forwards: PortForwards, ports: any AutoForwardPortSource, settings: @escaping @Sendable () -> PortForwardSettings,
        retryDelay: Duration = .seconds(2)
    ) {
        self.forwards = forwards
        self.ports = ports
        self.settings = settings
        self.retryDelay = retryDelay
    }

    /// Backoff cap (30 s by default); also the re-check interval of a clean apply holding leases.
    var maxRetryDelay: Duration { retryDelay * 15 }

    /// Sessions currently followed (tests).
    var followedSessions: Set<SessionID> { Set(entries.keys) }

    /// The ports `session`'s task holds a lease on (tests).
    func leasedPorts(of session: SessionID) -> Set<UInt16> { entries[session].map { Set($0.leases.keys) } ?? [] }

    /// The ports of a `PortsSession.servers` list as a snapshot: values outside 1...65535 dropped.
    public nonisolated static func ports(of servers: [DiscoveredServer]) -> Set<UInt16> {
        Set(servers.compactMap { (1...65535).contains($0.port) ? UInt16($0.port) : nil })
    }

    /// Forwards `session`'s discovered ports until the hold (and every other one of the session) is released. Inert
    /// after `closeAll()` or with `autoForward` off (read now).
    public func hold(session: SessionID) -> AutoForwardHold {
        guard !isClosed, settings().autoForward else { return AutoForwardHold(onRelease: nil) }
        let entry: Entry
        if let existing = entries[session] {
            existing.holds += 1
            entry = existing
        } else {
            entry = Entry(follow: ports.follow(session))
            entries[session] = entry
            entry.task = Task { [weak self] in await self?.run(entry) }
        }
        return AutoForwardHold { [weak self] in await self?.drop(session, entry) }
    }

    /// Ends every session's forwarding and releases all its leases; later holds are inert.
    public func closeAll() async {
        isClosed = true
        let all = Array(entries.values)
        entries.removeAll()
        for entry in all { await end(entry) }
    }

    private func drop(_ session: SessionID, _ entry: Entry) async {
        guard entries[session] === entry else { return }
        entry.holds -= 1
        guard entry.holds <= 0 else { return }
        entries[session] = nil
        await end(entry)
    }

    /// Stops the session's task (a lease it is still starting is given back by the task; its retry timer is cancelled),
    /// then every lease and the follow.
    private func end(_ entry: Entry) async {
        entry.task?.cancel()
        await entry.task?.value
        let held = Array(entry.leases.values)
        entry.leases = [:]
        for lease in held { await lease.release() }
        entry.follow.release()
    }

    /// Applies each snapshot. Observation yields only on change, so a dirty apply (lease failed, listener stopped) is
    /// re-applied after a backoff (`retryDelay` doubling to `maxRetryDelay`, reset by a clean apply or a new snapshot), and
    /// a clean one holding leases is re-checked every `maxRetryDelay` (a listener failing after ready). The retry timer and
    /// the snapshot pump are this task's: cancelled when it ends, so neither outlives `end`.
    private func run(_ entry: Entry) async {
        let (events, sink) = AsyncStream.makeStream(of: Event.self)
        let pump = Task { [snapshots = entry.follow.ports] in
            for await snapshot in snapshots { sink.yield(.snapshot(snapshot)) }
            sink.finish()
        }
        var retry: Task<Void, Never>?
        defer {
            retry?.cancel()
            pump.cancel()
            sink.finish()
        }
        var last: Set<UInt16>?
        var delay = retryDelay
        for await event in events {
            if Task.isCancelled { return }
            if case .snapshot(let snapshot) = event {
                last = snapshot
                delay = retryDelay
            }
            guard let snapshot = last else { continue }
            retry?.cancel()
            retry = nil
            guard let outcome = await apply(snapshot, to: entry), !Task.isCancelled else { return }
            let wait: Duration
            switch outcome {
            case .clean(let holding):
                delay = retryDelay
                guard holding else { continue }
                wait = maxRetryDelay
            case .dirty:
                wait = delay
                delay = min(delay * 2, maxRetryDelay)
            }
            retry = Task {
                try? await Task.sleep(for: wait)
                if !Task.isCancelled { sink.yield(.retry) }
            }
        }
    }

    /// Releases vanished and stopped leases, leases the wanted ports still missing. nil: stop the task (cancelled, or
    /// the forwards closed).
    private func apply(_ snapshot: Set<UInt16>, to entry: Entry) async -> Outcome? {
        let denied = settings().denied
        let wanted = snapshot.filter { $0 != 0 && !denied.contains($0) }
        for (port, lease) in entry.leases where !wanted.contains(port) || lease.isStopped {
            // Vanished (or its local listener died: lease a live one below).
            entry.leases[port] = nil
            await lease.release()
        }
        for port in wanted.sorted() where entry.leases[port] == nil {
            if Task.isCancelled { return nil }
            do {
                let lease = try await forwards.lease(remotePort: port)
                if Task.isCancelled {
                    await lease.release()
                    return nil
                }
                entry.leases[port] = lease
            } catch PortForwardError.closed {
                return nil
            } catch {
                // A cancelled teardown starts no further listener; anything else is retried after the backoff.
                if Task.isCancelled { return nil }
            }
        }
        let unleased = wanted.contains { entry.leases[$0] == nil }
        let stopped = entry.leases.values.contains { $0.isStopped }
        return unleased || stopped ? .dirty : .clean(holding: !entry.leases.isEmpty)
    }
}
