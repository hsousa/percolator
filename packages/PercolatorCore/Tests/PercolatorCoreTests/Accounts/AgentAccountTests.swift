import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AgentAccountTests {
    /// Points agents at the fake without a config `CLAUDE_CONFIG_DIR`, which would override the account's.
    private func writeConfig(_ f: ManagerFixture) throws {
        let json = #"{"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)"}}"#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
    }

    private func pinnedSession(_ f: ManagerFixture, to account: AccountID?) async throws -> Session {
        let session = try await f.rootSession()
        return try await f.store.updateSession(session.id) { $0.accountID = account }
    }

    private func waitForLaunch(_ f: ManagerFixture) async throws {
        for _ in 0 ..< 250 where f.fake.launchEnvironments().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aPinnedSessionLaunchesUnderItsAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let account = try await f.accounts.create(label: "Work")
        let session = try await pinnedSession(f, to: account.id)
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))

        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        try await waitForLaunch(f)
        let environment = try #require(f.fake.launchEnvironments().first)
        #expect(environment[AccountEnvironment.configVariable] == (await f.accounts.configDirectory(account.id)).path)
        #expect(environment[AccountEnvironment.credentialVariable] == (await f.accounts.credentialDirectory(account.id)).path)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnpinnedSessionLaunchesWithoutAccountVariables() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let session = try await pinnedSession(f, to: Account.defaultID)
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))

        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        try await waitForLaunch(f)
        #expect(f.fake.launchEnvironments() == [[:]])
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptOnAnUnknownPinFailsWithoutSpawning() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let session = try await pinnedSession(f, to: "gone")
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))

        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        }
        #expect(error?.code == .accountUnavailable)
        #expect(f.fake.launches().isEmpty)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
        #expect(stored.agents[0].lastExit?.message?.contains("gone") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func theHandoffTerminalRunsUnderTheAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let account = try await f.accounts.create(label: "Work")
        let pinned = try await pinnedSession(f, to: account.id)
        let session = try await f.store.updateSession(pinned.id) { $0.agents[0].conversationID = "00000000-0000-4000-8000-000000000001" }
        let project = try #require(await f.store.project(session.projectID))

        let program = try await f.agents.terminalCommand(for: session.agents[0], in: session, project: project)
        let configDirectory = (await f.accounts.configDirectory(account.id)).path
        #expect(program.accountOverlay[AccountEnvironment.configVariable] == configDirectory)

        let info = try await f.terminals.openHandoff(agent: session.agents[0].id, program: program, cols: 80, rows: 24, session: session, project: project)
        let attachment = try await f.terminals.attach(info.id)
        let probe = TerminalProbe()
        probe.sink(attachment.replay)
        let subscriber = attachment.subscriber
        Task {
            await subscriber.drain { delivery in
                if case let .bytes(_, data) = delivery { probe.sink(data) }
            }
            probe.finish()
        }
        #expect(await probe.waitFor("READY"))
        #expect(await f.terminals.write(Data("env CLAUDE_CONFIG_DIR\n".utf8), to: info.id))
        #expect(await probe.waitFor(configDirectory))
        try await f.terminals.close(info.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func theHandoffCommandForAnUnknownPinIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let pinned = try await pinnedSession(f, to: "gone")
        let session = try await f.store.updateSession(pinned.id) { $0.agents[0].conversationID = "00000000-0000-4000-8000-000000000001" }
        let project = try #require(await f.store.project(session.projectID))
        let error = await #expect(throws: ProtocolError.self) {
            try await f.agents.terminalCommand(for: session.agents[0], in: session, project: project)
        }
        #expect(error?.code == .accountUnavailable)
    }
}
