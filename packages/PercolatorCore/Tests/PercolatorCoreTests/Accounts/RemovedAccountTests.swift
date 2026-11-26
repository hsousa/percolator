import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A session pinned to an account that is then removed: nothing it had runs again under another login, and its
/// conversation stays readable.
@Suite(.timeLimit(.minutes(1))) struct RemovedAccountTests {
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
