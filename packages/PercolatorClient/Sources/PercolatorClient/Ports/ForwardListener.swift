import Foundation
import Network
import PercolatorProtocol
import Synchronization

/// One local forward to one remote loopback port (#259): a listener pair on `127.0.0.1:P` and `[::1]:P` (one port P
/// per `ForwardBinding`: the remote's own, fallback range, any), so `localhost` reaches the forward whichever family
/// the client tries first (WebKit, Node: `::1` first). Each accepted connection gets its own tunnel stream. Held by
/// `PortForwards`; `stop()` closes both listeners and every accepted connection.
final class ForwardListener: @unchecked Sendable {
    let remotePort: UInt16
    private let source: PortForwards.Source
    private let binding: ForwardBinding
    private let seams: Seams
    private let queue = DispatchQueue(label: "percolator.port-forward")
    private let boundPort = Mutex<UInt16>(0)
    private struct State {
        /// Listeners of the candidate currently starting, then of the bound one; a listener leaves when it reaches
        /// `.cancelled` (the forward is closed once none is left). Empty between candidates.
        var live: [NWListener] = []
        var refused = false
        var stopped = false
        var connections: [UUID: NWConnection] = [:]
        /// Every live listener reached `.cancelled` (the port is closed); `closed()` callers waiting for it.
        var listenerClosed = false
        var closeWaiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    /// Tries of the any-port candidate: the port `127.0.0.1` picks may be taken on `::1` by something else.
    static let anyPortAttempts = 4

    /// Test seams; the defaults are production.
    struct Seams: Sendable {
        /// Host of the second listener. An address this Mac lacks stands in for "no IPv6 loopback".
        var secondHost = "::1"
        var anyPortAttempts = ForwardListener.anyPortAttempts
        /// Runs once the v4 listener of a candidate is ready, before `secondHost` binds (gets the v4 port).
        var beforeSecondBind: (@Sendable (ForwardListener, UInt16) async -> Void)?
    }

    var localPort: UInt16 { boundPort.withLock { $0 } }
    /// The last accepted connection's open was refused (nothing listens on the host's port).
    var isRefused: Bool { state.withLock { $0.refused } }
    /// `stop()` ran (released, closed, or a listener failed after ready): closed or closing, never handed to a lease.
    var isStopped: Bool { state.withLock { $0.stopped } }
    /// Every listener is cancelled: the port accepts on neither family (what `closed()` waits for).
    var isClosed: Bool { state.withLock { $0.listenerClosed } }

    private init(remotePort: UInt16, binding: ForwardBinding, seams: Seams, source: @escaping PortForwards.Source) {
        self.remotePort = remotePort
        self.binding = binding
        self.seams = seams
        self.source = source
    }

    static func start(
        remotePort: UInt16, binding: ForwardBinding, seams: Seams = Seams(), source: @escaping PortForwards.Source
    ) async throws -> ForwardListener {
        let forward = ForwardListener(remotePort: remotePort, binding: binding, seams: seams, source: source)
        try await forward.run()
        return forward
    }

    /// Tries each candidate port in order; a failed candidate's listeners are cancelled before the next starts. The
    /// last candidate (`0`, any port) gets `anyPortAttempts` tries. The final try's failure (or `stop()` during the
    /// start) is the forward's: stopped (every listener and accepted connection cancelled), returns once no listener
    /// is left, throws `listenerFailed` (`CancellationError` only when something else ended it unstopped).
    private func run() async throws {
        let candidates = Array(binding.candidates(remotePort: remotePort).dropLast())
            + Array(repeating: 0, count: seams.anyPortAttempts)
        for (index, candidate) in candidates.enumerated() {
            let isLast = index == candidates.count - 1
            do {
                try await attempt(port: candidate, isLast: isLast)
                return
            } catch let error where !isLast && !(error is CancellationError) {
                continue
            } catch {
                let wasStopped = isStopped
                stop()
                await closed()
                if error is CancellationError && !wasStopped { throw error }
                throw PortForwardError.listenerFailed
            }
        }
        stop()
        throw PortForwardError.listenerFailed
    }

