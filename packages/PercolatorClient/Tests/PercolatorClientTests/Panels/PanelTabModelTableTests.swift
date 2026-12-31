import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A table in `PanelTabModel` (#1567): its rows act as a list's; its sort reruns the program through the tab's state; its columns
/// are saved without a run.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelTableTests {
    typealias Base = PanelTabModelTests

    static func tree(rows: String = #"{"id":"a","title":"A","lazyDetail":true,"children":[{"id":"b","title":"B","cells":{"s":{"action":{"title":"Edit","form":{"id":"f","fields":[],"submit":{"title":"Save","action":{"verb":"callback","id":"save"}}}}}}}]}"#) throws -> PanelTree {
        try Base.tree(#"""
        {"panelAPI":1,"body":{"kind":"table","id":"t","columns":[{"id":"title","title":"Name","sortable":true},{"id":"s","title":"Status","sortable":true},{"id":"n","title":"Note"}],
         "sort":[{"column":"s"}],"sections":[{"id":"x","rows":[\#(rows)]}]}}
        """#)
    }

    private func started(_ source: Base.FakeSource, state: [String: JSONValue]? = nil) async throws -> PanelTabModel {
        var session = Fixtures.session("s", in: Fixtures.project())
        var tab = PanelTab(id: Base.tabID, panel: "p")
        tab.state = state
        session.panelTabs = [tab]
        source.sessions[Base.session] = session
        source.answer = .success(Base.view(try Self.tree()))
        let model = PanelTabModel(key: Base.key, source: source, clock: ManualClock())
        model.start()
        await waitUntil { model.phase != .loading }
        return model
    }

    @Test func itsRowsSelectLoadDetailsAndHoldForms() async throws {
        let source = Base.FakeSource()
        let model = try await started(source)
        #expect(model.table?.id == "t" && model.sections?.count == 1)
        model.select(["a"])
        await waitUntil { source.acts.count == 1 }
        #expect(source.acts == [.detail(row: "a")])
        #expect(model.shownDetail(of: "a") == .loading)
        source.emit(Base.view(try Self.tree(rows: #"{"id":"c","title":"C"}"#), at: 2))
        await waitUntil { model.row("c") != nil }
        #expect(model.selection.isEmpty)
        #expect(PanelTabModel.forms(in: try Self.tree()).keys.map(\.id) == ["f"], "a cell's own form")
        await model.stop()
    }

    @Test func aHeadingClickIsSentAsTheTablesState() async throws {
        let source = Base.FakeSource()
        let model = try await started(source, state: ["q": .string("x")])
        #expect(model.chosenSort.isEmpty, "the program's order is no choice")
        model.clickSort("n")
        #expect(model.chosenSort.isEmpty, "not sortable")
        model.clickSort("title")
        model.clickSort("s")
        let both = [PanelTableSort(column: "title"), PanelTableSort(column: "s")]
        #expect(model.chosenSort == both)
        await waitUntil { source.states.count == 2 }
        #expect(source.states.last == ["q": .string("x"), "t": PanelTableSort.value(of: both)])
        model.setSort([])
        await waitUntil { source.states.count == 3 }
        #expect(model.chosenSort.isEmpty && source.states.last?["t"] == .array([]))
        model.setSort([])
        #expect(source.columns.isEmpty)
        await model.stop()
        #expect(source.states.count == 3, "no change, no run")
    }

    @Test func columnsShowAtOnceAndAreSavedOnce() async throws {
        let source = Base.FakeSource()
        source.storesColumns = false
        let model = try await started(source)
        let wide = PanelTableColumns(widths: ["s": 120])
        model.setColumns(wide)
        #expect(model.savedColumns == wide)
        model.setColumns(wide)
        await waitUntil { model.columnEdits["t"]?.answered == true }
        #expect(source.columns.map(\.table) == ["t"] && source.columns.map(\.columns) == [wide])
        #expect(model.savedColumns == wide, "answered before the upsert came")
        source.store(wide, of: "t")
        let others = PanelTableColumns(hidden: ["s": true])
        source.store(others, of: "t")
        #expect(model.savedColumns == others, "another client's change")
        model.setColumns(PanelTableColumns())
        #expect(model.savedColumns == nil)
        await waitUntil { source.columns.count == 2 }
        #expect(source.columns.last?.columns == nil && source.states.isEmpty, "no run")
        await model.stop()
    }

    @Test func aSavedChangeNeverComesBackWhenAnotherClientUndoesIt() async throws {
        let source = Base.FakeSource()
        source.storesColumns = false
        let model = try await started(source)
        let hidden = PanelTableColumns(hidden: ["s": true])
        model.setColumns(hidden)
        await waitUntil { model.columnEdits["t"]?.answered == true }
        source.store(hidden, of: "t")
        await waitUntil { model.columnEdits.isEmpty }
        source.store(nil, of: "t")
        #expect(model.savedColumns == nil)
        // The upsert before the answer.
        source.storesColumns = true
        model.setColumns(hidden)
        await waitUntil { source.columns.count == 2 && model.columnEdits.isEmpty }
        source.store(nil, of: "t")
        #expect(model.savedColumns == nil && model.columnEdits.isEmpty)
        await model.stop()
    }

    @Test func aRefusedChangeSnapsBackAndSaysWhy() async throws {
        let source = Base.FakeSource()
        source.columnsResult = .failure(ProtocolError(code: .invalidRequest, message: "Archived"))
        let model = try await started(source)
        model.setColumns(PanelTableColumns(widths: ["s": 120]))
        await waitUntil { model.actionError != nil }
        #expect(model.actionError == "Archived" && model.savedColumns == nil)
        await model.stop()
    }

    @Test func anOlderDaemonKeepsNoColumns() async throws {
        let source = Base.FakeSource()
        source.refusedMethods = ["panel.setColumns"]
        let model = try await started(source)
        #expect(!model.canSetColumns)
        model.setColumns(PanelTableColumns(widths: ["s": 120]))
        #expect(model.savedColumns == nil && model.columnEdits.isEmpty)
        await model.stop()
    }
}
