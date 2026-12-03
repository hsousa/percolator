import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `EditorSession.reportSelection` (#1174): the person's caret goes to the daemon against the revision it was on, never
/// while a local edit is pending, newest wins, again after a reopen.
@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorSessionSelectionTests {
    static let session = EditorSessionTests.session

    final class Links {
        var current: FakeEditorLink?
    }

    private func opened(_ text: String) async -> (EditorSession, FakeEditorDaemon, Links) {
        let daemon = FakeEditorDaemon(session: Self.session, text: text)
        let links = Links()
        links.current = daemon.link(1)
        let editor = EditorSession(key: EditorSessionTests.key, source: { links.current }, backoff: .standard, clock: ManualClock())
        editor.start()
        _ = await waitFor { editor.phase == .open }
        return (editor, daemon, links)
    }

    @Test func aReportReachesTheDaemonAtTheConfirmedRevision() async {
        let (editor, daemon, _) = await opened("hello world")
        editor.reportSelection(EditorSelection(location: 6, length: 5))
        #expect(await waitFor { await daemon.selects.count == 1 })
        let sent = await daemon.selects.first
        #expect(sent?.revision == 0 && sent?.location == 6 && sent?.length == 5)
        #expect(sent?.epoch == "e1" && sent?.sessionID == Self.session)
        await editor.stop()
    }

    @Test func aReportWaitsForPendingEditsAndFollowsThem() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.pause(1)
        #expect(editor.edit([TextOp(offset: 0, length: 0, text: "xx")]))
        editor.reportSelection(EditorSelection(location: 4))
        // Its offsets are in text the daemon hasn't confirmed: held back.
        #expect(await staysFalse(for: .milliseconds(50)) { await !daemon.selects.isEmpty })
        await daemon.release(1)
        #expect(await waitFor { await daemon.selects.count == 1 })
        let sent = await daemon.selects.first
        #expect(sent?.revision == 1 && sent?.location == 4)
        await editor.stop()
    }

    /// Sent at the acknowledged revision, before the foreign op behind it: the daemon carries it from there.
    @Test func aReportGoesAtTheRevisionItsOffsetsBelongTo() async throws {
        let (editor, daemon, _) = await opened("abc")
        await daemon.pause(1)
        #expect(editor.edit([TextOp(offset: 3, length: 0, text: "!")]))
        _ = await waitFor { await daemon.edits.count == 1 }
        editor.reportSelection(EditorSelection(location: 2, length: 1))
        try await daemon.foreignEdit([TextOp(offset: 0, length: 0, text: ">>")], base: 0, by: EditorSessionTests.other)
        await daemon.release(1)
        #expect(await waitFor { await daemon.selects.count == 1 })
        let sent = await daemon.selects.first
        #expect(sent?.revision == 1 && sent?.location == 2 && sent?.length == 1)
        #expect(await daemon.text == ">>abc!")
        await editor.stop()
    }

    @Test func theNewestReportWins() async {
        let (editor, daemon, _) = await opened("abcdef")
        await daemon.pause(1)
        #expect(editor.edit([TextOp(offset: 0, length: 0, text: "x")]))
        for location in 1...4 { editor.reportSelection(EditorSelection(location: location)) }
        await daemon.release(1)
        #expect(await waitFor { await daemon.selects.count == 1 })
        #expect(await staysFalse(for: .milliseconds(50)) { await daemon.selects.count > 1 })
        #expect(await daemon.selects.map(\.location) == [4])
        await editor.stop()
    }

    @Test func aReopenSendsTheSelectionAgain() async {
        let (editor, daemon, links) = await opened("one\ntwo\n")
        editor.reportSelection(EditorSelection(location: 5))
        #expect(await waitFor { await daemon.selects.count == 1 })
        links.current = daemon.link(2)
        await daemon.restart(text: "one\ntwo\n")
        #expect(await waitFor { await daemon.selects.count == 2 })
        #expect(await daemon.selects.last?.epoch == "e2")
        #expect(await daemon.selects.last?.location == 5)
        await editor.stop()
    }

    @Test func aReportRefusedNotFoundReopensAndIsSentAgain() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.refuseNextSelect(ProtocolError(code: .notFound, message: "That selection is too far behind; open the file again"))
        editor.reportSelection(EditorSelection(location: 2))
        #expect(await waitFor { await daemon.opens.count == 2 })
        #expect(await waitFor { await daemon.selects.count == 2 })
        #expect(await daemon.selects.map(\.location) == [2, 2])
        await editor.stop()
    }

    @Test func anotherRefusalIsNotRetried() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.refuseNextSelect(ProtocolError(code: .invalidRequest, message: "That selection is ahead of the file"))
        editor.reportSelection(EditorSelection(location: 2))
        #expect(await waitFor { await daemon.selects.count == 1 })
        #expect(await staysFalse(for: .milliseconds(50)) {
            let selects = await daemon.selects.count
            let opens = await daemon.opens.count
            return selects > 1 || opens > 1
        })
        // The next move goes as usual.
        editor.reportSelection(EditorSelection(location: 1))
        #expect(await waitFor { await daemon.selects.count == 2 })
        await editor.stop()
    }

    @Test func nothingIsSentBeforeTheBufferIsOpen() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "abc")
        let editor = EditorSession(key: EditorSessionTests.key, source: { daemon.link(1) }, backoff: .standard, clock: ManualClock())
        editor.reportSelection(EditorSelection(location: 1))
        editor.start()
        _ = await waitFor { editor.phase == .open }
        // The report made before the open goes once the buffer is held.
        #expect(await waitFor { await daemon.selects.count == 1 })
        await editor.stop()
    }
}
