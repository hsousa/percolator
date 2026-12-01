import Foundation
import Testing
import PercolatorProtocol
import PercolatorMCPKit

/// `MCPServer` (#258) over in-memory lines with a scripted `ToolContext`: JSON-RPC framing, MCP lifecycle, the browser
/// tools' argument checks.
@Suite(.timeLimit(.minutes(1))) struct MCPServerTests {
    private static let host = FakeToolContext.host

    // MARK: initialize

    @Test(.timeLimit(.minutes(1)), arguments: MCPServer.supportedProtocolVersions)
    func initializeAgreesToAKnownVersion(version: String) async {
        let harness = MCPHarness(context: FakeToolContext())
        let response = await harness.call(id: 1, method: "initialize", params: #"{"protocolVersion": "\#(version)", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}"#)
        #expect(response?["id"] == .number(1))
        #expect(response?["jsonrpc"] == .string("2.0"))
        #expect(response?["result"]?["protocolVersion"] == .string(version))
        #expect(response?["result"]?["capabilities"]?["tools"]?.objectValue != nil)
        #expect(response?["result"]?["serverInfo"]?["name"] == .string("percolator"))
        #expect(response?["result"]?["serverInfo"]?["version"]?.stringValue != nil)
        #expect(response?["result"]?["instructions"] == .string(MCPServer.instructions))
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [#"{"protocolVersion": "1999-01-01"}"#, #"{"protocolVersion": 7}"#, "{}"])
    func initializeOffersTheLatestForAnUnknownVersion(params: String) async {
        let harness = MCPHarness(context: FakeToolContext())
        let response = await harness.call(id: 1, method: "initialize", params: params)
        #expect(response?["result"]?["protocolVersion"] == .string(MCPServer.supportedProtocolVersions[0]))
        await harness.finish()
    }

    /// #318: a tab the agent drives says so; one a person took over (or never driven) doesn't.
    @Test(.timeLimit(.minutes(1)))
    func browserListMarksTheTabsTheAgentDrives() async throws {
        let host = FakeToolContext.host
        let context = FakeToolContext(tabs: [
            BrowserTab(id: BrowserTabID(host: host, local: "a"), url: "https://a.test/", title: "A", agentActive: true),
            BrowserTab(id: BrowserTabID(host: host, local: "b"), url: "https://b.test/", agentActive: false),
        ])
        let harness = MCPHarness(context: context)
        #expect(await harness.callTool(id: 1, "browser_list").text == "browser:a https://a.test/ [agent] A\nbrowser:b https://b.test/")
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func notificationsGetNoAnswerAndPingAnswersEmpty() async {
        let harness = MCPHarness(context: FakeToolContext())
        harness.send(#"{"jsonrpc": "2.0", "method": "notifications/initialized"}"#)
        harness.send(#"{"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 3}}"#)
        harness.send(#"{"jsonrpc": "2.0", "method": "some/unknown/notification"}"#)
        harness.send(#"{"jsonrpc": "2.0", "id": 9, "result": {}}"#)
        harness.send("")
        harness.send("   ")
        let response = await harness.call(id: 4, method: "ping")
        #expect(response?["id"] == .number(4))
        #expect(response?["result"] == .object([:]))
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func stringIDsAreEchoed() async {
        let harness = MCPHarness(context: FakeToolContext())
        harness.send(#"{"jsonrpc": "2.0", "id": "abc", "method": "ping"}"#)
        #expect(await harness.next()?["id"] == .string("abc"))
        await harness.finish()
    }

    // MARK: JSON-RPC errors

    @Test(.timeLimit(.minutes(1)))
    func malformedJSONIsAParseErrorAndTheServerCarriesOn() async {
        let harness = MCPHarness(context: FakeToolContext())
        harness.send(#"{"jsonrpc": "2.0", "id": 1, "method": "#)
        let error = await harness.next()
        #expect(error?["id"] == .null)
        #expect(error?["error"]?["code"] == .number(Double(JSONRPC.parseError)))
        harness.send("\u{FF}")
        #expect(await harness.next()?["error"]?["code"] == .number(Double(JSONRPC.parseError)))
        #expect(await harness.call(id: 2, method: "ping")?["result"] == .object([:]))
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        "[]", #"[{"jsonrpc": "2.0", "id": 1, "method": "ping"}]"#, "42", #""text""#,
        #"{"id": 1, "method": "ping"}"#, #"{"jsonrpc": "1.0", "id": 1, "method": "ping"}"#,
        #"{"jsonrpc": "2.0", "id": {"a": 1}, "method": "ping"}"#, #"{"jsonrpc": "2.0", "id": 1.5, "method": "ping"}"#,
        #"{"jsonrpc": "2.0", "id": 1}"#, #"{"jsonrpc": "2.0", "id": 1, "method": 5}"#,
    ])
    func invalidRequestsAreRefused(line: String) async {
        let harness = MCPHarness(context: FakeToolContext())
        harness.send(line)
        #expect(await harness.next()?["error"]?["code"] == .number(Double(JSONRPC.invalidRequest)), "\(line)")
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownMethodIsMethodNotFound() async {
        let harness = MCPHarness(context: FakeToolContext())
        let response = await harness.call(id: 5, method: "resources/list")
        #expect(response?["id"] == .number(5))
        #expect(response?["error"]?["code"] == .number(Double(JSONRPC.methodNotFound)))
        await harness.finish()
    }

    // MARK: tools/list

    static let browserToolNames = [
        "browser_open", "browser_list", "browser_snapshot", "browser_click", "browser_type", "browser_press_key",
        "browser_scroll", "browser_wait_for", "browser_navigate", "browser_back", "browser_forward", "browser_reload",
        "browser_screenshot",
    ]

    /// Each browser tool's properties and their JSON schema types: string unless noted.
    static let browserPropertyTypes: [String: [String: String]] = [
        "browser_open": ["url": "string", "path": "string", "region": "string", "reveal": "boolean"],
        "browser_list": [:],
        "browser_snapshot": ["tab": "string"],
        "browser_click": ["tab": "string", "ref": "string"],
        "browser_type": ["tab": "string", "ref": "string", "text": "string", "submit": "boolean"],
        "browser_press_key": ["tab": "string", "key": "string"],
        "browser_scroll": ["tab": "string", "ref": "string", "dx": "number", "dy": "number"],
        "browser_wait_for": ["tab": "string", "ref": "string", "text": "string", "load": "boolean", "timeoutMs": "integer"],
        "browser_navigate": ["tab": "string", "url": "string"],
        "browser_back": ["tab": "string"],
        "browser_forward": ["tab": "string"],
        "browser_reload": ["tab": "string"],
        "browser_screenshot": ["tab": "string", "full_page": "boolean"],
    ]

    @Test(.timeLimit(.minutes(1)))
    func toolsListHasTheBrowserToolsWithObjectSchemas() async throws {
        let harness = MCPHarness(registry: .browser(), context: FakeToolContext())
        let tools = try #require(await harness.call(id: 1, method: "tools/list")?["result"]?["tools"]?.arrayValue)
        #expect(tools.compactMap { $0["name"]?.stringValue } == Self.browserToolNames)
        for tool in tools {
            let name = tool["name"]?.stringValue ?? "?"
            let description = tool["description"]?.stringValue ?? ""
            #expect(description.count > 20, "\(name): \(description)")
            let schema = try #require(tool["inputSchema"], "\(name)")
            #expect(schema["type"] == .string("object"), "\(name)")
            let properties = try #require(schema["properties"]?.objectValue, "\(name)")
            let expected = Self.browserPropertyTypes[name] ?? [:]
            #expect(Set(properties.keys) == Set(expected.keys), "\(name)")
            for (key, property) in properties {
                #expect(property["type"]?.stringValue == expected[key], "\(name).\(key)")
            }
            let required = schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            #expect(Set(required).isSubset(of: properties.keys), "\(name)")
        }
        let open = try #require(tools.first { $0["name"] == .string("browser_open") })
        #expect(open["inputSchema"]?["required"] == nil, "url or path: exactly one, checked by the tool")
        #expect(open["inputSchema"]?["properties"]?["region"]?["enum"] == .array([.string("main"), .string("bottom"), .string("side")]))
        await harness.finish()
    }

    // MARK: tools/call

    @Test(.timeLimit(.minutes(1)))
    func browserOpenOpensAndNamesTheTab() async {
        let context = FakeToolContext()
        let harness = MCPHarness(context: context)
        let plain = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "https://example.com/"}"#)
        #expect(plain.text?.components(separatedBy: "\n").first == "Opened browser:t1 https://example.com/")
        #expect(plain.isError == false)
        let placed = await harness.callTool(id: 2, "browser_open", arguments: #"{"url": "http://localhost:3000/", "region": "main"}"#)
        #expect(placed.text?.components(separatedBy: "\n").first == "Opened browser:t2 http://localhost:3000/")
        let opened = await context.opened
        #expect(opened.map(\.url) == ["https://example.com/", "http://localhost:3000/"])
        #expect(opened.map(\.region) == [nil, .main])
        #expect(opened.map(\.path) == [nil, nil])
        await harness.finish()
    }

    /// ADR 0022 (#929): an HTML file the agent wrote opens as a rendered page; the daemon resolves the path.
    @Test(.timeLimit(.minutes(1)))
    func browserOpenWithAPathOpensTheLocalFileAsAPage() async {
        let context = FakeToolContext()
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "browser_open", arguments: #"{"path": "mock/index.html"}"#)
        #expect(result.isError == false)
        #expect(result.text?.components(separatedBy: "\n").first == "Opened browser:t1 file:///ws/mock/index.html")
        let opened = await context.opened
        #expect(opened.map(\.url) == [""])
        #expect(opened.map(\.path) == ["mock/index.html"])
        await harness.finish()
    }

    /// The hint and the tool descriptions send an HTML file to `browser_open` `path`, never to the file preview (which
    /// shows its source).
    @Test(.timeLimit(.minutes(1)))
    func theBrowserToolDescriptionsSendLocalHTMLToBrowserOpenPath() async throws {
        let harness = MCPHarness(registry: .browser(), context: FakeToolContext())
        let tools = try #require(await harness.call(id: 1, method: "tools/list")?["result"]?["tools"]?.arrayValue)
        let description = { (name: String) in tools.first { $0["name"] == .string(name) }?["description"]?.stringValue ?? "" }
        #expect(description("browser_open").contains("path"))
        #expect(description("browser_open").contains("HTML"))
        #expect(description("browser_navigate").contains("browser_open"))
        #expect(!description("browser_open").contains("workspace_open"))
        await harness.finish()
    }

    /// #666 (seen in a session): the person moved the agent's browser tab to side; the agent opened each new mock version
    /// with region main. While the session shows browser tabs, the named region is dropped so the daemon puts the new tab
    /// beside them.
    @Test(.timeLimit(.minutes(1)))
    func browserOpenDropsTheNamedRegionWhileBrowserTabsAreOpen() async throws {
        let context = FakeToolContext()
        let harness = MCPHarness(context: context)
        try await context.place([.browser(BrowserTabID(host: FakeToolContext.host, local: "moved"))], in: .side)
        let result = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "http://127.0.0.1:8765/?v=2", "region": "main"}"#)
        #expect(result.isError == false)
        #expect(await context.opened.map(\.region) == [nil])
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func browserListListsOneTabPerLine() async {
        let context = FakeToolContext(tabs: [
            BrowserTab(id: BrowserTabID(host: Self.host, local: "a"), url: "https://example.com/", title: "Example\nDomain"),
            BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "http://localhost:3000/"),
        ])
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "browser_list")
        #expect(result.text == "browser:a https://example.com/ Example Domain\nbrowser:b http://localhost:3000/")
        #expect(result.isError == false)
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func browserListSaysWhenThereAreNoTabs() async {
        let harness = MCPHarness(context: FakeToolContext())
        let result = await harness.callTool(id: 1, "browser_list", arguments: "null")
        #expect(result.text == "No browser tabs are open in this session.")
        #expect(result.isError == false)
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownOrUnnamedToolIsInvalidParams() async {
        let harness = MCPHarness(context: FakeToolContext())
        let unknown = await harness.call(id: 1, method: "tools/call", params: #"{"name": "browser_hover", "arguments": {}}"#)
        #expect(unknown?["error"]?["code"] == .number(Double(JSONRPC.invalidParams)))
        #expect(unknown?["error"]?["message"]?.stringValue?.contains("browser_hover") == true)
        for params in [#"{"arguments": {}}"#, #"{"name": 3}"#, #""browser_list""#] {
            let response = await harness.call(id: 2, method: "tools/call", params: params)
            #expect(response?["error"]?["code"] == .number(Double(JSONRPC.invalidParams)), "\(params)")
        }
        #expect(await harness.call(id: 3, method: "tools/call")?["error"]?["code"] == .number(Double(JSONRPC.invalidParams)))
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        ("browser_open", "{}"), ("browser_open", #"{"url": 5}"#), ("browser_open", #"{"url": null}"#),
        ("browser_open", #"{"url": ["https://a.b/"]}"#), ("browser_open", #""https://a.b/""#),
        ("browser_open", #"{"url": "https://a.b/", "region": "top"}"#), ("browser_open", #"{"url": "https://a.b/", "region": 1}"#),
        ("browser_open", #"{"url": "https://a.b/", "region": "MAIN"}"#),
        ("browser_open", #"{"url": ""}"#), ("browser_open", #"{"url": " \t\n "}"#),
        ("browser_open", #"{"url": "https://a.b/", "reveal": "yes"}"#),
        ("browser_open", #"{"url": "https://a.b/", "path": "a.html"}"#), ("browser_open", #"{"path": ""}"#),
        ("browser_open", #"{"path": 5}"#), ("browser_open", #"{"path": "a\u0000b.html"}"#), ("browser_open", #"{"path": "a\nb.html"}"#),
        ("browser_open", "{\"path\": \"\(String(repeating: "a", count: 4097))\"}"),
        ("browser_snapshot", "{}"), ("browser_snapshot", #"{"tab": 1}"#), ("browser_snapshot", #"{"tab": "nocolon"}"#),
        ("browser_snapshot", #"{"tab": "mac:a\nb"}"#), ("browser_snapshot", #"{"tab": "mac:a b"}"#), ("browser_snapshot", #"{"tab": ":a"}"#),
        ("browser_snapshot", #"{"tab": "mac:\u0000"}"#), ("browser_snapshot", "{\"tab\": \"mac:\(String(repeating: "a", count: 300))\"}"),
    ])
    func badArgumentsAreToolErrorsAndNeverReachTheDaemon(tool: String, arguments: String) async {
        let context = FakeToolContext(tabs: [BrowserTab(id: BrowserTabID(host: Self.host, local: "a"), url: "https://example.com/")])
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, tool, arguments: arguments)
        #expect(result.isError == true, "\(tool) \(arguments)")
        #expect(!(result.text ?? "").isEmpty)
        #expect(await context.opened.isEmpty)
        #expect(await context.cdpCalls.isEmpty)
        #expect(await context.workspaceCalls.isEmpty)
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func daemonErrorsBecomeToolErrorsWithTheDaemonsMessage() async {
        let context = FakeToolContext()
        await context.fail(with: ProtocolError(code: .invalidRequest, message: "Only http and https addresses open in a browser tab"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "browser_open", arguments: #"{"url": "file:///etc/passwd"}"#)
        #expect(result.isError == true)
        #expect(result.text == "Only http and https addresses open in a browser tab")
        await context.fail(with: ToolError("Percolator daemon unreachable"))
        #expect(await harness.callTool(id: 2, "browser_list").text == "Percolator daemon unreachable")
        await context.fail(with: CancellationError())
        #expect(await harness.callTool(id: 3, "browser_list").isError == true)
        // Still serving.
        #expect(await harness.call(id: 4, method: "ping")?["result"] == .object([:]))
        await harness.finish()
    }

    // MARK: concurrency, end of input

    @Test(.timeLimit(.minutes(1)))
    func twoRequestsAreInFlightAtOnce() async {
        let context = FakeToolContext(openWaitsForList: true)
        let harness = MCPHarness(context: context)
        // browser_open blocks until browser_list runs: a server handling one request at a time never answers.
        harness.send(#"{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "browser_open", "arguments": {"url": "https://a.b/"}}}"#)
        harness.send(#"{"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "browser_list"}}"#)
        let first = await harness.next()
        let second = await harness.next()
        #expect(Set([first?["id"], second?["id"]].compactMap { $0 }) == [.number(1), .number(2)])
        await harness.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func endOfInputEndsTheRunAfterAnsweringWhatWasAsked() async {
        let harness = MCPHarness(context: FakeToolContext())
        harness.send(#"{"jsonrpc": "2.0", "id": 1, "method": "ping"}"#)
        harness.input.finish()
        await harness.run.value
        #expect(await harness.next()?["id"] == .number(1))
        #expect(await harness.next() == nil)
    }

    // MARK: pieces

    @Test func jsonLinesKeepBoolsApartAndIntegerIDsIntegral() throws {
        let value = try JSONValue.decode(Data(#"{"a": true, "b": 1, "c": 1.5, "d": "x", "e": null, "f": [false, 0]}"#.utf8))
        #expect(value == .object([
            "a": .bool(true), "b": .number(1), "c": .number(1.5), "d": .string("x"), "e": .null, "f": .array([.bool(false), .number(0)]),
        ]))
        #expect(try JSONValue.decode(value.encodedLine()) == value)
        #expect(String(decoding: JSONValue.string("a\nb").encodedLine(), as: UTF8.self) == #""a\nb""#)
        // An integer id is echoed as an integer, not `1.0`.
        #expect(String(decoding: JSONValue.object(["id": .number(12)]).encodedLine(), as: UTF8.self) == #"{"id":12}"#)
    }

    @Test func lineSplitterSplitsOnNewlinesAndDropsOversizedLines() {
        var splitter = LineSplitter(maxLineBytes: 4)
        var lines: [LineSplitter.Line] = []
        for byte in Array("ab\r\ncd\n\nabcdefgh\nxy".utf8) {
            if let line = splitter.feed(byte) { lines.append(line) }
        }
        if let last = splitter.finish() { lines.append(last) }
        #expect(lines == [.line(Data("ab".utf8)), .line(Data("cd".utf8)), .line(Data()), .oversized, .line(Data("xy".utf8))])
        #expect(splitter.finish() == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        [String: String](),
        ["PERCOLATOR_MCP_SOCKET": "/tmp/x.sock", "PERCOLATOR_MCP_TOKEN": "t"],
        ["PERCOLATOR_MCP_SOCKET": "/tmp/x.sock", "PERCOLATOR_MCP_TOKEN": "", "PERCOLATOR_MCP_SESSION": "mac:s"],
        ["PERCOLATOR_MCP_SOCKET": "/tmp/x.sock", "PERCOLATOR_MCP_TOKEN": "t", "PERCOLATOR_MCP_SESSION": "nocolon"],
        ["PERCOLATOR_MCP_TOKEN": "t", "PERCOLATOR_MCP_SESSION": "mac:s"],
    ])
    func aBadEnvironmentServesToolErrorsNamingTheProblem(environment: [String: String]) async {
        var logged: [String] = []
        let context = MCPLaunch.context(environment: environment) { logged.append($0) }
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "browser_list")
        #expect(result.isError == true)
        #expect(result.text?.contains("PERCOLATOR_MCP_") == true, "\(result.text ?? "")")
        #expect(logged.count == 1)
        await harness.finish()
    }
}
