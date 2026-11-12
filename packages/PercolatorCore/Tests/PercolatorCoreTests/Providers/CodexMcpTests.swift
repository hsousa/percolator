import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Codex's side of the percolator MCP server (#258): `-c mcp_servers.percolator.*` overrides, TOML-encoded. Verified
/// against codex-cli 0.166.0: `codex mcp get percolator --json` and a live `codex app-server` (`mcpServerStatus/list`)
/// read these exact overrides and start the server.
@Suite(.timeLimit(.minutes(1))) struct CodexMcpTests {
    let provider = CodexProvider()

    private func config() throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8)))
    }

    private func launch(command: String = "/Apps/Per colator/percolator-mcp", env: [String: String]? = nil) -> McpServerLaunch {
        McpServerLaunch(
            command: URL(fileURLWithPath: command),
            env: env ?? [McpServerLaunch.socketVariable: "/h/d.sock", McpServerLaunch.tokenVariable: "abc_-1", McpServerLaunch.sessionVariable: "mac:s1"],
            serverName: "percolator", hint: McpServerLaunch.browserHint, configFile: URL(fileURLWithPath: "/unused.json")
        )
    }

    private static let expectedOverrides = [
        "-c", #"mcp_servers.percolator.command="/Apps/Per colator/percolator-mcp""#,
        "-c", "mcp_servers.percolator.args=[]",
        "-c", #"mcp_servers.percolator.env={"PERCOLATOR_MCP_SESSION" = "mac:s1", "PERCOLATOR_MCP_SOCKET" = "/h/d.sock", "PERCOLATOR_MCP_TOKEN" = "abc_-1"}"#,
    ]

    @Test func theAppServerGetsTheServerBeforeListen() throws {
        let configuration = provider.launch(
            binary: URL(fileURLWithPath: "/opt/codex"), conversation: .new(id: nil), config: try config(), settings: nil, projectPath: "/p",
            workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: launch()
        )
        #expect(configuration.arguments == ["app-server"] + Self.expectedOverrides + ["--listen", "stdio://"])
    }

    @Test func withoutMcpTheLaunchIsUnchanged() throws {
        let configuration = provider.launch(
            binary: URL(fileURLWithPath: "/opt/codex"), conversation: .new(id: nil), config: try config(), settings: nil, projectPath: "/p",
            workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: nil
        )
        #expect(configuration.arguments == ["app-server", "--listen", "stdio://"])
        #expect(CodexMcpOverrides.arguments(for: nil).isEmpty)
    }

    @Test func theHandoffGetsTheServerBeforeTheThreadOperand() throws {
        let id = "019e1234-abcd-7000-8000-0123456789ab"
        let program = try #require(provider.terminalProgram(
            binary: URL(fileURLWithPath: "/opt/codex"), conversationID: id, config: try config(), settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"),
            accountOverlay: [:], mcp: launch()
        ))
        #expect(Array(program.arguments.suffix(Self.expectedOverrides.count + 2)) == Self.expectedOverrides + ["--", id])
    }

    @Test(arguments: [
        ("plain", #""plain""#),
        (#"a"b"#, #""a\"b""#),
        (#"back\slash"#, #""back\\slash""#),
        ("line\nbreak\ttab\r", #""line\nbreak\ttab\r""#),
        ("bell\u{07}del\u{7F}", #""bell\u0007del\u007F""#),
        ("x\" = 1}, evil = {", #""x\" = 1}, evil = {""#),
        ("unicode é ✓", #""unicode é ✓""#),
    ])
    func stringsAreEscaped(raw: String, encoded: String) {
        #expect(CodexToml.string(raw) == encoded)
    }

    @Test func keysAreBareOnlyWhenSafe() {
        #expect(CodexToml.key("percolator") == "percolator")
        #expect(CodexToml.key("a-b_1") == "a-b_1")
        #expect(CodexToml.key("a.b") == #""a.b""#)
        #expect(CodexToml.key("") == #""""#)
        #expect(CodexToml.key(#"x"y"#) == #""x\"y""#)
    }

    @Test func hostileValuesStayInsideTheirStrings() {
        let arguments = CodexMcpOverrides.arguments(for: launch(
            command: #"/tmp/a"b\c"#, env: ["WEIRD KEY": "v\"}\n", McpServerLaunch.tokenVariable: "t"]
        ))
        #expect(arguments == [
            "-c", #"mcp_servers.percolator.command="/tmp/a\"b\\c""#,
            "-c", "mcp_servers.percolator.args=[]",
            "-c", #"mcp_servers.percolator.env={"PERCOLATOR_MCP_TOKEN" = "t", "WEIRD KEY" = "v\"}\n"}"#,
        ])
        #expect(CodexToml.inlineTable([:]) == "{}")
    }
}