    /// One candidate: `127.0.0.1:port`, then `[::1]` on the port it got. Both must bind, so a local server on either
    /// family (`::1`, dual-stack `[::]`, `0.0.0.0`) fails the candidate rather than share `localhost` with it.
    /// Exception: `::1` failing with an error meaning this Mac has no IPv6 loopback (`noIPv6Loopback`) keeps the v4
    /// listener alone (nothing else can listen on `::1` either); any other `::1` error fails the candidate.
    /// A failed candidate that is not the last is detached before it is cancelled (its `.cancelled` is not the
    /// forward's close); the last stays live so `closed()` resolves.
    private func attempt(port: UInt16, isLast: Bool) async throws {
        let first: NWListener
        do {
            first = try await bind(host: "127.0.0.1", port: port)
        } catch let failure as BindFailure {
            discard([failure.listener], keepLive: isLast)
            throw PortForwardError.listenerFailed
        }
        let bound = first.port?.rawValue ?? 0
        guard bound != 0 else {
            discard([first], keepLive: isLast)
            throw PortForwardError.listenerFailed
        }
        await seams.beforeSecondBind?(self, bound)
        do {
            _ = try await bind(host: seams.secondHost, port: bound)
        } catch let failure as BindFailure {
            if Self.noIPv6Loopback(failure.error) {
                discard([failure.listener], keepLive: false)
            } else {
                discard([first, failure.listener], keepLive: isLast)
                throw PortForwardError.listenerFailed
            }
        } catch let error where !(error is CancellationError) {
            discard([first], keepLive: isLast)
            throw error
        }
        boundPort.withLock { $0 = bound }
    }

    /// `::1` cannot exist here (no IPv6 / no loopback address): degrade to v4 only. Only these probed errors: an
    /// unknown error must not leave `[::1]:P` to a local server, so it fails the candidate instead.
    static func noIPv6Loopback(_ error: NWError?) -> Bool {
        guard case .posix(let code)? = error else { return false }
        return [.EADDRNOTAVAIL, .EAFNOSUPPORT, .EPFNOSUPPORT, .EPROTONOSUPPORT].contains(code)
    }

    private struct BindFailure: Error {
        let listener: NWListener
        let error: NWError?
    }

