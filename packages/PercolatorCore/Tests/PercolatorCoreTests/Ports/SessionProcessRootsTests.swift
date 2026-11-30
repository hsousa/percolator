import Darwin
import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

/// The supervisors' `processesBySession()`: the roots `PortDiscovery` attributes listeners to.
@Suite(.timeLimit(.minutes(1))) struct SessionProcessRootsTests {
    @Test(.timeLimit(.minutes(1)))
    func terminalsReportTheirPids() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let other = try await f.rootSession(named: "other")

        let shell = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let second = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let otherShell = try await f.manager.openTerminal(TerminalOpenParams(sessionID: other.id, preset: nil, cols: 80, rows: 24))
        let all = await f.terminals.processesBySession()
        #expect(Set(all.keys) == [session.id, other.id])
        let roots = try #require(all[session.id])
        #expect(Set(roots.map(\.source)) == [.terminal(shell.id), .terminal(second.id)])
        #expect(roots.map(\.pid) == roots.map(\.pid).sorted())
        for root in roots { #expect(kill(root.pid, 0) == 0) }
        #expect(all[other.id]?.map(\.source) == [.terminal(otherShell.id)])

        try await f.terminals.close(second.id)
        try await f.terminals.close(shell.id)
        try await f.terminals.close(otherShell.id)
        #expect(await f.terminals.processesBySession().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func agentsReportTheirLiveProcess() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        #expect(await f.agents.processesBySession().isEmpty)

        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)

        let all = await f.agents.processesBySession()
        #expect(Array(all.keys) == [session.id])
        let roots = try #require(all[session.id])
        #expect(roots.map(\.source) == [.agent(agent)])
        #expect(roots.allSatisfy { kill($0.pid, 0) == 0 })

        await f.agents.stop([agent])
        #expect(await f.agents.processesBySession().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func agentsReportTheirCommandCalls() async throws {
        // #1101: the slot monitor's input, one entry per live provider process.
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        #expect(await f.agents.commandCalls().isEmpty)

        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: "@SESSION@"),
            FakeLine.toolUse(id: "toolu_1", command: "scripts/test.sh"), FakeLine.result("ok"),
        ])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)

        let all = await f.agents.commandCalls()
        #expect(all.map { $0.calls.map(\.toolUseID) } == [["toolu_1"]])
        #expect(all.map(\.processID) == (await f.agents.processesBySession())[session.id]?.map(\.pid))

        await f.agents.stop([agent])
        #expect(await f.agents.commandCalls().isEmpty)
    }
}
