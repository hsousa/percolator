import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TerminalLaunchTests {
    private func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    @Test func argumentsAreALoginInteractiveShell() {
        #expect(TerminalLaunch.arguments(command: nil) == ["-l", "-i"])
        #expect(TerminalLaunch.arguments(command: "make test") == ["-l", "-i", "-c", "make test"])
    }

    @Test func configEnvOverridesTheLoginEnvironmentButTheTerminalIdentityAlwaysWins() throws {
        let config = try config(#"{"env": {"FOO": "config", "TERM": "dumb", "TERM_PROGRAM": "other"}}"#)
        let environment = TerminalLaunch.environment(base: ["FOO": "login", "BAR": "login", "TERM": "vt100", "COLORTERM": "no"], config: config)
        #expect(environment["FOO"] == "config")
        #expect(environment["BAR"] == "login")
        #expect(environment["TERM"] == "xterm-256color")
        #expect(environment["COLORTERM"] == "truecolor")
        #expect(environment["TERM_PROGRAM"] == "Percolator")
    }

    @Test func nothingFromTheDaemonsOwnEnvironmentLeaks() throws {
        setenv("PERCOLATOR_TEST_LEAK", "1", 1)
        defer { unsetenv("PERCOLATOR_TEST_LEAK") }
        let environment = TerminalLaunch.environment(base: ["ONLY": "this"], config: try config("{}"))
        #expect(Set(environment.keys) == ["ONLY", "TERM", "COLORTERM", "TERM_PROGRAM"])
    }
}
