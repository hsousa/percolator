import Foundation
import Testing
@testable import PercolatorProtocol

/// A table in a panel's tree and the columns kept with its tab (#1567), protocol 265.
@Suite(.timeLimit(.minutes(1))) struct PanelTableWireTests {
    private static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private static let tab = PanelTabID(host: HostID(rawValue: "h"), local: "t")

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func table(_ text: String) throws -> PanelTable {
        guard case .table(let table) = try decode(PanelNode.self, text) else { throw CancellationError() }
        return table
    }

    @Test func aTableDecodesAndGoesBackAsItCame() throws {
        let text = #"{"columns":[{"id":"title","sortable":true,"title":"Issue"},{"hidden":true,"id":"s","title":"Status","width":"small"}],"id":"t","kind":"table","sections":[{"id":"a","rows":[{"cells":{"s":{"action":{"action":{"verb":"open.url"},"title":"Open"},"badges":[{"text":"New"}],"value":{"kind":"count","value":3}}},"id":"r","title":"R"}]}],"selection":"single","sort":[{"column":"s","descending":true}],"sticky":2}"#
        let node = try decode(PanelNode.self, text)
        #expect(try json(node) == text)
        #expect(node.kind == "table")
        let table = try table(text)
        #expect(table.columns.map(\.id) == ["title", "s"])
        #expect(table.columns[1].hidden == true && table.columns[1].width == .small && table.columns[0].sortable == true)
        #expect(table.sort == [PanelTableSort(column: "s", descending: true)])
        #expect(table.sticky == 2)
        #expect(node.rowList?.selection == .single)
        let cell = node.rowList?.allRows.first?.cells?["s"]
        #expect(cell?.value == .count(3, symbol: nil))
        #expect(cell?.action?.title == "Open" && cell?.badges?.map(\.text) == ["New"])
    }

    @Test func badPartsAreDroppedAndTheRestStays() throws {
        let table = try table(#"""
            {"kind":"table","id":"t","sticky":"two","sort":[{"column":"a"},7,{"column":"a","descending":true},{"column":"b","descending":"x"},{"column":"c"}],
             "columns":[{"id":"a","title":"A","width":"huge","hidden":"no"},{"id":"b"},{"id":"c","title":"C"}],
             "sections":[{"id":"s","rows":[{"id":"r","title":"R","cells":{"a":7,"c":{"value":{"kind":"chart"},"badges":[3,{"text":"x"}],"action":{"title":"No verb"}}}}]}]}
            """#)
        #expect(table.columns.map(\.title) == ["A", "C"], "a column without a title goes")
        #expect(table.columns[0].width == nil && table.columns[0].hidden == nil && table.sticky == nil)
        #expect(table.sort == [PanelTableSort(column: "a"), PanelTableSort(column: "b")], "two at most, each column once")
        let cells = table.list.allRows[0].cells
        #expect(cells?.keys.sorted() == ["c"])
        #expect(cells?["c"]?.badges?.map(\.text) == ["x"] && cells?["c"]?.action == nil)
        if case .unknown(let kind, _)? = cells?["c"]?.value { #expect(kind == "chart") } else { Issue.record("no placeholder") }
    }

    @Test(arguments: [
        #"{"kind":"table","columns":[],"sections":[]}"#, #"{"kind":"table","id":"t","sections":[]}"#,
        #"{"kind":"table","id":"t","columns":[]}"#, #"{"kind":"table","id":"t","columns":{},"sections":[]}"#,
    ])
    func aTableWithoutItsIdColumnsOrSectionsIsAPlaceholder(text: String) throws {
        guard case .unknown(let kind, _) = try decode(PanelNode.self, text) else { Issue.record("\(text)"); return }
        #expect(kind == "table")
    }

    @Test func aSortGoesThroughTheTabsState() {
        let sort = [PanelTableSort(column: "a", descending: true), PanelTableSort(column: "b")]
        let value = PanelTableSort.value(of: sort)
        #expect(value == .array([.object(["column": .string("a"), "descending": .bool(true)]), .object(["column": .string("b")])]))
        #expect(PanelTableSort.list(from: value) == sort)
        for none: JSONValue? in [nil, .null, .string("a"), .array([]), .array([.string("a")]), .object([:])] {
            #expect(PanelTableSort.list(from: none) == nil)
        }
    }

    @Test func aTabKeepsItsTablesAndDropsBadOnes() throws {
        let columns = PanelTableColumns(widths: ["a": 90], order: ["b", "a"], hidden: ["b": true])
        let tab = PanelTab(id: Self.tab, panel: "p", tables: ["t": columns])
        let text = #"{"id":"h:t","panel":"p","tables":{"t":{"hidden":{"b":true},"order":["b","a"],"widths":{"a":90}}}}"#
        #expect(try json(tab) == text)
        #expect(try decode(PanelTab.self, text) == tab)
        #expect(try decode(PanelTab.self, #"{"id":"h:t","panel":"p"}"#).tables == nil, "an older daemon's")
        #expect(try decode(PanelTab.self, #"{"id":"h:t","panel":"p","tables":7}"#).tables == nil)
        let hostile = try decode(PanelTab.self, #"{"id":"h:t","panel":"p","tables":{"x":7,"t":{"widths":{"a":-4,"b":0,"c":70},"order":"a","hidden":[1]}}}"#)
        #expect(hostile.tables == ["t": PanelTableColumns(widths: ["c": 70])])
    }

    @Test func settingColumnsIsARequestOnlyNewDaemonsGet() throws {
        let request = Request.panelSetColumns(PanelSetColumnsParams(
            sessionID: Self.session, tabID: Self.tab, table: "t", columns: PanelTableColumns(hidden: ["a": false])))
        let text = #"{"id":1,"method":"panel.setColumns","params":{"columns":{"hidden":{"a":false}},"sessionID":"h:s","tabID":"h:t","table":"t"},"type":"req"}"#
        #expect(try json(Envelope.request(id: 1, request)) == text)
        #expect(try decode(Envelope.self, text) == .request(id: 1, request))
        let reset = try decode(PanelSetColumnsParams.self, #"{"sessionID":"h:s","tabID":"h:t","table":"t"}"#)
        #expect(reset.columns == nil)
        #expect(!ProtocolFeature.isSupported(method: "panel.setColumns", byPeer: 264))
        #expect(ProtocolFeature.isSupported(method: "panel.setColumns", byPeer: 265))
    }

    @Test func noChangeIsEmpty() {
        #expect(PanelTableColumns().isEmpty && PanelTableColumns(widths: [:], order: [], hidden: [:]).isEmpty)
        #expect(!PanelTableColumns(hidden: ["a": false]).isEmpty, "shown by hand is a change")
    }

    @Test func savedColumnsHaveALimit() {
        #expect(PanelTab.fits(tables: ["t": PanelTableColumns(order: ["a", "b"])]))
        #expect(!PanelTab.fits(tables: ["t": PanelTableColumns(order: [String(repeating: "a", count: PanelTab.maxJSONBytes)])]))
    }

    /// Only controls with a value have a key in the state, which a table's id may not repeat.
    @Test func aControlWithAValueNamesItsState() throws {
        let items = try decode([PanelToolbarItem].self, #"""
            [{"kind":"segmented","id":"a","options":[]},{"kind":"picker","id":"b","options":[]},{"kind":"search","id":"c"},
             {"kind":"toggle","id":"d","title":"D"},{"kind":"button","id":"e","title":"E","action":{"verb":"refresh"}},{"kind":"spacer"},{"kind":"later"}]
            """#)
        #expect(items.map(\.stateID) == ["a", "b", "c", "d", nil, nil, nil])
    }
}
