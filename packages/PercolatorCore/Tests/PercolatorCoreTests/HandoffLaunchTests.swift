import Foundation
import Testing
@testable import PercolatorCore

@Suite struct HandoffLaunchTests {
    private func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    @Test func theTuiResumesTheConversationWithTheStructuredRunsFlags() throws {
        let id = "11111111-2222-3333-4444-555555555555"
        let plain = try config("{}")
        #expect(ClaudeLaunch.terminalArguments(claudeSessionID: id, config: plain, projectPath: "/p") == ["--resume", id])

        let full = try config(#"{"agent":{"model":"opus","permissionMode":"acceptEdits","appendSystemPrompt":"be brief"}}"#)
        #expect(ClaudeLaunch.terminalArguments(claudeSessionID: id, config: full, projectPath: "/p")
            == ["--resume", id, "--model=opus", "--permission-mode", "acceptEdits", "--append-system-prompt", "be brief"])
    }

    @Test func theShellCommandQuotesEveryWordAndReplacesTheShell() {
        let command = ClaudeLaunch.shellCommand(
            binary: URL(fileURLWithPath: "/Users/me/my tools/claude"),
            arguments: ["--resume", "abc", "--append-system-prompt", "it's \"fine\" $HOME"]
        )
        #expect(command == #"exec '/Users/me/my tools/claude' '--resume' 'abc' '--append-system-prompt' 'it'\''s "fine" $HOME'"#)
        #expect(ClaudeLaunch.quote("") == "''")
    }

    @Test func anAgentTerminalGetsAgentEnvAndNoNestingMarkers() throws {
        let config = try config(#"{"env":{"A":"1"},"agent":{"env":{"B":"2","A":"override"}}}"#)
        let base = ["PATH": "/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"]
        let agent = TerminalLaunch.environment(base: base, config: config, isAgent: true)
        #expect(agent["B"] == "2" && agent["A"] == "override")
        #expect(agent["CLAUDECODE"] == nil && agent["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(agent["TERM"] == "xterm-256color")
        let plain = TerminalLaunch.environment(base: base, config: config)
        #expect(plain["B"] == nil && plain["A"] == "1")
    }
}
