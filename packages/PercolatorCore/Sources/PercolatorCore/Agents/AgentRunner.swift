import Foundation
import PercolatorProtocol

/// What a runner tells its owner, in order, so the owner can keep session state in step.
enum AgentRunnerUpdate: Equatable, Sendable {
    case turnStarted
    /// A permission request is waiting for the user.
    case waitingForUser
    /// No permission requests are pending any more; the turn continues.
    case resumed
    case turnEnded
    /// The Claude session ID the process reported (it changes on /clear and similar).
    case sessionIdentified(String)
    /// The process is gone. Non-nil when it ended abnormally (crash, or mid-turn).
    case exited(AgentExit?)
}

/// Drives one agent's Claude process: launches it on demand, feeds it prompts and permission answers,
/// publishes what it says to the `ConversationHub`, and retires it after `idleTimeout` without a turn.
/// One process serves many turns; the next prompt after an exit launches (and resumes) a new one.
///
/// Updates are queued synchronously, in the same actor step that changes state, and delivered to the
/// reporter one at a time by a single pump task. So the owner always sees them in the order the runner's
/// state changed, however slow the reporter is and however calls interleave at suspension points.
actor AgentRunner {
    typealias Launcher = @Sendable () async throws -> ProcessConfiguration
    typealias Reporter = @Sendable (AgentRunnerUpdate) async -> Void

    private enum Delivery: Sendable {
        case update(AgentRunnerUpdate)
        /// Resumed once everything queued before it has been reported.
        case barrier(CheckedContinuation<Void, Never>)
    }

    let agentID: AgentID
    private let hub: ConversationHub
    private let now: @Sendable () -> Date
    private let registry: ProcessGroupRegistry
    private let deliveries: AsyncStream<Delivery>.Continuation
    private var process: ManagedProcess?
    private var reader: Task<Void, Never>?
    /// An idle process being terminated. A new launch (and `stop()`) waits for it, so two processes never
    /// share a session, and its `.exited(nil)` is queued before anything from the next turn.
    private var retiring: Task<Void, Never>?
    private var adapter = ClaudeAdapter()
    private var pending: [String: PermissionRequest] = [:]
    private var inTurn = false
    private var expectingExit = false
    private var idleTimeout: Duration = .seconds(900)
    private var idleTimer: Task<Void, Never>?
    /// Identifies the armed idle timer; a timer that fires with a stale value does nothing.
    private var timerGeneration = 0
    /// Bumped by `stop()`; a `startTurn` that began earlier fails instead of launching or writing.
    private var stopGeneration = 0
    /// True while a `startTurn` is between claiming the turn and writing the prompt (or failing).
    private var starting = false
    private var startSettledWaiters: [CheckedContinuation<Void, Never>] = []

    init(agentID: AgentID, hub: ConversationHub, now: @escaping @Sendable () -> Date = { Date() }, registry: ProcessGroupRegistry = .shared, report: @escaping Reporter) {
        self.agentID = agentID
        self.hub = hub
        self.now = now
        self.registry = registry
        let (stream, continuation) = AsyncStream.makeStream(of: Delivery.self)
        deliveries = continuation
        Task {
            for await delivery in stream {
                switch delivery {
                case .update(let update): await report(update)
                case .barrier(let waiter): waiter.resume()
                }
            }
        }
    }

    deinit { deliveries.finish() }

    var isProcessRunning: Bool { process != nil }
    var isInTurn: Bool { inTurn }
    var isBusy: Bool { inTurn || !pending.isEmpty }

    private func enqueue(_ update: AgentRunnerUpdate) {
        deliveries.yield(.update(update))
    }

    /// Returns once every update queued so far has been reported.
    private func flushReports() async {
        await withCheckedContinuation { deliveries.yield(.barrier($0)) }
    }

    /// Sends `text` as a new turn, launching the process with `launch` first if none is running.
    /// Returns once the prompt is written; the turn's progress arrives as hub events and updates.
    /// Fails if `stop()` is called while it is launching; a `startTurn` after `stop()` returns starts afresh.
    func startTurn(_ text: String, idleTimeout: Duration, launch: Launcher) async throws {
        guard !inTurn else {
            throw ProtocolError(code: .sessionBusy, message: "The agent is still working on the previous prompt")
        }
        // Claimed before any await so a concurrent call can't start a second turn.
        inTurn = true
        starting = true
        defer { finishStarting() }
        cancelIdleTimer()
        self.idleTimeout = idleTimeout
        let generation = stopGeneration
        do {
            if process == nil { try await spawn(launch, generation: generation) }
        } catch {
            inTurn = false
            let failure = (error as? ProtocolError) ?? ProtocolError(code: .launchFailed, message: "Couldn't start Claude: \(error)")
            // No process was spawned, so nothing else will report this. Queued here (not written by the owner)
            // so it is ordered with every other update; a failure caused by `stop()` is not a launch failure.
            if failure.code == .launchFailed, generation == stopGeneration, process == nil {
                enqueue(.exited(AgentExit(reason: .launchFailed, message: failure.message, at: now())))
                await flushReports()
            }
            throw failure
        }
        guard let process, generation == stopGeneration else {
            inTurn = false
            throw ProtocolError(code: .launchFailed, message: "Claude exited before the prompt was sent")
        }
        // Queued, and delivered, before writing, so nothing Claude says in reply can be reported ahead of it.
        hub.publish(.userMessage(UserMessage(id: UUID().uuidString.lowercased(), text: text, parentToolUseID: nil)), for: agentID)
        enqueue(.turnStarted)
        await flushReports()
        // A stop or crash during the flush has already ended the turn and queued the exit.
        guard self.process === process else {
            throw ProtocolError(code: .launchFailed, message: "Claude exited before the prompt was sent")
        }
        do {
            try process.write(ClaudeAdapter.userMessage(text))
        } catch {
            // The process would stay alive with the turn claimed and no prompt. Kill it: its exit then ends
            // the turn through the normal crash path (published and reported).
            await process.terminate()
            await reader?.value
            throw ProtocolError(code: .launchFailed, message: "Claude stopped accepting input: \(error)")
        }
    }

    private func finishStarting() {
        starting = false
        let waiters = startSettledWaiters
        startSettledWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Asks Claude to stop the current turn. No-op between turns.
    func interrupt() {
        guard inTurn, let process else { return }
        try? process.write(ClaudeAdapter.interrupt(requestID: "percolator-\(UUID().uuidString.lowercased())"))
    }

    func respond(to requestID: String, with decision: PermissionDecision) async throws {
        guard let request = pending[requestID], let process else {
            throw ProtocolError(code: .notFound, message: "No pending request \(requestID)")
        }
        do {
            try process.write(ClaudeAdapter.permissionResponse(requestID: requestID, decision: decision, input: request.input))
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't send the answer to Claude: \(error)")
        }
        pending[requestID] = nil
        let outcome: PermissionResolution.Outcome = switch decision {
        case .allow: .allowed
        case .deny: .denied
        case .answer: .answered
        }
        hub.publish(.permissionResolved(PermissionResolution(requestID: requestID, outcome: outcome)), for: agentID)
        if pending.isEmpty { enqueue(.resumed) }
    }

    /// Terminates the process (if any), waits for any launch in flight to fail or finish, and returns once
    /// the exit has been handled and reported.
    func stop() async {
        stopGeneration += 1
        cancelIdleTimer()
        while true {
            await retiring?.value
            if let process {
                expectingExit = true
                let reader = self.reader
                await process.terminate()
                await reader?.value
            } else if starting {
                // A launch in flight sees the new generation and fails without spawning.
                await withCheckedContinuation { startSettledWaiters.append($0) }
            } else if retiring == nil {
                break
            }
        }
        await flushReports()
    }

    // MARK: Process lifecycle

    private func spawn(_ launch: Launcher, generation: Int) async throws {
        while let retiring { await retiring.value }
        let stopped = ProtocolError(code: .launchFailed, message: "The agent was stopped while Claude was starting")
        guard generation == stopGeneration else { throw stopped }
        let configuration = try await launch()
        // Nothing may suspend between this check and the spawn, or a stop() could miss the new process.
        guard generation == stopGeneration, process == nil else { throw stopped }
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, registry: registry)
        } catch {
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(configuration.executable.path): \(error)")
        }
        self.process = process
        adapter = ClaudeAdapter()
        expectingExit = false
        reader = Task { [weak self] in
            // Race output EOF against the process's exit: a descendant that escaped the group (setsid) can hold
            // stdout open forever. Once the leader is gone, output gets `outputDrainGrace` to finish, then it is dropped.
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await output in process.output {
                        await self?.handle(output, from: process)
                    }
                    return true
                }
                group.addTask {
                    _ = await process.waitForExit()
                    do { try await Task.sleep(for: Self.outputDrainGrace) } catch { return false }
                    return false
                }
                _ = await group.next()
                group.cancelAll()
            }
            let termination = await process.waitForExit()
            await self?.ended(process, with: termination)
        }
    }

    /// How long output may keep arriving after the process exited (a descendant holding stdout open).
    static let outputDrainGrace: Duration = .seconds(2)

    private func handle(_ output: ProcessOutput, from source: ManagedProcess) {
        guard source === process else { return }
        switch output {
        case .oversizedLine(let length):
            hub.publish(.unrecognized(.string("Skipped a \(length)-byte line from Claude")), for: agentID)
        case .line(let line):
            for message in adapter.decode(line) {
                apply(message, from: source)
            }
        }
    }

    private func apply(_ message: ClaudeOutput, from source: ManagedProcess) {
        // Never apply output from a process that has been replaced or retired.
        guard source === process else { return }
        switch message {
        case .event(let event):
            hub.publish(event, for: agentID)
            switch event {
            case .sessionStarted(let info) where ClaudeLaunch.isValidSessionID(info.claudeSessionID):
                enqueue(.sessionIdentified(info.claudeSessionID))
            case .turnCompleted:
                // The conversation drops pending requests at the end of a turn; so does the runner.
                pending.removeAll()
                guard inTurn else { return }
                inTurn = false
                enqueue(.turnEnded)
                scheduleIdleTimer()
            default:
                break
            }
        case let .permission(request, fullInput):
            hub.publish(.permissionRequested(request), for: agentID)
            // Answers echo Claude's original input, not the capped copy clients saw.
            var original = request
            original.input = fullInput
            pending[request.id] = original
            enqueue(.waitingForUser)
        case let .unsupportedControlRequest(id, subtype):
            try? source.write(ClaudeAdapter.controlError(requestID: id, message: "Percolator doesn't handle \(subtype) requests"))
        case .controlCancelled(let requestID):
            guard pending.removeValue(forKey: requestID) != nil else { return }
            hub.publish(.permissionResolved(PermissionResolution(requestID: requestID, outcome: .cancelled)), for: agentID)
            if pending.isEmpty, inTurn { enqueue(.resumed) }
        }
    }

    private func ended(_ source: ManagedProcess, with termination: Termination) {
        // A retired process was already detached from the runner.
        guard source === process else { return }
        process = nil
        reader = nil
        cancelIdleTimer()
        let wasInTurn = inTurn
        inTurn = false
        let hadPending = !pending.isEmpty
        pending.removeAll()
        if expectingExit {
            expectingExit = false
            if wasInTurn || hadPending {
                // Clients would otherwise keep a half-streamed message and permission prompts nobody can answer.
                // The conversation drops pending requests on a turn result, like at the end of any turn.
                hub.publish(.turnCompleted(TurnResult(isError: true, subtype: "stopped", text: "Stopped by Percolator", durationMs: nil, costUSD: nil)), for: agentID)
            }
            enqueue(.exited(nil))
            return
        }
        guard wasInTurn || termination != .exited(0) else {
            enqueue(.exited(nil))
            return
        }
        let tail = source.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = tail.isEmpty ? nil : String(tail.suffix(2000))
        let exit = switch termination {
        case .exited(let code): ProcessExit(status: code, signaled: false, message: detail)
        case .signaled(let signal): ProcessExit(status: signal, signaled: true, message: detail)
        }
        hub.publish(.processExited(exit), for: agentID)
        let summary = switch termination {
        case .exited(let code): "Claude exited with status \(code)"
        case .signaled(let signal): "Claude was killed by signal \(signal)"
        }
        let lastLine = tail.split(separator: "\n").last.map { ": \($0)" } ?? ""
        enqueue(.exited(AgentExit(reason: .crashed, message: summary + lastLine, at: now())))
    }

    private func cancelIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        timerGeneration += 1
    }

    private func scheduleIdleTimer() {
        cancelIdleTimer()
        let timeout = idleTimeout
        let generation = timerGeneration
        idleTimer = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            await self?.retireIfIdle(generation: generation)
        }
    }

    /// Ends an idle process; the next prompt launches a new one that resumes the session.
    private func retireIfIdle(generation: Int) {
        guard !Task.isCancelled, generation == timerGeneration, !inTurn, !starting, retiring == nil, let process else { return }
        idleTimer = nil
        self.process = nil
        reader = nil
        pending.removeAll()
        let id = UUID()
        retiringID = id
        retiring = Task { [weak self] in
            await process.terminate()
            await self?.finishRetiring(id)
        }
    }

    private var retiringID: UUID?

    private func finishRetiring(_ id: UUID) {
        guard retiringID == id else { return }
        retiringID = nil
        retiring = nil
        enqueue(.exited(nil))
    }
}
