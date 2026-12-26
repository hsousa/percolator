import Foundation
import os
import PercolatorProtocol

private let mergeQueueLogger = Logger(subsystem: "dev.percolator.daemon", category: "merge-queue")

/// What the merge queue does to sessions (#1591, ADR 0061): a returned entry starts a turn, a landed one sets the outcome
/// given at submission, tells a parent and may archive the session. Read `docs/internals/merge-queue.md` (Sessions) first.
/// None of it waits for the guard of a session whose project is being removed: the removal waits for the queue.
extension SessionManager {
    /// The project's landing settings with the target branch's `files` (ADR 0063).
    func landingSettings(_ id: ProjectID, files: [LandingFile]) async -> LandingSettings? {
        guard let project = await store.project(id) else { return nil }
        return await configs.landing(for: project, files: files)
    }

    // MARK: Archive

    /// Whether the session is archived, being archived or gone: a submission is taken back.
    func isLeaving(_ id: SessionID) async -> Bool {
        if archivingSessions.contains(id) { return true }
        guard let session = await store.session(id) else { return true }
        return session.status == .archived
    }

    /// Refuses `sessionQueued` while work of the session is in the queue, `force` or not, unless `removeFromQueue` can take it
    /// out. Changes nothing. The session is marked archiving already, so no submission comes in after this.
    func checkQueued(_ session: Session, params: SessionArchiveParams) async throws {
        switch await mergeQueue?.hold(session.id, session.projectID) ?? .none {
        case .none: return
        case .waiting where params.removeFromQueue == true: return
        case .waiting:
            throw ProtocolError(
                code: .sessionQueued,
                message: "\(session.name) has work in the merge queue: archive it when that landed, or take it out of the queue first.")
        case .pushing: throw Self.isPushing(session)
        }
    }

    /// With `removeFromQueue`: takes the session's work out, once nothing else would refuse the archive.
    func withdrawQueued(_ session: Session, project: Project, params: SessionArchiveParams) async throws {
        guard let mergeQueue, await mergeQueue.hold(session.id, project.id) != .none else { return }
        try await checkQueued(session, params: params)
        try await checkParentRefusals(session, project: project, params: params)
        guard await mergeQueue.withdraw(session.id, project.id) else { throw Self.isPushing(session) }
    }

    private static func isPushing(_ session: Session) -> ProtocolError {
        ProtocolError(code: .sessionQueued, message: "\(session.name)'s work is being pushed: it lands or comes back in a moment. Try again then.")
    }

    /// As `checkQueued`, for the children archived with their parent, before any is touched.
    func checkQueuedChildren(_ children: [Session], params: SessionArchiveParams) async throws {
        var queued: [Session] = []
        for child in children {
            do { try await checkQueued(child, params: params) } catch { queued.append(child) }
        }
        guard !queued.isEmpty else { return }
        throw ProtocolError(
            code: .sessionQueued,
            message: "Work of \(queued.map(\.name).joined(separator: ", ")) is in the merge queue: wait for it to land, or take it out first.",
            children: queued.map { ArchiveChild(sessionID: $0.id, name: $0.name) })
    }

    // MARK: Returned

    /// Starts a turn about the returned `entry` on the agent that submitted it, or the session's default one if it closed.
    func takeReturned(_ entry: MergeQueueEntry) async -> MergeQueueDelivery {
        guard !shuttingDown, !draining, !removingProjects.contains(entry.projectID) else { return .later }
        guard let session = await store.session(entry.sessionID), session.status != .archived else { return .impossible(isGone: true) }
        guard session.status != .missing, let agentID = session.recipient(for: entry.agentID),
              let agent = session.agents.first(where: { $0.id == agentID }) else { return .impossible(isGone: false) }
        guard agent.limit == nil, await !agents.isInTurn(agentID) else { return .later }
        var result = MergeQueueDelivery.later
        await startWaitingTurn(on: agentID, in: session.id) { current, live, project in
            // Reached while it waited.
            guard live.limit == nil else { return }
            guard let prompt = await agents.continuationPrompt(MergeQueueText.returnedBody(entry, branch: entry.target?.branch), for: live) else {
                result = .impossible(isGone: false)
                return
            }
            returnTurns[agentID] = (entry.projectID, entry.id, await agents.turnsStarted(agentID) + 1)
            do {
                try await agents.startTurn(
                    prompt, agent: agentID, in: current, project: project,
                    kind: .mergeQueue(notice: MergeQueueText.returnedNotice(entry), landing: entry.summary()))
                result = .taken
            } catch {
                returnTurns[agentID] = nil
                mergeQueueLogger.error("Couldn't tell \(current.id.local, privacy: .public) of its returned work: \(String(describing: error), privacy: .public)")
                result = (error as? ProtocolError)?.code == .sessionBusy ? .later : .impossible(isGone: false)
            }
        }
        return result
    }

