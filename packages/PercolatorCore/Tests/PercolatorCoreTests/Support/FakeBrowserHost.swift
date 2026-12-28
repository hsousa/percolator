import Foundation
import Synchronization

@testable import PercolatorCore

/// Scripted browser host for `BrowserHostClient` tests (#322). Every `launch()` makes a `FakeBrowserConnection` (index
/// 1, 2, …). By default it emits `ready{version,build}` at once and answers every request `ok` with an empty result.
final class FakeBrowserHost: BrowserHostLaunching, Sendable {
    struct Received: Sendable, Equatable {
        var launch: Int
        var request: BrowserHostRequest
    }

    struct Override: Sendable {
        var ok: Bool
        var code: String?
        var message: String?
        var result: [String: String]?
    }

    struct Termination: Sendable, Equatable {
        var launch: Int
        var killAfter: Duration
    }

    struct LaunchFailure: Error {}

    private struct State {
        var version = "156.0.0"
        var build = "build-1"
        var readyDelay: Duration?
        var neverReady = false
        var failLaunches = 0
        var launchError: (any Error)?
        var launchAttempts = 0
        var overrides: [String: Override] = [:]
        var refusedTabs: [String: Override] = [:]
        var hung: Set<String> = []
        var stalled: Set<String> = []
        var onStallCancel: (@Sendable (FakeBrowserConnection) -> Void)?
        var zombie = false
        var received: [Received] = []
        var log: [String] = []
        var terminations: [Termination] = []
        var connections: [FakeBrowserConnection] = []
        var mediaFactory: @Sendable () throws -> any BrowserHostMediaConnection = {
            throw BrowserHostError.unavailable("no media channel")
        }
        var medias: [FakeHostMedia] = []
        /// `openMedia()` calls, per launch index.
        var mediaOpens: [Int] = []
    }

    private let state = Mutex(State())

    // MARK: Script

    func setBuild(_ build: String) { state.withLock { $0.build = build } }
    func setReadyDelay(_ delay: Duration?) { state.withLock { $0.readyDelay = delay } }
    func setNeverReady(_ never: Bool) { state.withLock { $0.neverReady = never } }
    /// The next `count` launches throw.
    /// The next `count` launches throw `error` (default `LaunchFailure`, i.e. any failure the launcher can't name).
    func failNextLaunch(_ count: Int = 1, with error: (any Error)? = nil) {
        state.withLock {
            $0.failLaunches = count
            $0.launchError = error
        }
    }
    /// Every `launch()` call, failed ones included.
    var launchAttempts: Int { state.withLock { $0.launchAttempts } }
    /// Every `op` request answers this way from now on (`result` = the reply's result map, e.g. a scripted `cdp` answer).
    func reply(for op: String, ok: Bool, code: String? = nil, message: String? = nil, result: [String: String]? = nil) {
        state.withLock { $0.overrides[op] = Override(ok: ok, code: code, message: message, result: result) }
    }
    /// `tab.create` of tab `id` answers `ok:false` with `code`/`message` (wins over `reply(for:)`).
    func refuseTabCreate(_ id: String, code: String, message: String = "") {
        state.withLock { $0.refusedTabs[id] = Override(ok: false, code: code, message: message) }
    }
    func allowTabCreate(_ id: String) { state.withLock { _ = $0.refusedTabs.removeValue(forKey: id) } }
    func hang(_ op: String) { state.withLock { _ = $0.hung.insert(op) } }
    func unhang(_ op: String) { state.withLock { _ = $0.hung.remove(op) } }
    /// `write` of `op` never returns until cancelled or the connection ends (a host that stopped reading its socket).
    func stallWrites(_ op: String) { state.withLock { _ = $0.stalled.insert(op) } }
    fileprivate func isStalled(_ op: String) -> Bool { state.withLock { $0.stalled.contains(op) } }
    /// Runs inside the `cancel()` of a stalled write: neither the canceller nor the write goes on until it returns.
    func onStalledWriteCancelled(_ body: @escaping @Sendable (FakeBrowserConnection) -> Void) {
        state.withLock { $0.onStallCancel = body }
    }
    fileprivate func stalledWriteCancelled(_ connection: FakeBrowserConnection) {
        state.withLock { $0.onStallCancel }?(connection)
    }
    /// `terminate` records but keeps `incoming` open (a host that ignores SIGTERM for a while).
    func setZombieOnTerminate(_ zombie: Bool) { state.withLock { $0.zombie = zombie } }

    /// What a connection's `openMedia()` returns (default: throws `.unavailable("no media channel")`).
    var mediaFactory: @Sendable () throws -> any BrowserHostMediaConnection {
        get { state.withLock { $0.mediaFactory } }
        set { state.withLock { $0.mediaFactory = newValue } }
    }
    /// Every `openMedia()` makes a fresh `FakeHostMedia`, recorded in `medias`.
    func useFakeMedia() {
        mediaFactory = { [weak self] in
            let media = FakeHostMedia()
            self?.state.withLock { $0.medias.append(media) }
            return media
        }
    }

    // MARK: Drive

