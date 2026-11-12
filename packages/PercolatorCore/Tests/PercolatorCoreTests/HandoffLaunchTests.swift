import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct HandoffLaunchTests {
    private func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    @Test func theTuiResumesTheConversationWithTheStructuredRunsFlags() throws {
        let id = "11111111-2222-3333-4444-555555555555"
        let plain = try config("{}")
        #expect(ClaudeLaunch.terminalArguments(conversationID: id, config: plain, settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p")) == ["--resume", id])

        let full = try config(#"{"agent":{"model":"opus","permissionMode":"acceptEdits","appendSystemPrompt":"be brief"}}"#)
        #expect(ClaudeLaunch.terminalArguments(conversationID: id, config: full, settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"))
            == ["--resume", id, "--model=opus", "--permission-mode", "acceptEdits", "--append-system-prompt", "be brief"])
    }

    @Test func theDisplayedCommandQuotesEveryWord() {
        let program = TerminalProgram(
            executable: URL(fileURLWithPath: "/Users/me/my tools/claude"),
            arguments: ["--resume", "abc", "--append-system-prompt", "it's \"fine\" $HOME"], strippedVariables: []
        )
        #expect(program.displayCommand == #"'/Users/me/my tools/claude' '--resume' 'abc' '--append-system-prompt' 'it'\''s "fine" $HOME'"#)
        #expect(ShellQuoting.quote("") == "''")
    }

    /// A model name is free text a repo's `.percolator.json` can set without trust. Every shell quotes differently (fish
    /// reads `\'` inside single quotes as an escape), so the TUI is spawned directly: nothing in an argument is ever shell syntax.
    @Test(.timeLimit(.minutes(1)))
    func aHostileModelReachesClaudeAsOneArgumentAndRunsNothing() async throws {
        let f = try await ManagerFixture.make()
        // A short absolute marker so the model stays within `AgentSettings.maxModelLength`, past which resolution drops it (#248).
        let markerDirectory = URL(fileURLWithPath: "/tmp/p" + String(UUID().uuidString.prefix(8)), isDirectory: true)
        try FileManager.default.createDirectory(at: markerDirectory, withIntermediateDirectories: true)
        defer {
            f.temp.remove()
            try? FileManager.default.removeItem(at: markerDirectory)
        }
        let marker = markerDirectory.appending(path: "m")
        let model = #"x\'; touch \#(marker.path); #'; touch \#(marker.path); $(touch \#(marker.path)) #"#
        #expect(model.utf8.count <= AgentSettings.maxModelLength)
        let json = #"""
        {"claude": {"binaryPath": "\#(f.fake.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)"},
         "agent": {"model": \#(String(decoding: try JSONEncoder().encode(model), as: UTF8.self))}}
        """#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let claudeID = "11111111-2222-3333-4444-555555555555"
        let updated = try await f.store.updateSession(session.id) { $0.agents[0].conversationID = claudeID }

        let program = try await f.agents.terminalCommand(for: updated.agents[0], in: updated, project: project)
        #expect(program.executable == f.fake.executable)
        #expect(program.arguments == ["--resume", claudeID, "--model=\(model)"])
        let info = try await f.terminals.openHandoff(agent: updated.agents[0].id, program: program, cols: 80, rows: 24, session: updated, project: project)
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
        let argv = try String(contentsOf: f.fake.directory.appending(path: "argv.log"), encoding: .utf8)
        #expect(argv.split(separator: "\n").map(String.init) == ["--- launch", "--resume", claudeID, "--model=\(model)"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        try await f.terminals.close(info.id)
    }

    @Test func anAgentTerminalGetsAgentEnvAndNoNestingMarkers() throws {
        let config = try config(#"{"env":{"A":"1"},"agent":{"env":{"B":"2","A":"override"}}}"#)
        let base = ["PATH": "/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"]
        let agent = TerminalLaunch.environment(
            base: base, config: config, isAgent: true, strippedVariables: ClaudeProvider().strippedVariables
        )
        #expect(agent["B"] == "2" && agent["A"] == "override")
        #expect(agent["CLAUDECODE"] == nil && agent["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(agent["TERM"] == "xterm-256color")
        let plain = TerminalLaunch.environment(base: base, config: config)
        #expect(plain["B"] == nil && plain["A"] == "1")
    }
}
