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
}
