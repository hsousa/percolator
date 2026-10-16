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
actor AgentRunner {
    typealias Launcher = @Sendable () async throws -> ProcessConfiguration
    typealias Reporter = @Sendable (AgentRunnerUpdate) async -> Void

    let agentID: AgentID
    private let hub: ConversationHub
    private let report: Reporter
    private let now: @Sendable () -> Date
    private var process: ManagedProcess?
    private var reader: Task<Void, Never>?
    /// A process being retired after idling; a new launch waits for it so two never share a session.
    private var retiring: ManagedProcess?
    private var adapter = ClaudeAdapter()
    private var pending: [String: PermissionRequest] = [:]
    private var inTurn = false
    private var expectingExit = false
    private var idleTimeout: Duration = .seconds(900)
    private var idleTimer: Task<Void, Never>?

    init(agentID: AgentID, hub: ConversationHub, now: @escaping @Sendable () -> Date = { Date() }, report: @escaping Reporter) {
        self.agentID = agentID
        self.hub = hub
        self.now = now
        self.report = report
    }

    var isProcessRunning: Bool { process != nil }
    var isInTurn: Bool { inTurn }

    /// Sends `text` as a new turn, launching the process with `launch` first if none is running.
    /// Returns once the prompt is written; the turn's progress arrives as hub events and updates.
    func startTurn(_ text: String, idleTimeout: Duration, launch: Launcher) async throws {
        guard !inTurn else {
            throw ProtocolError(code: .sessionBusy, message: "The agent is still working on the previous prompt")
        }
        // Claimed before any await so a concurrent call can't start a second turn.
        inTurn = true
        idleTimer?.cancel()
        idleTimer = nil
        self.idleTimeout = idleTimeout
        do {
            if process == nil { try await spawn(launch) }
        } catch {
            inTurn = false
            if let error = error as? ProtocolError { throw error }
            throw ProtocolError(code: .launchFailed, message: "Couldn't start Claude: \(error)")
        }
        guard let process else {
            inTurn = false
            throw ProtocolError(code: .launchFailed, message: "Claude exited before the prompt was sent")
        }
        // Reported before writing, so nothing Claude says in reply can be reported ahead of it.
        hub.publish(.userMessage(UserMessage(id: UUID().uuidString.lowercased(), text: text, parentToolUseID: nil)), for: agentID)
        await report(.turnStarted)
        do {
            try process.write(ClaudeAdapter.userMessage(text))
        } catch {
            // The process is exiting; its reader reports the exit, and the turn counts as crashed.
            throw ProtocolError(code: .launchFailed, message: "Claude stopped accepting input: \(error)")
        }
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
        if pending.isEmpty { await report(.resumed) }
    }

    /// Terminates the process (if any) and waits until its exit has been handled.
    func stop() async {
        idleTimer?.cancel()
        idleTimer = nil
        if let retiring { _ = await retiring.waitForExit() }
        guard let process else { return }
        expectingExit = true
        let reader = self.reader
        await process.terminate()
        await reader?.value
    }

    // MARK: Process lifecycle

    private func spawn(_ launch: Launcher) async throws {
        if let retiring { _ = await retiring.waitForExit() }
        let configuration = try await launch()
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration)
        } catch {
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(configuration.executable.path): \(error)")
        }
        self.process = process
        adapter = ClaudeAdapter()
        expectingExit = false
        reader = Task { [weak self] in
            for await output in process.output {
                await self?.handle(output, from: process)
            }
            let termination = await process.waitForExit()
            await self?.ended(process, with: termination)
        }
    }

    private func handle(_ output: ProcessOutput, from source: ManagedProcess) async {
        guard source === process else { return }
        switch output {
        case .oversizedLine(let length):
            hub.publish(.unrecognized(.string("Skipped a \(length)-byte line from Claude")), for: agentID)
        case .line(let line):
            for message in adapter.decode(line) {
                await apply(message, from: source)
            }
        }
    }

    private func apply(_ message: ClaudeOutput, from source: ManagedProcess) async {
        switch message {
        case .event(let event):
            hub.publish(event, for: agentID)
            switch event {
            case .sessionStarted(let info) where !info.claudeSessionID.isEmpty:
                await report(.sessionIdentified(info.claudeSessionID))
            case .permissionRequested(let request):
                pending[request.id] = request
                await report(.waitingForUser)
            case .turnCompleted:
                // The conversation drops pending requests at the end of a turn; so does the runner.
                pending.removeAll()
                guard inTurn else { return }
                inTurn = false
                await report(.turnEnded)
                scheduleIdleTimer()
            default:
                break
            }
        case let .unsupportedControlRequest(id, subtype):
            try? source.write(ClaudeAdapter.controlError(requestID: id, message: "Percolator doesn't handle \(subtype) requests"))
        case .controlCancelled(let requestID):
            guard pending.removeValue(forKey: requestID) != nil else { return }
            hub.publish(.permissionResolved(PermissionResolution(requestID: requestID, outcome: .cancelled)), for: agentID)
            if pending.isEmpty, inTurn { await report(.resumed) }
        }
    }

    private func ended(_ source: ManagedProcess, with termination: Termination) async {
        if source === retiring {
            retiring = nil
            return
        }
        guard source === process else { return }
        process = nil
        reader = nil
        idleTimer?.cancel()
        idleTimer = nil
        let wasInTurn = inTurn
        inTurn = false
        pending.removeAll()
        if expectingExit {
            expectingExit = false
            await report(.exited(nil))
            return
        }
        guard wasInTurn || termination != .exited(0) else {
            await report(.exited(nil))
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
        await report(.exited(AgentExit(reason: .crashed, message: summary + lastLine, at: now())))
    }

    private func scheduleIdleTimer() {
        idleTimer?.cancel()
        let timeout = idleTimeout
        idleTimer = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            await self?.retireIfIdle()
        }
    }

    /// Ends an idle process; the next prompt launches a new one that resumes the session.
    private func retireIfIdle() async {
        guard !inTurn, let process else { return }
        idleTimer = nil
        self.process = nil
        reader = nil
        retiring = process
        await process.terminate()
        await report(.exited(nil))
    }
}