    /// The newest connection's process dies: its `incoming` finishes.
    func crash() { connection()?.finish() }
    func emit(_ event: BrowserHostEvent, launch: Int? = nil) {
        guard let line = try? JSONEncoder().encode(event) else { return }
        connection(launch)?.yield(line)
    }
    func emitRaw(_ line: Data, launch: Int? = nil) { connection(launch)?.yield(line) }
    func sendReply(_ reply: BrowserHostReply, launch: Int? = nil) {
        guard let line = try? JSONEncoder().encode(reply) else { return }
        connection(launch)?.yield(line)
    }

    // MARK: Observe

    var launchCount: Int { state.withLock { $0.connections.count } }
    var received: [Received] { state.withLock { $0.received } }
    var requests: [BrowserHostRequest] { received.map(\.request) }
    func requests(op: String) -> [BrowserHostRequest] { requests.filter { $0.op == op } }
    /// "launch#n", "ready#n", "<op>#n" in the order they happened.
    var log: [String] { state.withLock { $0.log } }
    var terminations: [Termination] { state.withLock { $0.terminations } }
    var medias: [FakeHostMedia] { state.withLock { $0.medias } }
    var mediaOpens: [Int] { state.withLock { $0.mediaOpens } }
    /// Launch indices in the order they were terminated.
    var terminateOrder: [Int] { terminations.map(\.launch) }

    // MARK: BrowserHostLaunching

    func launch() async throws -> any BrowserHostConnection {
        let (connection, ready, delay) = try state.withLock { state -> (FakeBrowserConnection, BrowserHostEvent?, Duration?) in
            state.launchAttempts += 1
            if state.failLaunches > 0 {
                state.failLaunches -= 1
                throw state.launchError ?? LaunchFailure()
            }
            let connection = FakeBrowserConnection(index: state.connections.count + 1, host: self)
            state.connections.append(connection)
            state.log.append("launch#\(connection.index)")
            let ready = state.neverReady ? nil : BrowserHostEvent(event: BrowserHostEventName.ready,
                                                                  data: ["version": state.version, "build": state.build])
            return (connection, ready, state.readyDelay)
        }
        if let ready {
            if let delay {
                Task {
                    try? await Task.sleep(for: delay)
                    self.emitReady(ready, on: connection)
                }
            } else {
                emitReady(ready, on: connection)
            }
        }
        return connection
    }

    private func emitReady(_ ready: BrowserHostEvent, on connection: FakeBrowserConnection) {
        state.withLock { $0.log.append("ready#\(connection.index)") }
        guard let line = try? JSONEncoder().encode(ready) else { return }
        connection.yield(line)
    }

    private func connection(_ launch: Int? = nil) -> FakeBrowserConnection? {
        state.withLock { state in
            guard let launch else { return state.connections.last }
            return state.connections.first { $0.index == launch }
        }
    }

    /// The scripted answer to `request` (nil = hang).
    fileprivate func handle(_ request: BrowserHostRequest, launch: Int) -> BrowserHostReply? {
        state.withLock { state in
            state.received.append(Received(launch: launch, request: request))
            state.log.append("\(request.op)#\(launch)")
            if state.hung.contains(request.op) { return nil }
            if request.op == BrowserHostOp.tabCreate, let id = request.args["id"], let refusal = state.refusedTabs[id] {
                return BrowserHostReply(id: request.id, ok: false, code: refusal.code, message: refusal.message)
            }
            if let override = state.overrides[request.op] {
                return BrowserHostReply(id: request.id, ok: override.ok, code: override.code, message: override.message,
                                        result: override.result)
            }
            return BrowserHostReply(id: request.id, ok: true, result: [:])
        }
    }

    fileprivate func openMedia(launch: Int) throws -> any BrowserHostMediaConnection {
        let factory = state.withLock { state in
            state.mediaOpens.append(launch)
            return state.mediaFactory
        }
        return try factory()
    }

    /// Records the termination; true when `incoming` should finish.
    fileprivate func terminated(_ launch: Int, killAfter: Duration) -> Bool {
        state.withLock { state in
            state.terminations.append(Termination(launch: launch, killAfter: killAfter))
            return !state.zombie
        }
    }
}

final class FakeBrowserConnection: BrowserHostConnection {
    struct Closed: Error {}

    let index: Int
    let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let host: FakeBrowserHost
    private let closed = Mutex(false)

    init(index: Int, host: FakeBrowserHost) {
        self.index = index
        self.host = host
        (incoming, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
    }

    func yield(_ line: Data) { continuation.yield(line) }

    func finish() {
        closed.withLock { $0 = true }
        continuation.finish()
    }

    func write(_ line: Data) async throws {
        if closed.withLock({ $0 }) { throw Closed() }
        let body = line.last == UInt8(ascii: "\n") ? line.dropLast() : line[...]
        let request = try JSONDecoder().decode(BrowserHostRequest.self, from: Data(body))
        if host.isStalled(request.op) {
            try await withTaskCancellationHandler {
                while !closed.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            } onCancel: {
                host.stalledWriteCancelled(self)
            }
            throw Closed()
        }
        guard let reply = host.handle(request, launch: index) else { return }
        yield(try JSONEncoder().encode(reply))
    }

    func openMedia() async throws -> any BrowserHostMediaConnection {
        if closed.withLock({ $0 }) { throw BrowserHostError.unavailable("host gone") }
        return try host.openMedia(launch: index)
    }

    func terminate(killAfter: Duration) async {
        if host.terminated(index, killAfter: killAfter) { finish() }
    }
}
