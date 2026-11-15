import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ApprovalSummaryTests {
    static func request(_ tool: String, _ input: JSONValue) -> PermissionRequest {
        PermissionRequest(id: "r", toolName: tool, toolUseID: nil, input: input, description: nil, questions: nil)
    }

    @Test func bashShowsTheCommandAndFilesShowThePath() {
        #expect(ApprovalSummary.text(for: Self.request("Bash", .object(["command": .string("rm -rf build")]))) == "rm -rf build")
        #expect(ApprovalSummary.text(for: Self.request("Edit", .object(["file_path": .string("/a/b.swift")]))) == "Edit /a/b.swift")
        #expect(ApprovalSummary.text(for: Self.request("Mystery", .object(["x": .number(1)]))).hasPrefix("Mystery"))
    }

    @Test func unknownToolsUseStableCompactJSON() {
        let text = ApprovalSummary.text(for: Self.request("Mystery", .object(["b": .string("/x"), "a": .bool(true)])))
        #expect(text == #"Mystery {"a":true,"b":"/x"}"#)
    }

    /// #583: the card shows the request whole (scrolling), but never lays out a huge input on every surface layout.
    @Test func displayShowsUpToTheLimitThenSaysTheRestIsCut() {
        let short = String(repeating: "a", count: ApprovalSummary.displayLimit)
        #expect(ApprovalSummary.display(short) == short)
        let long = short + "TAIL"
        let shown = ApprovalSummary.display(long)
        #expect(shown.hasPrefix(short))
        #expect(!shown.contains("TAIL"))
        #expect(shown.count > short.count, "no note that the rest was cut")
    }

    /// #639: the card's body re-evaluates on every surface pass; the summary (JSON for unknown tools) is built once per
    /// request.
    @MainActor @Test func theMemoBuildsOncePerRequest() {
        let memo = ApprovalSummary.Memo()
        let first = Self.request("Mystery", .object(["a": .bool(true)]))
        for _ in 0..<3 { #expect(memo.display(for: first) == #"Mystery {"a":true}"#) }
        #expect(memo.builds == 1)
        let second = PermissionRequest(
            id: "r2", toolName: "Mystery", toolUseID: nil, input: .object(["b": .bool(false)]), description: nil, questions: nil)
        #expect(memo.display(for: second) == #"Mystery {"b":false}"#)
        #expect(memo.display(for: second) == #"Mystery {"b":false}"#)
        #expect(memo.builds == 2)
        // Ids can repeat (Codex's counter restarts with its app-server): another request under the same id rebuilds.
        let reused = Self.request("Bash", .object(["command": .string("rm -rf build")]))
        #expect(memo.display(for: first) == #"Mystery {"a":true}"#)
        #expect(memo.display(for: reused) == "rm -rf build")
        #expect(memo.builds == 4)
    }

    /// The limit counts characters; the fast byte check must not cut text of multi-byte characters within it.
    @Test func displayKeepsMultiByteTextUpToTheLimit() {
        let accents = String(repeating: "é", count: ApprovalSummary.displayLimit)
        #expect(ApprovalSummary.display(accents) == accents)
        let emoji = String(repeating: "👩‍👩‍👧", count: ApprovalSummary.displayLimit)
        #expect(ApprovalSummary.display(emoji) == emoji)
        #expect(ApprovalSummary.display(emoji + "x").hasPrefix(emoji))
        #expect(!ApprovalSummary.display(emoji + "x").hasSuffix("x"))
    }
}
