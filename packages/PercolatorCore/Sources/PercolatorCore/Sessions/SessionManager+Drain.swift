import Foundation
import os
import PercolatorProtocol

private let drainLogger = Logger(subsystem: "dev.percolator.daemon", category: "drain")

/// A turn the previous daemon's end cut short (`SessionManager.reconcile`), continued once by the next start (#494).
struct InterruptedTurn: Equatable, Sendable {
    var agentID: AgentID
    var sessionID: SessionID
    /// A permission request or question was waiting on the person.
    var pendingRequest: Bool
}

/// "Restart when idle" (#494, ADR 0006), the session side: while `draining`, prompts queue and nothing new starts
/// (`deliver`, `turnSettled`, `queueSendNow`, idle compaction); the next daemon continues the turns a restart cut short and
/// sends the queues a drain held.
extension SessionManager {
    /// Starts or ends holding. Ending without a restart (a cancelled drain) sends every held queue on, in the background
    /// (the cancel answers at once; `heldQueueResume` is that work, for tests).
    func setDraining(_ on: Bool) async {
        guard draining != on else { return }
        draining = on
        guard !on else { return }
        heldQueueResume = Task { await self.resumeHeldQueues() }
    }

    /// Waits for the held queues a release sent on (`setDraining(false)`) to start: a drain that reads its blockers right
    /// after releasing would otherwise find them idle and stop with them still held (#1234).
    func heldQueuesResumed() async {
        await heldQueueResume?.value
    }

    /// What the drain still waits for (`AgentSupervisor.drainBlockers`), plus each session an operation holds that has
    /// none: a prompt past `deliver`'s check may still be starting its turn.
    func drainBlockers() async -> [DrainBlocker] {
        var blockers = await agents.drainBlockers(in: store.snapshot.sessions)
        let listed = Set(blockers.map(\.sessionID))
        for session in sessionsInOperation.subtracting(listed).sorted(by: { $0.local < $1.local }) {
            blockers.append(DrainBlocker(kind: .turn, sessionID: session))
        }
        return blockers
    }

    /// The drain is done and the daemon about to stop: running queues load running in the next daemon.
    func holdQueuesForRestart() async {
        await agents.holdQueuesForRestart(in: store.snapshot.sessions)
    }

    /// After start (off the start path, which never waits for it): continues each turn `reconcile` found cut short, then
    /// sends the queues a drain held for the agents left idle. One continuation per cut turn: one that a restart cuts
    /// short in turn (its mark still there) is not continued again.
    func continueInterruptedTurns() async {
        let turns = interruptedAtStart
        interruptedAtStart = []
        for turn in turns { await continueTurn(turn) }
        await resumeHeldQueues()
    }

    /// Sends the head of every running queue whose agent is idle (`startHeldQueue`).
    func resumeHeldQueues() async {
        for agentID in await agents.runningQueues(in: store.snapshot.sessions) {
            await startHeldQueue(agentID)
        }
        await deliverAllChildEvents()
        await deliverAllSessionMessages()
        await mergeQueue?.deliver(nil)
    }

    private func continueTurn(_ turn: InterruptedTurn) async {
        guard !shuttingDown, !draining, let session = await store.session(turn.sessionID), let project = await store.project(session.projectID) else { return }
        let marks = ContinuationMarks(directory: paths.projectDirectory(session.projectID).appending(path: "continuing", directoryHint: .isDirectory))
        guard !marks.take(turn.agentID) else {
            drainLogger.info("\(turn.agentID.local, privacy: .public)'s continuation was cut short too: not continued again")
            return
        }
        await waitForOperation(on: session.id)
        defer { endOperation(on: session.id) }
        guard !shuttingDown, !draining, let current = await store.session(session.id),
              let agent = current.agents.first(where: { $0.id == turn.agentID }),
              ContinuationRules.continues(session: current, agent: agent),
              await !agents.isInTurn(agent.id) else { return }
        let killed = await agents.book(for: agent.id, in: current).stoppedAtLoad.map(\.title)
        let body = TurnContinuation.body(pendingRequest: turn.pendingRequest, killedTasks: killed)
        guard let prompt = await agents.continuationPrompt(body, for: agent) else { return }
        marks.set(agent.id)
        continuing.insert(agent.id)
        do {
            try await agents.startTurn(
                prompt, agent: agent.id, in: current, project: project,
                kind: .continuation(notice: TurnContinuation.noticeText)
            )
        } catch {
            continuing.remove(agent.id)
            marks.clear(agent.id)
            drainLogger.error("Couldn't continue \(agent.id.local, privacy: .public)'s turn: \(String(describing: error), privacy: .public)")
        }
    }

    /// A turn of `agentID` settled: a continuation's mark goes (it ran to its end, whatever the outcome).
    func clearContinuationMark(_ agentID: AgentID, session sessionID: SessionID) async {
        guard continuing.remove(agentID) != nil, let session = await store.session(sessionID) else { return }
        ContinuationMarks(directory: paths.projectDirectory(session.projectID).appending(path: "continuing", directoryHint: .isDirectory))
            .clear(agentID)
    }
}

/// Which cut turns are continued (pure): still the agent's last word (no turn since: a turn start clears `lastExit`).
enum ContinuationRules {
    static func continues(session: Session, agent: Agent) -> Bool {
        session.status != .archived && session.status != .missing && agent.conversationID != nil
            && agent.limit == nil && agent.turn == nil && agent.lastExit?.reason == .daemonRestart
    }
}

/// Per project: one empty file per agent whose continuation (#494) is in flight, `<project dir>/continuing/<agent local>`.
/// Set before the continuation starts and cleared when it settles, so a mark found at the next start means the
/// continuation itself was cut short (never continued twice).
struct ContinuationMarks: Sendable {
    let directory: URL

    private func url(for id: AgentID) -> URL? {
        guard PercolatorPaths.isSafeFileName(id.local) else { return nil }
        return directory.appending(path: id.local, directoryHint: .notDirectory)
    }

    func set(_ id: AgentID) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(atPath: url.path, contents: Data())
    }

    func clear(_ id: AgentID) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Whether the agent had a mark, removing it.
    func take(_ id: AgentID) -> Bool {
        guard let url = url(for: id), FileManager.default.fileExists(atPath: url.path) else { return false }
        clear(id)
        return true
    }
}
