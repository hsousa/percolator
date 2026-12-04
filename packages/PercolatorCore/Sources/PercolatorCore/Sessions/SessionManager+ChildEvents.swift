import Foundation
import os
import PercolatorProtocol

private let childEventLogger = Logger(subsystem: "dev.percolator.daemon", category: "child-events")

/// Child events (#700, ADR 0012): a child's report, needs-you or crash prompts its parent with a turn (`TurnKind.childEvent`:
/// the transcript row is an info notice, never the person's message), so an orchestrator reacts instead of polling.
/// Events wait in memory per parent (lost with the daemon: the children's outcomes and requests stay on their sessions).
/// While the parent's agent runs a turn they accumulate and go out as one turn once it settles successfully; after an
/// unsuccessful end (a stop, a failure) they wait for the next event or settle. An archived parent drops them; an event
/// about a child no longer parented by it (detached, archived-away) is dropped at delivery, except the detach and archive notices.
extension SessionManager {
    /// Makes the supervisor tell this manager when a child's agent needs the person or crashes. Call once, with `installQueueHooks`.
    func installChildEventHooks() async {
        await agents.setChildSignalHandler { [weak self] session, signal in
            await self?.noteChildSignal(signal, from: session)
        }
    }

    /// How many events wait for `parent`'s next turn.
    func pendingChildEventCount(for parent: SessionID) -> Int { childEvents[parent]?.count ?? 0 }

    /// A child's report stored (`reportSession`): queued for its parent, if it has one.
    func noteChildReported(_ child: Session) async {
        guard let outcome = child.outcome else { return }
        await enqueueChildEvent(ChildEvent(child: child.id, childName: child.name, kind: .reported(outcome.state, outcome.summary)), of: child)
    }

    /// A child's agent needs the person or crashed.
    func noteChildSignal(_ signal: ChildSignal, from sessionID: SessionID) async {
        guard let child = await store.session(sessionID) else { return }
        let kind: ChildEvent.Kind
        switch signal {
        case let .needsYou(request): kind = .needsYou(tool: request.tool, detail: request.detail)
        case let .crashed(exit):
            guard exit.reason != .daemonRestart else { return }
            kind = .crashed(exit.message)
        }
        await enqueueChildEvent(ChildEvent(child: child.id, childName: child.name, kind: kind), of: child)
    }

    /// The person detached `child` from `parent` (`parentID` already cleared): the parent hears it once.
    func noteChildDetached(_ child: SessionID, from parent: SessionID) async {
        guard let session = await store.session(child), let parentSession = await store.session(parent), parentSession.status != .archived else { return }
        append(ChildEvent(child: child, childName: session.name, kind: .detached), to: parent)
        await deliverChildEvents(to: parent)
    }

    /// The person archived `child` (#1268; not `parent`'s own tool): the parent hears it once, also when it was its last.
    func noteChildArchived(_ child: SessionID, from parent: SessionID) async {
        guard let session = await store.session(child), let parentSession = await store.session(parent), parentSession.status != .archived else { return }
        append(ChildEvent(child: child, childName: session.name, kind: .archived), to: parent)
        await deliverChildEvents(to: parent)
    }

    /// An answer about `parent`'s own plan (#1069): queued for its next turn like a child's event.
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

    private func append(_ event: ChildEvent, to parent: SessionID) {
        var pending = childEvents[parent, default: []]
        // One batch never grows without bound: the newest events matter, the oldest are dropped.
        if pending.count >= Self.maxPendingChildEvents { pending.removeFirst(pending.count - Self.maxPendingChildEvents + 1) }
        pending.append(event)
        childEvents[parent] = pending
    }

    /// Drops what waits for `parent` (it was archived).
    func dropChildEvents(of parent: SessionID) { childEvents.removeValue(forKey: parent) }

    /// Starts one turn on `parent`'s agent with every waiting event, unless a turn runs (its settle comes back here), the
    /// daemon drains, or nothing can start. `turnSettled` calls it only after a successful end.
    func deliverChildEvents(to parent: SessionID) async {
        guard !shuttingDown, !draining, childEvents[parent]?.isEmpty == false else { return }
        guard let session = await store.session(parent), session.status != .archived, session.status != .missing, let agent = session.agents.first,
              await !agents.isInTurn(agent.id) else { return }
        await waitForOperation(on: parent)
        defer { endOperation(on: parent) }
        guard !shuttingDown, !draining, let current = await store.session(parent), current.status != .archived, current.status != .missing,
              let project = await store.project(current.projectID), let live = current.agents.first(where: { $0.id == agent.id }),
              await !agents.isInTurn(agent.id) else { return }
        // Events about children this parent no longer has are stale; a detach notice is the one about exactly that.
        var events: [ChildEvent] = []
        for event in childEvents.removeValue(forKey: parent) ?? [] {
            if case .detached = event.kind { events.append(event); continue }
            if case .archived = event.kind { events.append(event); continue }
            if event.isAboutPlan { events.append(event); continue }
            if let child = event.child, await store.session(child)?.parentID == parent { events.append(event) }
        }
        guard !events.isEmpty, let prompt = await agents.continuationPrompt(ChildEvent.body(for: events), for: live) else { return }
        do {
            try await agents.startTurn(prompt, agent: live.id, in: current, project: project, kind: .childEvent(notice: ChildEvent.notice(for: events)))
        } catch {
            childEventLogger.error("Couldn't prompt \(parent.local, privacy: .public) about its children: \(String(describing: error), privacy: .public)")
            // Kept for the next try (an event or a settle), ahead of anything that arrived meanwhile.
            childEvents[parent] = events + (childEvents[parent] ?? [])
        }
    }

    /// Every parent with events waiting (a drain that ended, a cancelled one).
    func deliverAllChildEvents() async {
        for parent in Array(childEvents.keys) { await deliverChildEvents(to: parent) }
    }

    static let maxPendingChildEvents = 64
}
