import Foundation
import Testing
@testable import PercolatorProtocol

/// Nested list rows on the wire (221, #1436): `PanelRow.children` and its initial `collapsed`.
@Suite(.timeLimit(.minutes(1))) struct PanelRowChildrenWireTests {
    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    /// A row `levels` deep: `r1` holds `r2` … holds `r<levels>`.
    private func chain(_ levels: Int) -> String {
        (1...levels).reversed().reduce("") { inner, level in
            inner.isEmpty ? #"{"id":"r\#(level)","title":"R"}"# : #"{"id":"r\#(level)","title":"R","children":[\#(inner)]}"#
        }
    }

    private func depth(_ row: PanelRow) -> Int { 1 + (row.children ?? []).map(depth).reduce(0, max) }

    @Test func childrenAndCollapsedArePinned() throws {
        let text = #"{"children":[{"id":"job","title":"Job","children":[{"id":"step","title":"Step"}]}],"collapsed":true,"id":"run","title":"Run"}"#
        let row = try decode(PanelRow.self, text)
        #expect(row.collapsed == true)
        #expect(row.children?.map(\.id) == ["job"])
        #expect(row.children?.first?.children?.map(\.id) == ["step"])
        #expect(try JSONValue.decoded(json(row)) == JSONValue.decoded(text))
    }

    @Test func anOlderRowHasNoChildren() throws {
        let row = try decode(PanelRow.self, #"{"id":"r","title":"R"}"#)
        #expect(row.children == nil && row.collapsed == nil)
        #expect(try json(row) == #"{"id":"r","title":"R"}"#)
    }

    @Test func aBadChildIsDroppedAndABadCollapsedReadsNil() throws {
        let row = try decode(PanelRow.self, #"{"id":"r","title":"R","collapsed":"yes","children":[{"id":"a"},7,{"id":"b","title":"B"}]}"#)
        #expect(row.collapsed == nil)
        #expect(row.children?.map(\.id) == ["b"])
        let notAList = try decode(PanelRow.self, #"{"id":"r","title":"R","children":{"id":"b","title":"B"}}"#)
        #expect(notAList.children == nil)
    }

    @Test func nestingStopsAtTheMaximumDepth() throws {
        let kept = try decode(PanelRow.self, chain(PanelRow.maxDepth))
        #expect(depth(kept) == PanelRow.maxDepth)
        let deep = try decode(PanelRow.self, chain(PanelRow.maxDepth + 5))
        #expect(depth(deep) == PanelRow.maxDepth)
        let section = try decode(PanelSection.self, #"{"id":"s","rows":[\#(chain(PanelRow.maxDepth + 1))]}"#)
        #expect(section.rows.map(depth) == [PanelRow.maxDepth])
    }

    @Test func allRowsWalksDepthFirstInDrawnOrder() throws {
        let section = try decode(PanelSection.self, #"""
        {"id":"s","rows":[
          {"id":"a","title":"A","children":[{"id":"a1","title":"A1","children":[{"id":"a1x","title":"X"}]},{"id":"a2","title":"A2"}]},
          {"id":"b","title":"B"}
        ]}
        """#)
        #expect(section.allRows.map(\.id) == ["a", "a1", "a1x", "a2", "b"])
        let list = try decode(PanelList.self, #"{"sections":[{"id":"s","rows":[{"id":"a","title":"A","children":[{"id":"c","title":"C"}]}]},{"id":"t","rows":[{"id":"d","title":"D"}]}]}"#)
        #expect(list.allRows.map(\.id) == ["a", "c", "d"])
    }
}
