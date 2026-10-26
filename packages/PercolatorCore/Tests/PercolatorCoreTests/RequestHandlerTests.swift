import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct RequestHandlerTests {
    func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    @Test func helloReturnsWelcomeWithSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let response = await handler(f).handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case let .welcome(welcome) = response else { Issue.record("expected welcome, got \(response)"); return }
        #expect(welcome.hostID == ManagerFixture.host)
        #expect(welcome.daemonVersion == "test")
        #expect(welcome.snapshot.projects == [project])
        #expect(welcome.seq == f.hub.lastSeq)
        #expect(welcome.epoch == f.hub.epoch)
    }

    @Test func helloWithWrongVersionFails() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // `transport` as DaemonServer stamps it for the local socket.
        let response = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .test, transport: "local")))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .versionMismatch)
        // The local socket says what runs: nothing here.
        #expect(error.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current, runningTerminals: 0, busyAgents: 0))
    }

    @Test func aRemoteHelloWithTheWrongVersionGetsVersionsOnly() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // `transport` as DaemonServer stamps it for a remote connection.
        let response = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .ios, transport: "remote")))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .versionMismatch)
        #expect(error.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current))
        // A local one is counted.
        let local = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .test, transport: "local")))
        guard case let .failure(localError) = local else { Issue.record("expected failure"); return }
        #expect(localError.mismatch?.runningTerminals == 0)
        // Fails closed: a hello nobody stamped (or stamped with anything but "local") is not counted.
        for transport in [nil, "", "Local", "unknown"] as [String?] {
            let unstamped = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .test, transport: transport)))
            guard case let .failure(unstampedError) = unstamped else { Issue.record("expected failure"); return }
            #expect(unstampedError.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current), "transport \(String(describing: transport))")
        }
    }

    @Test func aDaemonOnAnotherProtocolWelcomesItsOwnVersion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let next = ProtocolVersion.current + 1
        let gate = VersionGate(daemonVersion: "next", protocolVersion: next)
        let h = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: gate)
        guard case let .failure(error) = await h.handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("expected versionMismatch")
            return
        }
        #expect(error.mismatch?.protocolVersion == next)
        guard case let .welcome(welcome) = await h.handle(.hello(Hello(protocolVersion: next, clientKind: .test))) else {
            Issue.record("expected welcome")
            return
        }
        #expect(welcome.protocolVersion == next)
        #expect(welcome.daemonVersion == "next")
    }

    @Test func projectsSetGroupingAnswersWithTheGroupingAndReordersTheStore() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected a project"); return
        }
        let other = try await f.store.addProject(at: "/zzz/other") {
            Project(id: ProjectID(host: ManagerFixture.host, local: "zzz"), name: "aaa", path: "/zzz/other", isGitRepository: false)
        }
        #expect(await f.store.projects.map(\.id) == [other.id, project.id])
        let events = f.hub.subscribe()
        var iterator = events.makeAsyncIterator()
        let grouping = ProjectGrouping(groupByParent: true)  // the repo's parent sorts before /zzz
        guard case let .projectGrouping(applied) = await h.handle(.projectsSetGrouping(grouping)) else { Issue.record("expected projectGrouping"); return }
        #expect(applied == grouping)
        #expect(await f.store.projects.map(\.id) == [project.id, other.id])
        #expect(await iterator.next()?.event == .projectsOrder(ProjectOrder(grouping: grouping, ids: [project.id, other.id])))
    }

    @Test func domainErrorsBecomeFailures() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = SessionCreateParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope"), name: "x", workspace: .root)
        let response = await handler(f).handle(.sessionCreate(missing))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test func agentHistoryAnswersWithAPage() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let response = await handler(f).handle(.agentHistory(AgentHistoryParams(agentID: agent, before: 0, limit: nil)))
        guard case let .history(page) = response else { Issue.record("expected history, got \(response)"); return }
        #expect(page.agentID == agent)
        #expect(page.items.isEmpty)
        #expect(!page.hasMore)

        let missing = await handler(f).handle(.agentHistory(AgentHistoryParams(agentID: AgentID(host: ManagerFixture.host, local: "nope"), before: 0, limit: nil)))
        guard case let .failure(error) = missing else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test func layoutApplyReturnsTheUpdatedSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("expected project and session"); return
        }
        guard case let .session(updated) = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, op: .openTab(.diff, in: .main, at: nil)))) else {
            Issue.record("expected session"); return
        }
        #expect(updated.layout?.main.last == .diff)
    }

    @Test func layoutApplyTakesABatch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("expected project and session"); return
        }
        let ops: [LayoutOp] = [.openTab(.diff, in: .main, at: nil), .setCollapsed(.side, false)]
        guard case let .session(updated) = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, ops: ops))) else {
            Issue.record("expected session"); return
        }
        #expect(updated.layout?.main.last == .diff)
        #expect(updated.layout?.sideCollapsed == false)
    }

    @Test func layoutApplyWithNoOpsOrTooManyIsInvalid() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("expected project and session"); return
        }
        for ops in [[], Array(repeating: LayoutOp.setCollapsed(.side, true), count: LayoutApplyParams.maxOps + 1)] {
            guard case let .failure(error) = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, ops: ops))) else {
                Issue.record("expected failure"); return
            }
            #expect(error.code == .invalidRequest)
        }
        #expect(await f.store.session(session.id)?.layout == session.layout)
    }

    @Test func layoutApplyBatchWithOneBadOpChangesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("expected project and session"); return
        }
        let ghost = TerminalID(host: ManagerFixture.host, local: "ghost")
        let ops: [LayoutOp] = [.openTab(.diff, in: .main, at: nil), .openTab(.terminal(ghost), in: .bottom, at: nil)]
        guard case .failure = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, ops: ops))) else {
            Issue.record("expected failure"); return
        }
        #expect(await f.store.session(session.id)?.layout == session.layout)
    }

    @Test func layoutApplyForAnUnknownSessionIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = SessionID(host: ManagerFixture.host, local: "nope")
        let response = await handler(f).handle(.layoutApply(LayoutApplyParams(sessionID: missing, op: .closeTab(.diff))))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test func layoutApplyOnAnArchivedSessionIsRefusedAndLeavesTheLayoutAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))),
              case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))),
              case let .session(archived) = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))) else {
            Issue.record("expected project, session and archive"); return
        }
        let response = await h.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, op: .openTab(.diff, in: .main, at: nil))))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .invalidRequest)
        #expect(await f.store.session(session.id)?.layout == archived.layout)
    }

    @Test func routesProjectAndSessionRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected project"); return
        }
        guard case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("expected session"); return
        }
        guard case let .session(archived) = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))) else {
            Issue.record("expected session"); return
        }
        #expect(archived.status == .archived)
    }

    @Test(.timeLimit(.minutes(1)))
    func routesAgentRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let h = handler(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        #expect(await h.handle(.agentPrompt(AgentPromptParams(agentID: agent, text: "hi"))) == .accepted)
        #expect(await h.handle(.agentInterrupt(AgentTarget(agentID: agent))) == .accepted)
        guard case let .failure(noRequest) = await h.handle(.agentRespond(AgentRespondParams(agentID: agent, requestID: "nope", decision: .allow))) else {
            Issue.record("expected failure"); return
        }
        #expect(noRequest.code == .notFound)
        guard case let .failure(noAgent) = await h.handle(.agentInterrupt(AgentTarget(agentID: AgentID(host: ManagerFixture.host, local: "nope")))) else {
            Issue.record("expected failure"); return
        }
        #expect(noAgent.code == .notFound)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func routesTerminalRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let h = handler(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        guard case let .terminal(info) = await h.handle(.terminalOpen(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))) else {
            Issue.record("expected terminal"); return
        }
        var published = false
        while let event = await events.next() {
            if case let .sessionUpserted(upserted) = event.event, upserted.terminals.contains(where: { $0.id == info.id }) { published = true; break }
        }
        #expect(published)
        #expect(await h.handle(.terminalResize(TerminalResizeParams(terminalID: info.id, cols: 100, rows: 40))) == .accepted)
        guard case let .failure(subscribe) = await h.handle(.terminalSubscribe(TerminalSubscribeParams(terminalID: info.id, streamID: 1))) else {
            Issue.record("expected failure"); return
        }
        #expect(subscribe.code == .invalidRequest)
        guard case .failure = await h.handle(.terminalUnsubscribe(TerminalTarget(terminalID: info.id))) else { Issue.record("expected failure"); return }
        #expect(await h.handle(.terminalClose(TerminalTarget(terminalID: info.id))) == .accepted)
        guard case let .failure(gone) = await h.handle(.terminalClose(TerminalTarget(terminalID: info.id))) else {
            Issue.record("expected failure"); return
        }
        #expect(gone.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func terminalOpenOnAnArchivedSessionFails() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let h = handler(f)
        _ = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false)))
        guard case let .failure(error) = await h.handle(.terminalOpen(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }
}
