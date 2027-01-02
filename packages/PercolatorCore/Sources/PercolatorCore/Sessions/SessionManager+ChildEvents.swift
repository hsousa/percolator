import Foundation
import os
import PercolatorProtocol

private let childEventLogger = Logger(subsystem: "dev.percolator.daemon", category: "child-events")

/// Child events (#700, ADR 0012): a child's report, needs-you or crash prompts its parent with a turn (`TurnKind.childEvent`:
/// the transcript row is an info notice, never the person's message), so an orchestrator reacts instead of polling.
/// Each goes to the agent that started the child or declared the plan (ADR 0056), else to the session's default agent.
/// Events wait in memory per parent (lost with the daemon: the children's outcomes and requests stay on their sessions).
/// While that agent runs a turn they accumulate and go out as one turn once it settles successfully; after an
/// unsuccessful end (a stop, a failure) they wait for the next event or settle. An archived parent drops them; an event
/// about a child no longer parented by it (detached, archived-away) is dropped at delivery, except the detach and archive notices.
/// An agent added by another one of its session (#1454) tells that one the same way, and only it: never the parent session,
/// and nobody once it closed.
extension SessionManager {
    /// Makes the supervisor tell this manager when a child's agent needs the person or crashes. Call once, with `installQueueHooks`.
    func installChildEventHooks() async {
        await agents.setChildSignalHandler { [weak self] session, agent, signal in
            await self?.noteChildSignal(signal, from: session, agent: agent)
        }
    }

    /// How many events wait for `parent`'s next turn.
    func pendingChildEventCount(for parent: SessionID) -> Int { childEvents[parent]?.count ?? 0 }

    /// A report of `agent` stored (`reportSession`): queued for whoever started it, the agent that added it or the parent.
    func noteChildReported(_ outcome: SessionOutcome, by agent: AgentID, in session: Session) async {
        await enqueue(.reported(outcome.state, outcome.summary), of: agent, in: session)
    }

    /// The person closed an agent another one added: that one hears it.
    func noteAgentClosed(_ agent: Agent, name: String, in session: Session) async {
        guard let adder = agent.addedBy else { return }
        await enqueueAgentEvent(.closed, name: name, for: adder, in: session)
    }

    /// `child`'s work landed and its own outcome stayed as it was.
    func noteChildLanded(_ child: Session, on branch: String?) async {
        await enqueueChildEvent(ChildEvent(child: child.id, childName: child.name, kind: .landed(branch: branch), agent: child.parentAgentID), of: child)
    }

    /// `kind` happened to `agent` of `session`.
    private func enqueue(_ kind: ChildEvent.Kind, of agent: AgentID?, in session: Session) async {
        if let agent = session.ownedAgents.first(where: { $0.id == agent }), let adder = agent.addedBy {
            // Closed since: what its stopping process still said is nobody's news, least of all the parent session's.
            guard session.agents.contains(where: { $0.id == agent.id }) else { return }
            await enqueueAgentEvent(kind, name: await agentName(agent), for: adder, in: session)
        } else {
            await enqueueChildEvent(ChildEvent(child: session.id, childName: session.name, kind: kind, agent: session.parentAgentID), of: session)
        }
    }

    private func enqueueAgentEvent(_ kind: ChildEvent.Kind, name: String, for adder: AgentID, in session: Session) async {
        guard session.status != .archived, session.agents.contains(where: { $0.id == adder }) else { return }
        append(ChildEvent(childName: name, kind: kind, agent: adder, isAboutAgent: true), to: session.id)
        await deliverChildEvents(to: session.id)
    }

    /// A child's agent, or one another agent added, needs the person or crashed.
    func noteChildSignal(_ signal: ChildSignal, from sessionID: SessionID, agent: AgentID? = nil) async {
        guard let child = await store.session(sessionID) else { return }
        let kind: ChildEvent.Kind
        switch signal {
        case let .needsYou(request): kind = .needsYou(tool: request.tool, detail: request.detail)
        case let .crashed(exit):
            guard exit.reason != .daemonRestart else { return }
            kind = .crashed(exit.message)
        }
        await enqueue(kind, of: agent, in: child)
    }

    /// The person detached `child` from `parent` (`parentID` already cleared): `starter`, its agent there, hears it once.
    func noteChildDetached(_ child: SessionID, from parent: SessionID, startedBy starter: AgentID? = nil) async {
        guard let session = await store.session(child), let parentSession = await store.session(parent), parentSession.status != .archived else { return }
        append(ChildEvent(child: child, childName: session.name, kind: .detached, agent: starter), to: parent)
        await deliverChildEvents(to: parent)
    }

    /// The person archived `child` (#1268; not `parent`'s own tool): the parent hears it once, also when it was its last.
    func noteChildArchived(_ child: SessionID, from parent: SessionID) async {
        guard let session = await store.session(child), let parentSession = await store.session(parent), parentSession.status != .archived else { return }
        append(ChildEvent(child: child, childName: session.name, kind: .archived, agent: session.parentAgentID), to: parent)
        await deliverChildEvents(to: parent)
    }

    /// An answer about `parent`'s own plan (#1069) or project request (#1732): queued for its next turn like a child's event.
    func enqueuePlanEvent(_ event: ChildEvent, for parent: SessionID) async {
        guard let parentSession = await store.session(parent), parentSession.status != .archived else { return }
        append(event, to: parent)
        await deliverChildEvents(to: parent)
    }

