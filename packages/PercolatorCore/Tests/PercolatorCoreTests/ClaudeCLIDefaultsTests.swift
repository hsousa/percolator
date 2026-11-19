import Foundation
import Testing
@testable import PercolatorCore

/// The Claude settings file whose edit re-probes the CLI default (#668).
@Suite(.timeLimit(.minutes(1))) struct ClaudeCLIDefaultsTests {
    @Test func theFileIsInClaudesConfigDir() {
        #expect(ClaudeCLIDefaults.settingsFile(environment: ["HOME": "/Users/a"]).path == "/Users/a/.claude/settings.json")
        #expect(ClaudeCLIDefaults.settingsFile(environment: ["HOME": "/Users/a", "CLAUDE_CONFIG_DIR": "/cfg"]).path == "/cfg/settings.json")
        #expect(ClaudeProvider().cliDefaultsFiles(environment: ["HOME": "/Users/a"]).map(\.path) == ["/Users/a/.claude/settings.json"])
        #expect(CodexProvider().cliDefaultsFiles(environment: ["HOME": "/Users/a"]).isEmpty)
    }
}