    /// Set once a listener reached `.ready` (a later `.failed` is a failure after ready).
    private final class ReadyMark: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    /// Starts one listener on `host:port` (0 = any), live before it starts (so `stop()` reaches it). Returns once
    /// ready; a failure before ready throws `BindFailure` with the listener still live and not cancelled (the caller
    /// `discard`s it). Stopped before it starts → `CancellationError`.
    private func bind(host: String, port: UInt16) async throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        // Network.framework refuses a second listener on a port held in ANY family unless both allow reuse, so the pair
        // needs it. Probed (macOS 27): the reuse pair still fails against any earlier holder of the port (127.0.0.1,
        // ::1, [::], 0.0.0.0, BSD socket or NWListener, any SO_REUSEADDR/SO_REUSEPORT) and, while held, every later
        // bind of it fails (BSD: EADDRINUSE on every address and flag set), except a later wildcard NWListener (0.0.0.0,
        // [::]), which binds but never gets loopback connections (the more specific address wins).
        parameters.allowLocalEndpointReuse = true
        let nw = try NWListener(using: parameters)
        let (stopped, empty) = state.withLock { s -> (Bool, Bool) in
            if !s.stopped { s.live.append(nw) }
            return (s.stopped, s.live.isEmpty)
        }
        guard !stopped else {
            nw.cancel()
            // A listener still cancelling closes the forward from its own `.cancelled`.
            if empty { listenerDidClose() }
            throw CancellationError()
        }
        let once = ResumeOnce()
        let wasReady = ReadyMark()
        nw.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            nw.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard once.claim() else { return }
                    wasReady.set()
                    ready.resume()
                case .failed(let error), .waiting(let error):
                    if once.claim() {
                        ready.resume(throwing: BindFailure(listener: nw, error: error))
                    } else if case .failed = state, wasReady.isSet, self?.isLive(nw) == true {
                        // Died after ready: stopped (both listeners), so `PortForwards`/`TabForwarding` replace it
                        // instead of handing out a dead port.
                        self?.stop()
                    }
                case .cancelled:
                    self?.didCancel(nw)
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            nw.start(queue: queue)
        }
        return nw
    }

    /// Cancels `listeners`, detached first unless `keepLive` (the forward's last try: their `.cancelled` closes it).
    private func discard(_ listeners: [NWListener], keepLive: Bool) {
        if !keepLive {
            state.withLock { s in s.live.removeAll { live in listeners.contains { $0 === live } } }
        }
        for listener in listeners { listener.cancel() }
    }

    private func isLive(_ nw: NWListener) -> Bool {
        state.withLock { s in s.live.contains { $0 === nw } }
    }

    /// A live listener reached `.cancelled`: the forward is closed once it was the last one.
    private func didCancel(_ nw: NWListener) {
        let closed = state.withLock { s -> Bool in
            guard s.live.contains(where: { $0 === nw }) else { return false }
            s.live.removeAll { $0 === nw }
            return s.live.isEmpty
        }
        if closed { listenerDidClose() }
    }

    /// Idempotent. With no live listener (none started, or every one already detached) the forward is closed now.
    func stop() {
        let (live, listeners) = state.withLock { s -> ([NWConnection], [NWListener]) in
            s.stopped = true
            defer { s.connections = [:] }
            return (Array(s.connections.values), s.live)
        }
        for listener in listeners { listener.cancel() }
        for connection in live { connection.cancel() }
        if listeners.isEmpty { listenerDidClose() }
    }

    /// Returns once every listener is cancelled (the port accepts on neither family); call after `stop()`.
    func closed() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done = state.withLock { s -> Bool in
                if s.listenerClosed { return true }
                s.closeWaiters.append(continuation)
                return false
            }
            if done { continuation.resume() }
        }
    }

    private func listenerDidClose() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.listenerClosed = true
            defer { s.closeWaiters = [] }
            return s.closeWaiters
        }
        for waiter in waiters { waiter.resume() }
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let stopped = state.withLock { s -> Bool in
            if s.stopped { return true }
            s.connections[id] = connection
            return false
        }
        guard !stopped else {
            connection.cancel()
            return
        }
        Task { [weak self] in
            await self?.serve(connection)
            self?.state.withLock { $0.connections[id] = nil }
        }
    }

    private func serve(_ local: NWConnection) async {
        local.start(queue: queue)
        guard let tunnel = await source() else {
            local.cancel()
            return
        }
        let stream: PortStream
        do {
            stream = try await tunnel.openPort(remotePort)
            state.withLock { $0.refused = false }
        } catch let error as ProtocolError where error.code == .portRefused {
            state.withLock { $0.refused = true }
            local.cancel()
            return
        } catch {
            local.cancel()
            return
        }
        await Self.pump(local, stream)
    }

    /// Both directions until either ends; each side waits for the other's previous step (the credit window rides on it).
    private static func pump(_ local: NWConnection, _ stream: PortStream) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while let data = await receive(local) {
                    do { try await stream.write(data) } catch { break }
                }
                await stream.close()
            }
            group.addTask {
                for await chunk in stream {
                    guard await send(local, chunk) else { break }
                }
                local.cancel()
            }
            await group.next()
            local.cancel()
            await stream.close()
            await group.waitForAll()
        }
    }

    private static func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, error in
                continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
            }
        }
    }

    private static func send(_ connection: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
        }
    }
}
