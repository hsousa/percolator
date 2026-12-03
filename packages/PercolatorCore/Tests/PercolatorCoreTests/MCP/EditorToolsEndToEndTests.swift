import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The editor selection tools (#1174) through `DaemonSession` against a real daemon (`ToolConnectionTests` rig): the
/// person's editor reports its selection, an agent reads it with no consent prompt and sets one through `layout.reveal`.
@Suite(.timeLimit(.minutes(1))) struct EditorToolsEndToEndTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    /// The person's client holding `path` open for editing.
    private static func personEditor(_ rig: Rig, path: String) async throws -> (DaemonClient, EditorBuffer) {
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .mac, token: nil)
        guard case .welcome = response else { throw ToolError("hello refused: \(response)") }
        let opening = try await client.openEditor(session: rig.mine.id, path: path, unlock: false)
        return (client, try #require(opening.opened.buffer))
    }

    @Test func theNewestFocusedSelectionReachesTheTool() async throws {
        let rig = try await ToolConnectionTests.rig(files: true)
        defer { Task { await rig.teardown() } }
        try Data("one\ntwo\nthree\n".utf8).write(to: rig.f.repo.appending(path: "a.txt"))
        try Data("alpha\n".utf8).write(to: rig.f.repo.appending(path: "b.txt"))
        let harness = MCPHarness(context: try await Self.session(rig))

        let empty = await harness.callTool(id: 1, "editor_selection")
        #expect(empty.isError == false && empty.text?.contains("no caret") == true, "\(empty.text ?? "")")

        let (first, a) = try await Self.personEditor(rig, path: "a.txt")
        let (second, b) = try await Self.personEditor(rig, path: "b.txt")
        defer { Task { await first.close(); await second.close() } }
        try await first.selectEditor(EditorSelectParams(
            sessionID: rig.mine.id, bufferID: a.bufferID, epoch: a.epoch, revision: a.revision, location: 4, length: 3
        ))
        try await second.selectEditor(EditorSelectParams(
            sessionID: rig.mine.id, bufferID: b.bufferID, epoch: b.epoch, revision: b.revision, location: 2, length: 0
        ))
        var read = await harness.callTool(id: 2, "editor_selection")
        #expect(read.isError == false, "\(read.text ?? "")")
        #expect(read.text == """
            The person's editor carets and selections, newest first:
            1. (current) "b.txt": caret at 1:3, no selection
            2. "a.txt": selected 2:1 to 2:4 (3 UTF-16 units):
                two
            """, "\(read.text ?? "")")

        // The first editor gains focus again (same caret): it is the current one.
        try await first.selectEditor(EditorSelectParams(
            sessionID: rig.mine.id, bufferID: a.bufferID, epoch: a.epoch, revision: a.revision, location: 4, length: 3
        ))
        read = await harness.callTool(id: 3, "editor_selection")
        #expect(read.text?.contains(#"1. (current) "a.txt": selected 2:1 to 2:4"#) == true, "\(read.text ?? "")")
        await harness.finish()
    }

    @Test func aToolMayReadOnlyItsOwnSessionAndNeverReport() async throws {
        let rig = try await ToolConnectionTests.rig(files: true)
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (tool, hello) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await tool.close() } }
        guard case .welcome = hello else { Issue.record("tool hello refused: \(hello)"); return }

        guard case .editorSelections = try await tool.request(.editorSelection(SessionTarget(sessionID: rig.mine.id))) else {
            Issue.record("own session's selections refused"); return
        }
        guard case .failure(let other) = try await tool.request(.editorSelection(SessionTarget(sessionID: rig.other.id))) else {
            Issue.record("another session's selections answered"); return
        }
        #expect(other.message == "editor.selection is not allowed for this tool")
        let select = EditorSelectParams(sessionID: rig.mine.id, bufferID: "b", epoch: "e", revision: 0, location: 0, length: 0)
        guard case .failure(let refused) = try await tool.request(.editorSelect(select)) else {
            Issue.record("a tool reported a selection"); return
        }
        #expect(refused.message == "editor.select is not allowed for this tool")
    }

    @Test func editorSelectOpensTheFileAndRevealsTheRangeToEveryClient() async throws {
        let rig = try await ToolConnectionTests.rig(files: true)
        defer { Task { await rig.teardown() } }
        try Data("one\ntwo\nthree\n".utf8).write(to: rig.f.repo.appending(path: "a.txt"))
        var events = rig.f.hub.subscribe().makeAsyncIterator()
        let harness = MCPHarness(context: try await Self.session(rig))

        let selected = await harness.callTool(id: 1, "editor_select", arguments: #"{"path": "a.txt", "line": 2, "end_line": 3}"#)
        #expect(selected.isError == false, "\(selected.text ?? "")")
        let tab = try #require(await rig.f.store.session(rig.mine.id)?.previewTabs?.first)
        #expect(tab.path == "a.txt")
        #expect(selected.text == #"Showed preview:\#(tab.id.local) (file "a.txt") with lines 2-3 selected (text files; an image or PDF just shows)."#, "\(selected.text ?? "")")
        var revealed: LayoutRevealParams?
        while revealed == nil, let next = await events.next() {
            if case .layoutRevealed(let params) = next.event { revealed = params }
        }
        #expect(revealed == LayoutRevealParams(sessionID: rig.mine.id, surface: .preview(tab.id), selection: EditorLineRange(line: 2, endLine: 3)))

        // A range the daemon refuses on a non-preview tab never reaches the windows.
        let session = try await Self.session(rig)
        await #expect(throws: (any Error).self) { try await session.reveal(.diff, selection: EditorLineRange(line: 1)) }

        let bad = await harness.callTool(id: 2, "editor_select", arguments: #"{"path": "a.txt", "line": 3, "end_line": 2}"#)
        #expect(bad.isError == true && bad.text == "end_line must not be before line")
        let noColumn = await harness.callTool(id: 3, "editor_select", arguments: #"{"path": "a.txt", "line": 1, "end_column": 2}"#)
        #expect(noColumn.isError == true && noColumn.text == "end_column needs column")
        await harness.finish()
    }
}
