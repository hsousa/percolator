import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Claude Code starting in its minimal mode (#1642). The init lines carry what claude 2.1.195 and 2.1.355 printed in each case.
@Suite(.timeLimit(.minutes(1))) struct ClaudeBareModeTests {
    static let fullTools = ["Task", "Bash", "Edit", "Read", "Skill", "ToolSearch", "WebFetch", "Write"]
    /// As launched with Percolator's MCP server: one with resources adds Claude's three tools that read them.
    static let bareTools = [
        "Bash", "Edit", "ListMcpResourcesTool", "Read", "ReadMcpResourceDirTool", "ReadMcpResourceTool", "mcp__percolator__browser_open",
    ]
    static let loginFailure = "Not logged in · Please run /login"

    static func initLine(tools: [String]?, memory: Bool, apiKeySource: String = "none") -> Data {
        var line: [String: JSONValue] = [
            "type": .string("system"), "subtype": .string("init"), "session_id": .string("00000000-0000-4000-8000-000000000001"),
            "apiKeySource": .string(apiKeySource),
        ]
        if let tools { line["tools"] = .array(tools.map(JSONValue.string)) }
        if memory { line["memory_paths"] = .object(["auto": .string("/memory")]) }
        return Data(FakeLine.json(.object(line)).utf8)
    }

    static func notices(_ outputs: [ProviderOutput]) -> [AgentNotice] {
        outputs.compactMap { if case .event(.notice(let notice)) = $0 { notice } else { nil } }
    }

    @Test(arguments: ["none", "ANTHROPIC_API_KEY"])
    func aBareStartIsAnErrorOncePerProcess(apiKeySource: String) throws {
        var connection = ClaudeConnection()
        connection.launched(environment: [:])
        let line = Self.initLine(tools: Self.bareTools, memory: false, apiKeySource: apiKeySource)
        let first = connection.decode(line: line)
        guard case .event(.sessionStarted) = first.first else { Issue.record("the init line still starts the session"); return }
        let notice = try #require(Self.notices(first).first)
        #expect(notice.level == .error)
        #expect(notice.text == ClaudeBareMode.notice)
        #expect(notice.text.contains("bare mode") && notice.text.contains("login") && notice.text.contains("CLAUDE.md"))
        // Claude prints an init line for every turn.
        #expect(Self.notices(connection.decode(line: line)).isEmpty)
    }

    /// Signed out, on an API key, with auto memory off, with most tools denied, or a version that doesn't say.
    @Test(arguments: [
        initLine(tools: fullTools, memory: true), initLine(tools: fullTools, memory: true, apiKeySource: "ANTHROPIC_API_KEY"),
        initLine(tools: fullTools, memory: false), initLine(tools: ["Bash", "Edit", "Read"], memory: true),
        initLine(tools: nil, memory: false), initLine(tools: [], memory: false), initLine(tools: ["ListMcpResourcesTool"], memory: false),
    ])
    func anyOtherStartIsNot(line: Data) {
        var connection = ClaudeConnection()
        connection.launched(environment: [:])
        #expect(Self.notices(connection.decode(line: line)).isEmpty)
        #expect(connection.isAuthFailure(resultText: Self.loginFailure))
    }

    /// Signing in again can't help: bare mode never reads the login.
    @Test func aBareLoginFailureDoesNotFlagTheAccount() {
        var connection = ClaudeConnection()
        #expect(connection.isAuthFailure(resultText: Self.loginFailure))
        _ = connection.decode(line: Self.initLine(tools: ["Bash", "Edit", "Read"], memory: false))
        #expect(!connection.isAuthFailure(resultText: Self.loginFailure))
        #expect(!connection.isAuthFailure(stderr: Self.loginFailure))
    }

    @Test(arguments: [("1", false), ("true", false), ("0", true), ("false", true), ("", true)])
    func aPersonWhoChoseBareModeIsNotToldAboutIt(value: String, told: Bool) {
        var connection = ClaudeConnection()
        connection.launched(environment: [ClaudeBareMode.variable: value])
        let outputs = connection.decode(line: Self.initLine(tools: ["Bash", "Edit", "Read"], memory: false))
        #expect(Self.notices(outputs).isEmpty != told)
    }
}
