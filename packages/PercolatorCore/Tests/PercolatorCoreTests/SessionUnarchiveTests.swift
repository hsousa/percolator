import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SessionUnarchiveTests {
    private func archive(_ f: ManagerFixture, _ id: SessionID, removeWorktree: Bool = false) async throws -> Session {
        try await f.manager.archiveSession(SessionArchiveParams(sessionID: id, removeWorktree: removeWorktree, force: false))
    }

    private func expectError(_ code: ProtocolError.Code, _ body: () async throws -> Session) async {
        do {
            _ = try await body()
            Issue.record("expected \(code)")
        } catch let error as ProtocolError {
            #expect(error.code == code)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func anArchivedSessionIsRestoredIdleAndSeenAndStaysSoAfterAReload() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        _ = try await archive(f, session.id)
        // A stale flag left on the archived record must not come back with it.
        _ = try await f.store.updateSession(session.id) { $0.unread = true }

        let restored = try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(restored.status == .idle)
        #expect(restored.unread == false)
        #expect(restored.lastActivityAt == ManagerFixture.now)

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let stored = try #require(await reloaded.session(session.id))
        #expect(stored.status == .idle)
        #expect(stored.unread == false)
    }

    @Test func aSessionThatIsntArchivedIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        await expectError(.invalidRequest) { try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id)) }
        #expect(await f.store.session(session.id)?.status == session.status)
    }

    @Test func anUnknownSessionIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let id = SessionID(host: ManagerFixture.host, local: "nope")
        await expectError(.notFound) { try await f.manager.unarchiveSession(SessionTarget(sessionID: id)) }
    }

    @Test func anOwnedWorktreeDeletedSinceTheArchiveIsWorktreeMissingAndStaysArchived() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "temp", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, owned) = session.workspace, owned else { Issue.record("expected an owned worktree"); return }
        _ = try await archive(f, session.id)
        try FileManager.default.removeItem(atPath: path)

        await expectError(.worktreeMissing) { try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id)) }
        #expect(await f.store.session(session.id)?.status == .archived)
    }

    @Test func anOwnedWorktreeKeptByTheArchiveIsRestored() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "temp", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        _ = try await archive(f, session.id)
        let restored = try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(restored.status == .idle)
        #expect(restored.workspace == session.workspace)
    }

    @Test func aSessionArchivedWithItsWorktreeRemovedIsWorktreeMissing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "temp", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        _ = try await archive(f, session.id, removeWorktree: true)
        await expectError(.worktreeMissing) { try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id)) }
        #expect(await f.store.session(session.id)?.status == .archived)
    }

    @Test func aMissingWorktreeThatIsntOwnedDoesNotBlockTheRestore() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let date = ManagerFixture.now
        let session = Session(
            id: SessionID(host: ManagerFixture.host), projectID: project.id, name: "adopted",
            workspace: .worktree(path: f.temp.url.appending(path: "gone").path, branch: "b", baseRef: nil, owned: false), status: .archived,
            agents: [Agent(id: AgentID(host: ManagerFixture.host), conversationID: nil, previousConversationIDs: [])],
            createdAt: date, lastActivityAt: date
        )
        try await f.store.insert(session)
        let restored = try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(restored.status == .idle)
    }

    @Test func aPinToARemovedAccountIsClearedAndAPinToALiveOneIsKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let gone = try await f.accounts.create(label: "Gone")
        let kept = try await f.accounts.create(label: "Kept")
        let first = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "one", workspace: .root)).session
        let second = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "two", workspace: .root)).session
        _ = try await f.store.updateSession(first.id) { $0.accountID = gone.id }
        _ = try await f.store.updateSession(second.id) { $0.accountID = kept.id }
        _ = try await archive(f, first.id)
        _ = try await archive(f, second.id)
        try await f.accounts.remove(gone.id)

        let restoredFirst = try await f.manager.unarchiveSession(SessionTarget(sessionID: first.id))
        #expect(restoredFirst.accountID == nil)
        let restoredSecond = try await f.manager.unarchiveSession(SessionTarget(sessionID: second.id))
        #expect(restoredSecond.accountID == kept.id)
    }

    @Test func aSystemPinIsKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "one", workspace: .root)).session
        _ = try await f.store.updateSession(session.id) { $0.accountID = Account.defaultID }
        _ = try await archive(f, session.id)
        let restored = try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(restored.accountID == Account.defaultID)
    }

    @Test func theHomeIsNeverRestorable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let homeID = try #require(project.homeSessionID)
        await expectError(.invalidRequest) { try await f.manager.unarchiveSession(SessionTarget(sessionID: homeID)) }
        #expect(await f.store.session(homeID)?.status != .archived)
    }

    @Test func unarchiveTakesTheSessionsOperationGuard() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        _ = try await archive(f, session.id)
        // An archive (or anything else) holding the guard: the restore is refused, not interleaved.
        try await f.manager.beginOperation(on: session.id)
        await expectError(.sessionBusy) { try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id)) }
        #expect(await f.store.session(session.id)?.status == .archived)
        await f.manager.endOperation(on: session.id)
        #expect(try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id)).status == .idle)
    }

    private actor Recorded {
        var code: ProtocolError.Code?
        func set(_ code: ProtocolError.Code) { self.code = code }
    }

    @Test func aRestoreDuringThatSessionsArchiveIsRefusedBusy() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        _ = try await archive(f, session.id)
        let manager = f.manager
        let target = SessionTarget(sessionID: session.id)
        // The archive of `other` holds its own guard only: a restore of another session isn't blocked by it.
        let other = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "temp", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        let seen = Recorded()
        await f.manager.setAfterStopForTesting {
            // Inside `other`'s archive, under its guard: a restore of `other` itself is refused, one of `session` runs.
            do { _ = try await manager.unarchiveSession(SessionTarget(sessionID: other.id)) } catch let error as ProtocolError {
                await seen.set(error.code)
            } catch {}
            _ = try? await manager.unarchiveSession(target)
        }
        _ = try await archive(f, other.id, removeWorktree: true)
        await f.manager.setAfterStopForTesting(nil)
        #expect(await seen.code == .sessionBusy)
        #expect(await f.store.session(other.id)?.status == .archived)
        #expect(await f.store.session(session.id)?.status == .idle)
    }

    @Test func aRestoredSessionThatIsntTheHomeLosesAStaleHomeTab() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "old home", workspace: .root)).session
        _ = try await f.store.applyLayout([.openTab(.home, in: .main, at: 0)], to: session.id)
        _ = try await archive(f, session.id)
        let restored = try await f.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(!restored.effectiveLayout.main.contains(.home))
        #expect(restored.effectiveLayout.main.contains(.agent(session.agents[0].id)))
    }

    @Test func aSessionGoneBeforeTheCommitIsNotFound() {
        let id = SessionID(host: ManagerFixture.host, local: "gone")
        #expect(SessionManager.unarchiveSaveError(StateError.unknownSession(id), session: id).code == .notFound)
        #expect(SessionManager.unarchiveSaveError(CocoaError(.fileWriteUnknown), session: id).code == .internalError)
    }

    @Test func requestHandlerRoutesUnarchive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .sessionCreated(created) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "x", workspace: .root))),
              case .session = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: created.session.id, removeWorktree: false, force: false))) else {
            Issue.record("expected project, session and archive"); return
        }
        guard case let .session(restored) = await h.handle(.sessionUnarchive(SessionTarget(sessionID: created.session.id))) else {
            Issue.record("expected session"); return
        }
        #expect(restored.status == .idle)
        guard case let .failure(error) = await h.handle(.sessionUnarchive(SessionTarget(sessionID: created.session.id))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }

    // MARK: Home layout

    @Test func aNewHomeLeadsWithItsHomeTab() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let homeID = try #require(project.homeSessionID)
        let home = try #require(await f.store.session(homeID))
        #expect(home.effectiveLayout.main.first == .home)
        #expect(home.effectiveLayout.main.contains(.agent(home.agents[0].id)))
        // Other sessions get no Home tab.
        let other = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "other", workspace: .root)).session
        #expect(!other.effectiveLayout.main.contains(.home))
    }

    @Test func anAdoptedHomeWithoutAStoredLayoutGetsItsHomeTab() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.store.addProject(at: f.repo.path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: "snout", path: f.repo.path, isGitRepository: true)
        }
        let date = ManagerFixture.now
        let root = Session(
            id: SessionID(host: ManagerFixture.host), projectID: project.id, name: "root", workspace: .root, status: .idle,
            agents: [Agent(id: AgentID(host: ManagerFixture.host), conversationID: nil, previousConversationIDs: [])],
            createdAt: date, lastActivityAt: date
        )
        try await f.store.insert(root)
        await f.manager.ensureHomes()
        let home = try #require(await f.store.session(root.id))
        #expect(home.effectiveLayout.main == [.home, .agent(root.agents[0].id)])
    }

    @Test func aStoredHomeFromBeforeHomeTabsGetsItsHomeTabOnceAtStartup() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let homeID = SessionID(host: ManagerFixture.host)
        let project = try await f.store.addProject(at: f.repo.path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: "snout", path: f.repo.path, isGitRepository: true, homeSessionID: homeID)
        }
        let date = ManagerFixture.now
        let agent = AgentID(host: ManagerFixture.host)
        let root = Session(
            id: homeID, projectID: project.id, name: "snout", workspace: .root, status: .idle,
            agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            createdAt: date, lastActivityAt: date
        )
        try await f.store.insert(root)
        #expect(root.layout == nil)

        await f.manager.ensureHomes()
        let home = try #require(await f.store.session(homeID))
        #expect(home.layout?.main == [.home, .agent(agent)])
        #expect(home.layout == .default(for: root, isHome: true))
        #expect(await f.store.project(project.id)?.homeSessionID == homeID)

        // A second start changes nothing: no write, no event.
        let seq = f.hub.lastSeq
        await f.manager.ensureHomes()
        #expect(f.hub.lastSeq == seq)
        #expect(await f.store.session(homeID) == home)
    }

    @Test func aHomeWithAStoredLayoutWithoutHomeIsLeftAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.store.addProject(at: f.repo.path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: "snout", path: f.repo.path, isGitRepository: true)
        }
        let date = ManagerFixture.now
        let agent = AgentID(host: ManagerFixture.host)
        let stored = SessionLayout(main: [.agent(agent), .diff])
        let root = Session(
            id: SessionID(host: ManagerFixture.host), projectID: project.id, name: "root", workspace: .root, status: .idle,
            agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            createdAt: date, lastActivityAt: date, layout: stored
        )
        try await f.store.insert(root)
        await f.manager.ensureHomes()
        #expect(await f.store.project(project.id)?.homeSessionID == root.id)
        let home = try #require(await f.store.session(root.id))
        #expect(home.layout == stored)
        // The client opens Home lazily; the daemon accepts it.
        let opened = try await f.manager.applyLayout(LayoutApplyParams(sessionID: root.id, op: .openTab(.home, in: .main, at: 0)))
        #expect(opened.effectiveLayout.main == [.home, .agent(agent), .diff])
    }

    @Test func theHomesHomeTabIsPinnedThroughLayoutApply() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let homeID = try #require(project.homeSessionID)
        let before = try #require(await f.store.session(homeID))
        for op: LayoutOp in [.closeTab(.home), .moveTab(.home, to: .side, at: nil), .moveTab(.home, to: .main, at: 1)] {
            do {
                _ = try await f.manager.applyLayout(LayoutApplyParams(sessionID: homeID, op: op))
                Issue.record("\(op) was accepted")
            } catch let error as ProtocolError {
                #expect(error.code == .invalidRequest)
            }
        }
        #expect(await f.store.session(homeID) == before)
        // A tab dragged before it lands after it.
        let moved = try await f.manager.applyLayout(LayoutApplyParams(sessionID: homeID, op: .openTab(.diff, in: .main, at: 0)))
        #expect(moved.effectiveLayout.main.first == .home)
        #expect(moved.effectiveLayout.main[1] == .diff)
    }
}
