import Foundation
import PercolatorProtocol

/// Reply budget per worker op. The worker handles ONE request at a time (serial loop), so a slow op delays every request
/// behind it; each budget must cover the worker's own worst case for that op (`SimWorkerClientTests` pins them against
/// the kit's constants) so the client never gives up on work the worker is still legitimately doing.
struct SimWorkerTimeouts: Sendable, Equatable {
    /// touch/button/rotate/orientationSet/frame and anything unlisted.
    var standard: Duration = .seconds(30)
    /// Kit `WorkerHello.worstCase` 50 s: one `xcode-select -p` (10 s) + the AX helper's three `xcrun --show-sdk-*` probes
    /// (10 s each) + one bounded fold look (10 s); plus dlopen and the frameworks' own first calls.
    var hello: Duration = .seconds(90)
    /// axSet/axGet/axStatus on a cold cache: helper compile (120 s) + `simctl spawn` (30 s).
    var axSettings: Duration = .seconds(180)
    /// `uiTree`: the worker's walk (10 s) + one last AX request (2 s), with room for a slow device lookup.
    var uiTree: Duration = .seconds(30)
    /// `text`: the worker's deadline 5 s + 25 ms × strokes (1000 characters + 100 keys = 32.5 s).
    var text: Duration = .seconds(45)
    /// `fold` (`FoldOp.worstCase` 41 s: foldable look 10 s, eased sweep 10 s, one stalled send 5 s, settle 6 s + a look 10 s).
    var fold: Duration = .seconds(60)

    /// `frame {timeoutMs}` is clamped to this, below `standard`, so the worker answers "frame timed out" first.
    static let maxFrameTimeoutMs = 25_000

    func duration(for op: String) -> Duration {
        switch op {
        case "hello": hello
        case "axSet", "axGet", "axStatus": axSettings
        case "uiTree": uiTree
        case "text": text
        case "fold": fold
        default: standard
        }
    }

    /// `request` as sent: a `frame` `timeoutMs` above `maxFrameTimeoutMs` is lowered to it (non-numbers are left for the
    /// worker to refuse).
    static func prepared(_ request: SimWorkerRequest) -> SimWorkerRequest {
        guard request.op == "frame", let raw = request.args["timeoutMs"], !raw.isEmpty,
              raw.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
              (Int(raw) ?? .max) > maxFrameTimeoutMs else { return request }
        var request = request
        request.args["timeoutMs"] = String(maxFrameTimeoutMs)
        return request
    }
}

