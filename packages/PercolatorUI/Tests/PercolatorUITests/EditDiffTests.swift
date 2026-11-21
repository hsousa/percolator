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
}
