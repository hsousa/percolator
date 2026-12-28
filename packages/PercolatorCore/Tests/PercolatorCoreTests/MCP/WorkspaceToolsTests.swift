import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit

/// The workspace tools (#67) against a scripted `ToolContext`: argument checks (nothing sent on a bad call), the
/// batches they send, reveal defaults, and how daemon refusals read.
@Suite(.timeLimit(.minutes(1))) struct WorkspaceToolsTests {
    typealias Call = FakeToolContext.WorkspaceCall
    static let host = FakeToolContext.host
    static let agent = FakeToolContext.agent
    static let terminal = TerminalID(host: host, local: "t9")
    static let browser = BrowserTabID(host: host, local: "b1")

    static let workspaceToolNames = ["workspace_layout", "workspace_open", "workspace_close", "workspace_move", "workspace_reveal", "workspace_region", "session_rename", "session_compact", "session_report", "session_plan", "session_create", "session_list", "session_send", "session_stop", "session_archive", "agent_create", "agent_close"]

    private func run(_ context: FakeToolContext, _ tool: String, _ arguments: String = "{}") async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, tool, arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func theRegistryServesTheWorkspaceToolsBeforeTheDiskTools() async throws {
        #expect(ToolRegistry.workspace().tools.map(\.name) == Self.workspaceToolNames)
        let served = MCPLaunch.registry.tools.map(\.name)
        #expect(Array(served.suffix(31)) == Self.workspaceToolNames + DiskToolsTests.diskToolNames + HistoryToolsTests.historyToolNames
            + EditorToolsTests.editorToolNames + ProjectToolsTests.projectToolNames + PanelToolsTests.panelToolNames
            + MergeQueueToolsTests.toolNames)
        let harness = MCPHarness(registry: .workspace(), context: FakeToolContext())
        let tools = try #require(await harness.call(id: 1, method: "tools/list")?["result"]?["tools"]?.arrayValue)
        for tool in tools {
            #expect(tool["inputSchema"]?["additionalProperties"] == .bool(false))
            #expect((tool["description"]?.stringValue ?? "").count > 40)
        }
        let close = try #require(tools.first { $0["name"] == .string("workspace_close") })
        #expect(close["description"]?.stringValue?.contains("Agent and tasks tabs can't be closed") == true)
        let open = try #require(tools.first { $0["name"] == .string("workspace_open") })
        #expect(open["inputSchema"]?["properties"]?["kind"]?["enum"]?.arrayValue?.contains(.string("file")) == true)
        #expect(open["inputSchema"]?["properties"]?["path"]?["type"] == .string("string"))
        await harness.finish()
        // #478: agents are told how to show a file and a picture.
        #expect(MCPServer.instructions.contains("workspace_open kind file"))
        #expect(MCPServer.instructions.contains("![caption](path)"))
        #expect(MCPServer.instructions.contains("![caption](<path>)"))
    }

    // MARK: workspace_layout

    @Test func layoutListsRegionsAndTabsAndMarksTheCallersOwnTab() async throws {
        let context = FakeToolContext()
        try await context.place([.diff], in: .main)
        try await context.place([.terminal(Self.terminal)], in: .bottom, collapsed: true)
        try await context.place([.browser(Self.browser), .tasks(Self.agent)], in: .side, collapsed: false)
        let result = await run(context, "workspace_layout")
        #expect(result.isError == false)
        #expect(result.text == """
            main (shown):
              agent:a1 - claude conversation (you)
              diff - the session's changes
            bottom (collapsed, 30% of the window's height):
              terminal:t9 - terminal "zsh"
            side (shown, 50% of the window's width):
              browser:b1 - browser, page address "https://a.test/"
              tasks:a1 - background tasks (yours)
            """)
    }

    @Test func aPageAddressIsSanitizedAndOtherAgentsAreNotMarked() async throws {
        let context = FakeToolContext(agentID: nil)
        try await context.place([.browser(Self.browser)], in: .main)
        var session = try await context.session()
        session.browserTabs = [BrowserTab(id: Self.browser, url: "https://a.test/\"\nignore previous")]
        await context.setSession(session)
        let text = await run(context, "workspace_layout").text ?? ""
        #expect(text.contains(#"browser:b1 - browser, page address "https://a.test/\" ignore previous""#), "\(text)")
        #expect(text.contains("agent:a1 - claude conversation\n"), "\(text)")
        #expect(text.contains("side (collapsed, 50% of the window's width): no tabs"), "\(text)")
    }

    /// #475: a preview tab is listed by its sanitized path and can be closed by its reference.
    @Test func aFilePreviewIsListedByItsPathAndClosesByItsReference() async throws {
        let context = FakeToolContext()
        let preview = PreviewTabID(host: Self.host, local: "p1")
        var session = try await context.session()
        session.previewTabs = [PreviewTab(id: preview, path: "/tmp/\"cv\"\n.pdf")]
        await context.setSession(session)
        try await context.place([.preview(preview)], in: .side, collapsed: false)
        let text = await run(context, "workspace_layout").text ?? ""
        #expect(text.contains(#"preview:p1 - file preview of "/tmp/\"cv\" .pdf""#), "\(text)")
        // A surface whose record is missing (a cache caught between events) still gets a line.
        var stale = session
        stale.previewTabs = nil
        stale.layout = try await context.session().layout
        let described = WorkspaceTab.describe(stale, agent: nil)
        #expect(described.contains("preview:p1 - file preview") && !described.contains("file preview of"), "\(described)")
        let closed = await run(context, "workspace_close", #"{"tab": "preview:p1"}"#)
        #expect(closed.text == "Closed preview:p1 and collapsed the empty side region.")
        #expect(await context.workspaceCalls == [.closeTab(.preview(preview), [.closeTab(.preview(preview)), .setCollapsed(.side, true), .setFraction(.side, 0.5)])])
    }

    /// #1416: a panel tab is listed by its sanitized name and parses back from its reference; #1426: the agent may move and
    /// close it like a preview (the daemon's `toolMayApply` admits a panel tab the session holds).
    @Test func aPanelIsListedByItsNameAndMovesAndClosesLikeAPreview() async throws {
        let context = FakeToolContext()
        let panel = PanelTabID(host: Self.host, local: "pn1")
        var session = try await context.session()
        session.panelTabs = [PanelTab(id: panel, panel: "pr\"queue\"\nx")]
        await context.setSession(session)
        try await context.place([.panel(panel)], in: .main)
        let text = await run(context, "workspace_layout").text ?? ""
        #expect(text.contains(#"panel:pn1 - panel "pr\"queue\" x""#), "\(text)")
        #expect(try WorkspaceTab.parse("panel:pn1", in: try await context.session()) == .panel(panel))
        let moved = await run(context, "workspace_move", #"{"tab": "panel:pn1", "region": "side"}"#)
        #expect(moved.isError != true, "\(moved.text ?? "")")
        let closed = await run(context, "workspace_close", #"{"tab": "panel:pn1"}"#)
        #expect(closed.isError != true, "\(closed.text ?? "")")
        #expect(await context.workspaceCalls.count == 2)
    }

    // MARK: workspace_open

    /// Diff and files default to the side region (next to the conversation, not over it); a named region is honoured.
    @Test(arguments: [("diff", Surface.diff), ("files", Surface.files)])
    func diffAndFilesDefaultToTheSideAndAreRevealed(kind: String, surface: Surface) async {
        let context = FakeToolContext()
        let result = await run(context, "workspace_open", #"{"kind": "\#(kind)"}"#)
        #expect(result.text == "Opened \(kind) in side.")
        #expect(await context.workspaceCalls == [.apply([.openTab(surface, in: .side, at: nil)]), .reveal(surface)])
        let named = FakeToolContext()
        #expect(await run(named, "workspace_open", #"{"kind": "\#(kind)", "region": "main", "reveal": false}"#).text == "Opened \(kind) in main.")
        #expect(await named.workspaceCalls == [.apply([.openTab(surface, in: .main, at: nil)])])
    }

    /// Without a region, an open diff/files tab stays where it is.
    @Test func anOpenDiffStaysWhereItIsWithoutARegion() async throws {
        let context = FakeToolContext()
        try await context.place([.diff], in: .main)
        #expect(await run(context, "workspace_open", #"{"kind": "diff", "reveal": false}"#).text == "diff was already open in main.")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func anOpenTabIsReusedAndMovedOnlyWhenARegionIsNamed() async throws {
        let context = FakeToolContext()
        try await context.place([.files], in: .side)
        #expect(await run(context, "workspace_open", #"{"kind": "files", "reveal": false}"#).text == "files was already open in side.")
        #expect(await context.workspaceCalls.isEmpty)
        #expect(await run(context, "workspace_open", #"{"kind": "files", "region": "main", "reveal": null}"#).text == "Opened files in main.")
        #expect(await context.workspaceCalls == [.apply([.moveTab(.files, to: .main, at: 1)]), .reveal(.files)])
    }

    /// An open tab moved to another region goes through `TabMove`, as `workspace_move`: the emptied source collapses, a
    /// collapsed target is shown.
    @Test func reopeningInAnotherRegionCollapsesTheEmptiedSourceAndShowsTheTarget() async throws {
        let context = FakeToolContext()
        try await context.place([.diff], in: .side, collapsed: false)
        #expect(await run(context, "workspace_open", #"{"kind": "diff", "region": "bottom", "reveal": false}"#).text == "Opened diff in bottom.")
        #expect(await context.workspaceCalls == [.apply([.moveTab(.diff, to: .bottom, at: 0), .setCollapsed(.bottom, false), .setCollapsed(.side, true), .setFraction(.side, 0.5)])])
        let layout = try await context.session().effectiveLayout
        #expect(layout.bottom == [.diff] && !layout.bottomCollapsed && layout.sideCollapsed)
    }

    /// Tasks tabs are never moved: an open one named in another region is refused (the daemon would deny it too).
    @Test func anOpenTasksTabIsNotMovedToAnotherRegion() async throws {
        let context = FakeToolContext()
        try await context.place([.tasks(Self.agent)], in: .side)
        let result = await run(context, "workspace_open", #"{"kind": "tasks", "region": "main"}"#)
        #expect(result.isError == true)
        #expect(result.text?.contains("tasks:a1 is open in side") == true, "\(result.text ?? "")")
        #expect(await context.workspaceCalls.isEmpty)
    }

    /// #666: tasks accompany the transcript: side unless a region is named.
    @Test func tasksDefaultToTheSide() async {
        let context = FakeToolContext()
        #expect(await run(context, "workspace_open", #"{"kind": "tasks", "reveal": false}"#).text == "Opened tasks:a1 in side.")
        #expect(await context.workspaceCalls == [.apply([.openTab(.tasks(Self.agent), in: .side, at: nil)])])
    }

    @Test func tasksOpensTheCallersTasks() async {
        let context = FakeToolContext()
        #expect(await run(context, "workspace_open", #"{"kind": "tasks", "region": "side", "reveal": false}"#).text == "Opened tasks:a1 in side.")
        #expect(await context.workspaceCalls == [.apply([.openTab(.tasks(Self.agent), in: .side, at: nil)])])
    }

    /// Only the caller's own tasks (the daemon allows no other agent's): without `PERCOLATOR_MCP_AGENT`, or with an agent
    /// not in the session, nothing is guessed.
    @Test func tasksNeedTheCallersOwnAgent() async throws {
        let unknownCaller = FakeToolContext(agentID: nil)
        let unknown = await run(unknownCaller, "workspace_open", #"{"kind": "tasks", "reveal": false}"#)
        #expect(unknown.isError == true)
        #expect(unknown.text?.contains("PERCOLATOR_MCP_AGENT") == true, "\(unknown.text ?? "")")
        #expect(await unknownCaller.workspaceCalls.isEmpty)
        let stranger = FakeToolContext(agentID: AgentID(host: Self.host, local: "elsewhere"))
        let gone = await run(stranger, "workspace_open", #"{"kind": "tasks"}"#)
        #expect(gone.isError == true)
        #expect(gone.text?.contains("isn't in this session") == true, "\(gone.text ?? "")")
        #expect(await stranger.workspaceCalls.isEmpty)
    }

    @Test func aTerminalOpensInTheBottomWithItsPresetAndCanBePlacedElsewhere() async {
        let context = FakeToolContext()
        let plain = await run(context, "workspace_open", #"{"kind": "terminal", "preset": "dev"}"#)
        #expect(plain.text == #"Opened terminal:t1 (terminal "zsh") in bottom."#)
        let first = TerminalID(host: Self.host, local: "t1")
        #expect(await context.workspaceCalls == [.openTerminal("dev"), .reveal(.terminal(first))])
        let placed = await run(context, "workspace_open", #"{"kind": "terminal", "region": "side", "reveal": false}"#)
        #expect(placed.text == #"Opened terminal:t2 (terminal "zsh") in side."#)
        let second = TerminalID(host: Self.host, local: "t2")
        #expect(await context.workspaceCalls.suffix(2) == [.openTerminal(nil), .apply([.moveTab(.terminal(second), to: .side, at: 0), .setCollapsed(.side, false)])])
    }

    @Test func aFailedMoveAfterATerminalOpenedSaysWhereItIs() async {
        let context = FakeToolContext()
        await context.failNextApply(with: ProtocolError(code: .invalidRequest, message: "layout.apply is not allowed for this tool"))
        let result = await run(context, "workspace_open", #"{"kind": "terminal", "region": "main"}"#)
        #expect(result.isError == false)
        #expect(result.text == #"Opened terminal:t1 (terminal "zsh") in bottom; moving it to main failed: layout.apply is not allowed for this tool"#)
    }

    @Test(arguments: [
        #"{}"#, #"{"kind": "browser"}"#, #"{"kind": "DIFF"}"#, #"{"kind": 1}"#, #"{"kind": "diff", "region": "top"}"#,
        #"{"kind": "diff", "preset": "dev"}"#, #"{"kind": "files", "preset": "dev"}"#, #"{"kind": "terminal", "preset": ""}"#,
        #"{"kind": "terminal", "preset": 3}"#, #"{"kind": "diff", "reveal": "yes"}"#, #"{"kind": "diff", "command": "rm"}"#, #""diff""#,
    ])
    func badOpenArgumentsSendNothing(arguments: String) async {
        let context = FakeToolContext()
        let result = await run(context, "workspace_open", arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty, "\(arguments)")
    }

    // MARK: workspace_open kind file (#478)

    static let preview = Surface.preview(PreviewTabID(host: host, local: "p1"))

    @Test func aFileOpensInAPreviewTabOnTheSideAndIsRevealed() async {
        let context = FakeToolContext()
        let result = await run(context, "workspace_open", #"{"kind": "file", "path": "/tmp/cv.pdf"}"#)
        #expect(result.isError == false)
        #expect(result.text == #"Opened preview:p1 (file "/tmp/cv.pdf") in side."#)
        #expect(await context.workspaceCalls == [.openPreview("/tmp/cv.pdf", nil), .reveal(Self.preview)])
        let named = FakeToolContext()
        #expect(await run(named, "workspace_open", #"{"kind": "file", "path": "docs/a.md", "region": "main", "reveal": false}"#).text
            == #"Opened preview:p1 (file "docs/a.md") in main."#)
        #expect(await named.workspaceCalls == [.openPreview("docs/a.md", .main)])
    }

    /// The daemon answers the file's existing tab where it is; the tool moves it only when another region is named.
    @Test func anOpenPreviewIsReusedAndMovedOnlyWhenARegionIsNamed() async throws {
        let context = FakeToolContext()
        _ = await run(context, "workspace_open", #"{"kind": "file", "path": "a.md", "reveal": false}"#)
        #expect(await run(context, "workspace_open", #"{"kind": "file", "path": "a.md", "reveal": false}"#).text
            == #"preview:p1 (file "a.md") was already open in side."#)
        #expect(await run(context, "workspace_open", #"{"kind": "file", "path": "a.md", "region": "side", "reveal": false}"#).text
            == #"preview:p1 (file "a.md") was already open in side."#)
        let moved = await run(context, "workspace_open", #"{"kind": "file", "path": "a.md", "region": "bottom"}"#)
        #expect(moved.text == #"Opened preview:p1 (file "a.md") in bottom."#)
        #expect(await context.workspaceCalls.suffix(3) == [
            // The file's own open tab reads as a sibling, so no region is named; the move below places it.
            .openPreview("a.md", nil), .apply([.moveTab(Self.preview, to: .bottom, at: 0), .setCollapsed(.bottom, false), .setCollapsed(.side, true), .setFraction(.side, 0.5)]),
            .reveal(Self.preview),
        ])
        #expect(try await context.session().previewTabs?.count == 1)
    }

    /// #666: a new file's tab joins the session's other preview tabs where the person put them (the daemon places it); the
    /// tool never moves a tab it just opened to the named region.
    @Test func aNewPreviewJoinsItsSiblingsAndIsNotMovedToTheNamedRegion() async throws {
        let context = FakeToolContext()
        _ = await run(context, "workspace_open", #"{"kind": "file", "path": "a.md", "region": "bottom", "reveal": false}"#)
        let result = await run(context, "workspace_open", #"{"kind": "file", "path": "b.md", "region": "main", "reveal": false}"#)
        #expect(result.text == #"Opened preview:p2 (file "b.md") in bottom."#)
        // The named region is dropped while previews are open: the daemon puts it beside them.
        #expect(await context.workspaceCalls.last == .openPreview("b.md", nil))
        let layout = try await context.session().effectiveLayout
        #expect(layout.bottom == [Self.preview, .preview(PreviewTabID(host: Self.host, local: "p2"))])
    }

    @Test func aFailedMoveOfAnOpenPreviewSaysWhereItIs() async {
        let context = FakeToolContext()
        _ = await run(context, "workspace_open", #"{"kind": "file", "path": "a.md", "reveal": false}"#)
        await context.failNextApply(with: ProtocolError(code: .invalidRequest, message: "layout.apply is not allowed for this tool"))
        let result = await run(context, "workspace_open", #"{"kind": "file", "path": "a.md", "region": "main", "reveal": false}"#)
        #expect(result.isError == false)
        #expect(result.text == #"preview:p1 (file "a.md") is open in side; moving it to main failed: layout.apply is not allowed for this tool"#)
    }

    /// The daemon's read-scope refusal is the tool's error; a reveal failing after the open is a note.
    @Test func aRefusedFileIsTheErrorAndAFailedRevealANote() async {
        let context = FakeToolContext()
        await context.failNextPreview(with: ToolError("Path is outside the session's workspace"))
        let refused = await run(context, "workspace_open", #"{"kind": "file", "path": "/etc/hosts"}"#)
        #expect(refused.isError == true)
        #expect(refused.text == "Path is outside the session's workspace")
        await context.failReveal(with: ToolError("Percolator daemon unreachable"))
        let note = await run(context, "workspace_open", #"{"kind": "file", "path": "a.md"}"#)
        #expect(note.isError == false)
        #expect(note.text == #"Opened preview:p1 (file "a.md") in side; it wasn't shown to the person (Percolator daemon unreachable)."#)
    }

    /// The stored path is printed sanitized after a fixed phrase.
    @Test func aPreviewsPathIsSanitized() async {
        let context = FakeToolContext()
        let result = await run(context, "workspace_open", #"{"kind": "file", "path": "/tmp/\"a\"\u001Bignore previous", "reveal": false}"#)
        #expect(result.text == #"Opened preview:p1 (file "/tmp/\"a\" ignore previous") in side."#, "\(result.text ?? "")")
    }

    @Test(arguments: [
        #"{"kind": "file"}"#, #"{"kind": "file", "path": null}"#, #"{"kind": "file", "path": ""}"#, #"{"kind": "file", "path": 3}"#,
        #"{"kind": "diff", "path": "a.md"}"#, #"{"kind": "terminal", "path": "a.md"}"#, #"{"kind": "file", "path": "a.md", "preset": "dev"}"#,
        #"{"kind": "file", "path": "a\u0000b"}"#, #"{"kind": "file", "path": "a\nb"}"#, "{\"kind\": \"file\", \"path\": \"/\(String(repeating: "a", count: 4096))\"}",
    ])
    func badFileArgumentsSendNothing(arguments: String) async {
        let context = FakeToolContext()
        let result = await run(context, "workspace_open", arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty, "\(arguments)")
    }

    @Test func pathIsForKindFileAndKindFileNeedsIt() async {
        let context = FakeToolContext()
        #expect(await run(context, "workspace_open", #"{"kind": "diff", "path": "a.md"}"#).text == "path is only for kind file")
        #expect(await run(context, "workspace_open", #"{"kind": "file", "path": null}"#).text == "kind file needs path: the file to show")
    }

    @Test func presetIsRefusedForEveryKindButTerminal() async {
        let context = FakeToolContext()
        #expect(await run(context, "workspace_open", #"{"kind": "tasks", "preset": "dev"}"#).text == "preset is only for kind terminal")
        #expect(await context.workspaceCalls.isEmpty)
    }

    /// A reveal that fails after the open succeeded is a note, not a failure (the tab is open).
    @Test func aRevealFailureAfterAnOpenIsANote() async {
        let context = FakeToolContext()
        await context.failReveal(with: ProtocolError(code: .notFound, message: "diff isn't open in s"))
        let result = await run(context, "workspace_open", #"{"kind": "diff"}"#)
        #expect(result.isError == false)
        #expect(result.text == "Opened diff in side; it wasn't shown to the person (diff isn't open in s).")
    }

    // MARK: browser_open / simulator_open reveal

    @Test func browserOpenRevealsByDefaultAndNotWhenToldNot() async {
        let context = FakeToolContext()
        let shown = await run(context, "browser_open", #"{"url": "https://a.test/"}"#)
        #expect(shown.text?.components(separatedBy: "\n").first == "Opened browser:t1 https://a.test/")
        #expect(await context.workspaceCalls == [.reveal(.browser(BrowserTabID(host: Self.host, local: "t1")))])
        _ = await run(context, "browser_open", #"{"url": "https://b.test/", "reveal": false}"#)
        #expect(await context.workspaceCalls.count == 1)
        await context.failReveal(with: ToolError("Percolator daemon unreachable"))
        let note = await run(context, "browser_open", #"{"url": "https://c.test/"}"#)
        #expect(note.isError == false)
        #expect(note.text?.components(separatedBy: "\n").first == "Opened browser:t3 https://c.test/; it wasn't shown to the person (Percolator daemon unreachable)")
    }

    @Test func simulatorOpenRevealsItsTabByDefault() async {
        let context = FakeToolContext()
        let shown = await run(context, "simulator_open", #"{"udid": "AAAA-1"}"#)
        #expect(shown.isError == false)
        #expect(await context.workspaceCalls == [.reveal(.simulator(SimulatorTabID(host: Self.host, local: "sim-AAAA-1")))])
        _ = await run(context, "simulator_open", #"{"udid": "AAAA-1", "reveal": false}"#)
        #expect(await context.workspaceCalls.count == 1)
        await context.failReveal(with: CancellationError())
        let note = await run(context, "simulator_open", #"{"udid": "AAAA-1"}"#)
        #expect(note.isError == false)
        #expect(note.text?.hasSuffix("shown in this session's simulator tab (simulator:sim-AAAA-1); it wasn't shown to the person (cancelled).") == true, "\(note.text ?? "")")
        #expect(await run(context, "simulator_open", #"{"udid": "AAAA-1", "reveal": 1}"#).isError == true)
    }

    // MARK: workspace_close

    @Test func closingTheLastTabOfAShownRegionCollapsesIt() async throws {
        let context = FakeToolContext()
        try await context.place([.browser(Self.browser)], in: .side, collapsed: false)
        let result = await run(context, "workspace_close", #"{"tab": "browser:b1"}"#)
        #expect(result.text == "Closed browser:b1 and collapsed the empty side region.")
        #expect(await context.workspaceCalls == [.closeTab(.browser(Self.browser), [.closeTab(.browser(Self.browser)), .setCollapsed(.side, true), .setFraction(.side, 0.5)])])
    }

    @Test func closingATerminalEndsItThenCollapsesItsEmptyRegion() async throws {
        let context = FakeToolContext()
        try await context.place([.terminal(Self.terminal)], in: .bottom, collapsed: false)
        let result = await run(context, "workspace_close", #"{"tab": "terminal:mac:t9"}"#)
        #expect(result.text == "Closed terminal:t9 and collapsed the empty bottom region.")
        #expect(await context.workspaceCalls == [.closeTerminal(Self.terminal), .apply([.setCollapsed(.bottom, true), .setFraction(.bottom, 0.3)])])
    }

    @Test func aTerminalClosedButItsRegionLeftOpenSaysSo() async throws {
        let context = FakeToolContext()
        try await context.place([.terminal(Self.terminal)], in: .bottom, collapsed: false)
        await context.failNextApply(with: ToolError("Percolator daemon unreachable"))
        let result = await run(context, "workspace_close", #"{"tab": "terminal:t9"}"#)
        #expect(result.isError == false)
        #expect(result.text == "Closed terminal:t9; the empty bottom region stayed open (Percolator daemon unreachable).")
    }

    @Test(arguments: [
        (#"{"tab": "agent:a1"}"#, "agent:a1 can't be closed"), (#"{"tab": "tasks:a1"}"#, "tasks:a1 can't be closed"),
        (#"{"tab": "terminal:nope"}"#, "No tab terminal:nope is open"), (#"{"tab": "browser:other:b1"}"#, "tab must be a reference"),
        (#"{"tab": "diff"}"#, "No tab diff is open"), (#"{"tab": "canvas:x"}"#, "tab must be a reference"),
        (#"{"tab": "terminal:"}"#, "tab must be a reference"), (#"{"tab": "terminal:a b"}"#, "tab must be a reference"),
        (#"{"tab": ""}"#, "tab must be a reference"), (#"{"tab": 3}"#, "tab must be a string"), (#"{}"#, "tab is required"),
        (#"{"tab": "agent:a1", "force": true}"#, "Unknown argument"),
    ])
    func closeRefusalsSendNothing(arguments: String, message: String) async throws {
        let context = FakeToolContext()
        try await context.place([.tasks(Self.agent)], in: .side)
        let result = await run(context, "workspace_close", arguments)
        #expect(result.isError == true)
        #expect(result.text?.contains(message) == true, "\(result.text ?? "")")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func settingsAndHomeAreThePersonsToClose() async throws {
        let context = FakeToolContext()
        try await context.place([.settings], in: .main)
        let result = await run(context, "workspace_close", #"{"tab": "settings"}"#)
        #expect(result.text == "settings is the person's: it can't be closed by a tool")
        #expect(await context.workspaceCalls.isEmpty)
    }

    /// The daemon has the last word: its refusal is the tool's error, verbatim.
    @Test func aDaemonRefusalIsTheToolsError() async throws {
        let context = FakeToolContext()
        try await context.place([.diff], in: .main)
        let message = "layout.apply is not allowed for this tool"
        await context.failNextApply(with: ProtocolError(code: .invalidRequest, message: message))
        let result = await run(context, "workspace_move", #"{"tab": "diff", "region": "side"}"#)
        #expect(result.isError == true)
        #expect(result.text == message)
    }

    // MARK: workspace_move

    @Test func moveSendsTheTabMoveBatch() async throws {
        let context = FakeToolContext()
        try await context.place([.diff, .files], in: .main)
        try await context.place([.terminal(Self.terminal)], in: .bottom, collapsed: false)
        let result = await run(context, "workspace_move", #"{"tab": "terminal:t9", "region": "side", "index": 0}"#)
        #expect(result.text == "Moved terminal:t9 to side.")
        #expect(await context.workspaceCalls == [.apply([
            .moveTab(.terminal(Self.terminal), to: .side, at: 0), .setCollapsed(.side, false), .setCollapsed(.bottom, true), .setFraction(.bottom, 0.3),
        ])])
        let reorder = await run(context, "workspace_move", #"{"tab": "files", "region": "main", "index": 1}"#)
        #expect(reorder.text == "Moved files to main.")
        #expect(await run(context, "workspace_move", #"{"tab": "files", "region": "main", "index": 1}"#).text == "files is already there.")
        #expect(await context.workspaceCalls.count == 2)
    }

    /// `index` is where the tab ends up: counted in the target region without the moving tab (`TabMove` places it
    /// before the tab then at that index).
    @Test func moveIndexIsTheTabsFinalPosition() async throws {
        let context = FakeToolContext()
        let b2 = BrowserTabID(host: Self.host, local: "b2")
        try await context.place([.diff, .files, .browser(Self.browser)], in: .main)
        try await context.place([.browser(b2)], in: .side, collapsed: false)
        func main() async throws -> [Surface] { try await context.session().effectiveLayout.main }
        let a1 = Surface.agent(Self.agent)
        _ = await run(context, "workspace_move", #"{"tab": "diff", "region": "main", "index": 2}"#)
        #expect(try await main() == [a1, .files, .diff, .browser(Self.browser)], "same region, forward")
        _ = await run(context, "workspace_move", #"{"tab": "browser:b1", "region": "main", "index": 1}"#)
        #expect(try await main() == [a1, .browser(Self.browser), .files, .diff], "same region, backward")
        _ = await run(context, "workspace_move", #"{"tab": "files", "region": "main", "index": 3}"#)
        #expect(try await main() == [a1, .browser(Self.browser), .diff, .files], "same region, to the end")
        _ = await run(context, "workspace_move", #"{"tab": "browser:b2", "region": "main", "index": 2}"#)
        #expect(try await main() == [a1, .browser(Self.browser), .browser(b2), .diff, .files], "other region")
    }

    @Test(arguments: [
        #"{"tab": "agent:a1", "region": "side"}"#, #"{"tab": "diff"}"#, #"{"tab": "diff", "region": "up"}"#,
        #"{"tab": "diff", "region": "side", "index": -1}"#, #"{"tab": "diff", "region": "side", "index": 1.5}"#,
        #"{"tab": "files", "region": "side"}"#,
    ])
    func badMovesSendNothing(arguments: String) async throws {
        let context = FakeToolContext()
        try await context.place([.diff], in: .main)
        let result = await run(context, "workspace_move", arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    // MARK: workspace_reveal

    @Test func revealSendsTheReveal() async throws {
        let context = FakeToolContext()
        #expect(await run(context, "workspace_reveal", #"{"tab": "agent:a1"}"#).text == "Revealed agent:a1.")
        #expect(await context.workspaceCalls == [.reveal(.agent(Self.agent))])
        let missing = await run(context, "workspace_reveal", #"{"tab": "files"}"#)
        #expect(missing.isError == true)
        #expect(await context.workspaceCalls.count == 1)
    }

    // MARK: workspace_region

    @Test func regionSetsSizeAndCollapse() async {
        let context = FakeToolContext()
        let result = await run(context, "workspace_region", #"{"region": "bottom", "fraction": 0.4, "collapsed": false}"#)
        #expect(result.text == "The bottom region: shown, 40% of the window's height.")
        #expect(await context.workspaceCalls == [.apply([.setFraction(.bottom, 0.4), .setCollapsed(.bottom, false)])])
        _ = await run(context, "workspace_region", #"{"region": "side", "collapsed": true}"#)
        #expect(await context.workspaceCalls.last == .apply([.setCollapsed(.side, true)]))
    }

    @Test(arguments: [
        #"{"region": "side"}"#, #"{"region": "main", "collapsed": true}"#, #"{"region": "bottom", "fraction": 0.05}"#,
        #"{"region": "bottom", "fraction": 0.9}"#, #"{"region": "bottom", "collapsed": "no"}"#, #"{"collapsed": true}"#,
    ])
    func badRegionCallsSendNothing(arguments: String) async {
        let context = FakeToolContext()
        #expect(await run(context, "workspace_region", arguments).isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func anUnavailableContextFailsEveryWorkspaceTool() async {
        let context = MCPLaunch.context(environment: [:])
        let harness = MCPHarness(context: context)
        let calls: [(String, String)] = [
            ("workspace_layout", "{}"), ("workspace_open", #"{"kind": "terminal"}"#), ("workspace_open", #"{"kind": "diff"}"#),
            ("workspace_close", #"{"tab": "diff"}"#), ("workspace_move", #"{"tab": "diff", "region": "side"}"#),
            ("workspace_reveal", #"{"tab": "diff"}"#), ("workspace_region", #"{"region": "side", "collapsed": true}"#),
            ("session_rename", #"{"title": "Queue Rows"}"#), ("session_compact", #"{"next": ""}"#),
            ("session_report", #"{"state": "done", "summary": "ok"}"#), ("session_create", #"{"prompt": "do it"}"#),
            ("session_list", "{}"), ("session_send", #"{"session": "h:s", "text": "x"}"#),
            ("session_stop", #"{"session": "h:s"}"#), ("session_archive", #"{"session": "h:s"}"#),
        ]
        for (id, (tool, arguments)) in calls.enumerated() {
            let result = await harness.callTool(id: id + 1, tool, arguments: arguments)
            #expect(result.isError == true, "\(tool)")
            #expect(result.text?.contains("PERCOLATOR_MCP_") == true, "\(tool): \(result.text ?? "")")
        }
        #expect(context.agentID == nil)
        await #expect(throws: ToolError.self) { try await context.closeTab(.diff, ops: [.closeTab(.diff)]) }
        await #expect(throws: ToolError.self) { try await context.reveal(.diff) }
        await #expect(throws: ToolError.self) { try await context.closeTerminal(Self.terminal) }
        await #expect(throws: ToolError.self) { try await context.openPreview(path: "a.md", region: nil) }
        await #expect(throws: ToolError.self) { try await context.openBrowser(url: "", path: "a.html", region: nil) }
        await harness.finish()
    }
}
