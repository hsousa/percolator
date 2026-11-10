import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct EditDiffTests {
    @Test func marksChangedLinesAndKeepsContext() {
        let lines = EditDiff.lines(old: "a\nb\nc", new: "a\nx\nc")
        #expect(lines == [
            DiffLine(kind: .context, text: "a"), DiffLine(kind: .removed, text: "b"),
            DiffLine(kind: .added, text: "x"), DiffLine(kind: .context, text: "c"),
        ])
    }

    @Test func pureInsertionAndDeletion() {
        #expect(EditDiff.lines(old: "", new: "a").contains(DiffLine(kind: .added, text: "a")))
        #expect(EditDiff.lines(old: "a\nb", new: "a") == [DiffLine(kind: .context, text: "a"), DiffLine(kind: .removed, text: "b")])
    }

    static func tool(_ name: String, _ input: [String: JSONValue]) -> ToolRow {
        ToolRow(id: "t", name: name, input: .object(input), result: nil, children: [])
    }

    /// A lower bound on the diff's length (#456): never above the real count, capped, 0 when there is no diff.
    @Test(arguments: [
        tool("Edit", ["old_string": .string("a\nb\nc"), "new_string": .string("a\nx")]),
        tool("Edit", ["old_string": .string(""), "new_string": .string("a\r\nb\r\nc")]),
        tool("Edit", ["old_string": .string("same\nsame"), "new_string": .string("same\nsame")]),
        tool("Write", ["content": .string("one\ntwo\n")]),
        tool("MultiEdit", ["edits": .array([
            .object(["old_string": .string("a\nb"), "new_string": .string("c")]),
            .object(["new_string": .string("d\ne\nf")]),
        ])]),
    ])
    func minimumLineCountNeverExceedsTheDiff(_ tool: ToolRow) throws {
        let count = try #require(EditDiff.lines(for: tool)).count
        #expect(EditDiff.minimumLineCount(for: tool, cap: 100) <= count)
        #expect(EditDiff.minimumLineCount(for: tool, cap: 100) > 0)
        #expect(EditDiff.minimumLineCount(for: tool, cap: 1) == 1)
    }

    @Test func minimumLineCountStopsAtTheCap() {
        let big = String(repeating: "line\n", count: 10_000)
        #expect(EditDiff.minimumLineCount(for: Self.tool("Write", ["content": .string(big)]), cap: 16) == 16)
        let edits = JSONValue.array((0 ..< 40).map { _ in .object(["old_string": .string("a\nb"), "new_string": .string("c")]) })
        #expect(EditDiff.minimumLineCount(for: Self.tool("MultiEdit", ["edits": edits]), cap: 16) == 16)
    }

    @Test func minimumLineCountIsZeroWithoutADiff() {
        #expect(EditDiff.minimumLineCount(for: Self.tool("Bash", ["command": .string("a\nb")]), cap: 16) == 0)
        #expect(EditDiff.minimumLineCount(for: Self.tool("Write", ["content": .number(1)]), cap: 16) == 0)
        #expect(EditDiff.minimumLineCount(for: Self.tool("MultiEdit", ["edits": .string("x")]), cap: 16) == 0)
    }
}
