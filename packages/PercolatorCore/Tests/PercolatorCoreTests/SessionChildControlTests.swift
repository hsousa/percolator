import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #702 (ADR 0012): `session.stop` interrupts a child's turn; archiving a parent detaches its children.
@Suite(.timeLimit(.minutes(1))) struct SessionChildControlTests {
    private struct Rig {
        let f: ManagerFixture
        let project: Project
        let parent: Session
        let child: Session
    }

    private func rig() async throws -> Rig {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.rootSession(in: project.id, named: "epic")
        let child = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "child", workspace: .root), parentID: parent.id
        ).session
        return Rig(f: f, project: project, parent: parent, child: child)
    }

    private func finish(_ rig: Rig) async {
        let agents = await rig.f.allSessions().flatMap { $0.agents.map(\.id) }
        await rig.f.agents.stop(agents)
        rig.f.temp.remove()
    }

    /// `children: keep` (#1268): the parent's archive detaches its children instead of asking.
    private func archive(_ id: SessionID, force: Bool = false) -> SessionArchiveParams {
        SessionArchiveParams(sessionID: id, removeWorktree: false, force: force, children: .keep)
    }

    // MARK: stop

    @Test func stoppingInterruptsARunningTurn() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        let agent = try #require(rig.child.agents.first?.id)
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.text("Done"), FakeLine.result("Done")])
        try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        #expect(await waitFor { await rig.f.store.session(rig.child.id)?.status == .running })

        _ = try await rig.f.manager.stopSession(rig.child.id)
        #expect(await waitFor { await rig.f.store.session(rig.child.id)?.status == .idle })
    }

    @Test func stoppingAnIdleChildChangesNothing() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        let stopped = try await rig.f.manager.stopSession(rig.child.id)
        #expect(stopped.id == rig.child.id && stopped.status == rig.child.status && stopped.parentID == rig.parent.id)
    }

    @Test func stoppingAnUnknownSessionIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.stopSession(SessionID(host: ManagerFixture.host, local: "nope"))
        }
    }

    // MARK: parent archived -> children detach

    @Test func archivingTheParentDetachesItsChildrenAndTheyKeepRunning() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        let second = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: rig.project.id, name: "second", workspace: .root), parentID: rig.parent.id
        ).session
        let unrelated = try await rig.f.rootSession(in: rig.project.id, named: "elsewhere")
        let other = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: rig.project.id, name: "other", workspace: .root), parentID: unrelated.id
        ).session

        _ = try await rig.f.manager.archiveSession(archive(rig.parent.id))

        for id in [rig.child.id, second.id] {
            let stored = try #require(await rig.f.store.session(id))
            #expect(stored.parentID == nil)
            #expect(stored.status != .archived, "a detached child keeps running")
        }
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
        #expect(await rig.f.store.session(other.id)?.parentID == unrelated.id, "another parent's child stays attached")
    }

    @Test func theDetachSurvivesAReload() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        _ = try await rig.f.manager.archiveSession(archive(rig.parent.id))
        #expect(await rig.f.store.session(rig.child.id)?.parentID == nil, "the detached child is what clients are sent")
        await rig.f.store.flush()
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(try #require(await reloaded.session(rig.child.id)).parentID == nil)
    }

    @Test func aRefusedArchiveLeavesTheChildrenAttached() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        let agent = try #require(rig.parent.agents.first?.id)
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.text("Done"), FakeLine.result("Done")])
        var events = rig.f.hub.subscribe().makeAsyncIterator()
        try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: rig.parent.id, from: .idle, until: .running)

        await #expect(throws: ProtocolError.self) { try await rig.f.manager.archiveSession(archive(rig.parent.id)) }
        #expect(await rig.f.store.session(rig.child.id)?.parentID == rig.parent.id)
    }

    @Test func archivingAChildDoesNotTouchItsParentOrSiblings() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        let sibling = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: rig.project.id, name: "sibling", workspace: .root), parentID: rig.parent.id
        ).session
        _ = try await rig.f.manager.archiveSession(archive(rig.child.id))
        #expect(await rig.f.store.session(sibling.id)?.parentID == rig.parent.id)
        #expect(await rig.f.store.session(rig.parent.id)?.status != .archived)
    }

    @Test func theParentHearsNothingWhenItsChildrenDetachOnArchive() async throws {
        let rig = try await rig()
        defer { Task { await finish(rig) } }
        _ = try await rig.f.manager.archiveSession(archive(rig.parent.id))
        #expect(await rig.f.manager.childEvents[rig.parent.id]?.isEmpty ?? true)
    }
}
