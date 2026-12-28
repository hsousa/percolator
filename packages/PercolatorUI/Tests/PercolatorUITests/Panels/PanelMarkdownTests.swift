import Foundation
import Testing
@testable import PercolatorUI

/// A panel's Markdown (#1659) reads as its author wrote it, and a refresh never blanks it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelMarkdownTests {
    private func prose(_ text: String, _ style: AgentMarkdown.Style) throws -> AttributedString {
        guard case .prose(let rows)? = AgentMarkdown.parse(text, imageScheme: nil, style: style).first else { throw CancellationError() }
        return try #require(rows.first).text
    }

    @Test func aLineBreakStaysALineBreak() throws {
        let text = "Version: 1.2\nOS: *macOS\n27*"
        #expect(String(try prose(text, .verbatim).characters) == "Version: 1.2\nOS: macOS\n27")
        #expect(String(try prose(text, .prose).characters) == "Version: 1.2 OS: macOS 27")
        #expect(String(try prose("- a\n  b", .verbatim).characters) == "a\nb")
    }

    @Test(arguments: ["https://deploy-12--site.example/a", "https://a.example/compare/v1...v2"])
    func aBareURLKeepsItsPunctuation(url: String) throws {
        let text = try prose("See \(url) now", .verbatim)
        #expect(text.runs.compactMap(\.link).map(\.absoluteString) == [url])
        #expect(String(text.characters) == "See \(url) now")
    }

    @Test func flagsAndQuotesStayAsWritten() throws {
        #expect(String(try prose("run foo --verbose \"x\"", .verbatim).characters) == "run foo --verbose \"x\"")
    }

    @Test func thePanelsCacheParsesVerbatim() {
        let text = "a\nb --c"
        #expect(MarkdownBlockCache.panels.parse(text, linkingFiles: false) == AgentMarkdown.parse(text, imageScheme: nil, style: .verbatim))
    }

    /// A refresh's new text shows the last one's blocks until it parses, also when texts come faster than parses.
    @Test func aNewTextShowsThePreviousBlocksUntilItParses() {
        let cache = MarkdownBlockCache(countLimit: 10, style: .verbatim)
        let previous = PanelMarkdownPrevious()
        #expect(previous.blocks(before: "one", in: cache) == nil)
        let one = cache.parse("one", linkingFiles: false)
        #expect(previous.blocks(before: "two", in: cache) == one)
        #expect(previous.blocks(before: "two", in: cache) == one)
        #expect(previous.blocks(before: "three", in: cache) == one, "two never parsed")
        let three = cache.parse("three", linkingFiles: false)
        #expect(previous.blocks(before: "four", in: cache) == three)
    }
}
