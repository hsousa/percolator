import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TerminalLaunchAccountTests {
    private func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    @Test func anAgentTerminalGetsTheOverlayBelowConfigEnv() throws {
        let config = try config(#"{"env": {"B": "env"}}"#)
        let overlay = ["A": "overlay", "B": "overlay", "TERM": "overlay"]
        let environment = TerminalLaunch.environment(base: ["A": "shell", "B": "shell"], config: config, isAgent: true, accountOverlay: overlay)
        #expect(environment["A"] == "overlay")
        #expect(environment["B"] == "env")
        #expect(environment["TERM"] == "xterm-256color")
    }

    @Test func aPlainTerminalNeverGetsTheOverlay() throws {
        let config = try config("{}")
        let environment = TerminalLaunch.environment(base: ["A": "shell"], config: config, isAgent: false, accountOverlay: ["A": "overlay", "Z": "1"])
        #expect(environment["A"] == "shell")
        #expect(environment["Z"] == nil)
    }

    @Test func aHandoffProgramCarriesItsOverlay() {
        let program = TerminalProgram(executable: URL(fileURLWithPath: "/bin/claude"), arguments: ["--resume", "x"], accountOverlay: ["A": "1"], strippedVariables: [])
        #expect(program.accountOverlay == ["A": "1"])
        #expect(program.displayCommand == "'/bin/claude' '--resume' 'x'")
        #expect(TerminalProgram(executable: URL(fileURLWithPath: "/bin/claude"), arguments: [], strippedVariables: []).accountOverlay.isEmpty)
    }
}
