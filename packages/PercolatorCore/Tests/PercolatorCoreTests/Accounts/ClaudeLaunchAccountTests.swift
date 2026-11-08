import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ClaudeLaunchAccountTests {
    private func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    @Test func precedenceIsShellThenOverlayThenEnvThenAgentEnv() throws {
        let config = try config(#"{"env": {"B": "env", "C": "env"}, "agent": {"env": {"C": "agent"}}}"#)
        let base = ["A": "shell", "B": "shell", "C": "shell", "D": "shell", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"]
        let overlay = ["A": "overlay", "B": "overlay", "C": "overlay"]
        let environment = ClaudeLaunch.environment(base: base, config: config, accountOverlay: overlay)
        #expect(environment["A"] == "overlay")
        #expect(environment["B"] == "env")
        #expect(environment["C"] == "agent")
        #expect(environment["D"] == "shell")
        #expect(environment["CLAUDECODE"] == nil && environment["CLAUDE_CODE_ENTRYPOINT"] == nil)
    }

    @Test func anEmptyOverlayChangesNothing() throws {
        let config = try config(#"{"env": {"B": "env"}, "agent": {"env": {"C": "agent"}}}"#)
        let base = ["A": "shell", "CLAUDECODE": "1"]
        #expect(ClaudeLaunch.environment(base: base, config: config, accountOverlay: [:]) == ClaudeLaunch.environment(base: base, config: config))
    }

    @Test func theConfigurationCarriesTheOverlay() throws {
        let config = try config("{}")
        let configuration = ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "00000000-0000-4000-8000-000000000001", resume: false,
            config: config, settings: nil, projectPath: "/x", workspace: URL(fileURLWithPath: "/x"), baseEnvironment: ["PATH": "/bin"],
            accountOverlay: [AccountEnvironment.configVariable: "/accounts/claude/work/config"]
        )
        #expect(configuration.environment[AccountEnvironment.configVariable] == "/accounts/claude/work/config")
        #expect(configuration.environment["PATH"] == "/bin")
    }

    @Test func transcriptsAreReadFromTheAccountsConfigDirectory() throws {
        let config = try config("{}")
        let environment = ClaudeLaunch.environment(
            base: ["HOME": "/Users/me"], config: config, accountOverlay: [AccountEnvironment.configVariable: "/accounts/claude/work/config"]
        )
        #expect(ClaudeTranscripts.configDirectory(environment: environment).path == "/accounts/claude/work/config")
    }
}
