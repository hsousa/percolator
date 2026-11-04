import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorClient

/// A lock around a value, shareable by `@Sendable` closures (a bare `Mutex` can't be captured).
final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    func withLock<R: Sendable>(_ body: (inout Value) -> R) -> R { mutex.withLock { body(&$0) } }
}

/// Lets waiters through once opened (waiters before and after `open()` pass); idempotent.
final class OpenGate: Sendable {
    private struct State {
        var isOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let pass = state.withLock { s -> Bool in
                if s.isOpen { return true }
                s.waiters.append(continuation)
                return false
            }
            if pass { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.isOpen = true
            defer { s.waiters = [] }
            return s.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

/// Polls `condition` (up to ~10 s).
func pollUntil(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Starts a reader that calls `next()` once and waits until it is suspended in it. The returned box holds what `next()`
/// returned (empty while still parked), so a test bounds the wait itself with `pollUntil`.
func parkReader(on stream: PortStream) async -> Locked<[Data?]> {
    let results = Locked<[Data?]>([])
    Task {
        var iterator = stream.makeAsyncIterator()
        let chunk = await iterator.next()
        results.withLock { $0.append(chunk) }
    }
    _ = await pollUntil { stream.hasParkedReader }
    return results
}

/// What a scripted daemon can push at the client.
struct PortWireOut: Sendable {
    let transport: LoopbackTransport
    func data(_ id: UInt32, offset: UInt64 = 0, _ bytes: Data) async {
        try? await transport.send(TerminalData(streamID: id, offset: offset, bytes: bytes).frame())
    }
    func closed(_ id: UInt32, _ reason: PortCloseReason) async {
        try? await transport.send(Envelope.portClosed(PortClosed(streamID: id, reason: reason)).frame())
    }
}

/// A `DaemonClient` over loopback frames against a scripted daemon. `onRequest` answers every request after hello
/// (default: `port.open` -> stream `0x8000_0001`, anything else -> accepted) and may push frames through `PortWireOut`
/// before returning the answer (nil: no answer). Records every request and every data frame the client sent.
final class PortHarness: Sendable {
    typealias Handler = @Sendable (UInt64, Request, PortWireOut) async -> Response?

    private struct Log {
        var requests: [Request] = []
        var data: [TerminalData] = []
    }

    let client: DaemonClient
    let serverEnd: LoopbackTransport
    private let log: Locked<Log>
    private let reader: Task<Void, Never>

    var requests: [Request] { log.withLock { $0.requests } }
    var data: [TerminalData] { log.withLock { $0.data } }
    var upstreamBytes: Int { log.withLock { $0.data.reduce(0) { $0 + $1.bytes.count } } }
    var out: PortWireOut { PortWireOut(transport: serverEnd) }

    static let welcome = Welcome(
        protocolVersion: ProtocolVersion.current, daemonVersion: "t", hostID: HostID(rawValue: "t"),
        snapshot: Snapshot(projects: [], sessions: []), seq: 0
    )

    static func start(_ onRequest: @escaping Handler = { _, request, _ in
        if case .portOpen = request { return .portOpened(PortOpened(streamID: 0x8000_0001)) }
        return .accepted
    }) async throws -> PortHarness {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let log = Locked(Log())
        let out = PortWireOut(transport: serverEnd)
        let reader = Task {
            do {
                for try await frame in serverEnd.frames {
                    if let data = TerminalData(frame: frame) {
                        log.withLock { $0.data.append(data) }
                        continue
                    }
                    guard case .request(let id, let request)? = try? Envelope(frame: frame) else { continue }
                    if case .hello = request {
                        try? await serverEnd.send(Envelope.response(id: id, .welcome(Self.welcome)).frame())
                        continue
                    }
                    log.withLock { $0.requests.append(request) }
                    if let response = await onRequest(id, request, out) {
                        try? await serverEnd.send(Envelope.response(id: id, response).frame())
                    }
                }
            } catch {}
        }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        return PortHarness(client: client, serverEnd: serverEnd, log: log, reader: reader)
    }

    private init(client: DaemonClient, serverEnd: LoopbackTransport, log: Locked<Log>, reader: Task<Void, Never>) {
        self.client = client
        self.serverEnd = serverEnd
        self.log = log
        self.reader = reader
    }

    func stop() async {
        await client.close()
        serverEnd.cancel()
        reader.cancel()
    }
}
