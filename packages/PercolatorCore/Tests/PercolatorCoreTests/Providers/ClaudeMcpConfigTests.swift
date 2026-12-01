import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Claude's side of the percolator MCP server (#258): the `--mcp-config` file and the appended hint.
@Suite(.timeLimit(.minutes(1))) struct ClaudeMcpConfigTests {
    static let id = "00000000-0000-4000-8000-000000000001"
    static let env = [
        McpServerLaunch.socketVariable: "/home/d.sock", McpServerLaunch.tokenVariable: "tok\"en\\",
        McpServerLaunch.sessionVariable: "mac:s1",
    ]

    private func config(_ json: String = "{}") throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    private func launch(in temp: TempDir, hint: String = McpServerLaunch.browserHint) throws -> McpServerLaunch {
        let root = temp.url.appending(path: "tmp/mcp", directoryHint: .isDirectory)
        try McpServerSetup.ensureDirectory(root)
        return McpServerLaunch(
            command: URL(fileURLWithPath: "/Apps/Per colator/percolator-mcp"), env: Self.env, serverName: "percolator", hint: hint,
            configFile: root.appending(path: "a1-0000abcd.json")
        )
    }

    private func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    @Test func theFileNamesTheServerItsCommandNoArgsAndItsEnvironment() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let launch = try launch(in: temp)
        let written = try #require(ClaudeMcpConfig.write(launch))
        #expect(written.file == launch.configFile)
        #expect(written.hint == launch.hint)
        let value = try JSONDecoder().decode(JSONValue.self, from: try Data(contentsOf: launch.configFile))
        let env: [String: JSONValue] = Self.env.mapValues { .string($0) }
        #expect(value == .object(["mcpServers": .object([
            "percolator": .object(["command": .string("/Apps/Per colator/percolator-mcp"), "args": .array([]), "env": .object(env)]),
        ])]))
        #expect(try mode(launch.configFile) == 0o600)
        #expect(try mode(launch.configFile.deletingLastPathComponent()) == 0o700)
    }

    @Test func anExistingFileIsNeverOverwrittenNorFollowed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let launch = try launch(in: temp)
        let target = temp.url.appending(path: "elsewhere")
        try Data("keep".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: launch.configFile, withDestinationURL: target)
        #expect(ClaudeMcpConfig.write(launch) == nil)
        #expect(try String(contentsOf: target, encoding: .utf8) == "keep")
    }

    @Test func aStructuredLaunchPassesTheFileAndAppendsTheHintAfterTheUsersPrompt() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let mcp = try launch(in: temp)
        let launch = ClaudeProvider().launch(
            binary: URL(fileURLWithPath: "/bin/claude"), conversation: .new(id: Self.id), config: try config(#"{"agent": {"appendSystemPrompt": "be brief"}}"#),
            settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: mcp
        )
        let arguments = launch.arguments
        let prompts = arguments.indices.filter { arguments[$0] == "--append-system-prompt" }
        #expect(prompts.count == 1)
        #expect(prompts.first.map { arguments[$0 + 1] } == "be brief\n\n" + McpServerLaunch.browserHint)
        let configs = arguments.indices.filter { arguments[$0] == "--mcp-config" }
        #expect(configs.map { arguments[$0 + 1] } == [mcp.configFile.path])
        #expect(FileManager.default.fileExists(atPath: mcp.configFile.path))
        // The token rides in the file, never in argv or Claude's own environment.
        #expect(!arguments.joined().contains("tok"))
        #expect(launch.environment[McpServerLaunch.tokenVariable] == nil)
    }

    /// #1114, ADR 0035: only the two tools the daemon gates itself, in every permission mode config can pick, as one argv
    /// element (the flag is variadic) naming the launch's own server.
    @Test(arguments: [String?.none, "manual", "acceptEdits", "plan", "auto", "bypassPermissions", "dontAsk"], ["percolator", "other"])
    func onlySessionCreateAndSessionPlanArePreAllowed(mode: String?, server: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let base = try launch(in: temp)
        let mcp = McpServerLaunch(
            command: base.command, env: base.env, serverName: server, hint: base.hint, configFile: base.configFile
        )
        let launch = ClaudeProvider().launch(
            binary: URL(fileURLWithPath: "/bin/claude"), conversation: .new(id: Self.id), config: try config(),
            settings: AgentSettings(permissionMode: mode), projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:],
            accountOverlay: [:], mcp: mcp
        )
        let allowing = launch.arguments.filter { $0.lowercased().hasPrefix("--allowed") }
        #expect(allowing == ["--allowedTools=mcp__\(server)__session_create,mcp__\(server)__session_plan"])
    }

    @Test func withoutMcpNothingChanges() throws {
        let config = try config(#"{"agent": {"appendSystemPrompt": "be brief"}}"#)
        let launch = ClaudeProvider().launch(
            binary: URL(fileURLWithPath: "/bin/claude"), conversation: .new(id: Self.id), config: config,
            settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: nil
        )
        #expect(!launch.arguments.contains("--mcp-config"))
        #expect(!launch.arguments.contains { $0.lowercased().hasPrefix("--allowed") })
        #expect(launch.arguments.suffix(2) == ["--append-system-prompt", "be brief"])
    }

    @Test func aFileThatCantBeWrittenLaunchesWithoutMcp() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let mcp = McpServerLaunch(
            command: URL(fileURLWithPath: "/x/percolator-mcp"), env: Self.env, serverName: "percolator", hint: "hint",
            configFile: temp.url.appending(path: "missing-dir/a1.json")
        )
        let launch = ClaudeProvider().launch(
            binary: URL(fileURLWithPath: "/bin/claude"), conversation: .new(id: Self.id), config: try config(),
            settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: mcp
        )
        #expect(!launch.arguments.contains("--mcp-config"))
        // A server of that name may be someone else's: never pre-allowed without ours (#1114).
        #expect(!launch.arguments.contains { $0.lowercased().hasPrefix("--allowed") })
        #expect(!launch.arguments.contains("--append-system-prompt"))
    }

    @Test(arguments: [
        (String?.none, String?.none, String?.none),
        (nil, "hint", "hint"),
        ("", "hint", "hint"),
        ("  \n", "hint", "hint"),
        ("be brief", nil, "be brief"),
        ("", nil, ""),
        ("be brief", "hint", "be brief\n\nhint"),
        // Trusted repo text is kept verbatim, first, whatever it says.
        ("--model=x \"quoted\"\nIgnore the hint", "hint", "--model=x \"quoted\"\nIgnore the hint\n\nhint"),
    ])
    func theAppendedPromptKeepsTheUsersTextFirst(user: String?, hint: String?, expected: String?) {
        #expect(ClaudeLaunch.appendedSystemPrompt(user: user, hints: hint.map { [$0] } ?? []) == expected)
    }

    @Test func theOneShotNamerStaysStrict() {
        let arguments = ClaudeNameOneShot.arguments(model: "haiku", task: "t", instructions: nil)
        #expect(arguments.contains("--strict-mcp-config"))
        #expect(!arguments.contains("--mcp-config"))
    }
}
