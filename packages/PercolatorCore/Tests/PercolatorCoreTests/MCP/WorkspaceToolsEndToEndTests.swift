import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The workspace tools (#67) through `DaemonSession` against a real daemon (`ToolConnectionTests` rig): what a tool
/// connection may and may not do to its session's layout, decided by the daemon.
@Suite(.timeLimit(.minutes(1))) struct WorkspaceToolsEndToEndTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    @Test func aToolOpensAndRevealsTheDiffAndEveryClientIsTold() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        var events = rig.f.hub.subscribe().makeAsyncIterator()
        let harness = MCPHarness(context: try await Self.session(rig))
        let opened = await harness.callTool(id: 1, "workspace_open", arguments: #"{"kind": "diff", "region": "side"}"#)
        #expect(opened.isError == false, "\(opened.text ?? "")")
        #expect(opened.text == "Opened diff in side.")
        let layout = try #require(await rig.f.store.session(rig.mine.id)?.effectiveLayout)
        #expect(layout.region(of: .diff) == .side && !layout.sideCollapsed)
        var revealed: LayoutRevealParams?
        while revealed == nil, let next = await events.next() {
            if case .layoutRevealed(let params) = next.event { revealed = params }
        }
        #expect(revealed == LayoutRevealParams(sessionID: rig.mine.id, surface: .diff))
        let listed = await harness.callTool(id: 2, "workspace_layout")
        let agent = try #require(rig.mine.agents.first?.id)
        #expect(listed.text?.contains("agent:\(agent.local) - claude conversation (you)") == true, "\(listed.text ?? "")")
        #expect(listed.text?.contains("side (shown, 50% of the window's width):\n  diff") == true, "\(listed.text ?? "")")
        await harness.finish()
    }

    @Test func theDaemonRefusesClosingAnAgentTabEvenWhenTheToolAsks() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let session = try await Self.session(rig)
        let agent = try #require(rig.mine.agents.first?.id)
        let before = await rig.f.store.session(rig.mine.id)
        // The tool refuses first...
        let harness = MCPHarness(context: session)
        let viaTool = await harness.callTool(id: 1, "workspace_close", arguments: #"{"tab": "agent:\#(agent.local)"}"#)
        #expect(viaTool.isError == true)
        #expect(viaTool.text?.contains("can't be closed") == true, "\(viaTool.text ?? "")")
        await harness.finish()
        // ...and a connection that skips the tool's check is refused by the daemon.
        await #expect {
            try await session.closeTab(.agent(agent), ops: [.closeTab(.agent(agent))])
        } throws: { error in
            (error as? ToolError)?.message == "layout.apply is not allowed for this tool"
        }
        #expect(await rig.f.store.session(rig.mine.id) == before)
    }

    @Test func aToolOpensMovesAndClosesItsOwnTerminal() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        let opened = await harness.callTool(id: 1, "workspace_open", arguments: #"{"kind": "terminal"}"#)
        #expect(opened.isError == false, "\(opened.text ?? "")")
        let terminal = try #require(await rig.f.store.session(rig.mine.id)?.terminals.first)
        #expect(await rig.f.store.session(rig.mine.id)?.effectiveLayout.bottomCollapsed == false)
        let moved = await harness.callTool(id: 2, "workspace_move", arguments: #"{"tab": "terminal:\#(terminal.id.local)", "region": "side"}"#)
        #expect(moved.text == "Moved terminal:\(terminal.id.local) to side.", "\(moved.text ?? "")")
        let closed = await harness.callTool(id: 3, "workspace_close", arguments: #"{"tab": "terminal:\#(terminal.id.local)"}"#)
        #expect(closed.text == "Closed terminal:\(terminal.id.local) and collapsed the empty side region.", "\(closed.text ?? "")")
        let after = try #require(await rig.f.store.session(rig.mine.id))
        #expect(after.terminals.isEmpty && after.effectiveLayout.sideCollapsed)
        let region = await harness.callTool(id: 4, "workspace_region", arguments: #"{"region": "bottom", "fraction": 0.5}"#)
        #expect(region.text == "The bottom region: collapsed, 50% of the window's height.", "\(region.text ?? "")")
        await harness.finish()
    }

    /// A terminal close whose answer was lost is resent; the terminal being gone already is success.
    @Test func resendingATerminalCloseWhoseAnswerWasLostIsSuccess() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let terminal = try await rig.f.manager.openTerminal(TerminalOpenParams(sessionID: rig.mine.id, preset: nil, cols: 80, rows: 24))
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true)
        let session = DaemonSession(sessionID: rig.mine.id) {
            faults.connected()
            let base = try await FramedConnection.connect(unixPath: rig.socket.path)
            return try await DaemonClient.connect(transport: BrowserToolsTests.FaultyTransport(base: base, faults: faults), clientKind: .tool, token: token)
        }
        try await session.closeTerminal(terminal.id)
        #expect(faults.forwardedCount == 1 && faults.connectionCount == 2)
        #expect(await rig.f.store.session(rig.mine.id)?.terminals.isEmpty == true)
    }

    /// `terminal.open` is never resent: a lost answer may have started a shell.
    @Test func aLostTerminalOpenIsNotResent() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true)
        let session = DaemonSession(sessionID: rig.mine.id) {
            faults.connected()
            let base = try await FramedConnection.connect(unixPath: rig.socket.path)
            return try await DaemonClient.connect(transport: BrowserToolsTests.FaultyTransport(base: base, faults: faults), clientKind: .tool, token: token)
        }
        await #expect {
            _ = try await session.openTerminal(preset: nil)
        } throws: { error in
            (error as? ToolError)?.message.contains("check with workspace_layout before retrying") == true
        }
        #expect(faults.connectionCount == 1)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.mine.id)?.terminals.count == 1 }, "the first open reached the daemon")
    }

    /// #478: `workspace_open kind:file` opens a preview tab for a workspace file and for a file outside the workspace no
    /// earlier call touched (the call itself touches it); opening it again reuses the tab; the layout lists both and they
    /// close like any tab.
    @Test func aToolOpensFilePreviewsInsideAndOutsideTheWorkspace() async throws {
        let rig = try await ToolConnectionTests.rig(files: true)
        defer { Task { await rig.teardown() } }
        let outside = try TempDir()
        defer { outside.remove() }
        let file = outside.url.appending(path: "report.pdf")
        try Data("%PDF".utf8).write(to: file)
        let harness = MCPHarness(context: try await Self.session(rig))

        let inside = await harness.callTool(id: 1, "workspace_open", arguments: #"{"kind": "file", "path": "docs/spec.md"}"#)
        #expect(inside.isError == false, "\(inside.text ?? "")")
        var session = try #require(await rig.f.store.session(rig.mine.id))
        let spec = try #require(session.previewTabs?.first)
        #expect(spec.path == "docs/spec.md")
        #expect(inside.text == #"Opened preview:\#(spec.id.local) (file "docs/spec.md") in side."#)
        #expect(session.effectiveLayout.region(of: .preview(spec.id)) == .side && !session.effectiveLayout.sideCollapsed)

        let away = await harness.callTool(id: 2, "workspace_open", arguments: #"{"kind": "file", "path": "\#(file.path)", "region": "main", "reveal": false}"#)
        #expect(away.isError == false, "\(away.text ?? "")")
        session = try #require(await rig.f.store.session(rig.mine.id))
        let report = try #require(session.previewTabs?.first { $0.path == file.path })
        // #666: a new preview joins the session's other preview tab (side) over the named region.
        #expect(away.text == #"Opened preview:\#(report.id.local) (file "\#(file.path)") in side."#, "\(away.text ?? "")")
        #expect(session.effectiveLayout.side == [.preview(spec.id), .preview(report.id)])
        let again = await harness.callTool(id: 3, "workspace_open", arguments: #"{"kind": "file", "path": "\#(file.path)", "reveal": false}"#)
        #expect(again.text == #"preview:\#(report.id.local) (file "\#(file.path)") was already open in side."#, "\(again.text ?? "")")

        let listed = await harness.callTool(id: 4, "workspace_layout")
        #expect(listed.text?.contains(#"preview:\#(report.id.local) - file preview of "\#(file.path)""#) == true, "\(listed.text ?? "")")
        let closed = await harness.callTool(id: 5, "workspace_close", arguments: #"{"tab": "preview:\#(spec.id.local)"}"#)
        #expect(closed.isError == false, "\(closed.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.previewTabs == [report])
        await harness.finish()
    }

    /// A path the read scope refuses (`..`, never touched) is the tool's error and opens nothing; an archived session too.
    @Test func aRefusedOrArchivedFileOpenIsTheToolsError() async throws {
        let rig = try await ToolConnectionTests.rig(files: true)
        defer { Task { await rig.teardown() } }
        let session = try await Self.session(rig)
        let harness = MCPHarness(context: session)
        let refused = await harness.callTool(id: 1, "workspace_open", arguments: #"{"kind": "file", "path": "../elsewhere.md"}"#)
        #expect(refused.isError == true, "\(refused.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.previewTabs == nil)
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.mine.id, removeWorktree: false, force: true))
        let archived = await harness.callTool(id: 2, "workspace_open", arguments: #"{"kind": "file", "path": "a.md"}"#)
        #expect(archived.isError == true, "\(archived.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.previewTabs == nil)
        await harness.finish()
    }

    @Test func anArchivedSessionIsGoneForTheTools() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let session = try await Self.session(rig)
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.mine.id, removeWorktree: false, force: true))
        let harness = MCPHarness(context: session)
        let result = await harness.callTool(id: 1, "workspace_layout")
        #expect(result.isError == true)
        await harness.finish()
    }
}