/// Supervises one `percolator-sim-worker` child: NDJSON requests on its stdin, replies on its stdout.
///
/// Crash policy: the first crash allows one automatic relaunch; a second crash without 60 s (`healthyUptime`) of healthy
/// uptime in between trips the fuse (`workerFuse`) until `recover()`. A request in flight when the child dies fails with
/// `simulatorUnavailable` ("crashed"). Relaunch is lazy: after a crash the status is `.restarting` and the next `send`
/// waits out `restartDelay` (measured from the crash) and then launches; nothing runs in the background, so a `send`
/// can't race a timer-driven relaunch.
///
/// `stop()` is final: it sets `closed`, after which every `send` throws `simulatorUnavailable` and nothing relaunches
/// (including a `send` that was waiting out the restart delay); `recover()` never reopens it.
///
/// Stdout lines without an `id` are events (`SimWorking.setEventHandler`), not replies.
///
/// Concurrent sends are not ordered on the pipe: each write runs in its own task off the actor, so two requests sent
/// back to back may reach the child in either order. Replies are matched by `id`, so callers must not rely on order.
///
/// Every launch gets a `generation`; a reader task from an earlier child carries its old generation and is ignored.
///
/// Wedge recovery: a hung CoreSimulator call blocks the worker's capture queue or HID transport while the process stays
/// alive and keeps reading stdin. `wedgeLimit` consecutive wedge signals for one op (a request timeout that was not queued
/// behind a still-pending earlier request, or an ok:false "framebuffer busy" / "hid timed out" reply) terminate the
/// child; its exit takes the crash path (relaunch once, then the fuse). An ok reply of that op resets its count.
///
/// A cancelled `send` may still reach the worker and run: its write is already in flight.
actor SimWorkerClient: SimWorking {
    static let wedgeLimit = 3
    /// Worker replies that mean "the device side is stuck", not "this request was bad".
    static let wedgeMessages: Set<String> = ["framebuffer busy", "hid timed out"]

    private let executable: URL
    private let udid: String
    private let restartDelay: Duration
    private let healthyUptime: Duration
    private let timeoutPolicy: SimWorkerTimeouts
    private let writeTimeout: Duration
    /// The child's environment: empty in production (tests point the helper cache at a temp dir).
    private let environment: [String: String]
    /// Times request timeouts, the relaunch delay and `healthyUptime` (the pipe write deadline stays on real time).
    private let clock: any Clock<Duration>
    private var timeouts: [Int: Task<Void, Never>] = [:]
    private var process: ManagedProcess?
    private(set) var generation = 0
    private var reader: Task<Void, Never>?
    private var budgetReset: Task<Void, Never>?
    private var pending: [Int: CheckedContinuation<SimWorkerReply, Error>] = [:]
    /// Op name of each pending request, for wedge accounting.
    private var pendingOps: [Int: String] = [:]
    /// Consecutive wedge signals per op for the current launch.
    private var wedgeStrikes: [String: Int] = [:]
    private var nextID = 1
    private var restartUsed = false
    /// Time since the last crash on `clock` (nil: no relaunch wait pending).
    private var sinceCrash: (@Sendable () -> Duration)?
    private var state: SimWorkerStatus = .stopped
    private var cachedCapabilities: Set<String>?
    /// The same hello's `reason.*` keys (prefix stripped); cleared with `cachedCapabilities`.
    private var cachedReasons: [String: String]?
    private var closed = false
    private var eventHandler: (@Sendable (SimWorkerEvent) -> Void)?

    init(executable: URL, udid: String, restartDelay: Duration = .seconds(1), healthyUptime: Duration = .seconds(60),
         timeouts: SimWorkerTimeouts = SimWorkerTimeouts(), writeTimeout: Duration = .seconds(5),
         environment: [String: String] = [:], clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        timeoutPolicy = timeouts
        self.environment = environment
        self.writeTimeout = writeTimeout
        self.executable = executable
        self.udid = udid
        self.restartDelay = restartDelay
        self.healthyUptime = healthyUptime
    }

    var status: SimWorkerStatus { state }

    func capabilities() async throws -> Set<String> {
        if let cachedCapabilities { return cachedCapabilities }
        let reply = try await send(SimWorkerRequest(op: "hello", args: [:]))
        let caps = Set((reply.result?["capabilities"] ?? "").split(separator: ",").map(String.init))
        cachedCapabilities = caps
        cachedReasons = Self.reasons(in: reply.result ?? [:])
        return caps
    }

    /// Drops the cached hello (no I/O, child kept): the next `capabilities()` asks the worker again.
    func invalidateCapabilities() async {
        cachedCapabilities = nil
        cachedReasons = nil
    }

    /// `async` like the requirement: a sync overload would lose to `SimWorking`'s default (`[:]`) at concrete call sites.
    func helloReasons() async -> [String: String] { cachedReasons ?? [:] }

    /// `reason.<capability>` keys of a hello result, prefix stripped (empty names dropped).
    private static func reasons(in result: [String: String]) -> [String: String] {
        let prefix = "reason."
        var reasons: [String: String] = [:]
        for (key, value) in result where key.hasPrefix(prefix) && key.count > prefix.count {
            reasons[String(key.dropFirst(prefix.count))] = value
        }
        return reasons
    }

    private static var stoppedError: ProtocolError {
        ProtocolError(code: .simulatorUnavailable, message: "The simulator worker was stopped")
    }

    func send(_ request: SimWorkerRequest) async throws -> SimWorkerReply {
        if closed { throw Self.stoppedError }
        if Task.isCancelled { throw CancellationError() } // never launch a child for a caller that is already gone
        try await ensureRunning()
        guard let process else { throw ProtocolError(code: .simulatorUnavailable, message: "Simulator worker isn't running") }
        var request = SimWorkerTimeouts.prepared(request)
        request.id = nextID
        nextID += 1
        request.udid = udid
        var line = try JSONEncoder().encode(request)
        line.append(0x0A)
        let id = request.id
        let timeout = timeoutPolicy.duration(for: request.op)
        let op = request.op
        let deadline = ContinuousClock.now.advanced(by: writeTimeout)
        let payload = line
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SimWorkerReply, Error>) in
                // Registered before the write so a reply or crash can't slip between; whoever removes the entry resumes it.
                pending[id] = continuation
                pendingOps[id] = op
                let clock = clock
                timeouts[id] = Task { [weak self] in
                    guard (try? await clock.sleep(for: timeout)) != nil else { return }
                    await self?.expire(id)
                }
                if Task.isCancelled {
                    cancelPending(id)
                    return
                }
                Task { [weak self] in
                    do {
                        try await Self.write(process, payload, deadline: deadline)
                    } catch {
                        await self?.writeFailed(id, error: error, process: process)
                    }
                }
            }
        } onCancel: {
            Task { await self.cancelPending(id) }
        }
    }

    /// Runs the (possibly blocking) pipe write off the actor so `status`, `stop` and replies stay serviceable.
    @concurrent private static func write(_ process: ManagedProcess, _ data: Data, deadline: ContinuousClock.Instant) async throws {
        try process.write(data, deadline: deadline)
    }

    /// Number of requests awaiting a reply (test seam).
    var pendingCount: Int { pending.count }

    /// Number of armed request timeouts (test seam); always equals `pendingCount` once settled.
    var timeoutCount: Int { timeouts.count }

    /// Whether the one automatic relaunch is spent (test seam): cleared by `healthyUptime` of uptime, `stop` or `recover`.
    var restartSpent: Bool { restartUsed }

    private func removePending(_ id: Int) -> CheckedContinuation<SimWorkerReply, Error>? {
        timeouts.removeValue(forKey: id)?.cancel()
        pendingOps[id] = nil
        return pending.removeValue(forKey: id)
    }

    private func cancelPending(_ id: Int) {
        removePending(id)?.resume(throwing: CancellationError())
    }

    /// A request whose budget ran out. It counts as a wedge signal only when nothing sent before it is still pending: the
    /// worker is serial, so a request queued behind a slow earlier one (a cold axSet compile) timing out is not a wedge.
    private func expire(_ id: Int) {
        let op = pendingOps[id]
        let queuedBehindEarlier = pending.keys.contains { $0 < id }
        guard let continuation = removePending(id) else { return }
        continuation.resume(throwing: ProtocolError(code: .simulatorUnavailable, message: "Simulator worker timed out"))
        if let op, !queuedBehindEarlier { strike(op) }
    }

    private func strike(_ op: String) {
        let count = wedgeStrikes[op, default: 0] + 1
        wedgeStrikes[op] = count
        guard count >= Self.wedgeLimit, let wedged = process else { return }
        wedgeStrikes.removeAll()
        // Its output ends → `childEnded` → crash path (fails the rest, relaunch once, then the fuse).
        Task { await wedged.terminate() }
    }

    private func writeFailed(_ id: Int, error: Error, process failed: ManagedProcess) {
        removePending(id)?.resume(throwing: ProtocolError(code: .simulatorUnavailable, message: "Simulator worker write failed"))
        // A stuck pipe means the child isn't reading: kill it so the crash path fails the rest.
        if let error = error as? ManagedProcessError, error == .writeTimedOut {
            Task { await failed.terminate() }
        }
    }

    /// Idempotent and final: fails in-flight requests, kills the child, and refuses every later `send`. A tripped fuse stays
    /// tripped (`recover()` clears it).
    func stop() async {
        closed = true
        generation += 1
        reader?.cancel()
        reader = nil
        budgetReset?.cancel()
        budgetReset = nil
        let stopping = process
        process = nil
        cachedCapabilities = nil
        cachedReasons = nil
        sinceCrash = nil
        if state != .fused { state = .stopped; restartUsed = false }
        failPending(ProtocolError(code: .simulatorUnavailable, message: "Simulator worker stopped"))
        if let stopping { await stopping.terminate() }
    }

    /// Clears the fuse; the next `send` relaunches.
    func recover() {
        guard state == .fused else { return }
        state = .stopped
        restartUsed = false
        sinceCrash = nil
    }

    private func ensureRunning() async throws {
        while true {
            if closed { throw Self.stoppedError }
            switch state {
            case .fused:
                throw ProtocolError(code: .workerFuse, message: "The simulator worker stopped after repeated crashes")
            case .running:
                if process != nil { return }
                state = .stopped
            case .restarting:
                if let sinceCrash, case let remaining = restartDelay - sinceCrash(), remaining > .zero {
                    try await clock.sleep(for: remaining)
                }
                // The actor may have run stop/recover/another send during the sleep: re-evaluate.
                if state == .restarting { try launch() }
            case .stopped:
                try launch()
            }
        }
    }

    private func launch() throws {
        let configuration = ProcessConfiguration(executable: executable, arguments: [udid], environment: environment,
                                                 currentDirectory: URL(filePath: "/"))
        let launched: ManagedProcess
        do {
            launched = try ManagedProcess.launch(configuration, maxLineLength: 32 << 20, outputHighWater: 64 << 20)
        } catch {
            registerCrash()
            throw ProtocolError(code: .simulatorUnavailable, message: "Simulator worker failed to launch")
        }
        generation += 1
        let mine = generation
        process = launched
        state = .running
        sinceCrash = nil
        wedgeStrikes.removeAll()
        reader = Task { [weak self] in
            for await output in launched.output {
                guard case let .line(data) = output, let line = SimWorkerLine.decode(data) else { continue }
                switch line {
                case .reply(let reply): await self?.deliver(reply, generation: mine)
                case .event(let event): await self?.deliverEvent(event, generation: mine)
                }
            }
            await self?.childEnded(generation: mine)
        }
        budgetReset?.cancel()
        let uptime = healthyUptime
        let clock = clock
        budgetReset = Task { [weak self] in
            guard (try? await clock.sleep(for: uptime)) != nil else { return }
            await self?.resetRestartBudget(generation: mine)
        }
    }

    func setEventHandler(_ handler: (@Sendable (SimWorkerEvent) -> Void)?) async { eventHandler = handler }

    /// An unsolicited worker line of the CURRENT child, handed over in arrival order (the reader is sequential and the
    /// handler is synchronous). An earlier child's, or one after `stop()`, is dropped.
    /// Internal so tests can hand it a late or old-generation event deterministically.
    func deliverEvent(_ event: SimWorkerEvent, generation: Int) {
        guard generation == self.generation, !closed else { return }
        eventHandler?(event)
    }

    private func deliver(_ reply: SimWorkerReply, generation: Int) {
        guard generation == self.generation else { return }
        let op = pendingOps[reply.id]
        guard let continuation = removePending(reply.id) else { return }
        continuation.resume(returning: reply)
        guard let op else { return }
        if reply.ok {
            wedgeStrikes[op] = nil
        } else if let message = reply.message, Self.wedgeMessages.contains(message) {
            strike(op)
        }
    }

    private func resetRestartBudget(generation: Int) {
        if generation == self.generation, state == .running { restartUsed = false }
    }

    private func childEnded(generation: Int) {
        guard generation == self.generation, state == .running else { return }
        process = nil
        reader = nil
        budgetReset?.cancel()
        budgetReset = nil
        cachedCapabilities = nil
        cachedReasons = nil
        failPending(ProtocolError(code: .simulatorUnavailable, message: "Simulator worker crashed"))
        registerCrash()
    }

    /// Time elapsed on `clock` since this call.
    private static func stopwatch<C: Clock<Duration>>(_ clock: C) -> @Sendable () -> Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    /// A crash or failed launch: first spends the one relaunch, second trips the fuse.
    private func registerCrash() {
        if restartUsed {
            state = .fused
        } else {
            restartUsed = true
            state = .restarting
            let clock = clock
            sinceCrash = Self.stopwatch(clock)
        }
    }

    private func failPending(_ error: ProtocolError) {
        let continuations = pending.values
        pending.removeAll()
        pendingOps.removeAll()
        for task in timeouts.values { task.cancel() }
        timeouts.removeAll()
        for continuation in continuations { continuation.resume(throwing: error) }
    }
}
