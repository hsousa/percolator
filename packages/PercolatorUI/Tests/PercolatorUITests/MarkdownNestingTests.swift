import Foundation
import Testing
@testable import PercolatorUI

/// Hostile nesting (#1659): other people's text never overflows the stack of the thread that parses it. Each parse here
/// runs where the app runs it, on a small background stack.
@Suite(.timeLimit(.minutes(1))) struct MarkdownNestingTests {
    private func parsed(_ text: String) async -> [AgentMarkdownBlock] {
        await Task.detached { AgentMarkdown.parse(text, imageScheme: nil, style: .verbatim) }.value
    }

    private static func repeated(_ text: String, _ count: Int) -> String { String(repeating: text, count: count) }

    @Test(arguments: [33, 200, 20_000]) func quotesNestedTooDeepAreTheirSource(depth: Int) async {
        let text = Self.repeated(">", depth) + "x"
        #expect(await parsed(text) == [.prose([ProseRow(AttributedString(text))])])
    }

    @Test func aFewNestedQuotesStillDraw() async throws {
        guard case .prose(let rows)? = await parsed(Self.repeated("> ", 32) + "x").first else { Issue.record("no prose"); return }
        #expect(rows.first.map { String($0.text.characters) } == "x" && rows.first?.quoteBar == 0)
    }

    @Test(arguments: ["**", "~~", "*_"]) func deepInlineMarkupParses(delimiter: String) async throws {
        let text = Self.repeated(delimiter, 2000) + "x" + Self.repeated(String(delimiter.reversed()), 2000)
        #expect(await parsed(text).count == 1)
    }

    @Test func deepImagesAndListsParse() async {
        #expect(await parsed(Self.repeated("![", 2000) + "x" + Self.repeated("](a)", 2000)).count == 1)
        #expect(await !parsed(Self.repeated("- ", 2000) + "x").isEmpty)
        #expect(await !parsed((0 ..< 150).map { Self.repeated("  ", $0) + "- x" }.joined(separator: "\n")).isEmpty)
    }

    @Test func moreMarkupThanAnyStackHoldsIsItsSource() async {
        let text = Self.repeated("*a ", MarkdownNesting.maxLevels + 1)
        #expect(await parsed(text) == [.prose([ProseRow(AttributedString(text))])])
    }

    @Test func theBoundCountsLineStartsAndAParagraphsDelimiters() {
        #expect(MarkdownNesting.bound("plain text") == (0, 0))
        #expect(MarkdownNesting.bound("> > a\n\n**b**\nc *d*\n\n*e*") == (4 + 6, 2))
        #expect(MarkdownNesting.bound("a\r\n\r\n>>> b") == (4, 3))
        #expect(MarkdownNesting.bound("") == (0, 0))
    }
}
