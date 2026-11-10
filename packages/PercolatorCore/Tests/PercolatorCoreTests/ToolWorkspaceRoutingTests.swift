import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The workspace half of a tool's allowlist (#67, ADR 0001): its own session's layout, terminals and reveals. Agent and
/// tasks tabs are never closed or moved; terminals close through `terminal.close`; settings/home are the person's.
@Suite(.timeLimit(.minutes(1))) struct ToolWorkspaceRoutingTests {
    typealias Rig = ToolScopeRoutingTests.Rig
    private let routing = ToolScopeRoutingTests()

    private func apply(_ rig: Rig, _ ops: [LayoutOp], in session: SessionID? = nil) async -> Response {
        await routing.scoped(rig, .layoutApply(LayoutApplyParams(sessionID: session ?? rig.mine.id, ops: ops)))
    }

    private func simulatorTab(_ rig: Rig, in session: Session) async throws -> SimulatorTabID {
        guard case .simulatorTab(let id) = await rig.handler.handle(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: session.id))) else {
            throw CancellationError()
        }
        return id
    }

    @Test func openingDiffFilesTasksAndItsOwnBrowserAndSimulatorTabsIsAllowed() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        let browser = try await routing.openTab(rig, in: rig.mine)
        let simulator = try await simulatorTab(rig, in: rig.mine)
        let ops: [LayoutOp] = [
            .openTab(.diff, in: .main, at: nil), .openTab(.files, in: .side, at: 0), .openTab(.tasks(rig.scope.agentID), in: .side, at: nil),
            .openTab(.browser(browser), in: .main, at: nil), .openTab(.simulator(simulator), in: .bottom, at: nil),
        ]
        let response = await apply(rig, ops)
        guard case .session(let updated) = response else { Issue.record("expected session, got \(response)"); return }
        let layout = updated.effectiveLayout
        #expect(layout.region(of: .diff) == .main && layout.region(of: .files) == .side && layout.region(of: .tasks(rig.scope.agentID)) == .side)
        #expect(layout.region(of: .browser(browser)) == .main && layout.region(of: .simulator(simulator)) == .bottom)
    }

    @Test func movingClosingAndSizingRegionsIsAllowed() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        let browser = try await routing.openTab(rig, in: rig.mine)
        let terminal = try await rig.f.manager.openTerminal(TerminalOpenParams(sessionID: rig.mine.id, preset: nil, cols: 80, rows: 24))
        _ = try await rig.f.manager.applyLayout(LayoutApplyParams(sessionID: rig.mine.id, ops: [.openTab(.diff, in: .main, at: nil), .openTab(.files, in: .main, at: nil)]))
        let ops: [LayoutOp] = [
            .moveTab(.diff, to: .side, at: nil), .moveTab(.terminal(terminal.id), to: .side, at: 0), .moveTab(.browser(browser), to: .bottom, at: nil),
            .closeTab(.files), .setFraction(.bottom, 0.4), .setCollapsed(.side, false), .setCollapsed(.bottom, true),
        ]
        let response = await apply(rig, ops)
        guard case .session(let updated) = response else { Issue.record("expected session, got \(response)"); return }
        let layout = updated.effectiveLayout
        #expect(layout.side.first == .terminal(terminal.id) && layout.region(of: .diff) == .side)
        #expect(layout.region(of: .browser(browser)) == .bottom && layout.region(of: .files) == nil)
        #expect(layout.bottomFraction == 0.4 && !layout.sideCollapsed && layout.bottomCollapsed)
        // Closing its own browser tab (and the diff) still works, as before #67.
        guard case .session(let closed) = await apply(rig, [.closeTab(.browser(browser)), .closeTab(.diff)]) else {
            Issue.record("expected the close to pass"); return
        }
        #expect(closed.browserTabs == nil && closed.effectiveLayout.region(of: .diff) == nil)
    }

    @Test func agentTasksTerminalSettingsHomeAndUnknownSurfacesAreDeniedTheirOps() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        let agent = rig.scope.agentID
        let foreignAgent = try #require(rig.other.agents.first?.id)
        let terminal = try await rig.f.manager.openTerminal(TerminalOpenParams(sessionID: rig.mine.id, preset: nil, cols: 80, rows: 24))
        _ = try await rig.f.manager.applyLayout(LayoutApplyParams(sessionID: rig.mine.id, ops: [.openTab(.tasks(agent), in: .side, at: nil)]))
        let unknown = Surface.unknown(kind: "canvas", id: "x")
        let before = await rig.f.store.snapshot
        let denied: [(String, [LayoutOp])] = [
            ("close agent", [.closeTab(.agent(agent))]),
            ("move agent", [.moveTab(.agent(agent), to: .side, at: nil)]),
            ("open agent", [.openTab(.agent(agent), in: .side, at: nil)]),
            ("close tasks", [.closeTab(.tasks(agent))]),
            ("move tasks", [.moveTab(.tasks(agent), to: .main, at: nil)]),
            ("open another session's tasks", [.openTab(.tasks(foreignAgent), in: .side, at: nil)]),
            ("close terminal", [.closeTab(.terminal(terminal.id))]),
            ("open terminal", [.openTab(.terminal(terminal.id), in: .main, at: nil)]),
            ("open settings", [.openTab(.settings, in: .main, at: nil)]),
            ("close settings", [.closeTab(.settings)]),
            ("open home", [.openTab(.home, in: .main, at: nil)]),
            ("close home", [.closeTab(.home)]),
            ("open unknown", [.openTab(unknown, in: .main, at: nil)]),
            ("move unknown", [.moveTab(unknown, to: .main, at: nil)]),
            ("close unknown", [.closeTab(unknown)]),
            ("mixed batch", [.openTab(.diff, in: .main, at: nil), .closeTab(.agent(agent))]),
        ]
        for (name, ops) in denied {
            routing.expectDenied(await apply(rig, ops), "\(name)")
        }
        // Allowed ops, but for the other session.
        routing.expectDenied(await apply(rig, [.openTab(.diff, in: .main, at: nil)], in: rig.other.id), "other session")
        routing.expectDenied(await apply(rig, [.setCollapsed(.side, false)], in: rig.other.id), "other session's region")
        #expect(await rig.f.store.snapshot == before)
    }

    /// `openTab` of an open tab moves it (`LayoutEngine`): a tasks tab already open, or opened twice in one batch, would
    /// be moved past the no-move rule.
    @Test func openingAnAlreadyOpenTasksTabIsDenied() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        let agent = rig.scope.agentID
        routing.expectDenied(await apply(rig, [.openTab(.tasks(agent), in: .side, at: nil), .openTab(.tasks(agent), in: .main, at: nil)]), "opened twice")
        _ = try await rig.f.manager.applyLayout(LayoutApplyParams(sessionID: rig.mine.id, ops: [.openTab(.tasks(agent), in: .side, at: nil), .openTab(.diff, in: .side, at: nil)]))
        let before = await rig.f.store.snapshot
        routing.expectDenied(await apply(rig, [.openTab(.tasks(agent), in: .main, at: nil)]), "other region")
        routing.expectDenied(await apply(rig, [.openTab(.tasks(agent), in: .side, at: nil)]), "same region, to the end")
        #expect(await rig.f.store.snapshot == before)
    }

    /// The tool's own agent's tasks only (`ToolScope.agentID`), not another agent's of the same session.
    @Test func openingAnotherAgentsTasksOfTheSameSessionIsDenied() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        let second = AgentID(host: ManagerFixture.host, local: "second")
        _ = try await rig.f.store.updateSession(rig.mine.id) { $0.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: [])) }
        routing.expectDenied(await apply(rig, [.openTab(.tasks(second), in: .side, at: nil)]))
        guard case .session = await apply(rig, [.openTab(.tasks(rig.scope.agentID), in: .side, at: nil)]) else {
            Issue.record("expected its own tasks to open"); return
        }
    }

    /// A hand-off terminal runs an agent's TUI: closing it ends the hand-off, so a tool may neither close nor move it.
    @Test func aHandoffTerminalIsNeitherClosedNorMoved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let other = try await f.rootSession(named: "other")
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let rig = Rig(f: f, handler: handler, mine: idle.session, other: other, scope: ToolScope(sessionID: idle.session.id, agentID: idle.agent))
        let info = try await handOff(f, idle.agent)
        routing.expectDenied(await routing.scoped(rig, .terminalClose(TerminalTarget(terminalID: info.id))), "close")
        routing.expectDenied(await apply(rig, [.moveTab(.terminal(info.id), to: .side, at: nil)]), "move")
        #expect(await f.store.session(idle.session.id)?.terminals.map(\.id) == [info.id])
        _ = try? await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
    }

    @Test func terminalOpenAndCloseAreItsOwnSessionsOnly() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        let opened = await routing.scoped(rig, .terminalOpen(TerminalOpenParams(sessionID: rig.mine.id, preset: nil, cols: 80, rows: 24)))
        guard case .terminal(let mine) = opened else { Issue.record("expected terminal, got \(opened)"); return }
        routing.expectDenied(await routing.scoped(rig, .terminalOpen(TerminalOpenParams(sessionID: rig.other.id, preset: nil, cols: 80, rows: 24))))
        let theirs = try await rig.f.manager.openTerminal(TerminalOpenParams(sessionID: rig.other.id, preset: nil, cols: 80, rows: 24))
        routing.expectDenied(await routing.scoped(rig, .terminalClose(TerminalTarget(terminalID: theirs.id))), "other session's terminal")
        routing.expectDenied(await routing.scoped(rig, .terminalClose(TerminalTarget(terminalID: TerminalID(host: ManagerFixture.host, local: "ghost")))), "unknown")
        #expect(await rig.f.store.session(rig.other.id)?.terminals.map(\.id) == [theirs.id])
        let closed = await routing.scoped(rig, .terminalClose(TerminalTarget(terminalID: mine.id)))
        guard case .accepted = closed else { Issue.record("expected accepted, got \(closed)"); return }
        #expect(await rig.f.store.session(rig.mine.id)?.terminals.isEmpty == true)
    }

    @Test func revealIsItsOwnSessionsOnlyForAnySurface() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        let own = await routing.scoped(rig, .layoutReveal(LayoutRevealParams(sessionID: rig.mine.id, surface: .agent(rig.scope.agentID))))
        guard case .session = own else { Issue.record("expected session, got \(own)"); return }
        let foreignAgent = try #require(rig.other.agents.first?.id)
        routing.expectDenied(await routing.scoped(rig, .layoutReveal(LayoutRevealParams(sessionID: rig.other.id, surface: .agent(foreignAgent)))))
        // A tab that isn't open passes the scope and fails as the daemon's notFound.
        let missing = await routing.scoped(rig, .layoutReveal(LayoutRevealParams(sessionID: rig.mine.id, surface: .diff)))
        guard case .failure(let error) = missing else { Issue.record("expected failure, got \(missing)"); return }
        #expect(error.code == .notFound)
    }
}
