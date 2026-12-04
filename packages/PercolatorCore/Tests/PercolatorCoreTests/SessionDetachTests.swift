import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #704 (ADR 0012): `session.detach` is the person's: a child stops belonging to its parent.
@Suite(.timeLimit(.minutes(1))) struct SessionDetachTests {
    private struct Rig {
        let f: ManagerFixture
        let parent: Session
        let child: Session
    }

    private func rig() async throws -> Rig {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.rootSession(in: project.id, named: "epic")
        // The child stays in its turn: one that ends or crashes prompts the parent, whose operation guard that delivery
        // holds while a test archives it (`sessionBusy`).
        try f.fake.enqueue(["#await", "#hang"])
        let created = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "child", workspace: .root, prompt: "go"), parentID: parent.id
        )
        return Rig(f: f, parent: parent, child: created.session)
    }

    private func stop(_ rig: Rig) async {
        let agents = await rig.f.allSessions().flatMap { $0.agents.map(\.id) }
        await rig.f.agents.stop(agents)
        rig.f.temp.remove()
    }

    private func expectCode(_ code: ProtocolError.Code, _ body: () async throws -> some Any) async {
        do {
            _ = try await body()
            Issue.record("expected \(code), but it succeeded")
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)")
        } catch {
            Issue.record("expected a ProtocolError, got \(error)")
        }
    }

    @Test func detachingClearsTheParentAndPublishesTheSession() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        #expect(rig.child.parentID == rig.parent.id)
        var events = rig.f.hub.subscribe().makeAsyncIterator()
        let detached = try await rig.f.manager.detachSession(rig.child.id)
        #expect(detached.parentID == nil)
        #expect(await rig.f.store.session(rig.child.id)?.parentID == nil)
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
        var published = false
        while let event = await events.next()?.event {
            if case .sessionUpserted(let session) = event, session.id == rig.child.id, session.parentID == nil { published = true; break }
        }
        #expect(published)
    }

    @Test func anUnknownSessionIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.notFound) { try await rig.f.manager.detachSession(SessionID(host: ManagerFixture.host, local: "nope")) }
    }

    @Test func aSessionWithoutAParentIsRefused() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.invalidRequest) { try await rig.f.manager.detachSession(rig.parent.id) }
    }

    @Test func detachingTwiceFailsTheSecondTime() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await rig.f.manager.detachSession(rig.child.id)
        await expectCode(.invalidRequest) { try await rig.f.manager.detachSession(rig.child.id) }
    }

    @Test func aChildOfAnArchivedParentIsAlreadyDetached() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.parent.id, removeWorktree: false, force: true, children: .keep))
        #expect(await rig.f.store.session(rig.child.id)?.parentID == nil, "archiving the parent detached it (#702)")
        await expectCode(.invalidRequest) { try await rig.f.manager.detachSession(rig.child.id) }
    }

    @Test func theDetachSurvivesAReload() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await rig.f.manager.detachSession(rig.child.id)
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let stored = try #require(await reloaded.session(rig.child.id))
        #expect(stored.parentID == nil)
    }

    @Test func aDetachedChildKeepsItsPlanItemSpentAndLeavesTheLiveCount() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let plan = SpawnPlan(
            id: "p", summary: "s", items: [SpawnPlanItem(id: "i", title: "t", purpose: "", childID: rig.child.id), SpawnPlanItem(id: "j", title: "u", purpose: "")],
            state: .approved, approvedBy: .person, requestedAt: ManagerFixture.now
        )
        _ = try await rig.f.store.updateSession(rig.parent.id) { $0.plan = plan }
        #expect(await rig.f.manager.liveChildren(of: rig.parent.id) == 1)
        _ = try await rig.f.manager.detachSession(rig.child.id)
        #expect(await rig.f.store.session(rig.parent.id)?.plan?.items.first?.childID == rig.child.id)
        #expect(await rig.f.manager.liveChildren(of: rig.parent.id) == 0)
    }

    @Test func detachingIsPersonOnlyAndRoutedByTheHandler() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let target = SessionTarget(sessionID: rig.child.id)
        #expect(PersonOnly.candidate(.sessionDetach(target)) == .answer)
        let handler = RequestHandler(
            manager: rig.f.manager, store: rig.f.store, agents: rig.f.agents, terminals: rig.f.terminals, hostID: ManagerFixture.host, gate: .test
        )
        guard case .session(let detached) = await handler.handle(.sessionDetach(target)) else { Issue.record("expected a session"); return }
        #expect(detached.id == rig.child.id && detached.parentID == nil)
    }
}
