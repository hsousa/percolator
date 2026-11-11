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
        do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
    }
    return await condition()
}

/// What a scripted daemon can push at the client.
struct HarnessOut: Sendable {
    let transport: LoopbackTransport
    func data(_ id: UInt32, offset: UInt64 = 0, _ bytes: Data) async {
        try? await transport.send(TerminalData(streamID: id, offset: offset, bytes: bytes).frame())
    }
}

/// A `DaemonClient` over loopback frames against a scripted daemon. `onRequest` answers every request after hello
/// (default: accepted) and may push frames through `HarnessOut` before returning the answer (nil: no answer). Records
/// every request and every data frame the client sent.
final class PortHarness: Sendable {
    typealias Handler = @Sendable (UInt64, Request, HarnessOut) async -> Response?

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
    var out: HarnessOut { HarnessOut(transport: serverEnd) }

    static let welcome = Welcome(
        protocolVersion: ProtocolVersion.current, daemonVersion: "t", hostID: HostID(rawValue: "t"),
        snapshot: Snapshot(projects: [], sessions: []), seq: 0
    )

    static func start(_ onRequest: @escaping Handler = { _, _, _ in .accepted }) async throws -> PortHarness {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let log = Locked(Log())
        let out = HarnessOut(transport: serverEnd)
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
