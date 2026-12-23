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
        return try await f.store.updateSession(session.id) { $0.agents[0].accountID = account }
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
        _ = await waitFor { !f.fake.launchEnvironments().isEmpty }
        let environment = try #require(f.fake.launchEnvironments().first)
        #expect(environment[AccountEnvironment.configVariable] == (await f.accounts.configDirectory(account.id)).path)
        #expect(environment[AccountEnvironment.credentialVariable] == (await f.accounts.credentialDirectory(account.id)).path)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSystemSessionLaunchesInTheSystemHome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let session = try await pinnedSession(f, to: Account.defaultID)
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))

        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        _ = await waitFor { !f.fake.launchEnvironments().isEmpty }
        // ADR 0054: the Percolator-owned System home, never the person's own ~/.claude.
        let home = await f.accounts.systemDirectory(.claude)
        #expect(f.fake.launchEnvironments() == [[
            AccountEnvironment.configVariable: home.appending(path: "config", directoryHint: .isDirectory).path,
            AccountEnvironment.credentialVariable: home.path,
        ]])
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
}
