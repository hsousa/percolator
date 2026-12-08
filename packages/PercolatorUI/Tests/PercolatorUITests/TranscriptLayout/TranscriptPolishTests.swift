import CoreText
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #857: the transcript polish pass: the bubble's radius, code at prose − 1, wrapped tool output, no chevron on a call
/// with nothing to expand.
@Suite(.timeLimit(.minutes(1))) struct TranscriptPolishTests {
    static let context = ToolRowLayoutTests.context

    static func fontSize(_ string: NSAttributedString) -> Double {
        let font = string.attribute(kCTFontAttributeName as NSAttributedString.Key, at: 0, effectiveRange: nil) as! CTFont  // swiftlint:disable:this force_cast
        return Double(CTFontGetSize(font))
    }

    // MARK: Bubble

    @Test func theBubbleCornerRadiusIs16() {
        #expect(PromptBubbleMetrics.cornerRadius == 16)
    }

    // MARK: Code type

    @Test func codeIsOnePointUnderTheProseAndScalesWithTheBody() {
        #expect(TranscriptType.codeSize(bodySize: TranscriptType.defaultBodySize) == TranscriptType.defaultBodySize - 1)
        #expect(TranscriptType.codeSize(bodySize: 30) == 2 * TranscriptType.codeSize(bodySize: TranscriptType.designBodySize))
    }

    @Test func aCodeBlockDrawsAtTheCodeSize() throws {
        let row = try #require(CodeTableLayoutTests.reply(CodeTableLayoutTests.fence("let x = 1")))
        let piece = try #require(row.pieces.first)
        let (text, _) = try #require(CodeTableLayoutTests.codeText(piece.layout))
        #expect(Self.fontSize(text.layout.string) == TranscriptType.codeSize(bodySize: TranscriptType.designBodySize))
        #expect(CodeBlockMetrics.lineSpacing == 3)
    }

    @Test func toolOutputDrawsAtTheCodeSizeAndItsTitleStaysAtCallout() throws {
        let row = try #require(ToolRowLayoutTests.layout(ToolRowLayoutTests.tool(result: ToolRowLayoutTests.result("hello"))))
        let output = try #require(row.pieces.compactMap { $0.layout.texts.first?.layout.string }.first { $0.string == "hello" })
        #expect(Self.fontSize(output) == TranscriptType.codeSize(bodySize: TranscriptType.designBodySize))
        let title = try #require(row.pieces.first?.layout.texts.first?.layout.string)
        #expect(Self.fontSize(title) == TranscriptType.size(.callout, bodySize: TranscriptType.designBodySize))
    }

    @Test func anInlineDiffDrawsAtTheCodeSize() throws {
        let result = DiffLayout.make(DiffBlock(path: nil, lines: [DiffLine(kind: .added, text: "x")]), language: nil, width: 600,
                                     bodySize: TranscriptType.designBodySize, root: nil)
        let text = try #require(result.lines.texts.last?.layout.string)
        #expect(Self.fontSize(text) == TranscriptType.codeSize(bodySize: TranscriptType.designBodySize))
    }

    // MARK: Wrapped output

    @Test func longToolOutputLinesWrapInsteadOfScrollingSideways() throws {
        let line = String(repeating: "word ", count: 400) + "end"
        let row = try #require(ToolRowLayoutTests.layout(ToolRowLayoutTests.tool(result: ToolRowLayoutTests.result(line))))
        let piece = try #require(row.pieces.first { $0.layout.texts.first?.layout.string.string == line })
        let text = try #require(piece.layout.texts.first?.layout)
        #expect(text.lines.count > 1)
        #expect(!piece.layout.decorations.contains { if case .clip = $0 { true } else { false } })
    }

    // MARK: Chevron

    static let bodyless: [(String, ToolRow)] = [
        ("TodoWrite", ToolRowLayoutTests.tool("TodoWrite", input: .object(["todos": .array([])]))),
        ("TodoWrite result", ToolRowLayoutTests.tool("TodoWrite", input: .object(["todos": .array([])]),
                                                     result: ToolRowLayoutTests.result("Todos modified"))),
        ("Bash", ToolRowLayoutTests.tool("Bash", input: .null)),
        ("Bash empty result", ToolRowLayoutTests.tool("Bash", result: ToolRowLayoutTests.result(""))),
    ]

    @Test(arguments: bodyless) func aCallWithNothingToExpandHasNoChevronAndNoToggle(_ name: String, _ tool: ToolRow) throws {
        #expect(!ToolSummary.isExpandable(tool), "\(name)")
        let row = try #require(ToolRowLayoutTests.layout(tool))
        #expect(row.folds.isEmpty)
        #expect(!row.regions.contains { $0.kind == .toggle })
        let region = try #require(row.regions.first { $0.id == "tool-line-\(tool.id)" })
        #expect(region.collapsedText == nil)
    }

    static let withBody: [(String, ToolRow)] = [
        ("Bash result", ToolRowLayoutTests.tool("Bash", result: ToolRowLayoutTests.result("ok"))),
        ("Read result", ToolRowLayoutTests.tool("Read", input: .object(["file_path": .string("/a")]), result: ToolRowLayoutTests.result("x"))),
        ("TodoWrite error", ToolRowLayoutTests.tool("TodoWrite", result: ToolRowLayoutTests.result("bad", error: true))),
        ("Unknown tool input", ToolRowLayoutTests.tool("Frobnicate", input: .object(["a": .string("b")]))),
    ]

    @Test(arguments: withBody) func aCallWithABodyKeepsItsChevronAndToggle(_ name: String, _ tool: ToolRow) throws {
        #expect(ToolSummary.isExpandable(tool), "\(name)")
        let row = try #require(ToolRowLayoutTests.layout(tool))
        #expect(row.folds.contains { $0.key == tool.id })
        #expect(row.regions.contains { $0.kind == .toggle && $0.key == tool.id })
    }
}
