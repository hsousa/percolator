import Foundation
import PercolatorProtocol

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
/// Every launch gets a `generation`; a reader task from an earlier child carries its old generation and is ignored.
actor SimWorkerClient: SimWorking {
    private let executable: URL
    private let udid: String
    private let restartDelay: Duration
    private let healthyUptime: Duration
    private var process: ManagedProcess?
    private var generation = 0
    private var reader: Task<Void, Never>?
    private var budgetReset: Task<Void, Never>?
    private var pending: [Int: CheckedContinuation<SimWorkerReply, Error>] = [:]
    private var nextID = 1
    private var restartUsed = false
    private var restartNotBefore: ContinuousClock.Instant?
    private var state: SimWorkerStatus = .stopped
    private var cachedCapabilities: Set<String>?
    private var closed = false

    init(executable: URL, udid: String, restartDelay: Duration = .seconds(1), healthyUptime: Duration = .seconds(60)) {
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
        return caps
    }

    private static var stoppedError: ProtocolError {
        ProtocolError(code: .simulatorUnavailable, message: "The simulator worker was stopped")
    }

    func send(_ request: SimWorkerRequest) async throws -> SimWorkerReply {
        if closed { throw Self.stoppedError }
        try await ensureRunning()
        guard let process else { throw ProtocolError(code: .simulatorUnavailable, message: "Simulator worker isn't running") }
        var request = request
        request.id = nextID
        nextID += 1
        request.udid = udid
        var line = try JSONEncoder().encode(request)
        line.append(0x0A)
        let id = request.id
        return try await withCheckedThrowingContinuation { continuation in
            // Registered before the write so a reply or crash can't slip between; whoever removes the entry resumes it.
            pending[id] = continuation
            do {
                try process.write(line)
            } catch {
                pending.removeValue(forKey: id)?.resume(throwing: ProtocolError(code: .simulatorUnavailable, message: "Simulator worker write failed"))
            }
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
        restartNotBefore = nil
        if state != .fused { state = .stopped; restartUsed = false }
        failPending(ProtocolError(code: .simulatorUnavailable, message: "Simulator worker stopped"))
        if let stopping { await stopping.terminate() }
    }

    /// Clears the fuse; the next `send` relaunches.
    func recover() {
        guard state == .fused else { return }
        state = .stopped
        restartUsed = false
        restartNotBefore = nil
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
                if let notBefore = restartNotBefore {
                    try await Task.sleep(until: notBefore, clock: .continuous)
                }
                // The actor may have run stop/recover/another send during the sleep: re-evaluate.
                if state == .restarting { try launch() }
            case .stopped:
                try launch()
            }
        }
    }

    private func launch() throws {
        let configuration = ProcessConfiguration(executable: executable, arguments: [udid], environment: [:],
                                                 currentDirectory: URL(filePath: "/"))
        let launched: ManagedProcess
        do {
            launched = try ManagedProcess.launch(configuration, maxLineLength: 32 << 20, outputHighWater: 64 << 20)
        } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Simulator worker failed to launch")
        }
        generation += 1
        let mine = generation
        process = launched
        state = .running
        restartNotBefore = nil
        reader = Task { [weak self] in
            for await output in launched.output {
                guard case let .line(data) = output, let reply = try? JSONDecoder().decode(SimWorkerReply.self, from: data) else { continue }
                await self?.deliver(reply, generation: mine)
            }
            await self?.childEnded(generation: mine)
        }
        budgetReset?.cancel()
        let uptime = healthyUptime
        budgetReset = Task { [weak self] in
            guard (try? await Task.sleep(for: uptime)) != nil else { return }
            await self?.resetRestartBudget(generation: mine)
        }
    }

    private func deliver(_ reply: SimWorkerReply, generation: Int) {
        guard generation == self.generation else { return }
        pending.removeValue(forKey: reply.id)?.resume(returning: reply)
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
        failPending(ProtocolError(code: .simulatorUnavailable, message: "Simulator worker crashed"))
        if restartUsed {
            state = .fused
        } else {
            restartUsed = true
            state = .restarting
            restartNotBefore = ContinuousClock.now.advanced(by: restartDelay)
        }
    }

    private func failPending(_ error: ProtocolError) {
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations { continuation.resume(throwing: error) }
    }
}
