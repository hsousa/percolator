import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Go to line in the palette (#1171): `:120` / `:120:4` at the root is one row for the focused text preview, shown alone;
/// Return moves its caret (and the view scrolls to it).
@MainActor @Suite(.timeLimit(.minutes(1))) struct GoToLinePalettePluginTests {
    private let sessionID = SessionID(host: HostID(rawValue: "h"), local: "s")

    @MainActor private final class Host: EditorTextHost {
        var selected: [EditorSelection] = []
        func apply(_ ops: [TextOp], selection: EditorSelection) {}
        func select(_ selection: EditorSelection) { selected.append(selection) }
        func highlightsChanged() {}
        func highlightsReset() {}
        func scroll(toTop location: Int) {}
    }

    private func open(_ text: String) async -> (EditorSession, EditorDocument, Host) {
        let source = FakeEditorSource(text: text)
        let session = EditorSession(key: FilePreviewKey(session: sessionID, path: "Sources/a.swift"), source: { source })
        let document = EditorDocument(session: session, language: "swift", clock: ManualClock())
        let host = Host()
        document.host = host
        session.start()
        #expect(await waitUntil { session.phase == .open && document.text.length == (text as NSString).length })
        return (session, document, host)
    }

    private func model(_ plugins: [any PalettePlugin], clock: ManualClock = ManualClock()) -> PaletteModel {
        PaletteModel(plugins: plugins, context: PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")]),
                     clock: clock)
    }

    @Test func aLineAndColumnIsOneRowNamingTheFile() async {
        let (session, document, host) = await open("one\ntwo\nthree\n")
        let model = model([GoToLinePalettePlugin(document: document, name: "a.swift")])
        model.query = ":2:3"
        #expect(model.rows.map(\.item.title) == ["Go to line 2, column 3"])
        #expect(model.rows.first?.item.subtitle == "a.swift — 4 lines")
        #expect(model.selectedID == GoToLinePalettePlugin.itemID)
        var closed = false
        model.onClose = { closed = true }
        #expect(model.handle(.enter))
        #expect(closed)
        #expect(document.selection == EditorSelection(location: 6))
        #expect(host.selected == [EditorSelection(location: 6)], "the view selects (and scrolls to) it")
        await session.stop()
    }

    @Test func aLineAloneGoesToItsStartAndOutOfRangeClamps() async {
        let (session, document, _) = await open("one\ntwo")
        let model = model([GoToLinePalettePlugin(document: document, name: "a.swift")])
        model.query = ":2"
        #expect(model.rows.map(\.item.title) == ["Go to line 2"])
        model.query = ":120:9"
        #expect(model.rows.map(\.item.title) == ["Go to line 2, column 4"], "clamped to where it will land")
        #expect(model.handle(.enter))
        #expect(document.selection == EditorSelection(location: 7))
        await session.stop()
    }

    @Test func oneLineIsSingular() async {
        let (session, document, _) = await open("only")
        let model = model([GoToLinePalettePlugin(document: document, name: "a.swift")])
        model.query = ":1"
        #expect(model.rows.first?.item.subtitle == "a.swift — 1 line")
        await session.stop()
    }

    /// The row stands alone: nothing else is matched against `:12`, no daemon is asked.
    @Test func theRowHidesEveryOtherSectionAndAsksNoDaemon() async {
        let (session, document, _) = await open("a\nb\nc")
        let clock = ManualClock()
        let commands = PaletteSection(id: "commands", title: "Commands", order: 0)
        let found = PaletteSection(id: "found", title: "Found", order: 1, isAsync: true)
        let stub = StubPalettePlugin(sections: [commands, found])
        stub.instant = [PaletteItem(id: "x", title: "Line :12 things", section: "commands", actions: [])]
        stub.clock = clock
        let model = model([stub, GoToLinePalettePlugin(document: document, name: "a.swift")], clock: clock)
        model.query = ":12"
        #expect(model.rows.map(\.id) == [GoToLinePalettePlugin.itemID])
        #expect(!model.isSearching)
        clock.advance(by: .seconds(1))
        await Task.yield()
        #expect(stub.asked.isEmpty)
        // Junk after the colon: an ordinary query again.
        model.query = ":x"
        #expect(!model.rows.contains { $0.id == GoToLinePalettePlugin.itemID })
        await session.stop()
    }

    /// ⌘L's opening `:` is the plugin's too: no rows yet, and no daemon asked for ":".
    @Test func aLoneColonAsksNoDaemon() async {
        let (session, document, _) = await open("a\nb")
        let clock = ManualClock()
        let found = PaletteSection(id: "found", title: "Found", order: 1, isAsync: true)
        let stub = StubPalettePlugin(sections: [found])
        stub.clock = clock
        let model = model([stub, GoToLinePalettePlugin(document: document, name: "a.swift")], clock: clock)
        model.query = ":"
        #expect(model.rows.isEmpty)
        #expect(!model.isSearching)
        clock.advance(by: .seconds(1))
        await Task.yield()
        #expect(stub.asked.isEmpty)
        await session.stop()
    }

    /// No text preview focused (the plugin has no document): `:12` is an ordinary query.
    @Test func withoutAnEditorTheQueryIsOrdinary() {
        let commands = PaletteSection(id: "commands", title: "Commands", order: 0)
        let stub = StubPalettePlugin(sections: [commands])
        stub.instant = [PaletteItem(id: "x", title: "Run :12", section: "commands", actions: [])]
        let model = model([stub, GoToLinePalettePlugin(document: nil, name: "")])
        model.query = ":12"
        #expect(model.rows.map(\.id) == ["x"])
    }

    /// Only at the root: inside a scope or a pushed list `:` is typed text.
    @Test func aScopeKeepsItsOwnRows() async {
        let (session, document, _) = await open("a\nb")
        let commands = PaletteSection(id: "commands", title: "Commands", order: 0)
        let stub = StubPalettePlugin(sections: [commands])
        stub.scopes = [PaletteScope(id: "commands", title: "Commands", sections: ["commands"])]
        stub.instant = [PaletteItem(id: "x", title: "Run :1", section: "commands", actions: [])]
        let model = PaletteModel(
            plugins: [stub, GoToLinePalettePlugin(document: document, name: "a.swift")],
            context: PaletteContext(windowHost: .local, hosts: []), clock: ManualClock(), scope: "commands")
        model.query = ":1"
        #expect(model.rows.map(\.id) == ["x"])
        await session.stop()
    }

    @Test func goingToALineEndsTheTypingUndoStep() async {
        let (session, document, _) = await open("ab\ncd")
        #expect(document.edit(TextOp(offset: 2, length: 0, text: "x"), typing: true))
        document.goTo(EditorGoToLine.Request(line: 2, column: 1))
        #expect(document.selection == EditorSelection(location: 4))
        #expect(document.edit(TextOp(offset: 4, length: 0, text: "y"), typing: true))
        document.undo()
        #expect(document.text as String == "abx\ncd", "the second keystroke is its own step")
        await session.stop()
    }
}