    private func enqueueChildEvent(_ event: ChildEvent, of child: Session) async {
        guard let parent = child.parentID else { return }
        guard let parentSession = await store.session(parent), parentSession.status != .archived else { return }
        append(event, to: parent)
        await deliverChildEvents(to: parent)
    }

    func append(_ event: ChildEvent, to parent: SessionID) {
        var pending = childEvents[parent, default: []]
        // One batch never grows without bound: the newest events matter, the oldest are dropped.
        if pending.count >= Self.maxPendingChildEvents { pending.removeFirst(pending.count - Self.maxPendingChildEvents + 1) }
        pending.append(event)
        childEvents[parent] = pending
    }

    /// Drops what waits for `parent` (it was archived).
    func dropChildEvents(of parent: SessionID) { childEvents.removeValue(forKey: parent) }

    /// Whether something waits for `agent`'s next turn, as `session` stands: a child event or a message.
    func hasWaitingEvents(for agent: AgentID, in session: Session) -> Bool {
        (childEvents[session.id] ?? []).contains { session.recipient(for: $0.agent) == agent }
            || (sessionMessages[session.id] ?? []).contains { session.recipient(for: $0.toAgent) == agent }
    }

    /// Starts a turn on each agent of `parent` that events wait for (`only`: just that one), with all of its events, unless
    /// it runs a turn (its settle comes back here), the daemon drains, or nothing can start. `turnSettled` calls it for the
    /// agent that settled, only after a successful end. A session without agents keeps them for the next one.
    func deliverChildEvents(to parent: SessionID, only: AgentID? = nil) async {
        guard let waiting = childEvents[parent], !waiting.isEmpty, let session = await store.session(parent) else { return }
        for agent in session.recipients(for: waiting.map(\.agent)) where only == nil || agent == only {
            await deliverChildEvents(to: parent, agent: agent)
        }
    }

    private func deliverChildEvents(to parent: SessionID, agent: AgentID) async {
        await startWaitingTurn(on: agent, in: parent) { current, live, project in
            let mine = (childEvents[parent] ?? []).filter { current.recipient(for: $0.agent) == agent }
            guard !mine.isEmpty else { return }
            let others = (childEvents[parent] ?? []).filter { current.recipient(for: $0.agent) != agent }
            childEvents[parent] = others.isEmpty ? nil : others
            // Events about children this parent no longer has are stale; a detach notice is the one about exactly that.
            var events: [ChildEvent] = []
            for event in mine {
                // The one that added the agent closed: nobody else asked for this.
                if event.isAboutAgent || event.kind == .setupTrusted { if event.agent == agent { events.append(event) }; continue }
                if event.kind == .detached || event.kind == .archived || event.isAboutPlan || event.isAboutProject { events.append(event); continue }
                if let child = event.child, await store.session(child)?.parentID == parent { events.append(event) }
            }
            guard !events.isEmpty, let prompt = await agents.continuationPrompt(ChildEvent.body(for: events), for: live) else { return }
            do {
                try await agents.startTurn(prompt, agent: agent, in: current, project: project, kind: .childEvent(notice: ChildEvent.notice(for: events)))
                await forgetHeardProjectRequests(events.compactMap(\.projectRequest), in: parent)
            } catch {
                childEventLogger.error("Couldn't prompt \(parent.local, privacy: .public) about its children: \(String(describing: error), privacy: .public)")
                // Kept for the next try (an event or a settle), ahead of anything that arrived meanwhile.
                childEvents[parent] = events + (childEvents[parent] ?? [])
            }
        }
    }

    /// Runs `body` under `session`'s operation guard with its state then, when a turn the daemon starts may begin on `agent`:
    /// it is idle, the session usable, and nothing is shutting down or draining. A prompt to another agent waits meanwhile.
    func startWaitingTurn(
        on agent: AgentID, in session: SessionID, _ body: (_ current: Session, _ agent: Agent, _ project: Project) async -> Void
    ) async {
        guard !shuttingDown, !draining, let found = await store.session(session), found.status != .archived, found.status != .missing,
              await !agents.isInTurn(agent) else { return }
        // A removal of the project holds every guard while it waits for the merge queue, which may be the caller here.
        guard await waitForOperation(on: session, unlessRemoving: found.projectID) else { return }
        promptingAgents[session] = agent
        defer {
            promptingAgents[session] = nil
            endOperation(on: session)
        }
        guard !shuttingDown, !draining, let current = await store.session(session), current.status != .archived, current.status != .missing,
              let project = await store.project(current.projectID), let live = current.agents.first(where: { $0.id == agent }),
              await !agents.isInTurn(agent) else { return }
        await body(current, live, project)
    }

    /// Every parent with events waiting (a drain that ended, a cancelled one).
    func deliverAllChildEvents() async {
        for parent in Array(childEvents.keys) { await deliverChildEvents(to: parent) }
    }

    static let maxPendingChildEvents = 64
}

extension Session {
    /// Who takes things meant for `agents` (nil = no one in particular), each once, in order; none without agents.
    func recipients(for agents: [AgentID?]) -> [AgentID] {
        agents.reduce(into: []) { found, agent in
            if let recipient = recipient(for: agent), !found.contains(recipient) { found.append(recipient) }
        }
    }
}
