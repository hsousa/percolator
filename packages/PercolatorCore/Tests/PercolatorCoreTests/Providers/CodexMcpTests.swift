import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Codex's side of the percolator MCP server (#258): `-c mcp_servers.percolator.*` overrides, TOML-encoded. Verified
/// against codex-cli 0.166.0: `codex mcp get percolator --json` and a live `codex app-server` (`mcpServerStatus/list`)
/// read these exact overrides and start the server.
@Suite(.timeLimit(.minutes(1))) struct CodexMcpTests {
    let provider = CodexProvider()

    private func config(_ json: String = "{}") throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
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
        "-c", #"mcp_servers.percolator.env={"PERCOLATOR_MCP_SESSION" = "mac:s1", "PERCOLATOR_MCP_SOCKET" = "/h/d.sock"}"#,
        "-c", #"mcp_servers.percolator.env_vars=["PERCOLATOR_MCP_TOKEN"]"#,
    ]

    /// The token rides the process environment, never argv (#539): `env_vars` forwards it to the server (verified on 0.166.0).
    private static let token = "abc_-1"

    @Test func theAppServerGetsTheServerBeforeListen() throws {
        let configuration = provider.launch(
            binary: URL(fileURLWithPath: "/opt/codex"), conversation: .new(id: nil), config: try config(), settings: nil, projectPath: "/p",
            workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: launch()
        )
        #expect(configuration.arguments == ["app-server"] + Self.expectedOverrides + ["--listen", "stdio://"])
        #expect(!configuration.arguments.contains { $0.contains(Self.token) })
        #expect(configuration.environment[McpServerLaunch.tokenVariable] == Self.token)
    }

    @Test func configEnvNeverReplacesTheAppServersToken() throws {
        let configuration = provider.launch(
            binary: URL(fileURLWithPath: "/opt/codex"), conversation: .new(id: nil),
            config: try config(#"{"env": {"PERCOLATOR_MCP_TOKEN": "config"}, "agent": {"env": {"PERCOLATOR_MCP_TOKEN": "agent"}}}"#),
            settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"),
            baseEnvironment: [McpServerLaunch.tokenVariable: "shell"], accountOverlay: [:], mcp: launch()
        )
        #expect(configuration.environment[McpServerLaunch.tokenVariable] == Self.token)
    }

    @Test func withoutMcpTheLaunchIsUnchanged() throws {
        let configuration = provider.launch(
            binary: URL(fileURLWithPath: "/opt/codex"), conversation: .new(id: nil), config: try config(), settings: nil, projectPath: "/p",
            workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: nil
        )
        #expect(configuration.arguments == ["app-server", "--listen", "stdio://"])
        #expect(configuration.environment[McpServerLaunch.tokenVariable] == nil)
        #expect(CodexMcpOverrides.arguments(for: nil).isEmpty)
        #expect(CodexMcpOverrides.environment(for: nil).isEmpty)
    }

    @Test func theHandoffGetsTheServerBeforeTheThreadOperand() throws {
        let id = "019e1234-abcd-7000-8000-0123456789ab"
        let program = try #require(provider.terminalProgram(
            binary: URL(fileURLWithPath: "/opt/codex"), conversationID: id, config: try config(), settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"),
            accountOverlay: [:], mcp: launch()
        ))
        #expect(Array(program.arguments.suffix(Self.expectedOverrides.count + 2)) == Self.expectedOverrides + ["--", id])
        #expect(!program.arguments.contains { $0.contains(Self.token) })
        #expect(!program.displayCommand.contains(Self.token))
        #expect(program.launchVariables == [McpServerLaunch.tokenVariable: Self.token])
    }

    @Test func theHandoffTerminalSetsTheTokenLastAndAPlainTerminalNever() throws {
        let config = try config(#"{"env": {"PERCOLATOR_MCP_TOKEN": "config"}, "agent": {"env": {"PERCOLATOR_MCP_TOKEN": "agent"}}}"#)
        let base = [McpServerLaunch.tokenVariable: "shell"]
        let variables = [McpServerLaunch.tokenVariable: Self.token]
        let agent = TerminalLaunch.environment(base: base, config: config, isAgent: true, launchVariables: variables)
        #expect(agent[McpServerLaunch.tokenVariable] == Self.token)
        let plain = TerminalLaunch.environment(base: base, config: config, isAgent: false, launchVariables: variables)
        #expect(plain[McpServerLaunch.tokenVariable] == "config")
    }

    @Test func theHandoffWithoutMcpCarriesNoVariables() throws {
        let program = try #require(provider.terminalProgram(
            binary: URL(fileURLWithPath: "/opt/codex"), conversationID: "abc", config: try config(), settings: nil, projectPath: "/p",
            workspace: URL(fileURLWithPath: "/p"), accountOverlay: [:], mcp: nil
        ))
        #expect(program.launchVariables.isEmpty)
        #expect(!program.arguments.contains { $0.contains("env_vars") })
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
            "-c", #"mcp_servers.percolator.env={"WEIRD KEY" = "v\"}\n"}"#,
            "-c", #"mcp_servers.percolator.env_vars=["PERCOLATOR_MCP_TOKEN"]"#,
        ])
        #expect(CodexMcpOverrides.environment(for: launch(env: ["WEIRD KEY": "v"])).isEmpty)
        #expect(CodexToml.inlineTable([:]) == "{}")
    }
}
