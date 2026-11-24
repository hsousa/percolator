import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #941: answered calls carry their mark, standalone or in a group; the change hint stays true.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DecisionMarkInsertionTests {
    typealias C = TodoCardInsertionTests

    static func tool(_ id: String) -> ToolRow { ToolRow(id: id, name: "Bash", input: .object([:]), result: nil, children: []) }

    @Test func aMarkedCallCarriesItsMarkAndOthersStay() {
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("a")), .tool(Self.tool("b")), C.reply("r0")]
        let out = DecisionMarkInsertion.rows(rows, marks: ["b": .denied])
        #expect(out == [C.prompt("u0"), .tool(Self.tool("a")), .tool(Self.tool("b").marked(.denied)), C.reply("r0")])
    }

    @Test func aGroupMemberCarriesItsMark() {
        let group = TranscriptRow.toolGroup(ToolGroup(tools: [Self.tool("a"), Self.tool("b")]))
        let out = DecisionMarkInsertion.rows([group], marks: ["a": .allowed])
        #expect(out == [.toolGroup(ToolGroup(tools: [Self.tool("a").marked(.allowed), Self.tool("b")]))])
    }

    @Test func noMarksIsTheBaseItself() {
        let base = C.base([C.prompt("u0"), .tool(Self.tool("a"))], generation: 9_100_001, changes: nil)
        let insertion = DecisionMarkInsertion()
        let out = insertion.rows(base, marks: [:])
        #expect(out.generation == base.generation)
        let unmatched = insertion.rows(base, marks: ["zzz": .allowed])
        #expect(Array(unmatched) == Array(base))
    }

    /// A mark arrives for the second call: only rows from it on are new, and the same base again is the same output.
    @Test func theOutputRewritesFromTheFirstMarkedRowAndHoldsItsHint() {
        let insertion = DecisionMarkInsertion()
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("a")), .tool(Self.tool("b")), C.reply("r0")]
        let first = insertion.rows(C.base(rows, generation: 9_200_001, changes: nil), marks: [:])
        #expect(first.generation == 9_200_001)
        let marked = insertion.rows(C.base(rows, generation: 9_200_001, changes: nil), marks: ["b": .allowed])
        #expect(marked.generation != 9_200_001)
        #expect(Array(marked) == DecisionMarkInsertion.rows(rows, marks: ["b": .allowed]))
        #expect(marked.changes?.previous == 9_200_001)
        #expect(marked.changes?.stablePrefix == 2)
        let again = insertion.rows(C.base(rows, generation: 9_200_001, changes: nil), marks: ["b": .allowed])
        #expect(again.generation == marked.generation)
        // The reply streams on: the base moves, the marked call stays marked.
        let grown = rows + [C.reply("r1")]
        let next = insertion.rows(C.base(grown, generation: 9_200_002, changes: TranscriptRowChanges(previous: 9_200_001, stablePrefix: 4, changed: [])),
                                  marks: ["b": .allowed])
        #expect(Array(next) == DecisionMarkInsertion.rows(grown, marks: ["b": .allowed]))
        #expect(next.changes?.previous == marked.generation)
        #expect(next.changes?.stablePrefix == 2)
    }

    @Test func callsOlderThanTheWindowAreNotRescanned() {
        var rows: [TranscriptRow] = [.tool(Self.tool("old"))]
        for index in 0 ..< DecisionMarkInsertion.window { rows.append(C.reply("r\(index)")) }
        #expect(DecisionMarkInsertion.rows(rows, marks: ["old": .allowed]) == rows)
    }
}
