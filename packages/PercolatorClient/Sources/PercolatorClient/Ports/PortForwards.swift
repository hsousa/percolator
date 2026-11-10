import Foundation
import PercolatorProtocol
import Synchronization

public enum PortForwardError: Error, Equatable, Sendable {
    case invalidPort
    /// `closeAll` ran (host removed, app quitting).
    case closed
    case listenerFailed
}

/// A host's local forwards to its loopback ports (#259), ref-counted: `lease(remotePort:)` returns the local port of a
/// loopback listener pair (`127.0.0.1` + `::1`) whose accepted connections are tunnelled through `port.open`. One per remote host
/// (`HostScope`); the daemon connection comes from `source` each time a connection is accepted, so it survives reconnects.
/// The owner MUST `closeAll()` on teardown: leases hold the actor weakly, so dropping it with leases out leaks their
/// listeners (and accepted sockets) until the process ends.
public actor PortForwards {
    public typealias Source = @Sendable () async -> (any PortTunnelOpening)?
    typealias Start = @Sendable (
        _ remotePort: UInt16, _ binding: ForwardBinding, _ source: @escaping Source
    ) async throws -> ForwardListener
    public typealias Settings = @Sendable () -> PortForwardSettings

    private struct Forward {
        let listener: ForwardListener
        var leases = 0
    }

    private let source: Source
    private let start: Start
    /// Read once per fresh listener start, so a change applies to new listeners only.
    private let settings: Settings
    /// Test seam: runs after a lease's wait on a start task, before its bookkeeping (holds one waiter back).
    private let afterStart: @Sendable () async -> Void
    private var forwards: [UInt16: Forward] = [:]
    private var starting: [UInt16: Task<ForwardListener, any Error>] = [:]
    private var isClosed = false
    /// Leases currently waiting on a start task (tests).
    private(set) var waitingOnStart = 0

    public init(source: @escaping Source, settings: @escaping Settings = { .load() }) {
        self.init(
            source: source, settings: settings,
            start: { try await ForwardListener.start(remotePort: $0, binding: $1, source: $2) }, afterStart: {})
    }

    init(
        source: @escaping Source, settings: @escaping Settings = { .load() },
        start: @escaping Start, afterStart: @escaping @Sendable () async -> Void
    ) {
        self.source = source
        self.settings = settings
        self.start = start
        self.afterStart = afterStart
    }

    /// Lowest remote port forwarded under its own number; privileged ports (80, 443, 22, …) always fall back.
    static let minSamePort: UInt16 = 1024

    public var activeRemotePorts: [UInt16] { forwards.keys.sorted() }

    public func lease(remotePort: UInt16) async throws -> PortForwardLease {
        guard remotePort != 0 else { throw PortForwardError.invalidPort }
        while true {
            guard !isClosed else { throw PortForwardError.closed }
            if let dead = forwards[remotePort], dead.listener.isStopped {
                // Its listener failed after ready: its port accepts nothing. Forget it (its leases' releases are then
                // no-ops) and start a fresh one.
                forwards[remotePort] = nil
            }
            if var forward = forwards[remotePort] {
                forward.leases += 1
                forwards[remotePort] = forward
                let listener = forward.listener
                return PortForwardLease(remotePort: remotePort, localPort: listener.localPort, listener: listener) { [weak self] in
                    await self?.release(remotePort, listener)
                }
            }
            let listener = try await started(remotePort)
            if isClosed {
                listener.stop()
                await listener.closed()
                throw PortForwardError.closed
            }
            if let current = forwards[remotePort] {
                // Another start won while this one was parked: keep the live forward, drop this listener.
                if current.listener !== listener { listener.stop() }
                continue
            }
            // Released (stopped) while this waiter was parked: never hand it out; start (or join) another.
            guard !listener.isStopped else { continue }
            forwards[remotePort] = Forward(listener: listener)
        }
    }

    /// Joins (or starts) the start task of `remotePort`; clears it from `starting` only while it is still this task.
    private func started(_ remotePort: UInt16) async throws -> ForwardListener {
        let task: Task<ForwardListener, any Error>
        if let running = starting[remotePort] {
            task = running
        } else {
            let current = settings()
            // Never a privileged port on this Mac (a host page or auto-forward picks the number): below 1024 falls back.
            let binding = ForwardBinding(
                sameLocalPort: current.sameLocalPort && remotePort >= Self.minSamePort
                    && !current.denied.contains(remotePort),
                fallback: current.fallback)
            task = Task { [source, start] in try await start(remotePort, binding, source) }
            starting[remotePort] = task
        }
        waitingOnStart += 1
        let result = await task.result
        waitingOnStart -= 1
        await afterStart()
        if starting[remotePort] == task { starting[remotePort] = nil }
        return try result.get()
    }

    /// Closes every listener (also ones still starting) and its accepted connections; later leases throw `closed`.
    /// Returns once every port is closed.
    public func closeAll() async {
        isClosed = true
        let all = forwards.values.map(\.listener)
        forwards.removeAll()
        let pending = Array(starting.values)
        for listener in all { listener.stop() }
        for listener in all { await listener.closed() }
        for task in pending {
            guard let listener = try? await task.value else { continue }
            listener.stop()
            await listener.closed()
        }
    }

    /// The last lease's release returns once the listener's port is closed (a reconnect to it is refused).
    fileprivate func release(_ remotePort: UInt16, _ listener: ForwardListener) async {
        guard var forward = forwards[remotePort], forward.listener === listener else { return }
        forward.leases -= 1
        if forward.leases <= 0 {
            forwards[remotePort] = nil
            listener.stop()
            await listener.closed()
        } else {
            forwards[remotePort] = forward
        }
    }
}

/// One tab's (or one "Open in Default Browser"'s) hold on a forward. Release it when done; releasing twice is harmless.
public final class PortForwardLease: Sendable {
    public let remotePort: UInt16
    public let localPort: UInt16
    private let listener: ForwardListener
    private let onRelease: @Sendable () async -> Void
    private let released = Mutex(false)

    init(remotePort: UInt16, localPort: UInt16, listener: ForwardListener, onRelease: @escaping @Sendable () async -> Void) {
        self.remotePort = remotePort
        self.localPort = localPort
        self.listener = listener
        self.onRelease = onRelease
    }

    /// The forward got the remote port's own number on this Mac.
    public var isSamePort: Bool { remotePort == localPort }
    /// The host had nothing listening at `remotePort` the last time a connection was accepted.
    public var isRefused: Bool { listener.isRefused }
    /// The listener is gone (released, closed, or it failed): `localPort` accepts nothing; lease again for a live one.
    public var isStopped: Bool { listener.isStopped }
    /// Every listener of the forward is cancelled (tests: asserted on state, never by connecting to a freed port).
    var isClosed: Bool { listener.isClosed }

    public func release() async {
        let first = released.withLock { already -> Bool in
            defer { already = true }
            return !already
        }
        guard first else { return }
        await onRelease()
    }
}