    /// Turn number `turn` of `agentID` settled (the daemon's own ones too: work may have come back during one): whether one
    /// about returned work got through, and room for what waits. The late settle of an earlier turn leaves a newer one's mark.
    func settleReturned(_ agentID: AgentID, session sessionID: SessionID, succeeded: Bool, turn: Int?) async {
        guard let mergeQueue else { return }
        var told = returnTurns[agentID]
        if let mark = told, let turn, mark.turn > turn { told = nil } else { returnTurns[agentID] = nil }
        guard let session = await store.session(sessionID) else { return }
        if let told, !succeeded, session.agents.first(where: { $0.id == agentID })?.limit != nil {
            // Refused for its usage limit: the reset offers it again.
            await mergeQueue.notTaken(told.project, told.entry)
        } else if succeeded {
            await mergeQueue.deliver(session.projectID)
        }
    }

    // MARK: Landed

    /// Sets the outcome given at submission on the agent that submitted (else the default one) and tells the parent.
    /// The session's own later word goes first: an outcome reported since, a turn started since, or new work in the checkout.
    func noteLanded(_ entry: MergeQueueEntry) async {
        guard let session = await store.session(entry.sessionID), session.status != .archived else { return }
        if let wanted = entry.outcome, let agentID = session.recipient(for: entry.agentID),
           await !hasMovedOn(session, agent: agentID, since: entry) {
            let isAwaiting = handoffsAwaitingLanding.contains(agentID)
            let outcome = SessionOutcome(state: wanted.state, summary: Self.reportSummary(wanted.summary), at: now())
            if let stored = try? await store.updateSession(session.id, { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      !Self.hasNewerWord(session.agents[index], than: entry, handoffAwaitsLanding: isAwaiting) else { return }
                session.agents[index].outcome = outcome
            }), stored.agents.first(where: { $0.id == agentID })?.outcome == outcome {
                handoffsAwaitingLanding.remove(agentID)
                await noteChildReported(outcome, by: agentID, in: stored)
                return
            }
        }
        await noteChildLanded(session, on: entry.target?.branch)
    }

    /// A prompt of the person's that got a turn (`notePersonTurn`) or an outcome reported after the submission. A hand-off of
    /// the work that landed now is not newer.
    private static func hasNewerWord(_ agent: Agent, than entry: MergeQueueEntry, handoffAwaitsLanding: Bool) -> Bool {
        if entry.movedOn == true { return true }
        guard let outcome = agent.outcome, outcome.at > entry.submittedAt, !outcome.isInferred else { return false }
        return !(outcome.state == .handoff && handoffAwaitsLanding)
    }

    private func hasMovedOn(_ session: Session, agent agentID: AgentID, since entry: MergeQueueEntry) async -> Bool {
        guard let agent = session.agents.first(where: { $0.id == agentID }),
              !Self.hasNewerWord(agent, than: entry, handoffAwaitsLanding: handoffsAwaitingLanding.contains(agentID)) else { return true }
        return await hasNewWork(session, since: entry)
    }

    /// A prompt of `agentID` got its turn: work it submitted before no longer has its last word. The daemon's own prompts
    /// (compactions, "continue" after one or after a limit) ask for nothing new, and one that never ran says nothing.
    func notePersonTurn(_ text: String, origin: PromptOrigin?, agent agentID: AgentID, in session: Session) async {
        guard origin == nil, !text.hasPrefix("/compact"), text != Self.compactContinuePrompt, text != Self.limitResumePrompt else { return }
        await mergeQueue?.movedOn(session.projectID, session.id, agentID)
    }

    /// Whether the checkout holds anything but what was submitted or landed. A folder that is gone holds nothing.
    private func hasNewWork(_ session: Session, since entry: MergeQueueEntry) async -> Bool {
        guard let project = await store.project(session.projectID) else { return false }
        let checkout = session.workspace(in: project)
        guard await BlockingIO.runToCompletion({ FileManager.default.fileExists(atPath: checkout.path) }) else { return false }
        do {
            guard try await [entry.commit, entry.head].contains(worktrees.headCommit(of: checkout)) else { return true }
            return try await worktrees.hasUncommittedChanges(checkout)
        } catch {
            return true
        }
    }

    /// Archive When Landed: archives the session as the person would without `force`; else why not.
    func archiveLanded(_ entry: MergeQueueEntry) async -> String? {
        guard let session = await store.session(entry.sessionID), session.status != .archived else { return nil }
        if entry.outcome?.state == .handoff { return "a step is left for you" }
        if await hasNewWork(session, since: entry) { return "the checkout has new work" }
        do {
            _ = try await archiveSession(
                SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false, ifIdle: true), tellsParent: true)
            return nil
        } catch let error as ProtocolError {
            return error.message
        } catch {
            return String(describing: error)
        }
    }

    /// The row that says the work landed, whatever became of the session's outcome.
    func announceLanded(_ entry: MergeQueueEntry) async {
        await post(AgentNotice(level: .info, text: MergeQueueText.landedNotice(entry), sentAt: now(), landing: entry.summary()), for: entry)
    }

    /// `text` as a warning row in the transcript of the agent that submitted `entry`.
    func noteMergeQueue(_ text: String, for entry: MergeQueueEntry) async {
        await post(AgentNotice(level: .warning, text: "Merge queue: \(text)", sentAt: now(), landing: entry.summary(notice: text)), for: entry)
    }

    /// Archived too: Archive When Landed runs before the last notice.
    private func post(_ notice: AgentNotice, for entry: MergeQueueEntry) async {
        guard let session = await store.session(entry.sessionID), let agent = session.recipient(for: entry.agentID) else { return }
        await agents.post(notice, to: agent)
    }
}
