import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1268 (decisions on #1244): archiving a parent with unfinished children asks first (`hasChildren`), then keeps them
/// running or archives them; work they would lose asks again (`childrenWouldLoseWork`) until `forceChildren`.
@Suite(.timeLimit(.minutes(1))) struct SessionArchiveChildrenTests {
    struct Rig {
        let f: ManagerFixture
        let project: Project
        let parent: Session
        var manager: SessionManager { f.manager }
    }

    /// A root parent; the pool on when `pooled` (children in `ptr-NN` slots).
    func rig(pooled: Bool = false) async throws -> Rig {
        let f = try await ManagerFixture.make(worktreeReuse: pooled)
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.rootSession(in: project.id, named: "epic")
        return Rig(f: f, project: project, parent: parent)
    }

    func child(_ r: Rig, _ name: String, workspace: WorkspaceRequest = .root, outcome: SessionOutcomeState? = nil) async throws -> Session {
        var child = try await r.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: name, workspace: workspace), parentID: r.parent.id
        ).session
        if let outcome {
            child = try await r.f.store.updateSession(child.id) { $0.agents[0].outcome = SessionOutcome(state: outcome, summary: "s", at: ManagerFixture.now) }
        }
        return child
    }

    func worktreeChild(_ r: Rig, _ name: String) async throws -> (Session, URL) {
        let session = try await child(r, name, workspace: .newWorktree(branch: nil, baseRef: nil))
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return (session, URL(fileURLWithPath: path, isDirectory: true))
    }

    func archive(
        _ r: Rig, children: SessionArchiveChildren? = nil, forceChildren: Bool = false, force: Bool = false, removeWorktree: Bool = false
    ) async throws -> Session {
        try await r.manager.archiveSession(SessionArchiveParams(
            sessionID: r.parent.id, removeWorktree: removeWorktree, force: force, children: children, forceChildren: forceChildren
        ))
    }

    func refusal(_ r: Rig, children: SessionArchiveChildren? = nil, forceChildren: Bool = false, force: Bool = false, removeWorktree: Bool = false) async -> ProtocolError? {
        await #expect(throws: ProtocolError.self) {
            try await archive(r, children: children, forceChildren: forceChildren, force: force, removeWorktree: removeWorktree)
        }
    }

    func status(_ r: Rig, _ session: Session) async -> SessionStatus? { await r.f.store.session(session.id)?.status }
    func parentID(_ r: Rig, _ session: Session) async -> SessionID? { await r.f.store.session(session.id)?.parentID }

    func finish(_ r: Rig) async {
        await r.f.manager.setAfterStopForTesting(nil)
        await r.f.agents.stop(await r.f.allSessions().flatMap { $0.agents.map(\.id) })
        r.f.temp.remove()
    }

    /// Nothing changed: parent live, children attached and live, nothing archiving.
    func expectUntouched(_ r: Rig, _ children: [Session]) async {
        #expect(await status(r, r.parent) != .archived)
        for child in children {
            #expect(await status(r, child) != .archived)
            #expect(await parentID(r, child) == r.parent.id)
        }
        #expect(await r.manager.archivingSessions.isEmpty)
    }

    func busy(_ r: Rig, _ session: Session) async throws {
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.text("Done"), FakeLine.result("Done")])
        var events = r.f.hub.subscribe().makeAsyncIterator()
        try await r.manager.prompt(AgentPromptParams(agentID: try #require(session.agents.first?.id), text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
    }

    // MARK: Ask

    @Test func unfinishedChildrenRefuseHasChildrenListingOnlyThemAndChangeNothing() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let open = try await child(r, "open")
        let blocked = try await child(r, "blocked", outcome: .blocked)
        let done = try await child(r, "done", outcome: .done)
        let error = await refusal(r)
        #expect(error?.code == .hasChildren)
        #expect(Set(error?.children ?? []) == [ArchiveChild(sessionID: open.id, name: "open"), ArchiveChild(sessionID: blocked.id, name: "blocked")])
        await expectUntouched(r, [open, blocked, done])
    }

    @Test func withOnlyFinishedChildrenItArchivesUnaskedAndDetachesThem() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let done = try await child(r, "done", outcome: .done)
        let failed = try await child(r, "failed", outcome: .failed)
        let handoff = try await child(r, "handoff", outcome: .handoff)
        #expect(try await archive(r).status == .archived)
        for child in [done, failed, handoff] {
            #expect(await status(r, child) != .archived)
            #expect(await parentID(r, child) == nil)
        }
    }

    @Test func keepDetachesEveryChildAndTheyKeepRunning() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let open = try await child(r, "open")
        let done = try await child(r, "done", outcome: .done)
        #expect(try await archive(r, children: .keep).status == .archived)
        for child in [open, done] {
            #expect(await status(r, child) != .archived)
            #expect(await parentID(r, child) == nil)
        }
    }

    @Test func archiveArchivesEveryChildFinishedOnesTooAndNeverReattachesOnUnarchive() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let open = try await child(r, "open")
        let done = try await child(r, "done", outcome: .done)
        #expect(try await archive(r, children: .archive).status == .archived)
        for child in [open, done] {
            #expect(await status(r, child) == .archived)
            #expect(await parentID(r, child) == nil)
        }
        _ = try await r.manager.unarchiveSession(SessionTarget(sessionID: r.parent.id))
        #expect(await r.f.store.children(of: r.parent.id).isEmpty)
    }

    @Test func archivingStopsABusyChild() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let open = try await child(r, "open")
        try await busy(r, open)
        #expect(try await archive(r, children: .archive).status == .archived)
        #expect(await status(r, open) == .archived)
        #expect(await !r.f.agents.isBusy(open.agents.map(\.id)))
    }

    // MARK: Refusal order

    @Test func hasChildrenComesBeforeTheParentsOwnRefusal() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let open = try await child(r, "open")
        try await busy(r, r.parent)
        #expect(await refusal(r)?.code == .hasChildren)
        #expect(await refusal(r, children: .keep)?.code == .sessionBusy)
        await expectUntouched(r, [open])
    }

    @Test func theParentsRefusalComesBeforeTheChildrensLosses() async throws {
        let r = try await rig(pooled: true)
        defer { Task { await finish(r) } }
        let (dirty, slot) = try await worktreeChild(r, "dirty")
        try GitFixture.write("wip\n", to: "wip.txt", in: slot)
        try await busy(r, r.parent)
        #expect(await refusal(r, children: .archive)?.code == .sessionBusy)
        await expectUntouched(r, [dirty])
    }

    @Test func theParentsUncommittedChangesComeBeforeTheChildrensLosses() async throws {
        let f = try await ManagerFixture.make(worktreeReuse: true)
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "epic", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        let r = Rig(f: f, project: project, parent: parent)
        defer { Task { await finish(r) } }
        guard case let .worktree(parentPath, _, _, _) = parent.workspace else { throw CocoaError(.fileNoSuchFile) }
        try GitFixture.write("mine\n", to: "mine.txt", in: URL(fileURLWithPath: parentPath, isDirectory: true))
        let (dirty, slot) = try await worktreeChild(r, "dirty")
        try GitFixture.write("wip\n", to: "wip.txt", in: slot)
        #expect(await refusal(r, children: .archive)?.code == .workspaceDirty)
        // Forcing the parent never forces the children.
        let error = await refusal(r, children: .archive, force: true)
        #expect(error?.code == .childrenWouldLoseWork)
        #expect(error?.children?.map(\.sessionID) == [dirty.id])
        await expectUntouched(r, [dirty])
    }

    @Test func theParentsUnmergedBranchComesBeforeTheChildrensLosses() async throws {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "epic", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        let r = Rig(f: f, project: project, parent: parent)
        defer { Task { await finish(r) } }
        guard case let .worktree(parentPath, _, _, _) = parent.workspace else { throw CocoaError(.fileNoSuchFile) }
        let folder = URL(fileURLWithPath: parentPath, isDirectory: true)
        try GitFixture.write("mine\n", to: "mine.txt", in: folder)
        try await GitFixture.commitAll("mine", in: folder)
        let (wip, childFolder) = try await worktreeChild(r, "wip")
        try GitFixture.write("more\n", to: "more.txt", in: childFolder)
        #expect(await refusal(r, children: .archive, removeWorktree: true)?.code == .branchUnmerged)
        await expectUntouched(r, [wip])
    }

    @Test func aWorktreeSharedWithTheParentRefusesBeforeAnyChildIsArchived() async throws {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "epic", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        let r = Rig(f: f, project: project, parent: parent)
        defer { Task { await finish(r) } }
        guard case let .worktree(parentPath, _, _, _) = parent.workspace else { throw CocoaError(.fileNoSuchFile) }
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "guest", workspace: .existingWorktree(path: parentPath)))
        let open = try await child(r, "open")
        #expect(await refusal(r, children: .archive, removeWorktree: true)?.code == .invalidRequest)
        await expectUntouched(r, [open])
    }

    @Test func aBeingArchivedRefusalKeepsAnApprovedItem() {
        #expect(SessionManager.keepsPlanItem(after: SessionManager.beingArchived))
        #expect(!SessionManager.keepsPlanItem(after: ProtocolError(code: .invalidRequest, message: "The session is archived")))
        #expect(!SessionManager.keepsPlanItem(after: CocoaError(.fileNoSuchFile)))
    }

    @Test func aChildStillBeingSpawnedRefusesTheArchiveUntilItStarted() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let current = try #require(await r.f.store.session(r.parent.id))
        try await r.manager.reserveChildSlot(of: current)
        #expect(await refusal(r, children: .keep)?.code == .sessionBusy)
        #expect(await status(r, r.parent) != .archived)
        await r.manager.releaseChildSlot(of: r.parent.id)
        #expect(try await archive(r, children: .keep).status == .archived)
    }

    // MARK: Losses

    @Test func aDirtySlotChildRefusesAllOrNothingUntilForceChildren() async throws {
        let r = try await rig(pooled: true)
        defer { Task { await finish(r) } }
        let (dirty, slot) = try await worktreeChild(r, "dirty")
        let (clean, _) = try await worktreeChild(r, "clean")
        // An unmerged branch in a slot is kept, never a loss.
        try GitFixture.write("work\n", to: "work.txt", in: slot)
        try await GitFixture.commitAll("work", in: slot)
        try GitFixture.write("wip\n", to: "wip.txt", in: slot)
        let error = await refusal(r, children: .archive)
        #expect(error?.code == .childrenWouldLoseWork)
        #expect(error?.children == [ArchiveChild(sessionID: dirty.id, name: "dirty", losses: [.uncommitted])])
        await expectUntouched(r, [dirty, clean])

        #expect(try await archive(r, children: .archive, forceChildren: true).status == .archived)
        #expect(await status(r, dirty) == .archived)
        #expect(await status(r, clean) == .archived)
        #expect(!FileManager.default.fileExists(atPath: slot.appending(path: "wip.txt").path))
        #expect(try await WorktreeService().branchExists(repository: r.f.repo, branch: "dirty"), "the unmerged branch is kept")
    }

    @Test func aWorkingChildWithLossesSaysSo() async throws {
        let r = try await rig(pooled: true)
        defer { Task { await finish(r) } }
        let (dirty, slot) = try await worktreeChild(r, "dirty")
        try GitFixture.write("wip\n", to: "wip.txt", in: slot)
        try await busy(r, dirty)
        let error = await refusal(r, children: .archive)
        #expect(error?.children == [ArchiveChild(sessionID: dirty.id, name: "dirty", losses: [.uncommitted, .working])])
        #expect(await r.f.agents.isBusy(dirty.agents.map(\.id)), "a refusal stops nothing")
    }

    @Test func aPerSessionWorktreeChildLosesItsBranchAndChangesOnlyWhenRemoved() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let (wip, folder) = try await worktreeChild(r, "wip")
        try GitFixture.write("work\n", to: "work.txt", in: folder)
        try await GitFixture.commitAll("work", in: folder)
        try GitFixture.write("more\n", to: "more.txt", in: folder)
        let error = await refusal(r, children: .archive, removeWorktree: true)
        #expect(error?.children == [ArchiveChild(sessionID: wip.id, name: "wip", losses: [.unmergedBranch, .uncommitted])])
        await expectUntouched(r, [wip])
        // Kept on disk: nothing is lost.
        #expect(try await archive(r, children: .archive).status == .archived)
        #expect(await status(r, wip) == .archived)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "more.txt").path))
    }

    @Test func aChildThatTurnsDirtyAfterThePreCheckIsReportedLikeTheCheck() async throws {
        let r = try await rig(pooled: true)
        defer { Task { await finish(r) } }
        let (late, slot) = try await worktreeChild(r, "late")
        let path = slot.appending(path: "late.txt").path
        await r.manager.setAfterStopForTesting { try? "late\n".write(toFile: path, atomically: true, encoding: .utf8) }
        let error = await refusal(r, children: .archive)
        #expect(error?.code == .childrenWouldLoseWork)
        #expect(error?.children == [ArchiveChild(sessionID: late.id, name: "late", losses: [.uncommitted])])
        #expect(await status(r, r.parent) != .archived)
        #expect(await r.manager.archivingSessions.isEmpty)
    }

    // MARK: Spawn and plan

    @Test func noChildOrPlannedChildStartsWhileTheParentIsBeingArchived() async throws {
        let r = try await rig(pooled: true)
        defer { Task { await finish(r) } }
        _ = try await worktreeChild(r, "slot")
        let item = SpawnPlanItem(
            id: "i1", title: "later", purpose: "", workspace: .root,
            request: SessionSpawnParams(sessionID: r.parent.id, prompt: "do it", projectRoot: true)
        )
        let plan = SpawnPlan(id: "p1", summary: "s", items: [item], requestedAt: ManagerFixture.now)
        _ = try await r.f.store.updateSession(r.parent.id) { $0.plan = plan }
        let refused = Box(), implicitRefused = Box(), reserveRefused = Box()
        let manager = r.manager, parentID = r.parent.id, request = try #require(item.request)
        // Runs inside the child's archive, the parent still marked. `checkedSpawn` is a spawn's and `startImplicit`'s first
        // step (the latter itself would wait for the parent's guard, held by this archive).
        await manager.setAfterStopForTesting {
            do { _ = try await manager.spawningParent(parentID) } catch { refused.value = (error as? ProtocolError)?.message }
            do { _ = try await manager.checkedSpawn(request, agent: nil) } catch { implicitRefused.value = (error as? ProtocolError)?.message }
            // A spawn already past `spawningParent` when the archive began is refused at its reservation.
            if let parent = await manager.store.session(parentID) {
                do { try await manager.reserveChildSlot(of: parent) } catch { reserveRefused.value = (error as? ProtocolError)?.message }
            }
        }
        _ = try await archive(r, children: .archive)
        #expect(refused.value == "The session is being archived")
        #expect(implicitRefused.value == "The session is being archived")
        #expect(reserveRefused.value == "The session is being archived")
        #expect(await r.f.store.children(of: r.parent.id).allSatisfy { $0.status == .archived })
        #expect(await r.f.allSessions().count == 2, "the planned child never started")
        await r.manager.startImplicit(item, planID: "p1", of: r.parent.id)
        #expect(await r.f.allSessions().count == 2, "nor does it after the archive")
        #expect(await r.f.store.session(r.parent.id)?.plan == nil, "the archive ends the plan")
    }

    @Test func aRefusedArchiveKeepsThePlanAndSpawningWorks() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let open = try await child(r, "open")
        let plan = SpawnPlan(id: "p1", summary: "s", items: [SpawnPlanItem(id: "i1", title: "t", purpose: "")], requestedAt: ManagerFixture.now)
        _ = try await r.f.store.updateSession(r.parent.id) { $0.plan = plan }
        #expect(await refusal(r)?.code == .hasChildren)
        #expect(await r.f.store.session(r.parent.id)?.plan == plan)
        #expect(try await r.manager.spawningParent(r.parent.id).id == r.parent.id)
        await expectUntouched(r, [open])
    }

    @Test func aPlanEndsWithAKeepArchiveToo() async throws {
        let r = try await rig()
        defer { Task { await finish(r) } }
        let plan = SpawnPlan(id: "p1", summary: "s", items: [SpawnPlanItem(id: "i1", title: "t", purpose: "")], requestedAt: ManagerFixture.now)
        _ = try await r.f.store.updateSession(r.parent.id) { $0.plan = plan }
        _ = try await archive(r)
        #expect(await r.f.store.session(r.parent.id)?.plan == nil)
        _ = try await r.manager.unarchiveSession(SessionTarget(sessionID: r.parent.id))
        #expect(await r.f.store.session(r.parent.id)?.plan == nil, "unarchive starts with no plan")
    }

    // MARK: Older clients

    @Test func anOlderPeersArchiveWithoutChildrenKeepsThem() {
        let params = SessionArchiveParams(sessionID: SessionID(host: ManagerFixture.host, local: "p"), removeWorktree: false, force: false)
        let old = DaemonServer.asMeant(.sessionArchive(params), peerVersion: 174)
        guard case .sessionArchive(let read) = old else {
            Issue.record("not an archive")
            return
        }
        #expect(read.children == .keep)
        #expect(DaemonServer.asMeant(.sessionArchive(params), peerVersion: 175) == .sessionArchive(params), "a current peer is asked")
        var archiving = params
        archiving.children = .archive
        #expect(DaemonServer.asMeant(.sessionArchive(archiving), peerVersion: 174) == .sessionArchive(archiving))
        #expect(DaemonServer.asMeant(.sessionStop(SessionTarget(sessionID: params.sessionID)), peerVersion: 1) == .sessionStop(SessionTarget(sessionID: params.sessionID)))
    }
}

/// A value set from a `@Sendable` hook.
private final class Box: @unchecked Sendable {
    var value: String?
}
