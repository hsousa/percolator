import Foundation
import PercolatorProtocol
import Synchronization
import os

/// What a runner tells its owner, in order, so the owner can keep session state in step.
enum AgentRunnerUpdate: Equatable, Sendable {
    case turnStarted
    /// A permission request is waiting for the user.
    case waitingForUser
    /// No permission requests are pending any more; the turn continues.
    case resumed
    /// The turn finished; `succeeded` is false for an error result (an interrupt, a failure, a usage limit).
    case turnEnded(succeeded: Bool)
    /// The conversation id the provider reported (Claude: its session id; it changes on /clear and similar).
    case sessionIdentified(String)
    /// The process is gone. Non-nil when it ended abnormally (crash, or mid-turn).
    case exited(AgentExit?)
    /// A turn failed, or the process died, because Claude's login is no longer valid (`ProviderConnection.isAuthFailure`).
    case authFailed
    /// The provider reported a usage limit for the agent's account.
    case limitReached(AgentLimit)
    /// Tokens the context held after a top-level assistant message.
    case contextUsage(Int)
    /// The context window of the model that ran the turn.
    case contextWindow(Int, model: String?)
    /// The subscription windows a `rate_limit_event` reported.
    case usageWindows(fiveHour: UsageWindow?, sevenDay: UsageWindow?)
    /// The models an `initialize` answer offered.
    case catalog([ModelInfo])
    /// The slash commands Claude listed for the agent's folder: the union, so far, of the running launch's `initialize`
    /// answer's `commands` and its init lines' `slash_commands` (either can come first); never empty. Each launch starts
    /// a new union, so the latest launch's replaces the stored list.
    case commands([String])
    /// The account's plan a successful `initialize` answer reported (`ParsedResponse.initialized`); nil: none.
    case plan(String?)
    /// What Claude says it runs with. Partial: only the fields Claude reported are set.
    case effective(AgentSettings)
    /// How many of the agent's tasks are running, sent when it changes (`TaskBook`).
    case runningTasks(Int)

    /// Whether this reports status (usage, context, catalog, commands, plan, settings) rather than the turn's lifecycle.
    var isStatus: Bool {
        switch self {
        case .contextUsage, .contextWindow, .usageWindows, .catalog, .commands, .plan, .effective: true
        case .turnStarted, .waitingForUser, .resumed, .turnEnded, .sessionIdentified, .exited, .authFailed, .limitReached, .runningTasks: false
        }
    }
}

/// Updates (and barriers) waiting for the pump, in order. Bounded by coalescing instead of by dropping: an update identical
/// to the undelivered tail is redundant, and a `.resumed` right after an undelivered `.waitingForUser` cancels it, so a
/// runaway agent flooding permission requests and cancellations can't grow the queue while the reporter lags.
final class DeliveryQueue: Sendable {
    enum Item: Sendable {
        case update(AgentRunnerUpdate)
        /// Resumed once everything queued before it has been reported.
        case barrier(CheckedContinuation<Void, Never>)
    }

    private struct State {
        var items: [Item] = []
        var head = 0
        var waiter: CheckedContinuation<Item?, Never>?
        var finished = false
    }

    private let state = Mutex(State())

    /// Updates not yet taken by the pump.
    var count: Int { state.withLock { $0.items.count - $0.head } }

    func push(_ update: AgentRunnerUpdate) {
        enqueue(.update(update))
    }

    func pushBarrier(_ continuation: CheckedContinuation<Void, Never>) {
        enqueue(.barrier(continuation))
    }

    private func enqueue(_ item: Item) {
        let (waiter, rejected) = state.withLock { state -> (CheckedContinuation<Item?, Never>?, Bool) in
            if state.finished { return (nil, true) }
            if case let .update(update) = item, state.head < state.items.count, case let .update(last) = state.items[state.items.count - 1] {
                if last == update { return (nil, false) }
                if last == .waitingForUser, update == .resumed {
                    state.items.removeLast()
                    return (nil, false)
                }
            }
            if let waiter = state.waiter {
                state.waiter = nil
                return (waiter, false)
            }
            state.items.append(item)
            return (nil, false)
        }
        if let waiter { waiter.resume(returning: item) }
        // A barrier pushed after `finish` has nothing left to wait for.
        if rejected, case let .barrier(continuation) = item { continuation.resume() }
    }

