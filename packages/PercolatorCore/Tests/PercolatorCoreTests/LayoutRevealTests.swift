import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `layout.reveal` (#67): the tab must be open; a collapsed bottom/side region is un-collapsed through the normal layout
/// path (persisted, `session.upserted`); then the one-shot `layout.revealed` is published. Nothing else is stored.
@Suite(.timeLimit(.minutes(1))) struct LayoutRevealTests {
    private func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    private func reveal(_ h: RequestHandler, _ session: SessionID, _ surface: Surface) async -> Response {
        await h.handle(.layoutReveal(LayoutRevealParams(sessionID: session, surface: surface)))
    }

    /// Events published after `seq`, read until (and including) the first `layout.revealed`.
    private func eventsUntilReveal(_ events: inout AsyncStream<SequencedEvent>.Iterator) async -> [Event] {
        var seen: [Event] = []
        while let next = await events.next() {
            seen.append(next.event)
            if case .layoutRevealed = next.event { break }
        }
        return seen
    }

    @Test func revealingATabInAnExpandedRegionPublishesOnlyTheReveal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        let session = try await f.rootSession()
        let agent = try #require(session.agents.first?.id)
        let before = try #require(await f.store.session(session.id))
        var events = f.hub.subscribe().makeAsyncIterator()
        let response = await reveal(h, session.id, .agent(agent))
        guard case .session(let answered) = response else { Issue.record("expected session, got \(response)"); return }
        #expect(answered == before)
        #expect(await f.store.session(session.id) == before)
        #expect(await eventsUntilReveal(&events) == [.layoutRevealed(LayoutRevealParams(sessionID: session.id, surface: .agent(agent)))])
    }

    @Test(arguments: [LayoutRegion.side, .bottom])
    func revealingATabInACollapsedRegionUncollapsesItFirst(region: LayoutRegion) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        let session = try await f.rootSession()
        _ = try await f.manager.applyLayout(LayoutApplyParams(sessionID: session.id, ops: [.openTab(.diff, in: region, at: nil), .setCollapsed(region, true)]))
        #expect(await f.store.session(session.id)?.effectiveLayout.isCollapsed(region) == true)
        var events = f.hub.subscribe().makeAsyncIterator()
        let response = await reveal(h, session.id, .diff)
        guard case .session(let answered) = response else { Issue.record("expected session, got \(response)"); return }
        #expect(!answered.effectiveLayout.isCollapsed(region))
        #expect(await f.store.session(session.id) == answered)
        let seen = await eventsUntilReveal(&events)
        #expect(seen == [.sessionUpserted(answered), .layoutRevealed(LayoutRevealParams(sessionID: session.id, surface: .diff))])
        // The un-collapse is an ordinary layout change: stored. The reveal itself is not.
        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(session.id)?.effectiveLayout.isCollapsed(region) == false)
    }

    @Test func aTabThatIsNotOpenIsNotFoundAndNothingIsPublished() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        let session = try await f.rootSession()
        let ghost = Surface.terminal(TerminalID(host: ManagerFixture.host, local: "ghost"))
        let seq = f.hub.lastSeq
        for surface in [Surface.diff, .files, ghost, .unknown(kind: "canvas", id: "x")] {
            let response = await reveal(h, session.id, surface)
            guard case .failure(let error) = response else { Issue.record("expected failure for \(surface), got \(response)"); continue }
            #expect(error.code == .notFound, "\(surface)")
        }
        #expect(f.hub.lastSeq == seq)
    }

    @Test func anUnknownSessionIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let response = await reveal(handler(f), SessionID(host: ManagerFixture.host, local: "nope"), .diff)
        guard case .failure(let error) = response else { Issue.record("expected failure, got \(response)"); return }
        #expect(error.code == .notFound)
    }

    @Test func anArchivedSessionIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        let session = try await f.rootSession()
        _ = try await f.manager.applyLayout(LayoutApplyParams(sessionID: session.id, ops: [.openTab(.diff, in: .side, at: nil), .setCollapsed(.side, true)]))
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true))
        let archived = await f.store.session(session.id)
        let seq = f.hub.lastSeq
        let response = await reveal(h, session.id, .diff)
        guard case .failure(let error) = response else { Issue.record("expected failure, got \(response)"); return }
        #expect(error.code == .invalidRequest)
        #expect(await f.store.session(session.id) == archived)
        #expect(f.hub.lastSeq == seq)
    }

    /// The reveal reaches every connection that gets `session.upserted` (remote ones too); a tool connection is told
    /// nothing (it asked).
    @Test func theRevealIsNotLocalOnlyAndNotAdmittedToTools() {
        let session = SessionID(host: ManagerFixture.host, local: "s")
        let event = Event.layoutRevealed(LayoutRevealParams(sessionID: session, surface: .diff))
        #expect(!DaemonServer.isLocalOnly(event))
        #expect(!ToolScope(sessionID: session, agentID: AgentID(host: ManagerFixture.host, local: "a")).admits(event))
    }
}
