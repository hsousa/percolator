import Foundation
import os
import PercolatorProtocol
import Synchronization

/// A short-lived `codex app-server` the daemon talks to itself (history rebuild, the hand-off mirror, the thread check,
/// the adoption lookup, the catalog probe): spawned through `ManagedProcess` with the provider's launch configuration
/// (the account overlay's `CODEX_HOME` included), `initialize` + `initialized` sent, then plain JSON-RPC requests, each
/// answered under its own id or failed by its timeout. Server requests (none are expected) are refused with
/// `methodNotFound` so Codex never waits; the latest `thread/tokenUsage/updated` is kept, should one come. None of its
/// users resumes the thread (Codex refuses a second writer while another process holds it).
///
/// `run(_:timeout:deadline:registry:_:)` is the only way in for a one-off read (the mirror, which lives longer, opens and
/// closes its own): whatever the body does, returns, or however it is cancelled, the process group is terminated and
/// waited for before it returns, and with a `deadline` every request still pending or made after it fails at once, so a
/// read made of many requests is bounded overall, not only per request.
final class CodexAppServer: Sendable {
    /// How long the process gets to exit on SIGTERM before its group is killed.
    static let terminateGrace: Duration = .seconds(2)

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "codex-app-server")

    /// Receives every notification the server sends (`method`, `params`; `.null` without params), in the order they
    /// arrive and before any later line is handled, so a request answered after a notification has seen its hook call.
    /// Called on the reader's task: must not block. Not called for answers or server requests.
    typealias NotificationHook = @Sendable (_ method: String, _ params: JSONValue) -> Void

    let process: ManagedProcess
    private let channel: ControlChannel
    private let timeout: Duration
    private let onNotification: NotificationHook?
    private let contextTokens = Mutex<Int?>(nil)
    private let reader = Mutex<Task<Void, Never>?>(nil)
    /// Set once the process's output ended (it exited or closed stdout), before its pending requests fail.
    private let ended = Mutex(false)
    /// Set by `expire()`: `run`'s deadline passed.
    private let expired = Mutex(false)

    private init(process: ManagedProcess, timeout: Duration, clock: any Clock<Duration>, onNotification: NotificationHook?) {
        self.process = process
        self.timeout = timeout
        self.onNotification = onNotification
        channel = ControlChannel(timeout: timeout, clock: clock)
    }

    /// Starts the app-server from `configuration`, initializes it and runs `body` with it; nil when it can't start or
    /// doesn't answer `initialize` (the body then never runs). `deadline` (from the spawn): past it, every request fails
    /// at once (`expire()`), so the body ends with what it read. The process is always gone when this returns. `clock` times
    /// the deadline and each request's timeout (tests drive it); the terminate grace stays on real time.
    static func run<T: Sendable>(
        _ configuration: ProcessConfiguration, timeout: Duration, deadline: Duration? = nil, registry: ProcessGroupRegistry,
        clock: any Clock<Duration> = ContinuousClock(), onNotification: NotificationHook? = nil, _ body: (CodexAppServer) async -> T?
    ) async -> T? {
        let expiry = Expiry()
        let watchdog = deadline.map { deadline in
            Task {
                do { try await clock.sleep(for: deadline) } catch { return }
                expiry.fired.withLock { $0 = true }
                await expiry.server.withLock { $0 }?.expire()
            }
        }
        defer { watchdog?.cancel() }
        guard let server = await open(
            configuration, timeout: timeout, registry: registry, clock: clock, onNotification: onNotification, expiry: expiry
        ) else { return nil }
        let result = await body(server)
        await server.close()
        return result
    }

    /// Starts the app-server and initializes it; nil (and nothing left running) when it can't start or doesn't answer.
    /// The caller owns the server and must `close()` it.
    static func open(
        _ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry, onNotification: NotificationHook? = nil
    ) async -> CodexAppServer? {
        await open(configuration, timeout: timeout, registry: registry, clock: ContinuousClock(), onNotification: onNotification, expiry: nil)
    }

    /// `open`, handing the server to `expiry` (`run`'s watchdog) before `initialize`, so a deadline covers it too.
    private static func open(
        _ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry, clock: any Clock<Duration>,
        onNotification: NotificationHook?, expiry: Expiry?
    ) async -> CodexAppServer? {
        guard !Task.isCancelled,
              let server = await start(configuration, timeout: timeout, registry: registry, clock: clock, onNotification: onNotification)
        else { return nil }
        if let expiry {
            expiry.server.withLock { $0 = server }
            // A deadline that passed while it was spawning.
            if expiry.fired.withLock({ $0 }) { await server.expire() }
        }
        guard await server.initialize() else {
            await server.close()
            return nil
        }
        return server
    }

    /// Where `run`'s watchdog finds the server once it is spawned.
    private final class Expiry: Sendable {
        let server = Mutex<CodexAppServer?>(nil)
        let fired = Mutex(false)
    }

    /// Spawns the process and starts reading its output; nil when it can't be spawned.
    private static func start(
        _ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry, clock: any Clock<Duration>,
        onNotification: NotificationHook?
    ) async -> CodexAppServer? {
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, registry: registry)
        } catch {
            logger.info("Couldn't start \(configuration.executable.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        let server = CodexAppServer(process: process, timeout: timeout, clock: clock, onNotification: onNotification)
        server.startReading()
        return server
    }

    private func startReading() {
        let task = Task { [process, channel, weak self] in
            for await output in process.output {
                guard case .line(let line) = output else { continue }
                await self?.handle(line)
            }
            self?.ended.withLock { $0 = true }
            await channel.failAll("Codex exited")
        }
        reader.withLock { $0 = task }
    }

    private func handle(_ line: Data) async {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line), message.objectValue != nil else { return }
        let id = message["id"].flatMap { $0 == .null ? nil : $0 }
        if id == nil, let method = message["method"]?.stringValue { onNotification?(method, message["params"] ?? .null) }
        switch (message["method"]?.stringValue, id) {
        case let (method?, id?):
            // A server request: nothing here handles one, so Codex is told at once rather than left waiting.
            try? process.write(CodexWire.error(id: id, code: CodexWire.methodNotFound, message: "Percolator doesn't handle \(method) here"))
        case ("thread/tokenUsage/updated"?, nil):
            if let used = message["params"]?["tokenUsage"]?["last"]?["totalTokens"]?.intValue { contextTokens.withLock { $0 = used } }
        case let (nil, id?):
            guard let requestID = id.stringValue else { return }
            if let error = message["error"] {
                let text = error["message"]?.stringValue ?? "Codex refused the request"
                await channel.resolve(requestID, .failure(ProviderFailure(message: text, refused: true)))
            } else {
                await channel.resolve(requestID, .success(message["result"] ?? .null))
            }
        default:
            return
        }
    }

    /// `initialize` (the client named as on an agent's launch), then `initialized`.
    private func initialize() async -> Bool {
        let clientInfo: JSONValue = .object([
            "name": .string("percolator"), "title": .string("Percolator"), "version": .string(PercolatorCoreVersion.current),
        ])
        guard case .success = await send(CodexWire.initialize, params: ["clientInfo": clientInfo]) else { return false }
        do {
            try process.write(CodexWire.notification(method: CodexWire.initialized))
            return true
        } catch {
            return false
        }
    }

    /// Sends one request and waits for its answer (`timeout` nil: the server's).
    func send(_ method: String, params: [String: JSONValue], timeout: Duration? = nil) async -> ControlChannel.Outcome {
        let id = await channel.newRequestID()
        do {
            try process.write(CodexWire.request(id: id, method: method, params: params))
        } catch {
            return .failure(ProviderFailure(message: "Couldn't write \(method): \(error)"))
        }
        return await channel.await(id, timeout: timeout)
    }

    /// The answer's result, nil for an error, a timeout or a process that went.
    func request(_ method: String, params: [String: JSONValue], timeout: Duration? = nil) async -> JSONValue? {
        switch await send(method, params: params, timeout: timeout) {
        case .success(let result): return result
        case .failure(let failure):
            Self.logger.info("\(method, privacy: .public) got no answer: \(failure.message, privacy: .public)")
            return nil
        }
    }

    /// Whether the process's output has ended (it exited): a request that failed after this failed because Codex went.
    var hasExited: Bool { ended.withLock { $0 } }

    /// Whether `run`'s deadline passed (`expire()`).
    var hasExpired: Bool { expired.withLock { $0 } }

    /// The deadline passed: every pending and later request fails at once (the process is left to `close()`).
    func expire() async {
        expired.withLock { $0 = true }
        await channel.failAll("deadline passed")
    }

    /// The context the last `thread/tokenUsage/updated` reported (`last.totalTokens`), if one came.
    var lastContextTokens: Int? { contextTokens.withLock { $0 } }

    /// Closes stdin, terminates the process group and waits for it; the reader ends with the output.
    func close() async {
        process.closeInput()
        await process.terminate(grace: Self.terminateGrace)
        await channel.failAll("closed")
        reader.withLock { $0 }?.cancel()
    }
}