    /// No more pushes; `next` returns what is queued, then nil.
    func finish() {
        let waiter = state.withLock { state -> CheckedContinuation<Item?, Never>? in
            state.finished = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: nil)
    }

    func next() async -> Item? {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> (Item?, Bool) in
                if state.head < state.items.count {
                    let item = state.items[state.head]
                    state.head += 1
                    if state.head == state.items.count {
                        state.items.removeAll(keepingCapacity: true)
                        state.head = 0
                    }
                    return (item, true)
                }
                if state.finished { return (nil, true) }
                state.waiter = continuation
                return (nil, false)
            }
            if ready.1 { continuation.resume(returning: ready.0) }
        }
    }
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
    /// A launch that also says which resolved settings its flags carry (read at the moment of the spawn).
    typealias SettingsLauncher = @Sendable () async throws -> (ProcessConfiguration, AgentSettings)
    typealias Reporter = @Sendable (AgentRunnerUpdate) async -> Void

    let agentID: AgentID
    private let hub: ConversationHub
    private let now: @Sendable () -> Date
    private let registry: ProcessGroupRegistry
    private let turnLog: TurnLog?
    private let tasks: TaskBook
    private let deliveries = DeliveryQueue()
    private var process: ManagedProcess?
    private var reader: Task<Void, Never>?
    /// An idle process being terminated. A new launch (and `stop()`) waits for it, so two processes never
    /// share a session, and its `.exited(nil)` is queued before anything from the next turn.
    private var retiring: Task<Void, Never>?
    /// Builds a fresh connection for each spawn.
    private let makeConnection: @Sendable () -> any ProviderConnection
    /// The running (or last) process's codec; replaced with each spawn.
    private var connection: any ProviderConnection
    private var pending: [String: PermissionRequest] = [:]
    private var inTurn = false
    private var expectingExit = false
    /// Whether the stop being handled records its synthetic "stopped" result in the turn log.
    private var recordsStop = true
    private var idleTimeout: Duration = .seconds(900)
    private var idleTimer: Task<Void, Never>?
    /// Identifies the armed idle timer; a timer that fires with a stale value does nothing.
    private var timerGeneration = 0
    /// Bumped by `stop()`; a `startTurn` that began earlier fails instead of launching or writing.
    private var stopGeneration = 0
    /// True while a `startTurn` is between claiming the turn and writing the prompt (or failing).
    private var starting = false
    private var startSettledWaiters: [CheckedContinuation<Void, Never>] = []

    /// How long an idle retirement waits after SIGTERM before SIGKILL (a test lengthens it to tell an expedited retirement from a waited-out one).
    private let retirementGrace: Duration
    /// How long a control request waits for Claude's answer.
    private let controlTimeout: Duration
    /// The running process's control requests; replaced with each spawn.
    private var control: ControlChannel?
    /// A settings change failed on the running process: it is retired once idle, so the next prompt relaunches with the
    /// settings as launch flags.
    private var retireWhenIdle = false
    /// The resolved settings the running process has: its launch flags, then each `reconcile` target. nil with no process.
    private var processSettings: AgentSettings?
    /// The running task count last sent to the owner (`publishTasks`).
    private var reportedRunning = 0
    /// The resolved settings last launched or reconciled, kept across exits (what `effective` was last made from).
    private var lastSettings: AgentSettings?
    /// The slash commands the running process has reported so far (its `initialize` answer and init lines, merged in
    /// arrival order); reset with each spawn, so a later launch's lists replace an earlier one's.
    private var processCommands: [String] = []

    init(
        agentID: AgentID, hub: ConversationHub, now: @escaping @Sendable () -> Date = { Date() },
        registry: ProcessGroupRegistry = .shared, turnLog: TurnLog? = nil, tasks: TaskBook? = nil, retirementGrace: Duration = .seconds(3),
        controlTimeout: Duration = .seconds(10), makeConnection: @escaping @Sendable () -> any ProviderConnection = { ClaudeConnection() },
        report: @escaping Reporter
    ) {
        self.makeConnection = makeConnection
        connection = makeConnection()
        self.retirementGrace = retirementGrace
        self.controlTimeout = controlTimeout
        self.agentID = agentID
        self.hub = hub
        self.now = now
        self.registry = registry
        self.turnLog = turnLog
        self.tasks = tasks ?? TaskBook(agent: agentID, log: nil, now: now())
        let queue = deliveries
        Task {
            while let delivery = await queue.next() {
                switch delivery {
                case .update(let update): await report(update)
                case .barrier(let waiter): waiter.resume()
                }
            }
        }
    }

    deinit { deliveries.finish() }

    var isProcessRunning: Bool { process != nil }
    /// Calls waiting for a turn start in flight to settle (for tests).
    var startSettledWaiterCount: Int { startSettledWaiters.count }
    var isInTurn: Bool { inTurn }
    var isBusy: Bool { inTurn || !pending.isEmpty }

    private func enqueue(_ update: AgentRunnerUpdate) {
        deliveries.push(update)
    }

    /// Returns once every update queued so far has been reported.
    private func flushReports() async {
        await withCheckedContinuation { deliveries.pushBarrier($0) }
    }

    /// Sends `text` as a new turn, launching the process with `launch` first if none is running.
    /// Returns once the prompt is written; the turn's progress arrives as hub events and updates.
    /// Fails if `stop()` is called while it is launching; a `startTurn` after `stop()` returns starts afresh.
    func startTurn(_ text: String, idleTimeout: Duration, launch: Launcher) async throws {
        try await startTurn(text, idleTimeout: idleTimeout, launchWithSettings: { (try await launch(), AgentSettings()) })
    }

    /// `startTurn` for a launch whose flags carry resolved settings, which `reconcile` then diffs against.
    func startTurn(_ text: String, idleTimeout: Duration, launchWithSettings launch: SettingsLauncher) async throws {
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
        hub.publish(.userMessage(UserMessage(id: UUID().uuidString.lowercased(), text: text, parentToolUseID: nil, sentAt: now())), for: agentID)
        enqueue(.turnStarted)
        await flushReports()
        // A stop or crash during the flush has already ended the turn and queued the exit.
        guard self.process === process else {
            throw ProtocolError(code: .launchFailed, message: "Claude exited before the prompt was sent")
        }
        do {
            try process.write(connection.prompt(text: text))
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
        try? process.write(connection.interrupt())
    }

    func respond(to requestID: String, with decision: PermissionDecision) async throws {
        guard let request = pending[requestID], let process else {
            throw ProtocolError(code: .notFound, message: "No pending request \(requestID)")
        }
        do {
            try process.write(connection.respond(requestID: requestID, decision: decision, input: request.input))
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

    // MARK: Settings

    /// Live-applies the set fields of `changes` to the running process, one control request each (mid-turn too: Claude
    /// uses them from its next API request), then reads back what Claude runs with and reports it as `.effective`.
    /// Returns true when every request succeeded, or when nothing is running (nothing is sent). On a refusal, a timeout
    /// or an exit it returns false and the process is retired once idle (now, or when the turn ends), so the next prompt
    /// relaunches with the settings as launch flags. A connection without `liveSettings` sends nothing and takes that
    /// same path.
    func apply(_ changes: AgentSettings) async -> Bool {
        guard !changes.isEmpty, let process, let control else { return true }
        guard connection.capabilities.liveSettings else { return retireAfterFailedChange(process) }
        if let model = changes.model, case .failure = await send(.model(model), to: process, over: control) {
            return retireAfterFailedChange(process)
        }
        if let effort = changes.effort, case .failure = await send(.effort(effort), to: process, over: control) {
            return retireAfterFailedChange(process)
        }
        var mode: String?
        if let permissionMode = changes.permissionMode {
            switch await send(.permissionMode(permissionMode), to: process, over: control) {
            case .success(let payload):
                if case .permissionMode(let reported) = connection.parse(payload, for: .setPermissionMode) { mode = reported }
            case .failure: return retireAfterFailedChange(process)
            }
        }
        switch await send(.getSettings, to: process, over: control) {
        case .success(let payload):
            guard process === self.process else { return false }
            // Every request succeeded; a payload that isn't a settings readback only means there is nothing to report as
            // `.effective` (the change itself was accepted), so it is not a failure and the process is kept.
            guard case let .settings(model, effort) = connection.parse(payload, for: .getSettings) else { return true }
            let effective = AgentSettings(model: model, effort: effort, permissionMode: mode)
            if !effective.isEmpty {
                enqueue(.effective(effective))
                // Reported before this returns, so the caller's answer already has what Claude runs with.
                await flushReports()
            }
            return true
        case .failure:
            return retireAfterFailedChange(process)
        }
    }

    /// What a `reconcile` found: whether a process was running, the resolved settings it (or, with none, the last launch
    /// or reconcile) had before, and whether Claude took every change sent (false: one was refused or unanswered, so
    /// the process is retired once idle and only the relaunch has the new values).
    struct Reconciled: Equatable {
        var running: Bool
        var previous: AgentSettings?
        var applied = true
    }

    /// Moves the running process to `target` (resolved): control requests for the fields that changed since its launch or
    /// its last reconcile, and a retirement once idle for a field that went back to the CLI's default. A turn start in
    /// flight is waited for first (until its prompt is written), so a change stored after its launch flags were read still
    /// reaches the process it starts, and its requests always follow the prompt.
    /// `resolve` reads the target (and whatever else the caller needs at that moment) once no start is in flight (nil:
    /// the agent is gone, nothing is done), so a value stored and then replaced while a launch ran is never sent.
    func reconcile<Context: Sendable>(
        resolve: @Sendable () async -> (target: AgentSettings, context: Context)?
    ) async -> (outcome: Reconciled, target: AgentSettings, context: Context)? {
        var resolved: (target: AgentSettings, context: Context)?
        repeat {
            while starting {
                await withCheckedContinuation { startSettledWaiters.append($0) }
            }
            resolved = await resolve()
        } while starting
        guard let resolved else { return nil }
        return (await reconcile(to: resolved.target), resolved.target, resolved.context)
    }

    func reconcile(to target: AgentSettings) async -> Reconciled {
        if starting {
            await withCheckedContinuation { startSettledWaiters.append($0) }
        }
        guard let process, let current = processSettings else {
            let previous = lastSettings
            lastSettings = target
            return Reconciled(running: false, previous: previous)
        }
        processSettings = target
        lastSettings = target
        let change = AgentSettings.changes(from: current, to: target)
        let applied = change.send.isEmpty ? true : await apply(change.send)
        // Only the process the change was for (a newer one launched with the flags).
        if change.cleared { _ = retireAfterFailedChange(process) }
        return Reconciled(running: true, previous: current, applied: applied)
    }

    /// Writes one control request to `target` (on the runner, so requests keep their order) and waits for its answer.
    /// A connection that can't apply `change` live (nil request) fails it without writing anything.
    private func send(
        _ change: SettingChange, to target: ManagedProcess, over channel: ControlChannel
    ) async -> Result<JSONValue, ProviderFailure> {
        let id = await channel.newRequestID()
        guard target === process else { return .failure(ProviderFailure(message: "Claude exited")) }
        guard let request = connection.setting(change, requestID: id) else {
            return .failure(ProviderFailure(message: "The provider can't apply this change while it runs"))
        }
        do {
            try target.write(request)
        } catch {
            return .failure(ProviderFailure(message: "Couldn't send the request to Claude: \(error)"))
        }
        return await channel.await(id)
    }

    /// Marks `source` (if it is still the running process) to be retired once idle, retiring it now if it is; returns false.
    private func retireAfterFailedChange(_ source: ManagedProcess) -> Bool {
        guard source === process else { return false }
        retireWhenIdle = true
        retireNowIfIdle()
        return false
    }

    /// Sends a newly spawned process its connection's handshake (Claude: asks for its model catalog and settings), in the
    /// connection's order. None waits for its answer (the prompt is written right after), and a refused or unanswered one
    /// changes nothing.
    private func sendHandshake(_ source: ManagedProcess, over channel: ControlChannel) async {
        let requests = await connection.handshake { await channel.newRequestID() }
        guard source === process else { return }
        for request in requests {
            try? source.write(request.message)
        }
        for request in requests {
            Task { [weak self] in
                let outcome = await channel.await(request.requestID)
                await self?.received(outcome, for: request.kind, from: source)
            }
        }
    }

    private func received(_ outcome: Result<JSONValue, ProviderFailure>, for kind: ProviderRequestKind, from source: ManagedProcess) {
        guard source === process, case .success(let payload) = outcome else { return }
        switch connection.parse(payload, for: kind) {
        case let .initialized(models, commands, plan, mode):
            if !models.isEmpty { enqueue(.catalog(models)) }
            mergeCommands(commands, from: source)
            // Every successful answer: one without a plan clears the stored one.
            enqueue(.plan(plan))
            if let mode { enqueue(.effective(AgentSettings(permissionMode: mode))) }
        case let .settings(model, effort):
            let effective = AgentSettings(model: model, effort: effort)
            if !effective.isEmpty { enqueue(.effective(effective)) }
        case .permissionMode(let mode):
            if let mode { enqueue(.effective(AgentSettings(permissionMode: mode))) }
        case .acknowledged:
            break
        }
    }

    /// Adds a report's commands to the running process's list (existing order kept, new names appended) and reports
    /// the list when it changed. The `initialize` answer and the init line can arrive in either order; the project gets
    /// their union either way.
    private func mergeCommands(_ reported: [String], from source: ManagedProcess) {
        guard source === process else { return }
        let union = SlashCommandList.sanitized(processCommands + reported)
        guard union != processCommands else { return }
        processCommands = union
        enqueue(.commands(union))
    }

    /// The process is gone: its pending control requests fail at once, and a pending retirement is moot.
    private func detachControl() {
        retireWhenIdle = false
        processSettings = nil
        guard let control else { return }
        self.control = nil
        Task { await control.failAll("Claude exited") }
    }

    /// Terminates the process (if any), waits for any launch in flight to fail or finish, and returns once
    /// the exit has been handled and reported.
    /// `recordStop: false` (daemon shutdown) keeps the synthetic "stopped" result out of the turn log: the turn is
    /// reconciled as a daemon restart on the next start, which shows its own row.
    func stop(recordStop: Bool = true) async {
        stopGeneration += 1
        cancelIdleTimer()
        while true {
            await retiring?.value
            if let process {
                expectingExit = true
                recordsStop = recordStop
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

    private func spawn(_ launch: SettingsLauncher, generation: Int) async throws {
        while let retiring {
            // The process being retired was idle, so it has nothing to finish: after a short courtesy wait, a prompt that
            // needs its session back escalates the retirement to SIGKILL (cancelling `terminate` skips its grace).
            let expedite = Task {
                try? await Task.sleep(for: Self.retireCourtesy)
                retiring.cancel()
            }
            await retiring.value
            expedite.cancel()
        }
        let stopped = ProtocolError(code: .launchFailed, message: "The agent was stopped while Claude was starting")
        guard generation == stopGeneration else { throw stopped }
        let (configuration, settings) = try await launch()
        // Nothing may suspend between this check and the spawn, or a stop() could miss the new process.
        guard generation == stopGeneration, process == nil else { throw stopped }
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, registry: registry)
        } catch {
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(configuration.executable.path): \(error)")
        }
        self.process = process
        processSettings = settings
        lastSettings = settings
        processCommands = []
        connection = makeConnection()
        expectingExit = false
        let channel = ControlChannel(timeout: controlTimeout)
        control = channel
        retireWhenIdle = false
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
        // Before the first prompt, so its answers describe the process the turn runs on.
        await sendHandshake(process, over: channel)
    }

    /// How long a prompt waits for an idle process's retirement to finish on its own before forcing it.
    static let retireCourtesy: Duration = .milliseconds(500)

    /// How long output may keep arriving after the process exited (a descendant holding stdout open).
    static let outputDrainGrace: Duration = .seconds(2)

    private func handle(_ output: ProcessOutput, from source: ManagedProcess) {
        guard source === process else { return }
        switch output {
        case .oversizedLine(let length):
            hub.publish(.unrecognized(.string("Skipped a \(length)-byte line from Claude")), for: agentID)
        case .line(let line):
            for message in connection.decode(line: line) {
                apply(message, from: source)
            }
        }
    }

    private func apply(_ message: ProviderOutput, from source: ManagedProcess) {
        // Never apply output from a process that has been replaced or retired.
        guard source === process else { return }
        switch message {
        case .event(let event):
            hub.publish(event, for: agentID)
            switch event {
            case .sessionStarted(let info):
                if connection.isValidConversationID(info.claudeSessionID) { enqueue(.sessionIdentified(info.claudeSessionID)) }
                let reported = AgentSettings(model: info.model, permissionMode: info.permissionMode)
                if !reported.isEmpty { enqueue(.effective(reported)) }
                mergeCommands(info.slashCommands, from: source)
            case .limitReached(let limit):
                enqueue(.limitReached(limit))
            case .turnCompleted(let result):
                record(result)
                if result.isError, let text = result.text, connection.isAuthFailure(resultText: text) { enqueue(.authFailed) }
                // The conversation drops pending requests at the end of a turn; so does the runner.
                pending.removeAll()
                publishTasks(tasks.endTurn(at: now()))
                guard inTurn else { return }
                inTurn = false
                enqueue(.turnEnded(succeeded: !result.isError))
                scheduleIdleTimer()
                // A settings change failed during the turn.
                if retireWhenIdle { retireNowIfIdle() }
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
            try? source.write(connection.rejectUnsupported(requestID: id, message: "Percolator doesn't handle \(subtype) requests"))
        case .controlCancelled(let requestID):
            guard pending.removeValue(forKey: requestID) != nil else { return }
            hub.publish(.permissionResolved(PermissionResolution(requestID: requestID, outcome: .cancelled)), for: agentID)
            if pending.isEmpty, inTurn { enqueue(.resumed) }
        case let .task(signal):
            publishTasks(tasks.apply(signal, at: now()))
        case let .liveTasks(live):
            publishTasks(tasks.reconcile(live: live, at: now()))
        case .contextUsage(let used):
            enqueue(.contextUsage(used))
        case let .contextWindow(window, model):
            enqueue(.contextWindow(window, model: model))
        case let .usageWindows(fiveHour, sevenDay):
            enqueue(.usageWindows(fiveHour: fiveHour, sevenDay: sevenDay))
        case let .controlResponse(requestID, result):
            guard let control else { return }
            Task { await control.resolve(requestID, result) }
        }
    }

    /// Every task the book says changed goes to the conversation's followers; a changed running count goes to the owner.
    private func publishTasks(_ changed: [AgentTask]) {
        for task in changed { hub.publish(.taskUpdated(task), for: agentID) }
        guard !changed.isEmpty else { return }
        let running = tasks.tasks.count(where: \.isRunning)
        guard running != reportedRunning else { return }
        reportedRunning = running
        enqueue(.runningTasks(running))
    }

    /// Asks Claude to stop a task (`ProviderConnection.stopTask(id:)`). The task is `stopped` only when Claude's `task_updated` says so.
    func stopTask(_ taskID: String) throws {
        guard let process else {
            throw ProtocolError(code: .invalidRequest, message: "The agent isn't running, so task \(taskID) can't be stopped")
        }
        do {
            try process.write(connection.stopTask(id: taskID))
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't send the stop request to Claude: \(error)")
        }
    }

    /// Appends a published turn result to the agent's `TurnLog`; a failure is logged and never reaches the turn.
    private func record(_ result: TurnResult) {
        guard let turnLog else { return }
        do {
            try turnLog.append(result, at: now(), for: agentID)
        } catch {
            Self.logger.error("turn log append failed for \(self.agentID.local, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    private func ended(_ source: ManagedProcess, with termination: Termination) {
        // A retired process was already detached from the runner.
        guard source === process else { return }
        process = nil
        reader = nil
        detachControl()
        cancelIdleTimer()
        publishTasks(tasks.endProcess(at: now()))
        let wasInTurn = inTurn
        inTurn = false
        let hadPending = !pending.isEmpty
        pending.removeAll()
        if expectingExit {
            expectingExit = false
            let record = recordsStop
            recordsStop = true
            if wasInTurn || hadPending {
                // Clients would otherwise keep a half-streamed message and permission prompts nobody can answer.
                // The conversation drops pending requests on a turn result, like at the end of any turn.
                let stopped = TurnResult(isError: true, subtype: "stopped", text: "Stopped by Percolator", durationMs: nil, costUSD: nil)
                hub.publish(.turnCompleted(stopped), for: agentID)
                if record { self.record(stopped) }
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
        if connection.isAuthFailure(stderr: tail) { enqueue(.authFailed) }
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
        guard !Task.isCancelled, generation == timerGeneration else { return }
        retireNowIfIdle()
    }

    /// Ends the process now unless a turn is running or starting. A running task is work the person asked for: the
    /// process stays until it ends (the idle timer tries again).
    private func retireNowIfIdle() {
        guard !inTurn, !starting, retiring == nil, let process else { return }
        if tasks.hasRunning {
            scheduleIdleTimer()
            return
        }
        cancelIdleTimer()
        self.process = nil
        reader = nil
        pending.removeAll()
        detachControl()
        let id = UUID()
        retiringID = id
        let grace = retirementGrace
        retiring = Task { [weak self] in
            await process.terminate(grace: grace)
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
