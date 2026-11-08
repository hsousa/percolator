import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A session pinned to an account that is then removed: nothing it had runs again under another login, and its
/// conversation stays readable.
@Suite(.timeLimit(.minutes(1))) struct RemovedAccountTests {
    @Test(.timeLimit(.minutes(1)))
    func aHandoffWhoseAccountWasRemovedIsNotRestoredUnderAnotherAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let idle = try await idleAgent(f)
        // Pinned behind the lock's back: the turn above ran unpinned only to give the agent a conversation.
        _ = try await f.store.updateSession(idle.session.id) { $0.accountID = work.id }
        let info = try await handOff(f, idle.agent)
        #expect(info.state == .running)
        // Removal leaves the person's own hand-off terminal alone; it's the restart that must not bring it back.
        try await f.accountService().remove(work.id, force: true)
        #expect(await f.accounts.account(work.id) == nil)
        // The fake logs its launch from its own script, after the spawn returned (late under load): the turn's and the hand-off's.
        let logged = await TerminalProbe.eventually { f.fake.launches().count >= 2 }
        #expect(logged)
        let launches = f.fake.launches().count

        let next = await restartDaemon(f)
        defer { Task { await next.terminals.shutdown() } }
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.accountID == work.id)
        #expect(stored.agents[0].mode == .rendered)
        #expect(stored.terminals.isEmpty)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
        // Says why: the account is gone, not a claude binary that can't be found.
        let message = try #require(stored.agents[0].lastExit?.message)
        #expect(message.contains("Account \(work.id) no longer exists"))
        #expect(!message.contains("binaryPath"))
        #expect(f.registry.live.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.fake.launches().count == launches)

        // Prompts fail too, never falling back to the default login.
        let error = await #expect(throws: ProtocolError.self) {
            try await next.manager.prompt(AgentPromptParams(agentID: idle.agent, text: "hi"))
        }
        #expect(error?.code == .accountUnavailable)
        #expect(f.fake.launches().count == launches)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemovedPinStillReadsItsTranscriptFromTheDefaultLogin() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // No config `CLAUDE_CONFIG_DIR`: transcripts are found through the account's variables, or the default `~/.claude`
        // (the fixture's HOME is its temp directory).
        let json = #"{"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)"}}"#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let work = try await f.accounts.create(label: "Work")
        let claudeID = "00000000-0000-4000-8000-000000000042"
        let created = try await f.rootSession()
        let session = try await f.store.updateSession(created.id) {
            $0.accountID = work.id
            $0.agents[0].conversationID = claudeID
        }
        let agent = session.agents[0].id
        let transcript = f.temp.url.appending(path: ".claude/projects", directoryHint: .isDirectory)
            .appending(path: ClaudeTranscripts.folderName(forWorkspace: f.repo), directoryHint: .isDirectory)
            .appending(path: "\(claudeID).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: ClaudeFixtures.url("transcript-interrupt-then-deny"), to: transcript)

        try await f.accountService().remove(work.id, force: true)
        await f.agents.discardConversation(agent)

        let subscribed = try await f.agents.subscribe(agent)
        #expect(!subscribed.snapshot.conversation.items.isEmpty)
        let page = try await f.agents.history(agent, before: subscribed.snapshot.firstIndex + subscribed.snapshot.conversation.items.count, limit: nil)
        #expect(!page.items.isEmpty)
        // Read-only: a prompt is refused and launches nothing.
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hi"))
        }
        #expect(error?.code == .accountUnavailable)
        #expect(f.fake.launches().isEmpty)
    }
}
